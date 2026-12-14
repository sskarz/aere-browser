//
//  AgentPaneChats.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) The pane's views for several chats at once (Sanskar picked direction B
//  "Project Spaces"; step 1 is design A "More chats in the pane"):
//
//    • `AgentPaneChatStrip` under the header: one chip per chat in this window (agent logo, the chat's name, a status
//      mark), the chat on screen drawn as a card with its own ×, and "+N more" when they don't fit (it opens
//      "Chats in this window"). Shown whenever the window has a chat.
//    • `AgentPaneWorkplacePicker` at the top of the agent picker: "Work in" a folder (recent ones, Choose a folder…,
//      No folder) and, for a git project, "Its own copy" or "In this folder".
//    • `AgentPaneChatStatus`: the one vocabulary for a chat's state (the chip's mark, the menu's line, the tests'
//      word): Working, Needs you, Waiting for a free slot, Resting, Ready, Starting, Failed.
//
//  Identifiers (tests): chips `aere.agentPane.chat.<n>` (value = the status word), the chat on screen's ×
//  `aere.agentPane.chatClose`, `aere.agentPane.chats.more`, the folder line `aere.agentPane.workplace`; the picker's
//  folder button `aere.agentPane.workIn.folder`, modes `aere.agentPane.workIn.ownCopy` / `.sameFolder`, its note
//  `aere.agentPane.workIn.note`, `aere.agentPane.workIn.installTools`.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// A chat's state in one word, one mark and one line.
struct AgentPaneChatStatus: Equatable {
    enum Kind: String {
        case starting, ready, working, needsYou = "needs you", waiting, resting, failed, ended
    }
    var kind: Kind
    /// "Working · 6 min", "Needs you · Run npm test?", "Waiting for a free slot (2nd in line)".
    var line: String

    var word: String { kind.rawValue }

    /// The chip's mark (nil = none).
    var mark: String? {
        switch kind {
        case .needsYou: "!"
        case .waiting: "…"
        case .resting: "z"
        case .failed: "×"
        case .working, .starting, .ready, .ended: nil
        }
    }

    @MainActor
    static func of(_ chat: AgentPaneChat, needsYou: Bool, now: Date = Date()) -> AgentPaneChatStatus {
        switch chat.phase {
        case .idle, .starting:
            return AgentPaneChatStatus(kind: .starting, line: chat.startingNote.map { "Starting · \($0)" } ?? "Starting…")
        case .ready:
            return AgentPaneChatStatus(kind: .ready, line: "Ready")
        case .waiting:
            let place = chat.queuePosition.map { $0 == 1 ? " (next in line)" : " (\(ordinal($0)) in line)" } ?? ""
            let why = AgentRunSlots.shared.isUnderPressure ? "Waiting for memory to free up" : "Waiting for a free slot"
            return AgentPaneChatStatus(kind: .waiting, line: why + place)
        case .running:
            if let question = chat.pendingPermission {
                return AgentPaneChatStatus(kind: .needsYou, line: "Needs you · " + AgentAttentionCaption.singleLine(question.toolCall.title, limit: 50))
            }
            if needsYou { return AgentPaneChatStatus(kind: .needsYou, line: "Needs you") }
            let minutes = chat.turnStartedAt.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0
            return AgentPaneChatStatus(kind: .working, line: minutes < 1 ? "Working" : "Working · \(minutes) min")
        case .resting:
            return AgentPaneChatStatus(kind: .resting, line: "Resting · opens again when you pick it")
        case .failed(let why):
            return AgentPaneChatStatus(kind: .failed, line: "Stopped · " + AgentAttentionCaption.singleLine(why, limit: 60))
        case .closed:
            return AgentPaneChatStatus(kind: .ended, line: "Ended")
        }
    }

    static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : (n % 10 == 1 ? "st" : n % 10 == 2 ? "nd" : n % 10 == 3 ? "rd" : "th")
        return "\(n)\(suffix)"
    }
}

/// What a chip shows.
struct AgentPaneChatChipModel: Equatable {
    var kind: AgentPaneAgentKind
    var title: String
    var status: AgentPaneChatStatus
    var isSelected: Bool
    /// The tooltip's extra line ("Uses about 180 MB · aere-browser · own copy").
    var detail: String?
}

