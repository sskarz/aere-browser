//
//  NoteLine.swift
//  Aere Agents
//
//  (2026-12-27, docs/features/iphone-look.md) What goes between a coordinator and its threads, in one quiet line as on the Mac
//  (`ProjectNoteLineRow`): a pen's hook, with a head when it went out, a small note, and who it is about. Pressed, it opens to each
//  thread with what it said, and to the steps the agent took around it.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct NoteLine: View {
    let line: PhoneNoteLine
    let steps: [RemoteEntry]
    let link: PhoneLink
    let project: UUID
    let media: ChatMedia
    /// It comes while the page is open: the pen draws it.
    let isNew: Bool
    @State private var isOpen = false
    @State private var isDrawn = false
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.unfolding) private var unfolding
    @Environment(\.chatRow) private var chatRow

    private var count: Int { steps.reduce(0) { $0 + ($1.activity.map { $0.tools.count + max(0, $0.dropped) } ?? 0) } }
    /// How long it thought, where that is all it did.
    private var thought: String? { count == 0 ? steps.first { $0.activity != nil }.map(PhoneText.activity) : nil }
    /// What it wrote while other threads still worked.
    private var replies: Int { steps.count { $0.kind == "agent" } }
    private var around: String? {
        let parts = [count > 0 ? "\(count) \(count == 1 ? "step" : "steps")" : thought, replies == 0 ? nil : replies == 1 ? "reply" : "\(replies) replies"].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    private var opens: Bool { line.hasMore || count > 0 || replies > 0 || steps.contains { PhoneText.savedSteps($0) != nil } }
    /// One of its threads waits for the person, maybe for something that only stands on the Mac.
    private var needs: Bool { link.isCurrent && line.threads.contains { $0.id.flatMap(link.thread)?.group == "needsYou" } }
    /// The one thread it is about, where there is nothing more to it.
    private var only: UUID? { opens ? nil : line.threads.first.flatMap(place) }
    private var isThere: Bool { !isNew || isDrawn }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if let only { open(only) } else { unfold() } } label: {
                HStack(alignment: textSize.isAccessibilitySize ? .top : .center, spacing: 8) {
                    mark.padding(.top, textSize.isAccessibilitySize ? Self.air : 0)
                    pieces {
                        words
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            if let around { Text(verbatim: isStacked ? around : "\u{00B7} \(around)").lineLimit(1).fixedSize(horizontal: !isStacked, vertical: false) }
                            if needs { NeedDot().alignmentGuide(.firstTextBaseline) { $0[.bottom] }.transition(.scale.combined(with: .opacity)) }
                            if opens || only != nil { PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen ? 90 : 0)).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 } }
                        }
                    }
                    .padding(.vertical, Self.air)
                    .offset(x: isThere || isCalm ? 0 : -6)
                    .opacity(isThere ? 1 : 0)
                    .animation(isCalm ? .fade : .easeOut(duration: 0.3).delay(0.3), value: isDrawn)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .allowsHitTesting(opens || only != nil)
            .accessibilityRemoveTraits(opens || only != nil ? [] : .isButton)
            .accessibilityLabel(line.spoken + (around.map { ", " + $0 } ?? "") + (needs ? ", needs you" : ""))
            .accessibilityHint(only != nil ? "Opens the thread" : !opens ? "" : isOpen ? "Hides the rest" : "Shows the rest")
            .accessibilityIdentifier("note")
            if isOpen { rest.transition(.opacity) }
        }
        .font(.subheadline)
        .soft()
        .animation(.fade, value: line)
        .animation(.fade, value: needs)
        .onAppear { isDrawn = true }
    }

    private func unfold() {
        guard opens else { return }
        if let chatRow { unfolding?.starts?(chatRow, !isOpen) }
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() }
    }

    // MARK: The line

    /// Above and below the words, as much as the space around a line counts on (`PhoneChatRow.gap`), also where they run over more lines.
    static let air = 11.0
    /// With large text the steps have no room beside the words.
    private var isStacked: Bool { textSize.isAccessibilitySize && around != nil }
    private var pieces: AnyLayout { isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 7)) }

    private var mark: some View {
        ZStack(alignment: .leading) {
            Hook(isOutgoing: line.isOutgoing).trim(from: 0, to: isThere ? 1 : 0).stroke(Color.inkSoft.opacity(0.8), style: Self.pen).frame(width: 14, height: 25)
                .animation(isCalm ? nil : .easeInOut(duration: 0.3), value: isDrawn)
            Paper().stroke(Color.inkSoft, style: Self.pen).frame(width: 16, height: 12).rotationEffect(.degrees(-6)).offset(x: 20)
                .scaleEffect(isThere || isCalm ? 1 : 0.4).opacity(isThere ? 1 : 0)
                .animation(isCalm ? .fade : .spring(duration: 0.34, bounce: 0.4).delay(0.2), value: isDrawn)
        }
        .frame(width: 37, height: 25, alignment: .leading)
        .accessibilityHidden(true)
    }

    private static let pen = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)

    /// All the names in one line, or fewer of them.
    @ViewBuilder private var words: some View {
        if textSize.isAccessibilitySize {
            Text(text(.max)).lineLimit(4).multilineTextAlignment(.leading)
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach([.max, 3, 2].filter { $0 == .max || $0 < line.threads.count }, id: \.self) { Text(text($0)).lineLimit(1) }
                // (How a thread ended is worth a second line.)
                HStack(spacing: 0) {
                    Text(text(1, more: false)).lineLimit(line.wraps ? 2 : 1).multilineTextAlignment(.leading)
                    if line.threads.count > 1, !line.wraps { Text(" +\(line.threads.count - 1)").lineLimit(1).fixedSize() }
                }
            }
        }
    }

    private func text(_ most: Int, more: Bool = true) -> AttributedString {
        var pieces = line.pieces(most: most)
        if !more, !line.wraps, line.threads.count > 1 { pieces.removeAll { $0 == .words(" +\(line.threads.count - 1)") } }
        return pieces.reduce(into: AttributedString()) { all, piece in
            switch piece {
            case .words(let words): all.append(AttributedString(words))
            case .thread(let thread):
                var name = AttributedString(thread.shown)
                name.foregroundColor = Color.ink
                name.inlinePresentationIntent = .stronglyEmphasized
                all.append(name)
            }
        }
    }

    // MARK: Opened

    private var rest: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(line.threads.enumerated()), id: \.offset) { _, thread in
                if let place = place(of: thread) { Button { open(place) } label: { row(thread, opens: true) }.buttonStyle(.pressRow).accessibilityHint("Opens the thread") } else { row(thread, opens: false) }
            }
            StepsView(steps: steps, media: media)
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Capsule().fill(Color.inkSoft.opacity(0.35)).frame(width: 1.4) }
        .padding(.leading, 8)
        // (What comes next stands close to a folded line.)
        .padding(.bottom, 16)
    }

    private func row(_ thread: PhoneNoteLine.Thread, opens: Bool) -> some View {
        let words = line.words(of: thread)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: thread.shown).bold().foregroundStyle(Color.ink)
                if !words.isEmpty { Text(verbatim: line.cutsWords ? Self.plain(words) : PhoneText.visible(words)).lineLimit(line.cutsWords ? 3 : nil) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens { PenMark(.next, side: 13, weight: 2.6) }
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// The beginning of a report without its marks for headings and bold words.
    private static func plain(_ text: String) -> String {
        let lines = text.prefix(1200).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).drop { "#>".contains($0) } }
        let line = RemoteNames.oneLine(lines.joined(separator: " "), limit: 400)
        // (Markdown can spell out a character that turns the text around.)
        return PhoneText.visible((try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? line)
    }

    // MARK: Its threads

    /// Its chat, as long as that Mac has it.
    private func place(of thread: PhoneNoteLine.Thread) -> UUID? { thread.id.flatMap { id in link.projects.contains { $0.chats.contains { $0.id == id } } ? id : nil } }

    /// (An answer can go to another project's coordinator.)
    private func open(_ thread: UUID) {
        let owner = link.projects.first { $0.chats.contains { $0.id == thread } }
        if let owner, owner.coordinator?.id == thread { app.path.append(.project(mac: link.id, owner.id)) } else { app.openThread(thread, of: owner?.id ?? project, on: link.id) }
    }
}

