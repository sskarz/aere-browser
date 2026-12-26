//
//  BlocksView.swift
//  Aere Agents
//
//  An agent's answer: headings, lists, code, tables. The text is the agent's, so it is drawn as text only (`PhoneBlock`).
//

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
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .media(let names) = block, let media { MediaView(names: names, from: media) }
                else if let acts { BlockView(block: block, showsAll: showsAll, isHeld: true).holds(acts) }
                else { BlockView(block: block, showsAll: showsAll) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Bold, italic, code and links inside a line. Only web and mail links stay links.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var line = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        let closed = line.runs.filter { $0.link.map { !PhoneText.mayOpen($0) } ?? false }.map(\.range)
        for range in closed { line[range].link = nil }
        return line
    }
}

private struct BlockView: View {
    let block: PhoneBlock
    let showsAll: Bool
    var isHeld = false

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(BlocksView.inline(text)).font(level <= 2 ? .title3.bold() : .headline).padding(.top, 3).accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(BlocksView.inline(text))
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let isChecked = item.isChecked {
                            Image(systemName: isChecked ? "checkmark.square.fill" : "square").font(.footnote).accessibilityLabel(isChecked ? "Done" : "Not done")
                        } else {
                            Text(item.number ?? "\u{2022}").soft()
                        }
                        Text(BlocksView.inline(item.text))
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let text):
            Text(BlocksView.inline(text)).soft().padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 3) }
        case .code(_, let text):
            if showsAll { CodeView(text: text) } else { CodeView(text: text, wraps: false, isHeld: isHeld, room: 32).overlay(alignment: .topTrailing) { CopyButton(text: text) } }
        case .table(let header, let rows) where showsAll:
            // Row by row, each cell behind its column's name: that has room on any screen.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array((rows.isEmpty ? [header.map { _ in "" }] : rows).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(zip(header, row).enumerated()), id: \.offset) { _, cell in
                            Text("\(Text(BlocksView.inline(cell.0)).bold())  \(Text(BlocksView.inline(cell.1)))")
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
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(BlocksView.inline($0.element)).bold() } }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text(BlocksView.inline($0.element)).frame(maxWidth: 220, alignment: .leading) } }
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
    var wraps = true
    /// It is in something that has a menu of its own.
    var isHeld = false
    /// For a button over the end of its first line.
    var room: CGFloat = 0

    var body: some View {
        if isHeld { code } else { code.textSelection(.enabled) }
    }

    private var code: some View {
        Group {
            if wraps {
                Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { Text(verbatim: text).padding(14).padding(.trailing, room) }
            }
        }
        .font(.code)
        // The app's rounded letters win over a font's own design.
        .fontDesign(.monospaced)
        .background(Color.codeBack, in: .rect(cornerRadius: 11))
    }
}

/// Beside code. A tick says that it is copied.
private struct CopyButton: View {
    let text: String
    @State private var copies = 0
    @State private var isDone = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copies += 1
        } label: {
            PenMark(isDone ? .check : .copy, side: 16, weight: 2.4).id(isDone).transition(.opacity).frame(width: 32, height: 32)
                .background(Color.codeBack.opacity(0.92), in: .rect(cornerRadius: 9, style: .continuous))
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.press)
        .dynamicTypeSize(.large)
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
