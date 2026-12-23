//
//  AgentPaneStyle.swift
//  Aere Browser
//
//  (2026-12-22, roomier project page) How a chat is drawn. Beside a page and in its own tab a chat is `compact`: every
//  point counts there. On a project's page (`page`) and for a thread in its panel (`panel`) it has room: larger text, clear
//  space between one exchange and the next with little inside one, answers no wider than reads well, and no outlines but
//  the message box's.
//

import AppKit

struct AgentPaneStyle: Equatable {
    nonisolated enum Kind { case compact, page, panel }

    var kind = Kind.compact
    /// The project's stamp colour, behind the person's own messages (nil: a project with a picture).
    var tint: ProjectStampColor?

    nonisolated static let compact = AgentPaneStyle()

    nonisolated var isRoomy: Bool { kind != .compact }

    // MARK: Text

    var bodySize: CGFloat { isRoomy ? 15 : 13.5 }
    var bodyFont: NSFont { AereTheme.nsBodyFont(size: bodySize) }
    nonisolated var codeFont: NSFont { .monospacedSystemFont(ofSize: isRoomy ? 13 : 11.5, weight: .regular) }
    /// Tables.
    var tableSize: CGFloat { isRoomy ? 14 : 12.5 }
    /// What Aere says around the messages ("Stopped.", who sent it).
    var noteSize: CGFloat { isRoomy ? 13 : 11.5 }
    /// Between the lines of one paragraph.
    var lineSpacing: CGFloat { isRoomy ? 5 : 2.5 }
    var paragraphSpacing: CGFloat { isRoomy ? 12 : 8 }
    var listItemSpacing: CGFloat { isRoomy ? 8 : 3 }
    /// Between an answer's text and its code, tables and rules.
    var blockGap: CGFloat { isRoomy ? 14 : 8 }
    /// Answers are never wider than this: a longer line is hard to follow back.
    var readingWidth: CGFloat { isRoomy ? 760 : .greatestFiniteMagnitude }
    var linkUnderline: NSColor { (isRoomy ? AereTheme.Swatch.inkFaint : .accent).nsColor }

    /// `text` as the person's message draws it.
    func plain(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [.font: bodyFont, .foregroundColor: AereTheme.Swatch.ink.nsColor,
                                                             .paragraphStyle: paragraph])
    }

    // MARK: The person's bubble

    /// The most of the column's width a message takes.
    var bubbleFraction: CGFloat {
        switch kind {
        case .compact: AgentPaneUserRow.maxBubbleFraction
        case .page: 0.78
        case .panel: 0.88
        }
    }
    var bubblePad: NSSize { isRoomy ? NSSize(width: 18, height: 12) : NSSize(width: AgentPaneUserRow.pad, height: 9) }
    /// Room for the hard shadow.
    var bubbleShadow: CGFloat { isRoomy ? 0 : AereTheme.compactShadowOffset }

    func bubbleFill(dark: Bool) -> CGColor {
        guard let tint else { return AereTheme.Swatch.ink.resolved(dark: dark).withAlphaComponent(dark ? 0.12 : 0.07).cgColor }
        return tint.swatch.resolved(dark: dark).withAlphaComponent(dark ? 0.2 : 0.09).cgColor
    }

    // MARK: The transcript

    /// Above the first row, and under the last.
    var topInset: CGFloat {
        switch kind {
        case .compact: AgentPaneTranscriptView.inset
        case .page: 36
        case .panel: 26
        }
    }
    var bottomInset: CGFloat { isRoomy ? 28 : AgentPaneTranscriptView.inset }
    /// Between one exchange and the next.
    var turnGap: CGFloat { kind == .panel ? 30 : 36 }

    /// What a row is, for the space above it.
    enum Part {
        /// The person's message.
        case person
        /// One grey line: a passing note, the agent's steps.
        case line
        case answer
        /// Aere's small line ("Stopped.").
        case small
        case card
        /// The "New" line, "Started by the coordinator".
        case divider
    }

    /// The space between a row and the one above it. Compact: always the same.
    func gap(from above: Part, to part: Part) -> CGFloat {
        guard isRoomy else { return AgentPaneTranscriptView.rowGap }
        switch (above, part) {
        case (.person, .person), (.person, .small): return 8
        case (.divider, _), (_, .divider), (.person, _), (_, .person): return turnGap
        case (.line, .line): return 4
        case (.line, _): return 8
        // The agent goes on after some words: more steps, then the rest of the answer.
        case (_, .line): return 24
        case (_, .small), (.answer, .answer): return 12
        default: return 16
        }
    }
}