// MARK: - A chip

final class AgentPaneChatChip: ScribbleNSButton {
    private(set) var model: AgentPaneChatChipModel
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    static let height: CGFloat = 30
    static let titleFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
    static let markFont = AereTheme.nsBodyFont(size: 12, weight: .heavy)

    init(model: AgentPaneChatChipModel) {
        self.model = model
        super.init(frame: .zero)
        title = ""
        refusesFirstResponder = true
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ model: AgentPaneChatChipModel) {
        guard model != self.model else { return }
        self.model = model
        apply()
    }

    private func apply() {
        seed = AereTheme.seed(for: "aere.agentPane.chatChip.\(model.title)")
        setAccessibilityLabel(model.title)
        setAccessibilityValue(model.status.word)
        setAccessibilityHelp(model.status.line)
        toolTip = [model.title, model.status.line, model.detail].compactMap { $0 }.joined(separator: "\n")
        needsDisplay = true
    }

    /// The width it wants (logo, title up to `maxTitle`, mark).
    func preferredWidth(maxTitle: CGFloat) -> CGFloat {
        let text = min(maxTitle, ceil((model.title as NSString).size(withAttributes: [.font: Self.titleFont]).width))
        let mark = model.status.mark != nil ? 16 : (model.status.kind == .working ? 12 : 0)
        return 8 + 16 + 6 + text + CGFloat(mark) + (model.isSelected ? 22 : 10)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: preferredWidth(maxTitle: 140), height: Self.height) }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let face = bounds.insetBy(dx: 1.5, dy: 2.5)
        if model.isSelected || hovering || isHighlighted {
            let body = ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath
            ctx.addPath(body)
            ctx.setFillColor((model.isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(model.isSelected ? ink : AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(model.isSelected ? AereTheme.line : 1)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        var x: CGFloat = 8
        let logoRect = CGRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16)
        if let mark = AgentBrandLogo.forAgent(model.kind.rawValue) {
            ctx.saveGState()
            if model.status.kind == .resting || model.status.kind == .failed { ctx.setAlpha(0.5) }
            mark.draw(in: logoRect, ctx: ctx, dark: dark)
            ctx.restoreGState()
        }
        x += 16 + 6
        // Room for the mark, or for the working dot, so neither sits on the title.
        let markWidth: CGFloat = model.status.mark != nil ? 16 : (model.status.kind == .working ? 12 : 0)
        let right = bounds.width - (model.isSelected ? 22 : 8) - markWidth
        let swatch: AereTheme.Swatch = model.isSelected ? .ink : .inkSecondary
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .foregroundColor: swatch.resolved(dark: dark)]
        let titleRect = CGRect(x: x, y: (bounds.height - 16) / 2 - 1, width: max(0, right - x), height: 17)
        (model.title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                       attributes: attributes)
        if let mark = model.status.mark {
            let color: AereTheme.Swatch = model.status.kind == .needsYou ? .accent : .inkSecondary
            let markAttributes: [NSAttributedString.Key: Any] = [.font: Self.markFont, .foregroundColor: color.resolved(dark: dark)]
            let size = (mark as NSString).size(withAttributes: markAttributes)
            (mark as NSString).draw(at: CGPoint(x: right + (markWidth - size.width) / 2, y: (bounds.height - size.height) / 2),
                                    withAttributes: markAttributes)
        } else if model.status.kind == .working {
            // A small red dot: this chat is working.
            let dot = CGRect(x: right + (markWidth - 6) / 2, y: bounds.midY - 3, width: 6, height: 6)
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: dot)
        }
    }
}

// MARK: - The strip

