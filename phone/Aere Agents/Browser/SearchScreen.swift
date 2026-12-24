//
//  SearchScreen.swift
//  Aere Agents
//
//  (iPhone browser) Where to? The best answer is right above the keyboard.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct SearchScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.barEdge) private var edge
    @State private var text = ""
    @State private var rows: [PhoneSearchRow] = []
    @State private var suggestions: [String] = []
    @FocusState private var isWriting: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                // Read from the best on, whatever the eye sees first.
                ForEach(Array(rows.enumerated().reversed()), id: \.element.id) { index, row in
                    RowView(row: row, isFirst: index == 0 && !text.isEmpty) { model.perform(row.action) }.accessibilitySortPriority(Double(rows.count - index))
                }
            }
            .accessibilityElement(children: .contain)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.never)
        .background(Color.paper.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { field }
        .onAppear { isWriting = true }
        .task(id: text) { await look() }
    }

    private var field: some View {
        HStack(spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.body.bold()).accessibilityHidden(true)
                TextField("Search or enter an address", text: $text)
                    .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                    .focused($isWriting)
                    .onSubmit { Task { await go() } }
                    .frame(minHeight: 46)
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").soft().frame(width: 36, height: 46).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Clear")
                } else if model.searchesIn != nil, let url = model.page?.url {
                    Button("Edit Address") { text = url.absoluteString }.font(.small).foregroundStyle(Color.ink).frame(minHeight: 46).contentShape(.rect)
                }
            }
            .padding(.horizontal, 12)
            .paperCard(corner: 16)
            // Beside the page where iOS has the buttons (`SideBar`).
            if edge == nil { BarButton(name: "Close", symbol: "xmark") { model.leaveSearch() } }
        }
        .padding(10)
        // From edge to edge, also under the clock beside it.
        .background {
            SpacePaper(look: model.sidebar.space.look).overlay(alignment: .top) { Rectangle().fill(Color.ink).frame(height: 2) }.ignoresSafeArea(edges: [.horizontal, .bottom])
        }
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

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    switch row.kind {
                    case .search, .suggestion: Image(systemName: "magnifyingglass").font(.body.bold()).soft()
                    case .history: Image(systemName: "clock").font(.body.bold()).soft()
                    case .address, .site, .tab: SiteMark(url: row.page, title: row.title)
                    }
                }
                .frame(width: side)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).bold().lineLimit(1)
                    Text(row.detail).font(.footnote).soft().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 56)
            .background { if isFirst { UnevenRoundedRectangle.drawn(14).fill(Color.card) } }
            .overlay { if isFirst { UnevenRoundedRectangle.drawn(14).strokeBorder(Color.ink, lineWidth: 2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
