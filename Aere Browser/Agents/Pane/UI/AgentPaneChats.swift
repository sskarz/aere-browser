//
//  AgentPaneChats.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) Several chats at once in the pane:
//
//    • (2026-12-16) No chat strip any more: the sidebar's Chats lists the chats (Sanskar: "we already have that in the
//      sidebar"), the new chat box's Recent lists the open ones with their state, and the header says which chat is on
//      screen (its name).
//    • (2026-12-25) Where a new chat outside a project works is picked in the line under the message box
//      (`AgentPaneFolderLine`); a project's folders are set in its Context tab.
//    • `AgentPaneChatStatus`: the one vocabulary for a chat's state (the Recent rows' and the sidebar's line, the tests'
//      word): Working, Needs you, Waiting for memory to free up, Resting, Ready, Starting, Failed.
//
//  Identifiers (tests): the folder line `aere.agentPane.workplace` (+ `.mode`); its menus' rows
//  `aere.agentPane.workIn.recent.<n>` / `.found.<n>` / `.choose` / `.none` / `.ownCopy` / `.sameFolder` / `.installTools`.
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
    /// "Working · 6 min", "Needs you · Run npm test?", "Waiting for memory to free up".
    var line: String

    var word: String { kind.rawValue }

    /// What the agent held back by itself isn't a question like the others: it went on without it.
    @MainActor
    static func needsYouWhat(_ request: AgentChatPermissionRequest) -> String {
        (request.isHeld ? "Held back: " : "") + needsYouWhat(request.toolCall)
    }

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
        case .resting where chat.isTakingNewVersion && chat.pendingPermission == nil, .starting where chat.isTakingNewVersion && chat.pendingPermission == nil:
            return AgentPaneChatStatus(kind: .ready, line: "Ready")
        case .idle, .starting:
            return AgentPaneChatStatus(kind: .starting, line: chat.startingNote.map { "Starting · \($0)" } ?? "Starting…")
        case .ready where chat.pendingPermission != nil, .resting where chat.pendingPermission != nil:
            // (Decision cards) A question Aere asked for the agent (`ask_person`) waits between turns.
            let question = chat.pendingPermission!
            return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · " + needsYouWhat(question))
        case .ready where chat.isWorkingInBackground:
            return AgentPaneChatStatus(kind: .working, line: "Working in the background")
        case .ready:
            return AgentPaneChatStatus(kind: .ready, line: "Ready")
        case .waiting:
            return AgentPaneChatStatus(kind: .waiting, line: "Waiting for memory to free up")
        case .running:
            if let question = chat.pendingPermission {
                return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · " + needsYouWhat(question))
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
}

// MARK: - The folder line

/// Plain grey text that underlines on hover ("Change in Context"). (2026-12-16) With `glyph`, a small hand-drawn icon
/// leads it: the header's folder line (a folder, then "aere-browser").
final class AgentPaneLinkButton: ScribbleDrawnButton {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    /// The icon before the text (nil: text only).
    var glyph: ScribbleGlyph? { didSet { if glyph != oldValue { needsDisplay = true } } }
    static let glyphSide: CGFloat = 15
    private var textX: CGFloat { glyph == nil ? 0 : (Self.glyphSide + 5) * scale }
    private var trackingArea: NSTrackingArea?
    var textSize: CGFloat = 11.5 { didSet { if textSize != oldValue { needsDisplay = true } } }
    /// How big the chat round it is drawn: words, icon and chevron.
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var textFont: NSFont { AereTheme.nsBodyFont(size: textSize * scale) }
    /// A small chevron after the words: a press opens a menu. Under the pointer the words turn to ink (a link's are underlined).
    var opensMenu = false { didSet { if opensMenu != oldValue { needsDisplay = true } } }
    private var chevronRoom: CGFloat { 15 * scale }
    /// In ink, not grey: something was chosen.
    var isInked = false { didSet { if isInked != oldValue { needsDisplay = true } } }
    var isDimmed = false { didSet { if isDimmed != oldValue { needsDisplay = true } } }
    /// Its menu is open.
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }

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
    var textWidth: CGFloat { textX + ceil((title as NSString).size(withAttributes: [.font: textFont]).width) + (opensMenu ? chevronRoom : 0) }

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
        let isLit = opensMenu && (hovering || isOpen)
        let swatch: AereTheme.Swatch = isDimmed ? .inkFaint : isInked || isLit ? .ink : .inkSecondary
        var attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: swatch.resolved(dark: dark)]
        if hovering, !opensMenu { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let glyph, let ctx = NSGraphicsContext.current?.cgContext {
            let side = Self.glyphSide * scale
            let box = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
            ctx.addPath(glyph.path(in: box, seed: AereTheme.seed(for: "aere.agentPane.linkGlyph")))
            ctx.setStrokeColor(swatch.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
        let room = bounds.width - (opensMenu ? chevronRoom : 0)
        if opensMenu, let ctx = NSGraphicsContext.current?.cgContext {
            let words = min(room, textWidth - chevronRoom)
            let x = words + 5 * scale, y = bounds.midY - 1.5 * scale, reach = 3.5 * scale
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + reach, y: y + reach))
            ctx.addLine(to: CGPoint(x: x + 2 * reach, y: y))
            ctx.setStrokeColor((isLit ? AereTheme.Swatch.ink : .inkSecondary).cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
        let textHeight = ceil((title as NSString).size(withAttributes: attributes).height)
        let rect = NSRect(x: textX, y: (bounds.height - textHeight) / 2, width: max(0, room - textX), height: textHeight + 1)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
