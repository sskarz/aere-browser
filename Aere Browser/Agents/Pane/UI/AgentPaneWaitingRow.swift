//
//  AgentPaneWaitingRow.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/long-chats.md) The place of a chat's entry nobody has come near yet. A long chat makes the
//  views of the rows round what is in view; every other entry has one of these: no view in the window, only about how high
//  it will be. The transcript makes the real row before it scrolls into view (`AgentPaneTranscriptView.makeNear`).
//

import AereAgentKit
import AppKit

final class AgentPaneWaitingRow: AgentPaneRowView {
    /// What it will be, for the space above it.
    let part: AgentPaneStyle.Part
    /// Nothing will show for it (a message between agents).
    let isNothing: Bool
    /// The line "Started by the coordinator".
    let isStart: Bool
    /// A passing note or steps: made together with the ones next to it, which share a line.
    let sharesLine: Bool
    private let isNote: Bool
    /// "Codex picks up".
    private let isPickUp: Bool
    /// The steps are open (or the answer a note opens).
    private let isOpen: Bool
    /// An answer that is folded into a passing note.
    let isPartOfNote: Bool
    /// How high the row was at `width` when it was last there.
    private let known: Known?

    struct Known {
        var width: CGFloat
        var style: AgentPaneStyle
        var height: CGFloat
    }

    init(entry: AgentPaneEntry, isNote: Bool, isHidden: Bool, isStart: Bool, isOpen: Bool, isPartOfNote: Bool = false, known: Known?) {
        // (In the order the transcript's `makeRow` asks.)
        isPickUp = AgentPickUpRow.isPickUp(entry)
        let isNote = isNote && !isPickUp
        self.isNote = isNote
        let hides = isHidden && !isNote && !isPickUp
        self.isStart = hides && isStart
        isNothing = hides && !isStart
        self.isOpen = isOpen
        self.isPartOfNote = isPartOfNote
        self.known = known
        var shares = isNote || isNothing || isPartOfNote
        switch entry.kind {
        case _ where hides: part = .divider
        case _ where isNote || isPickUp: part = .line
        case .user: part = entry.from == nil || entry.from == AgentPaneChat.forwardedSource ? .person : .card
        case .agent: part = .answer
        case .activity: part = .line; shares = true
        case .notice: part = AgentPanePermissionHistoryRow.isResolvedHistory(entry) ? .line : .small
        case .card(let card):
            if case .away = card.kind { part = .divider }
            else if AgentPanePermissionHistoryRow.isResolvedHistory(entry) { part = .line }
            else { part = .card }
        }
        sharesLine = shares
        super.init(entry: entry)
        self.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func height(forWidth width: CGFloat) -> CGFloat {
        if isNothing || isPartOfNote && !isOpen { return 0 }
        if let known, known.style == style, abs(known.width - width) < 0.5 { return known.height }
        switch entry.kind {
        case _ where isStart: return style.room(AgentPaneRelayRow.lineHeight)
        case _ where isNote: return style.room(ProjectNoteLineRow.lineHeight)
        case _ where isPickUp: return style.room(AgentPickUpRow.lineHeight)
        case .user(let text, let context):
            let words = text.isEmpty ? 0 : lines(text, width: width * style.bubbleFraction - 2 * style.bubblePad.width, most: AgentPastedText.foldedLines + 2)
                + 2 * style.bubblePad.height
            return words + (entry.attachments.isEmpty ? 0 : style.room(AgentPaneFileChip.height) + 6) + (context == nil ? 0 : style.room(17) + 6)
        case .agent(let text): return lines(text, width: min(width - 4, style.readingWidth)) + 2
        case .activity(let activity):
            return style.room(AgentPaneActivityRow.headerHeight) + (isOpen ? CGFloat(min(activity.tools.count, AgentPaneActivityRow.maxSteps)) * (style.room(22) + 2) : 0)
        case .notice(let text, _):
            return AgentPanePermissionHistoryRow.isResolvedHistory(entry) ? style.room(AgentPanePermissionHistoryRow.lineHeight) : lines(text, width: width)
        case .card:
            return AgentPanePermissionHistoryRow.isResolvedHistory(entry) ? style.room(AgentPanePermissionHistoryRow.lineHeight) : 110
        }
    }

    /// About how high `text` is: its paragraphs' lines, by their length.
    private func lines(_ text: String, width: CGFloat, most: Int = .max) -> CGFloat {
        let perLine = max(8, Int(width / (style.bodySize * 0.5)))
        var full = 0, blank = 0, length = 0
        func end() {
            if length == 0 { blank += 1 } else { full += (length + perLine - 1) / perLine }
            length = 0
        }
        for byte in text.utf8 {
            // (The bytes of one character count once.)
            if byte == 0x0A { end(); if full >= most { break } } else if byte & 0xC0 != 0x80 { length += 1 }
        }
        end()
        let line = ceil(style.bodySize * 1.25) + style.lineSpacing
        return CGFloat(min(full, most)) * line + CGFloat(most == .max ? blank : 0) * style.paragraphSpacing
    }
}