final class AgentPaneChatStrip: FlippedView {
    private(set) var chips: [AgentPaneChatChip] = []
    let moreButton = ScribbleNSButton(frame: .zero)
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.agentPane.chatClose", label: "Close This Chat")
    /// A chip was pressed (its index in the models).
    var onSelect: ((Int) -> Void)?
    var onMore: (() -> Void)?
    var onClose: (() -> Void)?
    /// How many chips fit (the rest are behind "+N more").
    private(set) var visibleCount = 0
    static let height: CGFloat = 36

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.chats", label: "Chats in this window")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        moreButton.style = .secondary
        moreButton.refusesFirstResponder = true
        moreButton.seed = AereTheme.seed(for: "aere.agentPane.chats.more")
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        ScribbleLabels.identify(moreButton, "aere.agentPane.chats.more", label: "More chats")
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.toolTip = "Close this chat"
        closeButton.lineWidth = 1.4
        addSubview(moreButton)
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ models: [AgentPaneChatChipModel]) {
        while chips.count > models.count { chips.removeLast().removeFromSuperview() }
        for (index, model) in models.enumerated() {
            if index < chips.count {
                chips[index].update(model)
            } else {
                let chip = AgentPaneChatChip(model: model)
                chip.target = self
                chip.action = #selector(chipPressed(_:))
                addSubview(chip, positioned: .below, relativeTo: closeButton)
                chips.append(chip)
            }
            ScribbleLabels.identify(chips[index], "aere.agentPane.chat.\(index)", label: model.title)
            chips[index].setAccessibilityValue(model.status.word)
        }
        needsLayout = true
    }

    @objc private func chipPressed(_ sender: AgentPaneChatChip) {
        guard let index = chips.firstIndex(where: { $0 === sender }) else { return }
        onSelect?(index)
    }

    @objc private func morePressed() { onMore?() }
    @objc private func closePressed() { onClose?() }

    override func layout() {
        super.layout()
        let gap: CGFloat = 4
        let width = bounds.width
        // The selected chip always shows: it goes first among the visible ones when it would fall behind "+N more".
        // (Play-test, beta 25) Shorter titles before "+N more": two chats in a narrow pane both show, cut short.
        let caps: [CGFloat] = chips.count > 2 ? [110, 80] : [160, 110, 80, 56, 40]
        var widths = chips.map { $0.preferredWidth(maxTitle: caps[0]) }
        let moreWidth: CGFloat = 78
        var count = chips.count
        func total(_ n: Int) -> CGFloat { widths.prefix(n).reduce(0, +) + CGFloat(max(0, n - 1)) * gap }
        for cap in caps.dropFirst() where total(chips.count) > width {
            widths = chips.map { $0.preferredWidth(maxTitle: cap) }
        }
        if total(count) > width {
            count = 0
            while count < chips.count, total(count + 1) + gap + moreWidth <= width { count += 1 }
            count = max(1, count)
        }
        let selected = chips.firstIndex { $0.model.isSelected }
        var order = Array(chips.indices)
        if let selected, selected >= count {
            order.remove(at: selected)
            order.insert(selected, at: max(0, count - 1))
        }
        visibleCount = count
        var x: CGFloat = 0
        for (position, index) in order.enumerated() {
            let chip = chips[index]
            chip.isHidden = position >= count
            guard !chip.isHidden else { continue }
            let w = min(widths[index], max(60, width - x - (count < chips.count ? moreWidth + gap : 0)))
            widths[index] = w
            chip.frame = NSRect(x: x, y: 3, width: w, height: AgentPaneChatChip.height)
            x += w + gap
        }
        let hidden = chips.count - count
        moreButton.isHidden = hidden == 0
        if hidden > 0 {
            moreButton.title = "+\(hidden) more"
            moreButton.frame = NSRect(x: min(x, width - moreWidth), y: 1, width: moreWidth, height: 34)
        }
        if let selected, !chips[selected].isHidden {
            let chip = chips[selected].frame
            closeButton.isHidden = false
            closeButton.frame = NSRect(x: chip.maxX - 22, y: chip.midY - 9, width: 18, height: 18)
        } else {
            closeButton.isHidden = true
        }
    }
}

// MARK: - "Work in"

