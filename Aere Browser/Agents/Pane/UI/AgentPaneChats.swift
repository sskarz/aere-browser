//
//  AgentPaneChats.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) Several chats at once in the pane:
//
//    • (2026-12-16) No chat strip any more: the sidebar's Chats lists the chats (Sanskar: "we already have that in the
//      sidebar"), the new chat box's Recent lists the open ones with their state, and the header says which chat is on
//      screen (its name). Under the name, one line: a folder icon and the folder's name (`AgentPaneLinkButton`, a click
//      opens the folder in Finder; the tooltip says how: own copy and its branch, or in this folder), then the chat's
//      state. A project's chats show no folder (the project's settings say where its chats work).
//    • (2026-12-16) Where a new chat outside a project works is picked from + ▸ Folder (the "Work in" menu: recent
//      folders, Choose a folder…, No folder, and for a git project "Its own copy" or "In this folder"). The composer has
//      no folder chips; a project's folders are set in its Context tab.
//    • `AgentPaneChatStatus`: the one vocabulary for a chat's state (the Recent rows' and the sidebar's line, the tests'
//      word): Working, Needs you, Waiting for a free slot, Resting, Ready, Starting, Failed.
//
//  Identifiers (tests): the folder line `aere.agentPane.workplace`; the Work in menu's rows
//  `aere.agentPane.workIn.recent.<n>` / `.choose` / `.none` / `.ownCopy` / `.sameFolder` / `.installTools`.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// A chat's state in one word and one line.
struct AgentPaneChatStatus: Equatable {
    enum Kind: String {
        case starting, ready, working, needsYou = "needs you", waiting, resting, failed, ended
    }
    var kind: Kind
    /// "Working · 6 min", "Needs you · Run npm test?", "Waiting for a free slot (2nd in line)".
    var line: String

    var word: String { kind.rawValue }

    /// What a waiting question asks, in a few words: the tool call's title ("Run npm test?"), or for one of Aere's own
    /// tools its sentence ("Report back to the coordinator", not Antigravity's "MCP Tool report"). (Beta 34 fix)
    @MainActor
    static func needsYouWhat(_ call: AgentChatToolCall) -> String {
        if AgentPanePermissionText.aereTool(call) != nil {
            var what = AgentPanePermissionText.present(call, agentName: "").title.trimmingCharacters(in: .whitespaces)
            if what.hasPrefix("wants to ") { what.removeFirst("wants to ".count) }
            if what.hasSuffix(" in Aere") { what.removeLast(" in Aere".count) }  // (as `stepLine`)
            if !what.isEmpty { return AgentAttentionCaption.singleLine(AgentAttentionCaption.withoutMarks(what.prefix(1).uppercased() + what.dropFirst()), limit: 50) }
        }
        // (A command keeps its backticks: they are part of what runs.)
        return AgentAttentionCaption.singleLine(call.kind == "question" ? AgentAttentionCaption.withoutMarks(call.title) : call.title, limit: 50)
    }

    @MainActor
    static func of(_ chat: AgentPaneChat, needsYou: Bool, now: Date = Date()) -> AgentPaneChatStatus {
        switch chat.phase {
        case .starting where chat.isAskingAboutProjectServers:
            return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · This folder's MCP servers")
        case .idle, .starting:
            return AgentPaneChatStatus(kind: .starting, line: chat.startingNote.map { "Starting · \($0)" } ?? "Starting…")
        case .ready where chat.pendingPermission != nil, .resting where chat.pendingPermission != nil:
            // (Decision cards) A question Aere asked for the agent (`ask_person`) waits between turns.
            let question = chat.pendingPermission!
            return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · " + needsYouWhat(question.toolCall))
        case .ready where chat.isWorkingInBackground:
            return AgentPaneChatStatus(kind: .working, line: "Working in the background")
        case .ready:
            return AgentPaneChatStatus(kind: .ready, line: "Ready")
        case .waiting:
            let place = chat.queuePosition.map { $0 == 1 ? " (next in line)" : " (\(ordinal($0)) in line)" } ?? ""
            let why = AgentRunSlots.shared.isHeldByMemory ? "Waiting for memory to free up" : "Waiting for a free slot"
            return AgentPaneChatStatus(kind: .waiting, line: why + place)
        case .running:
            if let question = chat.pendingPermission {
                return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · " + needsYouWhat(question.toolCall))
            }
            if needsYou { return AgentPaneChatStatus(kind: .needsYou, line: "Needs you") }
            let minutes = chat.turnStartedAt.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0
            return AgentPaneChatStatus(kind: .working, line: minutes < 1 ? "Working" : "Working · \(minutes) min")
        case .resting:
            return AgentPaneChatStatus(kind: .resting, line: "Resting · wakes when you write to it")
        case .failed(let why):
            // (iPhone, 2026-12-24) "Stopped · The agent stopped (exit 7)." said it twice.
            let why = AgentAttentionCaption.singleLine(why, limit: 60)
            return AgentPaneChatStatus(kind: .failed, line: why.hasPrefix("The agent stopped") ? why : "Stopped · " + why)
        case .closed:
            return AgentPaneChatStatus(kind: .ended, line: "Ended")
        }
    }

    static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : (n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th")
        return "\(n)\(suffix)"
    }
}

// MARK: - The folder line

/// Plain grey text that underlines on hover ("Change in Context"). (2026-12-16) With `glyph`, a small hand-drawn icon
/// leads it: the header's folder line (a folder, then "aere-browser").
final class AgentPaneLinkButton: ScribbleDrawnButton {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    /// The icon before the text (nil: text only).
    var glyph: ScribbleGlyph? { didSet { if glyph != oldValue { needsDisplay = true } } }
    static let glyphSide: CGFloat = 15
    private var textX: CGFloat { glyph == nil ? 0 : Self.glyphSide + 5 }
    private var trackingArea: NSTrackingArea?
    var textSize: CGFloat = 11.5 { didSet { if textSize != oldValue { needsDisplay = true } } }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: textSize) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The width it wants: the icon (if any) and the text.
    var textWidth: CGFloat { textX + ceil((title as NSString).size(withAttributes: [.font: textFont]).width) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        var attributes: [NSAttributedString.Key: Any] = [.font: textFont,
                                                         .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)]
        if hovering { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let glyph, let ctx = NSGraphicsContext.current?.cgContext {
            let side = Self.glyphSide
            let box = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
            ctx.addPath(glyph.path(in: box, seed: AereTheme.seed(for: "aere.agentPane.linkGlyph")))
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
        let textHeight = ceil((title as NSString).size(withAttributes: attributes).height)
        let rect = NSRect(x: textX, y: (bounds.height - textHeight) / 2, width: max(0, bounds.width - textX), height: textHeight + 1)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
