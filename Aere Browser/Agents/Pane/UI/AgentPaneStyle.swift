//
//  AgentPaneStyle.swift
//  Aere Browser
//
//  How a chat is drawn. Every chat has the one look: large text, clear space between one exchange and the next with little
//  inside one, answers no wider than reads well, and no outlines but the message box's. Only the measures differ with the
//  room there is: a chat that fills the page (`page`: a project's coordinator, any chat in its own tab), a thread in the
//  project's panel (`panel`), and a chat beside a web page (`side`). (2026-12-23) Until then the look was a project page's
//  alone and every other chat was small, tight and outlined.
//

import AppKit

struct AgentPaneStyle: Equatable {
    nonisolated enum Kind { case page, panel, side }

    var kind = Kind.side
    /// The project's stamp colour, behind the person's own messages (nil: a project with a picture, or no project).
    var tint: ProjectStampColor?
    /// (Zoom, 2026-12-29) How big the chat is drawn (`AgentChatZoom`): every measure here is that much larger, and what
    /// has a size of its own takes it through `sized`.
    var scale: CGFloat = 1

    nonisolated static let side = AgentPaneStyle()

    nonisolated private var isSide: Bool { kind == .side }

    /// `points` at the chat's size.
    nonisolated func sized(_ points: CGFloat) -> CGFloat { scale == 1 ? points : points * scale }
    /// The same for a place or a height: on a whole point.
    nonisolated func room(_ points: CGFloat) -> CGFloat { scale == 1 ? points : (points * scale).rounded() }
    /// `words` with each of its fonts at the chat's size.
    func sized(_ words: NSAttributedString) -> NSAttributedString {
        guard scale != 1 else { return words }
        let copy = NSMutableAttributedString(attributedString: words)
        words.enumerateAttribute(.font, in: NSRange(location: 0, length: words.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            copy.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: sized(font.pointSize)) ?? font, range: range)
        }
        return copy
    }
    /// Whether text and rows are measured the same as in `other` (the tint only colours the person's bubbles).
    func isSameSize(as other: AgentPaneStyle) -> Bool { kind == other.kind && scale == other.scale }

    /// What the chat lies on.
    var ground: AereTheme.Swatch { kind == .page ? .paper : .card }

    // MARK: Text

    var bodySize: CGFloat { sized(isSide ? 14 : 15) }
    var bodyFont: NSFont { AereTheme.nsBodyFont(size: bodySize) }
    nonisolated var codeFont: NSFont { .monospacedSystemFont(ofSize: sized(isSide ? 12.5 : 13), weight: .regular) }
    /// Tables, and the words in cards.
    var tableSize: CGFloat { sized(isSide ? 13 : 14) }
    /// The agent's steps.
    var stepSize: CGFloat { sized(isSide ? 13 : 13.5) }
    /// What Aere says around the messages ("Stopped.", who sent it).
    var noteSize: CGFloat { sized(isSide ? 12.5 : 13) }
    /// Between the lines of one paragraph.
    var lineSpacing: CGFloat { sized(isSide ? 4 : 5) }
    var paragraphSpacing: CGFloat { room(isSide ? 10 : 12) }
    var listItemSpacing: CGFloat { room(isSide ? 6 : 8) }
    /// Between an answer's text and its code, tables and rules.
    var blockGap: CGFloat { room(isSide ? 12 : 14) }
    /// Answers are never wider than this: a longer line is hard to follow back.
    var readingWidth: CGFloat { room(760) }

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
    var bubbleFraction: CGFloat { kind == .page ? 0.78 : 0.88 }
    var bubblePad: NSSize { NSSize(width: room(isSide ? 14 : 18), height: room(isSide ? 10 : 12)) }
    var bubbleRadius: CGFloat { room(isSide ? 16 : 18) }

    func bubbleFill(dark: Bool) -> CGColor {
        guard let tint else { return AereTheme.Swatch.ink.resolved(dark: dark).withAlphaComponent(dark ? 0.12 : 0.07).cgColor }
        return tint.swatch.resolved(dark: dark).withAlphaComponent(dark ? 0.2 : 0.09).cgColor
    }

    // MARK: The message box

    var composerFont: NSFont { AereTheme.nsBodyFont(size: bodySize) }
    /// Its four choices. (They and the buttons are the window's, not the chat's: zoom leaves them as they are.)
    var pillFont: NSFont { AereTheme.nsBodyFont(size: kind == .page ? 13.5 : 13, weight: .medium) }
    var pillHeight: CGFloat { isSide ? 30 : 32 }
    /// The most the box of a new chat takes: centred under its heading.
    static let newChatWidth: CGFloat = 640

    // MARK: Cards

    /// A card that only says something (a plan, what waits to be sent, what happened) is a soft field; one that waits for the
    /// person has the message box's outline.
    static func drawField(_ ctx: CGContext, _ rect: NSRect, radius: CGFloat = 14, dark: Bool) {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2), transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.fillPath()
    }

    // MARK: The transcript

    /// Above the first row, and under the last.
    var topInset: CGFloat {
        switch kind {
        case .page: 36
        case .panel: 26
        case .side: 20
        }
    }
    var bottomInset: CGFloat { isSide ? 22 : 28 }
    /// Between one exchange and the next.
    var turnGap: CGFloat {
        switch kind {
        case .page: 36
        case .panel: 30
        case .side: 28
        }
    }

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

    /// The space between a row and the one above it.
    func gap(from above: Part, to part: Part) -> CGFloat {
        switch (above, part) {
        case (.person, .person), (.person, .small): return 8
        case (.divider, _), (_, .divider), (.person, _), (_, .person): return turnGap
        case (.line, .line): return 4
        case (.line, _): return 8
        // The agent goes on after some words: more steps, then the rest of the answer.
        case (_, .line): return isSide ? 20 : 24
        case (_, .small), (.answer, .answer): return 12
        default: return 16
        }
    }
}
