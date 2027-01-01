//
//  BlocksView.swift
//  Aere Agents
//
//  An agent's answer: headings, lists, code, tables. The text is the agent's, so it is drawn as text only (`PhoneBlock`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct BlocksView: View {
    let text: String
    var isStreaming = false
    /// For what the person is asked to approve: nothing is left out, and nothing stands beside the screen.
    var showsAll = false
    /// Where the pictures named in it come from. Nil: they stay text.
    var media: ChatMedia?
    /// What pressing and holding any of its paragraphs offers (`holds`). Nil: iOS's own menu for text.
    var acts: (() -> [HoldAct])?

    var body: some View {
        if acts == nil { blocks.textSelection(.enabled) } else { blocks }
    }

    private var blocks: some View {
        let blocks = PhoneBlock.read(text, isStreaming: isStreaming, showsAll: showsAll, findsMedia: media?.isShown == true)
        return VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let grows = isStreaming && index == blocks.count - 1
                if case .media(let names) = block, let media { MediaView(names: names, from: media) }
                else if let acts { BlockView(block: block, showsAll: showsAll, grows: grows, isHeld: true).holds(acts) }
                else { BlockView(block: block, showsAll: showsAll, grows: grows) }
            }
        }
        .lineSpacing(4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EnvironmentValues {
    /// What an answer can name in this chat's project.
    @Entry var refs = PhoneRefs(nil)
}

/// The threads, pull requests and artifacts that a project's chats name can be pressed.
struct KnowsRefs: ViewModifier {
    let link: PhoneLink
    let project: UUID
    var chat: UUID? = nil
    var profileID: UUID? = nil
    private let app = AppModel.shared

    func body(content: Content) -> some View {
        content
            .environment(\.refs, PhoneRefs(link.project(project), artifacts: link.artifacts(of: project), chat: chat, profileID: profileID))
            .environment(\.openURL, OpenURLAction { url in
                if let id = PhoneRefs.artifact(in: url), let artifact = link.artifacts(of: project).first(where: { $0.id == id }) {
                    app.open(artifact: id, in: artifact.chat, of: project, on: link.id)
                    return .handled
                }
                if let id = PhoneRefs.artifactUUID(in: url) {
                    if let artifact = link.artifacts(of: project).first(where: { $0.id == id }) {
                        app.open(artifact: artifact.id, in: artifact.chat, of: project, on: link.id)
                    }
                    return .handled
                }
                guard let thread = PhoneRefs.thread(in: url) else { return .systemAction }
                app.openThread(thread, of: project, on: link.id)
                return .handled
            })
    }
}

private struct BlockView: View {
    let block: PhoneBlock
    let showsAll: Bool
    /// It is still being written.
    var grows = false
    var isHeld = false
    @Environment(\.refs) private var refs

    /// Bold, italic, code and links inside a line. Only web and mail links stay links, and those to what the project has.
    private func parsed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: PhoneText.markdown(text), options: options)) ?? AttributedString(text)
    }

    /// Calm Aere ink styling for inline artifact links (wraps word-by-word like plain text).
    private func styled(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in out.runs {
            guard let url = run.link, PhoneRefs.artifactUUID(in: url) != nil else { continue }
            out[run.range].foregroundColor = Color.ink
            out[run.range].underlineStyle = .single
        }
        return out
    }

    private func inline(_ text: String) -> AttributedString {
        styled(refs.linked(parsed(text)))
    }

    /// Renders a line as plain `Text` when it has no thread tags, or flows word chunks + interactive Option B hairline tags when it does.
    @ViewBuilder private func inlineView(_ text: String) -> some View {
        let line = parsed(text)
        let segments = refs.segments(in: line)
        if segments.contains(where: { if case .thread = $0 { return true }; return false }) {
            HairlineTagFlowText(segments: segments.map { segment in
                switch segment {
                case .text(let attr): .text(styled(attr))
                case .thread(let info, let title): .thread(info, title: title)
                }
            })
        } else {
            Text(styled(refs.linked(line)))
        }
    }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inlineView(text).font(.system(level <= 2 ? .title2 : .title3, design: .serif, weight: .bold).italic()).fontDesign(.serif).lineSpacing(0).padding(.top, 5).accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inlineView(text)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let isChecked = item.isChecked {
                            Image(systemName: isChecked ? "checkmark.square.fill" : "square").font(.footnote).accessibilityLabel(isChecked ? "Done" : "Not done")
                        } else {
                            Text(item.number ?? "\u{2022}").soft()
                        }
                        inlineView(item.text)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let text):
            inlineView(text).soft().padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 3) }
        case .code(let language, let text):
            if showsAll { CodeView(text: text) } else { CodeView(text: text, language: language, isColored: !grows || text.utf8.count < 4000, wraps: false, isHeld: isHeld) }
        case .table(let header, let rows) where showsAll:
            // Row by row, each cell behind its column's name: that has room on any screen.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array((rows.isEmpty ? [header.map { _ in "" }] : rows).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(zip(header, row).enumerated()), id: \.offset) { _, cell in
                            Text("\(Text(inline(cell.0)).bold())  \(Text(inline(cell.1)))")
                        }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 3) }
                }
            }
            .font(.subheadline)
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 7) {
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(inline($0.element)).bold() } }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text(inline($0.element)).frame(maxWidth: 220, alignment: .leading) } }
                    }
                }
                .font(.subheadline)
                .padding(.vertical, 4)
            }
        // (`BlocksView` shows them.)
        case .media: EmptyView()
        case .rule:
            Rectangle().fill(Color.line).frame(height: 1.5)
        }
    }
}

