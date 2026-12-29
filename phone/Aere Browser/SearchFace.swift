//
//  SearchFace.swift
//  Aere Browser (iPhone)
//
//  Where to? The bar grows out of the address, with the best answer right above the field and the keyboard.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

struct SearchFace: View {
    /// As high as it may be.
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @State private var text = ""
    /// What is written is searched there ("yt" and a space).
    @State private var site: PhoneSiteSearch?
    @State private var rows: [PhoneSearchRow] = []
    @State private var suggestions: [String] = []
    /// Where the arrows of a keyboard are.
    @State private var pick = PhoneRowPick()
    /// The first rows come one after the other, from the field up.
    @State private var hasCome = false
    @State private var rowsHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 68
    @FocusState private var isWriting: Bool

    /// Before what is written for a site. iOS doesn't say that ⌫ was pressed in an empty field: this one goes then.
    private static let mark = "\u{200B}"
    private var written: String { site == nil ? text : text.replacingOccurrences(of: Self.mark, with: "") }
    /// What the rows are for.
    private struct Asked: Equatable { let text: String, site: UUID? }

    var body: some View {
        VStack(spacing: 0) {
            answers.frame(height: max(0, min(rowsHeight, most - fieldHeight)))
            field.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
        }
        .onAppear { isWriting = !(model.isPrivateLocked && model.showsPrivate) }
        .onChange(of: model.isPrivateLocked) { _, isLocked in if !isLocked { isWriting = true } }
        .onChange(of: rowsHeight + fieldHeight, initial: true) { stage.searchHeight = rowsHeight + fieldHeight }
        .task(id: Asked(text: written, site: site?.id)) { await look() }
        .onChange(of: text) { old, new in typed(new, after: old) }
        .task { try? await Task.sleep(for: .milliseconds(400)); hasCome = true }
    }

    private var answers: some View {
        let marked = pick.index(in: rows.map(\.id)) ?? (written.isEmpty ? nil : 0)
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Read from the best on, whatever the eye sees first.
                    ForEach(Array(rows.enumerated().reversed()), id: \.element.id) { index, row in
                        RowView(row: row, isMarked: index == marked) { open(row) }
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
            .onChange(of: pick) { if let id = pick.id ?? rows.first?.id { withAnimation(Feel.quiet.moving(isCalm)) { reader.scrollTo(id) } } }
        }
    }

    private var field: some View {
        HStack(spacing: 11) {
            if let site { SiteChip(site: site) { leaveSite() }.transition(isCalm ? .opacity : .scale(scale: 0.6, anchor: .leading).combined(with: .opacity)) } else { PenMark(.search).transition(.opacity) }
            TextField(site.map { "Search \($0.name)" } ?? "Search or enter an address", text: $text, prompt: Text("Search or address").foregroundStyle(Color.inkSoft))
                .font(.title3.weight(.semibold))
                .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                .focused($isWriting)
                .onSubmit { Task { await go() } }
                .onKeyPress(keys: [.upArrow, .downArrow, .tab], action: pressed)
                .frame(minHeight: 50)
            if !written.isEmpty {
                Button { text = site == nil ? "" : Self.mark } label: { PenMark(.close, side: 17).opacity(0.7).frame(width: 40, height: 50) }.buttonStyle(.press).accessibilityLabel("Clear").transition(isCalm ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            } else if site == nil, model.searchesIn != nil, let url = model.page?.url {
                Button("Edit") { text = url.absoluteString }.buttonStyle(.word).accessibilityLabel("Edit Address").transition(.opacity)
            }
        }
        .motion(value: written.isEmpty)
        .motion(value: site)
        .padding(.leading, 13)
        .padding(.trailing, 6)
        .background { InkSurface(corner: 13, fill: .paper, shadow: 0) }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    /// ↑ goes away from the field, ↓ back to it. Tab goes on like ↑, or into the site whose word is written, as on the Mac.
    private func pressed(_ press: KeyPress) -> KeyPress.Result {
        // (With one of these the arrows move the caret, or are a shortcut.)
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]), !HardwareKeyboard.isComposing else { return .ignored }
        let isBack = press.modifiers.contains(.shift)
        if press.key == .tab, !isBack, site == nil, let found = model.browser.site(for: text), text.lowercased() == found.keyword { choose(found) } else {
            guard press.key == .tab || !isBack else { return .ignored }
            pick.move(press.key == .upArrow || press.key == .tab && !isBack ? 1 : -1, in: rows.map(\.id), isFirstMarked: !written.isEmpty)
        }
        return .handled
    }

