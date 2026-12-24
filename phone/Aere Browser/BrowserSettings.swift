//
//  BrowserSettings.swift
//  Aere Browser (iPhone)
//
//  The few things to choose, and what sites and History left on the phone.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct BrowserSettings: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isClearing = false

    var body: some View {
        @Bindable var browser = model.browser
        let profile = model.sidebar.profile(model.sidebar.space.profile)?.name ?? ""
        NavigationStack {
            Form {
                SyncSection()
                Section {
                    Picker("Search With", selection: $browser.engineID) { ForEach(PhoneBrowser.engines) { Text($0.name).tag($0.id) } }
                    Toggle("Suggestions While You Type", isOn: $browser.suggests)
                } header: { Text("Search") } footer: { Text("For suggestions, what you type goes to the search engine. Addresses and anything that looks like a password never do.") }
                Section {
                    NavigationLink("History") { HistoryList() }
                    Button("Clear Website Data", role: .destructive) { isClearing = true }
                } header: { Text("On This iPhone") }
            }
            .scrollContentBackground(.hidden)
            .onPaper()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .background {
                Color.clear.alert("Clear website data? You\u{2019}ll be signed out of the sites you use in \u{201C}\(profile)\u{201D} on this iPhone.", isPresented: $isClearing) {
                    Button("Clear") { Task { await model.clearWebsiteData() } }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Your Macs keep theirs.") }
                .inkButtons()
            }
        }
    }
}

struct HistoryScreen: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack { HistoryList().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
    }
}

struct HistoryList: View {
    @Environment(BrowserModel.self) private var model
    @State private var visits: [PhoneVisit]?
    @State private var text = ""
    @State private var isClearing = false

    private var profile: UUID { model.sidebar.space.profile }

    var body: some View {
        List {
            ForEach(days, id: \.day) { day in
                Section(Self.name(of: day.day)) {
                    ForEach(day.visits) { visit in
                        Button {
                            model.sheet = nil
                            model.open(visit.url)
                        } label: {
                            HStack(spacing: 11) {
                                SiteMark(url: visit.url)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(visit.title).bold().lineLimit(1)
                                    Text("\(visit.host), \(visit.date.formatted(date: .omitted, time: .shortened))").font(.footnote).soft().lineLimit(1)
                                }
                            }
                        }
                        .foregroundStyle(Color.ink)
                    }
                    .onDelete { places in
                        let urls = places.map { day.visits[$0].url }
                        model.forgetHistory(urls)
                        visits?.removeAll { urls.contains($0.url) }
                    }
                }
            }
        }
        .overlay { if visits?.isEmpty == true { Text(text.isEmpty ? "Pages you visit show up here." : "Nothing found.").soft() } }
        .scrollContentBackground(.hidden)
        .onPaper()
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search History")
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .bottomBar) { Button("Clear All", role: .destructive) { isClearing = true }.disabled(visits?.isEmpty != false) } }
        .background {
            Color.clear.alert("Clear all of History?", isPresented: $isClearing) {
                Button("Clear All") {
                    model.forgetHistory()
                    visits = []
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Only on this iPhone. Your Macs keep theirs.") }
            .inkButtons()
        }
        .task(id: text) {
            let found = await model.browser.store.recent(text, profile: profile)
            if !Task.isCancelled { visits = found }
        }
    }

    private static func name(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    private var days: [(day: Date, visits: [PhoneVisit])] {
        Dictionary(grouping: visits ?? []) { Calendar.current.startOfDay(for: $0.date) }.map { (day: $0.key, visits: $0.value) }.sorted { $0.day > $1.day }
    }
}
