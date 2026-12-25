//
//  PrivacyScreens.swift
//  Aere Browser (iPhone)
//
//  In Settings: ads, cookie banners, and what sites left on this phone. For the profile of the Space that is open, as History is.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct PrivacySection: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        @Bindable var blocking = model.browser.blocking
        Section {
            Toggle("Block Ads and Trackers", isOn: $blocking.isOn)
            NavigationLink { FilterListsScreen() } label: { LabeledContent("Filter Lists", value: "\(blocking.lists.count(where: \.isOn))") }.disabled(!blocking.isOn)
            Toggle("Reject Cookie Banners", isOn: $blocking.rejectsBanners)
            NavigationLink("Cookies and Website Data") { SiteDataScreen() }
            NavigationLink("Clear Browsing Data") { ClearDataScreen() }
        } header: { Text("Privacy") }
    }
}

/// Which lists of ads and trackers are used, and how old they are.
struct FilterListsScreen: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let blocking = model.browser.blocking
        Form {
            Section {
                ForEach(blocking.lists) { list in Toggle(list.name, isOn: Binding { list.isOn } set: { blocking.setList(list.id, isOn: $0) }) }
            }
            Section {
                Button { blocking.update() } label: {
                    HStack {
                        Text("Update")
                        Spacer()
                        Group {
                            if blocking.isWorking { LoopMark(side: 18) } else if blocking.isMissingLists { Text("Some didn\u{2019}t load") } else if let date = blocking.updated {
                                Text(date.formatted(.relative(presentation: .named)))
                            }
                        }
                        .soft()
                        .transition(.opacity)
                    }
                    .animation(.default, value: blocking.isWorking)
                }
                .disabled(blocking.isWorking)
            }
        }
        .scrollContentBackground(.hidden)
        .onPaper()
        .navigationTitle("Filter Lists")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The sites that keep something here, and a swipe that takes it away.
struct SiteDataScreen: View {
    @Environment(BrowserModel.self) private var model
    @State private var sites: [String]?
    @State private var text = ""

    private var shown: [String] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? sites ?? [] : (sites ?? []).filter { $0.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        let shown = shown
        List {
            ForEach(shown, id: \.self) { site in
                HStack(spacing: 11) {
                    SiteMark(url: URL(string: "https://\(site)"))
                    Text(site).bold().lineLimit(1)
                }
            }
            .onDelete { places in
                let gone = Set(places.map { shown[$0] })
                sites?.removeAll(where: gone.contains)
                Task { await model.forgetData(of: gone) }
            }
        }
        .overlay {
            if sites == nil { LoopMark() } else if shown.isEmpty { Text(text.isEmpty ? "Nothing here" : "Nothing found").soft() }
        }
        .scrollContentBackground(.hidden)
        .onPaper()
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Sites")
        .navigationTitle("Cookies and Website Data")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton().disabled(sites?.isEmpty != false) } }
        .task { sites = await model.sitesWithData() }
    }
}

struct ClearDataScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var range = PhoneSiteData.ranges[0]
    @State private var takesHistory = true
    @State private var takesCookies = false
    @State private var takesFiles = false
    @State private var isAsking = false
    @State private var isClearing = false

    var body: some View {
        Form {
            Section {
                Picker("Time", selection: $range) { ForEach(PhoneSiteData.ranges) { Text($0.name).tag($0) } }
            }
            Section {
                Toggle("History", isOn: $takesHistory)
                Toggle("Cookies and Site Data", isOn: $takesCookies)
                Toggle("Cached Files", isOn: $takesFiles)
            }
            Section {
                Button { if takesCookies { isAsking = true } else { clear() } } label: {
                    HStack {
                        Text("Clear")
                        Spacer()
                        if isClearing { LoopMark(side: 18).transition(.opacity) }
                    }
                    .animation(.default, value: isClearing)
                }
                .disabled(isClearing || !(takesHistory || takesCookies || takesFiles))
            }
        }
        .scrollContentBackground(.hidden)
        .onPaper()
        .navigationTitle("Clear Browsing Data")
        .navigationBarTitleDisplayMode(.inline)
        .background {
            Color.clear.alert("Clear cookies? You\u{2019}ll be signed out of sites on this iPhone.", isPresented: $isAsking) {
                Button("Clear") { clear() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Your Macs keep theirs.") }
            .inkButtons()
        }
    }

    private func clear() {
        isClearing = true
        Task {
            await model.clear(range, history: takesHistory, cookies: takesCookies, files: takesFiles)
            isClearing = false
            dismiss()
        }
    }
}
