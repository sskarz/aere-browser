//
//  BrowserSettings.swift
//  Aere Browser (iPhone)
//
//  Everything there is to choose, on one page.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct BrowserSettings: View {
    @Environment(BrowserModel.self) private var model
    // (Not in the card, which stands in another column once an iPhone Duo is opened.)
    @State private var isTurningOff = false
    @State private var isLeaving = false

    var body: some View {
        let sync = SyncCard(isTurningOff: $isTurningOff, isLeaving: isLeaving)
        SettingsSheet(title: "Settings", scene: model.browser.sync.scene) {
            sync
        } root: { isWide in
            SettingsPage {
                if !isWide { sync }
                LookCard()
                SearchCard()
                TabsCard()
                PrivacyCard()
            }
        }
        .asksInSheet(isTurningOff)
        .background {
            Color.clear.alert("Turn sync off on this iPhone?", isPresented: $isTurningOff) {
                Button("Turn Off") {
                    isLeaving = true
                    Task {
                        await model.browser.sync.turnOff()
                        isLeaving = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Everything here stays, and so does everything on your Macs.") }
            .inkButtons()
        }
    }
}

private struct SearchCard: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show

    var body: some View {
        @Bindable var browser = model.browser
        SettingsCard("Search") {
            MarkPicker(label: "Search engine", choices: PhoneBrowser.engines.map { .init(id: $0.id, name: $0.name) },
                       chosen: Binding { browser.engineID } set: { browser.engineID = $0; show.play(.search(engine: $0, suggests: browser.suggests)) }) { EngineMark(id: $0) }
            SettingsSwitch(.letters, "Suggestions While You Type", isOn: $browser.suggests) { .search(engine: browser.engineID, suggests: $0) }
            SettingsMenu(.ask, "Ask AI With", choices: model.sidebar.askChoices.map { .init(id: $0.id, name: $0.name) }, chosen: $browser.askID) { _ in .search(engine: browser.engineID, suggests: browser.suggests) }
            SettingsLink(.search, "Site Searches", value: "\(model.sidebar.searchWords.count)", to: .searchWords)
            SettingsLink(.out, "Flight Paths", value: model.sidebar.flightPaths.isEmpty ? nil : "\(model.sidebar.flightPaths.count)", to: .flightPaths)
            SettingsSwitch(.find, "Pinned Tabs and Notes in Spotlight", isOn: Binding { model.systemSearch.isOn } set: { model.systemSearch.turn($0, browser) }) { _ in .search(engine: browser.engineID, suggests: browser.suggests) }
            SettingsLink(.clock, "History", to: .history)
        }
    }
}

private struct TabsCard: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var browser = model.browser
        SettingsCard("Tabs") {
            SettingsMenu(.drawer, "Put Old Tabs Away", choices: PhoneBrowser.archiveChoices.map { .init(id: $0.id, name: $0.name) }, chosen: $browser.archiveID) { .putAway(isOff: $0 == PhoneBrowser.neverArchive) }
            SettingsSwitch(.small, "Small Video Window", isOn: $model.hasSmallVideo) { .smallVideo(isOn: $0) }
            if HardwareKeyboard.shared.isThere { SettingsLink(.keyboard, "Keyboard Shortcuts", to: .keys) }
        }
    }
}
