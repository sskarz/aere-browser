//
//  PrivacyScreens.swift
//  Aere Browser (iPhone)
//
//  In Settings: ads, cookie banners, and what sites left on this phone. For the profile of the Space that is open, as History is.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct PrivacyCard: View {
    @Environment(BrowserModel.self) private var model
    @State private var sites: Int?

    var body: some View {
        @Bindable var blocking = model.browser.blocking
        SettingsCard("Privacy") {
            // The note: its rules didn't load so far, whatever the switch says.
            SettingsSwitch(.shield, "Block Ads and Trackers", stamp: .web, note: blocking.isMissing ? "Not blocking yet" : nil, isOn: $blocking.isOn) { .ads(isBlocking: $0) }
            SettingsSwitch(.cookie, "Reject Cookie Banners", stamp: .web, isOn: $blocking.rejectsBanners) { .cookies(isRejecting: $0) }
            SettingsLink(.drawer, "Cookies and Website Data", stamp: .web, value: sites.map(String.init), to: .websiteData)
            SettingsLink(.broom, "Clear Browsing Data", stamp: .web, to: .clearing)
        }
        // (Again when one comes back from there.)
        .onAppear { Task { sites = await model.sitesWithData().count } }
    }
}

/// The sites that keep something here, and a swipe that takes it away.
struct SiteDataList: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @State private var sites: [String]?
    @State private var text = ""

    private var shown: [String] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? sites ?? [] : (sites ?? []).filter { $0.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        let shown = shown
        SettingsList(prompt: "Search Sites", text: $text) {
            ForEach(shown, id: \.self) { site in
                HStack(spacing: 11) {
                    SiteMark(url: Self.url(of: site))
                    Text(site).bold().lineLimit(1)
                }
                .foregroundStyle(Color.ink)
            }
            .onDelete { places in
                let gone = Set(places.map { shown[$0] })
                sites?.removeAll(where: gone.contains)
                play()
                Task { await model.forgetData(of: gone) }
            }
        }
        .overlay {
            if sites == nil { LoopMark() } else if shown.isEmpty { Text(text.isEmpty ? "Nothing here" : "Nothing found").soft() }
        }
        .task {
            sites = await model.sitesWithData()
            if !Task.isCancelled { play() }
        }
    }

    private static func url(of site: String) -> URL? { URL(string: "https://\(site)") }

    /// Up to five of them, those whose icon is here first. With none left the picture stays as it was.
    private func play() {
        let urls = (sites ?? []).compactMap(Self.url), known = urls.filter { model.icon(for: $0) != nil }
        let first = (known + urls.filter { !known.contains($0) }).prefix(5)
        if !first.isEmpty { show.play(.sites(Array(first))) }
    }
}

struct ClearDataPage: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @State private var range = PhoneSiteData.ranges[0]
    @State private var takesHistory = true
    @State private var takesCookies = true
    @State private var takesFiles = true
    @State private var isAsking = false
    @State private var isClearing = false

    private var chosen: [Bool] { [takesHistory, takesCookies, takesFiles] }

    var body: some View {
        let profile = model.sidebar.profile(model.sidebar.space.profile)?.name ?? ""
        SettingsPage(scene: .clear(chosen, isSwept: false)) {
            SettingsChoice(label: "Time", values: PhoneSiteData.ranges.map { ($0, $0.word, $0.name) }, chosen: $range)
            SettingsCard {
                SettingsTick(.clock, "History", stamp: .web, isOn: $takesHistory)
                SettingsTick(.cookie, "Cookies and Site Data", stamp: .web, isOn: $takesCookies)
                SettingsTick(.folder, "Cached Files", stamp: .web, isOn: $takesFiles)
            }
            Button("Clear") {
                show.play(.clear(chosen, isSwept: false))
                isAsking = true
            }
            .buttonStyle(.inkPrimary)
            .disabled(isClearing || !chosen.contains(true))
        }
        .onChange(of: chosen) { show.play(.clear(chosen, isSwept: false)) }
        .background {
            Color.clear.alert(takesCookies ? "Clear browsing data? You\u{2019}ll be signed out of the sites you use in \u{201C}\(profile)\u{201D} on this iPhone." : "Clear browsing data?", isPresented: $isAsking) {
                Button("Clear") { clear() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your Macs keep theirs.") }
            .inkButtons()
        }
    }

    private func clear() {
        isClearing = true
        show.play(.clear(chosen, isSwept: true))
        Task {
            await model.clear(range, history: takesHistory, cookies: takesCookies, files: takesFiles)
            isClearing = false
        }
    }
}