/// `wraps`: every character is on screen, for what the person is asked to allow. Otherwise it scrolls sideways.
struct CodeView: View {
    let text: String
    /// What it is written in stands above it, with a word that copies it, and it is colored. Nil: only the text.
    var language: String?
    /// Not a long one that still grows: each new word would color all of it again (40 ms for 20 KB).
    var isColored = true
    var wraps = true
    /// It is in something that has a menu of its own.
    var isHeld = false

    var body: some View {
        if isHeld { code } else { code.textSelection(.enabled) }
    }

    private var code: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language {
                HStack {
                    Text(verbatim: PhoneCode.title(language)).lineLimit(1)
                    Spacer(minLength: 12)
                    CopyButton(text: text)
                }
                .font(.small).soft().padding(.leading, 14)
            }
            Group {
                if wraps {
                    Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { Text((isColored ? language : nil).map(colored) ?? AttributedString(text)).padding(.horizontal, 14).padding(.top, language == nil ? 14 : 0).padding(.bottom, 14) }
                }
            }
            .font(.code)
            // The app's rounded letters win over a font's own design.
            .fontDesign(.monospaced)
        }
        .background(Color.codeBack, in: .rect(cornerRadius: 13, style: .continuous))
    }

    private func colored(_ language: String) -> AttributedString {
        PhoneCode.pieces(text, language: language).reduce(into: AttributedString()) { all, piece in
            var words = AttributedString(piece.text)
            switch piece.kind {
            case .plain: break
            case .comment: words.foregroundColor = Color.inkSoft
            case .string: words.foregroundColor = Color(.stampOchre)
            case .keyword: words.foregroundColor = Color.signal
            case .number: words.inlinePresentationIntent = .stronglyEmphasized
            }
            all.append(words)
        }
    }
}

/// Over code. It says that it is copied.
private struct CopyButton: View {
    let text: String
    @State private var copies = 0
    @State private var isDone = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copies += 1
        } label: {
            // (As wide as the longer word: nothing moves.)
            ZStack(alignment: .trailing) {
                Text("Copied").opacity(isDone ? 1 : 0)
                Text("Copy").opacity(isDone ? 0 : 1)
            }
            .padding(.horizontal, 14).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.press)
        .animation(.fade, value: isDone)
        .sensoryFeedback(.success, trigger: copies)
        .accessibilityLabel(isDone ? "Copied" : "Copy Code")
        .task(id: copies) {
            guard copies > 0 else { return }
            isDone = true
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { isDone = false }
        }
    }
}

// MARK: - Option B · Hand-Drawn Hairline Tag inline flow

/// Flows plain `AttributedString` words alongside interactive Option B hairline thread pills.
private struct HairlineTagFlowText: View {
    let segments: [PhoneRefs.Segment]

    private var tokens: [Token] {
        var out: [Token] = []
        var nextID = 0
        for segment in segments {
            switch segment {
            case .thread(let info, let title):
                out.append(.tag(nextID, info, title))
                nextID += 1
            case .text(let attr):
                // Single-pass O(n) incremental split preserving every run's rich attributes (links, bold, italic, whitespace, newlines).
                var idx = attr.startIndex
                let end = attr.endIndex
                while idx < end {
                    let ch = attr.characters[idx]
                    if ch.isNewline {
                        let next = attr.characters.index(after: idx)
                        out.append(.breakLine(nextID))
                        nextID += 1
                        idx = next
                        continue
                    }
                    let isSpace = ch.isWhitespace
                    var runEnd = attr.characters.index(after: idx)
                    while runEnd < end {
                        let c = attr.characters[runEnd]
                        if c.isNewline || c.isWhitespace != isSpace { break }
                        runEnd = attr.characters.index(after: runEnd)
                    }
                    out.append(.text(nextID, AttributedString(attr[idx..<runEnd])))
                    nextID += 1
                    idx = runEnd
                }
            }
        }
        return out
    }

    private enum Token: Identifiable {
        case text(Int, AttributedString)
        case tag(Int, PhoneRefs.ThreadInfo, String)
        case breakLine(Int)

        var id: Int {
            switch self {
            case .text(let i, _), .tag(let i, _, _), .breakLine(let i): i
            }
        }
    }

