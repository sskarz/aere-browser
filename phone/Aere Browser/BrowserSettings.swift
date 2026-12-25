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
                SearchCard()
                TabsCard()
                PrivacyCard()
            }
        }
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
            EnginePicker(engine: Binding { browser.engineID } set: { browser.engineID = $0; show.play(.search(engine: $0, suggests: browser.suggests)) })
            SettingsSwitch(.letters, "Suggestions While You Type", isOn: $browser.suggests) { .search(engine: browser.engineID, suggests: $0) }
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
        }
    }
}

/// All of them side by side, the name of the chosen one below.
private struct EnginePicker: View {
    @Binding var engine: String
    @Namespace private var row
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(PhoneBrowser.engines) { one in
                    let isChosen = one.id == engine
                    Button { engine = one.id } label: {
                        EngineMark(id: one.id).padding(4)
                            .overlay { if isChosen { RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.signal, lineWidth: 2.4).matchedGeometryEffect(id: isCalm ? one.id : "chosen", in: row) } }
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(one.name)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            Text(PhoneBrowser.engines.first { $0.id == engine }?.name ?? "").font(.subheadline).fontWeight(.heavy).foregroundStyle(Color.ink).contentTransition(.opacity).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .animation(isCalm ? .fade : Feel.panel.animation, value: engine)
        .sensoryFeedback(.selection, trigger: engine)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search engine")
    }
}

private struct PrivacyCard: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @State private var isClearing = false

    var body: some View {
        let profile = model.sidebar.profile(model.sidebar.keptSpace.profile)?.name ?? ""
        SettingsCard("Privacy") {
            SettingsButton(.broom, "Clear Website Data", stamp: .web) {
                show.play(.clear([false, true, true], isSwept: false), touched: "Clear Website Data")
                isClearing = true
            }
        }
        .background {
            Color.clear.alert("Clear website data? You\u{2019}ll be signed out of the sites you use in \u{201C}\(profile)\u{201D} on this iPhone.", isPresented: $isClearing) {
                Button("Clear") {
                    show.play(.clear([false, true, true], isSwept: true), touched: "Clear Website Data")
                    Task { await model.clearWebsiteData() }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your Macs keep theirs.") }
            .inkButtons()
        }
    }
}