    private func open(_ row: PhoneSearchRow) { if case .search(let site) = row.action { choose(site) } else { model.perform(row.action) } }

    /// "yt" and then a space. (Not what was pasted, or is changed further in.)
    private func typed(_ new: String, after old: String) {
        pick.forget()
        if site != nil {
            // ⌫ before the first letter: the word is there again.
            guard !new.hasPrefix(Self.mark) else { return }
            if old == Self.mark + new { leaveSite() } else { text = Self.mark + written }
        } else if new == old + " ", let found = model.browser.site(for: old), old.lowercased() == found.keyword { choose(found) }
    }

    private func choose(_ new: PhoneSiteSearch) {
        site = new
        text = Self.mark
        isWriting = true
        UIAccessibility.post(notification: .announcement, argument: "Search \(new.name)")
    }

    private func leaveSite() {
        guard let old = site else { return }
        let words = written
        site = nil
        text = words.isEmpty ? old.keyword : "\(old.keyword) \(words)"
    }

    private func look() async {
        let text = written
        if let site {
            suggestions = []
            withAnimation(Feel.quiet.moving(isCalm)) { rows = model.browser.rows(for: text, in: site) }
            return
        }
        // Suggestions for what was typed a moment ago stay until the new ones are there, as far as they still fit.
        let start = text.lowercased()
        suggestions = start.isEmpty ? [] : suggestions.filter { $0.lowercased().hasPrefix(start) }
        let known = await model.browser.rows(for: text, suggestions: suggestions)
        guard !Task.isCancelled else { return }
        // (A new tab stays a blank page, not a list.)
        let few = text.isEmpty && model.isNewTab ? Array(known.prefix(4)) : known
        withAnimation(hasCome ? Feel.quiet.moving(isCalm) : nil) { rows = few }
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
        if let index = pick.index(in: rows.map(\.id)) { return open(rows[index]) }
        let written = written
        if let site {
            if let first = model.browser.rows(for: written, in: site).first { model.perform(first.action) } else { isWriting = true }
            return
        }
        guard !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return model.leaveSearch() }
        if let first = await model.browser.rows(for: written).first { model.perform(first.action) }
    }
}

/// The site that is searched. Pressed, it goes again.
private struct SiteChip: View {
    let site: PhoneSiteSearch
    let leave: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        Button(action: leave) {
            HStack(spacing: 7) {
                SitePicture(url: site.page, letter: PhonePageRules.letter(for: site.page, title: site.name), size: 14, picture: 20, mayAsk: false).frame(width: 22, height: 22)
                // (With the largest letters the words that are written need the room. The row above says the name.)
                if !textSize.isAccessibilitySize { Text(site.name).font(.subheadline.weight(.heavy)).lineLimit(1) }
            }
            .padding(.leading, 7).padding(.trailing, textSize.isAccessibilitySize ? 7 : 11)
            .frame(minHeight: 36)
            .background(Color.ink.opacity(0.09), in: .rect(cornerRadius: 11, style: .continuous))
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .frame(maxWidth: 170, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Stop Searching \(site.name)")
    }
}

private struct RowView: View {
    let row: PhoneSearchRow
    /// Return opens it.
    let isMarked: Bool
    let action: () -> Void
    @ScaledMetric private var side = 28.0
    @Environment(\.dynamicTypeSize) private var textSize

    // (What tells suggestions apart is often their end.)
    private var title: some View { Text(row.title).fontWeight(.semibold).lineLimit(row.kind == .suggestion || textSize.isAccessibilitySize ? 2 : 1) }
    @ViewBuilder private var detail: some View { if row.kind != .suggestion { Text(row.detail).font(.footnote).soft().lineLimit(textSize.isAccessibilitySize ? 2 : 1).truncationMode(row.kind == .tab || row.kind == .elsewhere ? .tail : .head) } }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    switch row.kind {
                    case .search, .suggestion: PenMark(.search, side: 20).soft()
                    case .history: PenMark(.clock, side: 20).soft()
                    case .address, .site, .tab, .elsewhere, .inSite, .siteSearch, .ask: SiteMark(url: row.page, title: row.title, paper: .line, isTab: row.kind == .tab)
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
            .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.07)).animation(.fade) { $0.opacity(isMarked ? 1 : 0) } }
        }
        .buttonStyle(.pressRow)
        .accessibilityLabel(row.kind == .suggestion || row.kind == .siteSearch ? row.title : row.kind == .inSite ? "Search \(row.detail) for \(row.title)" : "\(row.title), \(row.detail)")
    }
}

nonisolated struct Line: Shape {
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