    var body: some View {
        InlineTagFlowLayout(lineSpacing: 5) {
            ForEach(tokens) { token in
                switch token {
                case .text(_, let attr):
                    Text(attr)
                case .tag(_, let info, let title):
                    HairlineThreadTag(info: info, title: title)
                        .padding(.horizontal, 2)
                case .breakLine:
                    Color.clear
                        .frame(width: 0, height: 0)
                        .layoutValue(key: InlineFlowLineBreakKey.self, value: true)
                }
            }
        }
    }
}

/// Option B · Hand-Drawn Hairline Tag button for an inline thread mention.
struct HairlineThreadTag: View {
    let info: PhoneRefs.ThreadInfo
    let title: String
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let isResolved = info.isResolved
        let border: Color = isResolved ? .inkSoft : .ink
        let shadowColor: Color = isResolved ? .line : (scheme == .dark ? Color.white.opacity(0.28) : .ink)
        let shadowOffset: CGFloat = isResolved ? 1.0 : 1.5
        Button {
            if let url = PhoneRefs.address(of: info.id) {
                openURL(url)
            }
        } label: {
            HStack(spacing: 4.5) {
                ThreadStateMark(info: info, isCalm: isCalm)
                    .frame(width: 13, height: 13)
                Text(verbatim: title)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(isResolved ? Color.inkSoft : .ink)
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 2)
            .background(Color.card, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(border, lineWidth: 1.5)
            }
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(shadowColor)
                    .offset(x: shadowOffset, y: shadowOffset)
            }
        }
        .buttonStyle(.press)
        .accessibilityIdentifier("aere.threadLink.\(info.label)")
        .accessibilityLabel("\(title), \(info.stateName) thread")
        .accessibilityHint("Opens thread")
        .accessibilityAddTraits(.isLink)
    }
}

private struct ThreadStateMark: View {
    let info: PhoneRefs.ThreadInfo
    let isCalm: Bool
    @State private var spinning = false

    var body: some View {
        if info.isResolved {
            ZStack {
                Circle().strokeBorder(Color.inkSoft, lineWidth: 1.5)
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Color.inkSoft)
            }
        } else if info.isWorking {
            ZStack {
                Circle().strokeBorder(Color(.stampBlue).opacity(0.28), lineWidth: 1.8)
                Circle()
                    .trim(from: 0, to: 0.35)
                    .stroke(Color(.stampBlue), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : -90))
            }
            .onAppear {
                guard !isCalm else { return }
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
        } else if info.needsAttention {
            ZStack {
                Circle().strokeBorder(Color.signal, lineWidth: 1.6)
                Circle().fill(Color.signal).padding(3.5)
            }
        } else {
            ZStack {
                Circle().strokeBorder(Color.inkSoft, lineWidth: 1.6)
                Circle().fill(Color.inkSoft).padding(4.2)
            }
        }
    }
}

nonisolated private struct InlineFlowLineBreakKey: LayoutValueKey {
    static let defaultValue = false
}

/// Lightweight wrapping layout that keeps text chunks and hairline thread pills aligned cleanly on each line.
private struct InlineTagFlowLayout: Layout {
    var lineSpacing: CGFloat = 5

    private struct Line {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = arrange(maxWidth: maxWidth, subviews: subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + max(0, CGFloat(lines.count - 1)) * lineSpacing
        return CGSize(width: min(maxWidth, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = arrange(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            for (idx, size) in zip(line.indices, line.sizes) {
                let yOffset = (line.height - size.height) / 2
                subviews[idx].place(at: CGPoint(x: x, y: y + yOffset), proposal: ProposedViewSize(size))
                x += size.width
            }
            y += line.height + lineSpacing
        }
    }

    private func fittedSize(of subview: LayoutSubview, maxWidth: CGFloat) -> CGSize {
        let raw = subview.sizeThatFits(.unspecified)
        guard maxWidth.isFinite, maxWidth > 0, raw.width > maxWidth else { return raw }
        let wrapped = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        return CGSize(width: min(wrapped.width, maxWidth), height: wrapped.height)
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = [Line()]
        var previousWasBreak = false
        for (idx, subview) in subviews.enumerated() {
            if subview[InlineFlowLineBreakKey.self] {
                if previousWasBreak || lines[lines.count - 1].indices.isEmpty {
                    lines[lines.count - 1].height = max(lines[lines.count - 1].height, 18)
                }
                lines.append(Line())
                previousWasBreak = true
                continue
            }
            previousWasBreak = false
            let size = fittedSize(of: subview, maxWidth: maxWidth)
            let last = lines.count - 1
            if lines[last].width + size.width > maxWidth, !lines[last].indices.isEmpty {
                lines.append(Line(indices: [idx], sizes: [size], width: size.width, height: size.height))
            } else {
                lines[last].indices.append(idx)
                lines[last].sizes.append(size)
                lines[last].width += size.width
                lines[last].height = max(lines[last].height, size.height)
            }
        }
        // Keep intentional empty lines (height > 0 from consecutive line breaks); drop only trailing empty placeholder.
        return lines.filter { !$0.indices.isEmpty || $0.height > 0 }
    }
}