private extension PhoneNoteLine {
    /// Its end says what matters.
    var wraps: Bool { if case .ended = kind { true } else { false } }
}

/// The Mac's: down from the line above when it went out, up from it when it came in.
nonisolated private struct Hook: Shape {
    let isOutgoing: Bool

    func path(in rect: CGRect) -> Path {
        let y = rect.midY, way: CGFloat = isOutgoing ? -1 : 1
        return Path { pen in
            pen.move(to: CGPoint(x: 1.5, y: y + 8.5 * way))
            pen.addLine(to: CGPoint(x: 1.5, y: y + 4 * way))
            pen.addCurve(to: CGPoint(x: 5.5, y: y), control1: CGPoint(x: 1.5, y: y + way), control2: CGPoint(x: 3, y: y))
            pen.addLine(to: CGPoint(x: 12.5, y: y))
            if isOutgoing { pen.addLines([CGPoint(x: 9.5, y: y - 3), CGPoint(x: 12.5, y: y), CGPoint(x: 9.5, y: y + 3)]) }
        }
    }
}

/// A sheet with a cut corner and two lines on it.
nonisolated private struct Paper: Shape {
    func path(in rect: CGRect) -> Path {
        PenDrawing(data: "M.7 .7H12.5L15.3 3.6V11.3H.7ZM4 4.5H9.5M4 7.7H8.5", box: CGSize(width: 16, height: 12)).path(in: rect)
    }
}

/// Said once in the middle of the page: how a thread began.
struct BeganLine: View {
    let text: String
    var body: some View { Text(text).font(.small).soft().multilineTextAlignment(.center).frame(maxWidth: .infinity) }
}
