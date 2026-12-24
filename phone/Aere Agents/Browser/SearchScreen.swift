//
//  SearchScreen.swift
//  Aere Agents
//
//  (iPhone browser) Where to? Over the page, with the best answer right above the field and the keyboard.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct SearchScreen: View {
    @Environment(BrowserModel.self) private var model
    @State private var text = ""
    @State private var rows: [PhoneSearchRow] = []
    @State private var suggestions: [String] = []
    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let note = model.note { NoteView(note: note).padding(.top, 10).transition(.opacity) }
            AsHighAsNeeded { answers }
            field
        }
        .rising(on: Color.paper)
        .onAppear { isWriting = true }
        .task(id: text) { await look() }
    }

    private var answers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Read from the best on, whatever the eye sees first.
                ForEach(Array(rows.enumerated().reversed()), id: \.element.id) { index, row in
                    RowView(row: row, isFirst: index == 0 && !text.isEmpty) { model.perform(row.action) }.accessibilitySortPriority(Double(rows.count - index))
                }
            }
            .accessibilityElement(children: .contain)
            .padding(.horizontal, 10)
            .padding(.top, 10)
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.never)
    }

    private var field: some View {
        HStack(spacing: 9) {
            TextField("Search or enter an address", text: $text)
                .font(.title3.weight(.semibold))
                .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                .focused($isWriting)
                .onSubmit { Task { await go() } }
                .frame(minHeight: 52)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").soft().frame(width: 40, height: 52).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Clear")
            } else if model.searchesIn != nil, let url = model.page?.url {
                Button("Edit Address") { text = url.absoluteString }.buttonStyle(.plain).font(.small).foregroundStyle(Color.ink).frame(minHeight: 52).contentShape(.rect)
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
    }

    private func look() async {
        // Suggestions for what was typed a moment ago stay until the new ones are there, as far as they still fit.
        let start = text.lowercased()
        suggestions = start.isEmpty ? [] : suggestions.filter { $0.lowercased().hasPrefix(start) }
        let known = await model.browser.rows(for: text, suggestions: suggestions)
        guard !Task.isCancelled else { return }
        rows = known
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let new = await model.browser.suggest(for: text)
        guard !Task.isCancelled, !new.isEmpty else { return }
        suggestions = new
        let all = await model.browser.rows(for: text, suggestions: new)
        if !Task.isCancelled { rows = all }
    }

    /// What Return does is decided for what is written now, not for the rows of a letter ago.
    private func go() async {
        let written = text
        guard !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return model.leaveSearch() }
        if let first = await model.browser.rows(for: written).first { model.perform(first.action) }
    }
}

private struct RowView: View {
    let row: PhoneSearchRow
    let isFirst: Bool
    let action: () -> Void
    @ScaledMetric private var side = 28.0
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    switch row.kind {
                    case .search, .suggestion: Image(systemName: "magnifyingglass").font(.body.bold()).soft()
                    case .history: Image(systemName: "clock").font(.body.bold()).soft()
                    case .address, .site, .tab: SiteMark(url: row.page, title: row.title, paper: .line)
                    }
                }
                .frame(width: side)
                Text(row.title).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                // What is only one more way to say it needs no words.
                if row.kind != .suggestion, !textSize.isAccessibilitySize { Text(row.detail).font(.footnote).soft().lineLimit(1).truncationMode(.head).frame(maxWidth: 150, alignment: .trailing) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background { if isFirst { UnevenRoundedRectangle.drawn(13).fill(Color.card) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.kind == .suggestion ? row.title : "\(row.title), \(row.detail)")
    }
}
