//
//  BlocksView.swift
//  Aere Agents
//
//  An agent's answer: headings, lists, code, tables. The text is the agent's, so it is drawn as text only (`PhoneBlock`).
//

import AereAgentKit
import AerePhoneKit
import CoreText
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
    /// Set to false when embedded inside a tappable row button so text selection doesn't steal taps.
    var isSelectable = true

    var body: some View {
        if isSelectable, acts == nil { blocks.textSelection(.enabled) } else { blocks }
    }

    enum InlineRole {
        case body, subheadline, headline, caption, title, titleSerif

        fileprivate var typography: InlineTypography {
            switch self {
            case .body: .body
            case .subheadline: InlineTypography(textStyle: .subheadline, size: 15, isHeading: false)
            case .headline: InlineTypography(textStyle: .headline, size: 17, isHeading: false)
            case .caption: InlineTypography(textStyle: .caption1, size: 12, isHeading: false)
            case .title: InlineTypography(textStyle: .title3, size: 18, isHeading: false)
            case .titleSerif: InlineTypography(textStyle: .title3, size: 18, isHeading: true)
            }
        }
    }

    /// Parses inline Markdown (bold, italic, inline code pills, strikethrough, links) using Aere's native typography.
    static func inlineMarkdown(_ text: String, role: InlineRole = .body) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var out = (try? AttributedString(markdown: PhoneText.markdown(text), options: options)) ?? AttributedString(text)
        let typography = role.typography
        for run in out.runs {
            let intent = run.inlinePresentationIntent
            if intent?.contains(.code) == true {
                out[run.range].font = typography.code(bold: intent?.contains(.stronglyEmphasized) == true, italic: intent?.contains(.emphasized) == true)
                out[run.range].backgroundColor = Color.codeBack
                out[run.range].foregroundColor = Color.ink
            }
        }
        return out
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

/// Concrete UIKit fonts for inline code and thread mentions so ancestor `fontDesign` never overrides them.
private struct InlineTypography {
    let textStyle: UIFont.TextStyle
    let size: CGFloat
    let isHeading: Bool

    static let body = InlineTypography(textStyle: .body, size: 17, isHeading: false)
    static let table = InlineTypography(textStyle: .subheadline, size: 15, isHeading: false)
    static func heading(level: Int) -> InlineTypography {
        InlineTypography(textStyle: level <= 2 ? .title2 : .title3, size: level <= 2 ? 22 : 20, isHeading: true)
    }

    private var metrics: UIFontMetrics { UIFontMetrics(forTextStyle: textStyle) }

    private func bridged(_ font: UIFont) -> Font { Font(metrics.scaledFont(for: font) as CTFont) }

    func code(bold: Bool, italic: Bool) -> Font {
        let side = size * (isHeading ? 0.94 : 0.9)
        var font = UIFont.monospacedSystemFont(ofSize: side, weight: bold || isHeading ? .bold : .medium)
        if italic {
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) ?? font.fontDescriptor
            font = UIFont(descriptor: descriptor, size: side)
        }
        return bridged(font)
    }

    var mention: Font {
        let side = size * (isHeading ? 0.94 : 0.9)
        let base = UIFont.systemFont(ofSize: side, weight: .bold)
        var descriptor = base.fontDescriptor
        if isHeading {
            descriptor = descriptor.withDesign(.serif) ?? descriptor
            descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) ?? descriptor
        } else {
            descriptor = descriptor.withDesign(.rounded) ?? descriptor
        }
        return bridged(UIFont(descriptor: descriptor, size: side))
    }
}

private struct BlockView: View {
    let block: PhoneBlock
    let showsAll: Bool
    /// It is still being written.
    var grows = false
    var isHeld = false
    @Environment(\.refs) private var refs
    @Environment(\.colorScheme) private var scheme

    /// Bold, italic, code and links inside a line. Only web and mail links stay links, and those to what the project has.
    private func parsed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: PhoneText.markdown(text), options: options)) ?? AttributedString(text)
    }

    /// Explicit inline code (concrete monospaced font + soft `codeBack` tint) and calm artifact links. Other runs keep bold, italic, strike and links.
    private func styled(_ text: AttributedString, typography: InlineTypography) -> AttributedString {
        var out = text
        for run in out.runs {
            let intent = run.inlinePresentationIntent
            if intent?.contains(.code) == true {
                out[run.range].font = typography.code(bold: intent?.contains(.stronglyEmphasized) == true, italic: intent?.contains(.emphasized) == true)
                out[run.range].backgroundColor = Color.codeBack
                out[run.range].foregroundColor = Color.ink
            } else if let url = run.link, PhoneRefs.artifactUUID(in: url) != nil {
                out[run.range].foregroundColor = Color.ink
                out[run.range].underlineStyle = .single
            }
        }
        return out
    }

    /// Option A (`a23`): soft accent-tinted inline thread mention inside the native text run, wrapping cleanly at word breaks.
    private func threadMention(_ info: PhoneRefs.ThreadInfo, title: String, typography: InlineTypography) -> AttributedString {
        let tint: Color = info.isResolved ? .inkSoft : info.needsAttention ? .signal : Color(.stampBlue)
        var out = AttributedString(title)
        out.link = PhoneRefs.address(of: info.id)
        out.font = typography.mention
        out.foregroundColor = tint
        out.backgroundColor = info.isResolved
            ? Color.ink.opacity(scheme == .dark ? 0.08 : 0.065)
            : tint.opacity(scheme == .dark ? 0.15 : 0.10)
        return out
    }

    private func inline(_ text: String, typography: InlineTypography = .body) -> AttributedString {
        refs.segments(in: parsed(text)).reduce(into: AttributedString()) { all, segment in
            switch segment {
            case .text(let attr): all.append(styled(attr, typography: typography))
            case .thread(let info, let title): all.append(threadMention(info, title: title, typography: typography))
            }
        }
    }

    private func inlineView(_ text: String, typography: InlineTypography = .body) -> some View {
        Text(inline(text, typography: typography))
    }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inlineView(text, typography: .heading(level: level)).font(.system(level <= 2 ? .title2 : .title3, design: .serif, weight: .bold).italic()).fontDesign(.serif).lineSpacing(0).padding(.top, 5).accessibilityAddTraits(.isHeader)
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
                            Text("\(Text(inline(cell.0, typography: .table)).bold())  \(Text(inline(cell.1, typography: .table)))")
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
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(inline($0.element, typography: .table)).bold() } }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text(inline($0.element, typography: .table)).frame(maxWidth: 220, alignment: .leading) } }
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