/// The top of the agent picker: where the next chat works.
final class AgentPaneWorkplacePicker: FlippedView {
    let caption = AgentPaneRowView.label("WORK IN", font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy),
                                         swatch: .inkSecondary, selectable: false)
    let folderButton = ScribbleNSButton(frame: .zero)
    let ownCopyButton = ScribbleNSButton(frame: .zero)
    let sameFolderButton = ScribbleNSButton(frame: .zero)
    let note = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    let installToolsButton = ScribbleNSButton(frame: .zero)

    /// What it shows now.
    struct State: Equatable {
        /// The folder's name, nil for "No folder".
        var folderName: String?
        /// Both modes are offered (a git project); otherwise the chat works in the folder itself.
        var offersCopy = false
        var ownCopy = false
        var note: String = ""
        var offersInstallTools = false
        var checking = false
    }
    private(set) var state = State()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.workIn", label: "Work in")
        caption.setAccessibilityElement(false)
        for (button, id, title) in [(folderButton, "aere.agentPane.workIn.folder", "No folder"),
                                    (ownCopyButton, "aere.agentPane.workIn.ownCopy", "Its own copy"),
                                    (sameFolderButton, "aere.agentPane.workIn.sameFolder", "In this folder"),
                                    (installToolsButton, "aere.agentPane.workIn.installTools", "Install developer tools")] {
            button.title = title
            button.style = .secondary
            button.refusesFirstResponder = true
            button.seed = AereTheme.seed(for: id)
            ScribbleLabels.identify(button, id, label: title)
            addSubview(button)
        }
        ScribbleLabels.identify(note, "aere.agentPane.workIn.note", label: "")
        [caption, note].forEach(addSubview)
        show(State())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ state: State) {
        self.state = state
        folderButton.title = (state.folderName ?? "No folder") + "  ▾"
        folderButton.setAccessibilityLabel("Work in \(state.folderName ?? "no folder")")
        folderButton.setAccessibilityValue(state.folderName ?? "none")
        ownCopyButton.isHidden = !state.offersCopy
        sameFolderButton.isHidden = !state.offersCopy
        ownCopyButton.style = state.ownCopy ? .primary : .secondary
        sameFolderButton.style = state.ownCopy ? .secondary : .primary
        ownCopyButton.setAccessibilityValue(state.ownCopy ? "on" : "off")
        sameFolderButton.setAccessibilityValue(state.ownCopy ? "off" : "on")
        note.stringValue = state.checking ? "Looking at the folder…" : state.note
        note.setAccessibilityLabel(note.stringValue)
        installToolsButton.isHidden = !state.offersInstallTools
        needsLayout = true
        superview?.needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        if apply { caption.frame = NSRect(x: 0, y: y, width: width, height: 14) }
        y += 14 + 6
        let folderSize = folderButton.intrinsicContentSize
        if apply { folderButton.frame = NSRect(x: 0, y: y, width: min(width, max(120, folderSize.width)), height: folderSize.height) }
        y += folderSize.height + 6
        if state.offersCopy {
            var x: CGFloat = 0
            for button in [ownCopyButton, sameFolderButton] {
                let size = button.intrinsicContentSize
                let w = min(size.width, max(60, (width - 8) / 2))
                if apply { button.frame = NSRect(x: x, y: y, width: w, height: size.height) }
                x += w + 8
            }
            y += ownCopyButton.intrinsicContentSize.height + 4
        }
        let noteHeight = AgentPaneRowView.textHeight(note, width: width)
        if noteHeight > 0 {
            if apply { note.frame = NSRect(x: 0, y: y, width: width, height: noteHeight) }
            y += noteHeight + 4
        } else if apply {
            note.frame = .zero
        }
        if state.offersInstallTools {
            let size = installToolsButton.intrinsicContentSize
            if apply { installToolsButton.frame = NSRect(x: 0, y: y, width: min(width, size.width), height: size.height) }
            y += size.height + 4
        }
        return y
    }
}

// MARK: - The folder line

/// "aere-browser · own copy · aere/claude-3f2a" under the header: plain grey text that underlines on hover.
final class AgentPaneLinkButton: ScribbleDrawnButton {
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let font = AereTheme.nsBodyFont(size: 11.5)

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

    var textWidth: CGFloat { ceil((title as NSString).size(withAttributes: [.font: Self.font]).width) }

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
        var attributes: [NSAttributedString.Key: Any] = [.font: Self.font,
                                                         .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)]
        if hovering { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let rect = NSRect(x: 0, y: (bounds.height - 15) / 2, width: bounds.width, height: 16)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}
