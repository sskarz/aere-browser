//
//  BlocksView.swift
//  Aere Agents
//
//  An agent's answer: headings, lists, code, tables. The text is the agent's, so it is drawn as text only (`PhoneBlock`).
//

import AerePhoneKit
import Foundation
import SwiftUI

struct BlocksView: View {
    let text: String
    var isStreaming = false
    /// For what the person is asked to approve: nothing is left out, and nothing stands beside the screen.
    var showsAll = false
    /// Where the pictures named in it come from. Nil: they stay text.
    var media: ChatMedia?

    var body: some View {
        let blocks = PhoneBlock.read(text, isStreaming: isStreaming, showsAll: showsAll, findsMedia: media?.isShown == true)
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .media(let names) = block, let media { MediaView(names: names, from: media) } else { BlockView(block: block, showsAll: showsAll) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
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
            CodeView(text: text, wraps: showsAll)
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

    var body: some View {
        Group {
            if wraps {
                Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            } else {
                ScrollView(.horizontal, showsIndicators: false) { Text(verbatim: text).padding(14) }
            }
        }
        .font(.code)
        // The app's rounded letters win over a font's own design.
        .fontDesign(.monospaced)
        .textSelection(.enabled)
        .background(Color.codeBack, in: .rect(cornerRadius: 11))
    }
}
