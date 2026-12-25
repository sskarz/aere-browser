//
//  SearchFace.swift
//  Aere Browser (iPhone)
//
//  Where to? The bar grows out of the address, with the best answer right above the field and the keyboard.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct SearchFace: View {
    /// As high as it may be.
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var text = ""
    @State private var rows: [PhoneSearchRow] = []
    @State private var suggestions: [String] = []
    /// The first rows come one after the other, from the field up.
    @State private var hasCome = false
    @State private var rowsHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 60
    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(spacing: 0) {
            answers.frame(height: max(0, min(rowsHeight, most - fieldHeight)))
            field.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
        }
        .onAppear { isWriting = true }
        .onChange(of: rowsHeight + fieldHeight, initial: true) { stage.searchHeight = rowsHeight + fieldHeight }
        .task(id: text) { await look() }
        .task { try? await Task.sleep(for: .milliseconds(400)); hasCome = true }
    }

    private var answers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Read from the best on, whatever the eye sees first.
                ForEach(Array(rows.enumerated().reversed()), id: \.element.id) { index, row in
                    RowView(row: row, isFirst: index == 0 && !text.isEmpty) { model.perform(row.action) }
                        .accessibilitySortPriority(Double(rows.count - index))
                        .modifier(ComesUp(wait: hasCome ? nil : 0.05 + Double(index) * 0.026))
                }
            }
            .accessibilityElement(children: .contain)
            .padding(.horizontal, 6)
            .padding(.top, 7)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = rows.isEmpty ? 0 : $0 }
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.never)
    }

    private var field: some View {
        HStack(spacing: 11) {
            PenMark(.search)
            TextField("Search or enter an address", text: $text, prompt: Text("Search or address").foregroundStyle(Color.inkSoft))
                .font(.title3.weight(.semibold))
                .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                .focused($isWriting)
                .onSubmit { Task { await go() } }
                .frame(minHeight: 58)
            if !text.isEmpty {
                Button { text = "" } label: { PenMark(.close, side: 17).opacity(0.7).frame(width: 40, height: 52) }.buttonStyle(.press).accessibilityLabel("Clear").transition(isCalm ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            } else if model.searchesIn != nil, let url = model.page?.url {
                Button("Edit") { text = url.absoluteString }.buttonStyle(.word).accessibilityLabel("Edit Address").transition(.opacity)
            }
        }
        .motion(value: text.isEmpty)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .overlay(alignment: .top) {
            Line().stroke(Color.line, style: .init(lineWidth: 2, lineCap: .round, dash: [0.1, 5])).frame(height: 2).padding(.horizontal, 14).opacity(rows.isEmpty ? 0 : 1).animation(.fade, value: rows.isEmpty).accessibilityHidden(true)
        }
    }

    private func look() async {
        // Suggestions for what was typed a moment ago stay until the new ones are there, as far as they still fit.
        let start = text.lowercased()
        suggestions = start.isEmpty ? [] : suggestions.filter { $0.lowercased().hasPrefix(start) }
        let known = await model.browser.rows(for: text, suggestions: suggestions)
        guard !Task.isCancelled else { return }
        withAnimation(hasCome ? Feel.quiet.moving(isCalm) : nil) { rows = known }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let new = await model.browser.suggest(for: text)
        guard !Task.isCancelled, !new.isEmpty else { return }
        suggestions = new
        let all = await model.browser.rows(for: text, suggestions: new)
        if !Task.isCancelled { withAnimation(Feel.quiet.moving(isCalm)) { rows = all } }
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

    // (What tells suggestions apart is often their end.)
    private var title: some View { Text(row.title).fontWeight(.semibold).lineLimit(row.kind == .suggestion ? 2 : 1) }
    @ViewBuilder private var detail: some View { if row.kind != .suggestion { Text(row.detail).font(.footnote).soft().lineLimit(textSize.isAccessibilitySize ? 2 : 1).truncationMode(row.kind == .tab || row.kind == .elsewhere ? .tail : .head) } }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    switch row.kind {
                    case .search, .suggestion: PenMark(.search, side: 20).soft()
                    case .history: PenMark(.clock, side: 20).soft()
                    case .address, .site, .tab, .elsewhere: SiteMark(url: row.page, title: row.title, paper: .line, isTab: row.kind == .tab || row.kind == .elsewhere)
                    }
                }
                .frame(width: side)
                // Where it leads always has its place: a page writes its title itself. One more way to say it needs no words.
                if textSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 0) { title; detail }.frame(maxWidth: .infinity, alignment: .leading) } else {
                    // Each as wide as it is, and half of the row when both are long.
                    title.layoutPriority(1)
                    Spacer(minLength: 0)
                    detail.layoutPriority(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 50)
            .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.07)).animation(.fade) { $0.opacity(isFirst ? 1 : 0) } }
        }
        .buttonStyle(.pressRow)
        .accessibilityLabel(row.kind == .suggestion ? row.title : "\(row.title), \(row.detail)")
    }
}

nonisolated private struct Line: Shape {
    func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
}

/// `wait` nil: it is just there.
private struct ComesUp: ViewModifier {
    let wait: Double?
    @State private var isThere = false
    @Environment(\.accessibilityReduceMotion) private var isCalm
    func body(content: Content) -> some View {
        content.opacity(isThere || wait == nil ? 1 : 0).offset(y: isThere || wait == nil || isCalm ? 0 : 16)
            .onAppear { withAnimation(isCalm ? .fade : Feel.panel.animation.delay(wait ?? 0)) { isThere = true } }
    }
}
