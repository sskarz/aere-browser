//
//  HistoryScreen.swift
//  Aere Browser (iPhone)
//
//  What was open in this profile, by day. A page of Settings, and a sheet of its own from the menu.
//

import AereBrowserKit
import Foundation
import SwiftUI

/// By itself, from the menu.
struct HistoryScreen: View {
    var body: some View { SettingsSheet(title: "History", scene: .history) {} root: { _ in HistoryList() } }
}

struct HistoryList: View {
    @Environment(BrowserModel.self) private var model
    @State private var visits: [PhoneVisit]?
    @State private var text = ""
    @State private var isClearing = false

    private var profile: UUID { model.sidebar.space.profile }

    var body: some View {
        SettingsList(prompt: "Search History", text: $text, scene: .history) {
            ForEach(days, id: \.day) { day in
                Section {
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
                } header: { Text(Self.name(of: day.day)).font(.small).soft().textCase(nil) }
            }
            if text.isEmpty, visits?.isEmpty == false {
                Section { Button("Clear All") { isClearing = true }.bold().foregroundStyle(Color.signal).frame(maxWidth: .infinity) }
            }
        }
        .overlay { if visits?.isEmpty == true { Text(text.isEmpty ? "Nothing yet" : "Nothing found").soft() } }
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
