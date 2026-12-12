//
//  AgentPaneView.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The Agent pane's views (`aere.agentPane`): a card beside the page card, drawn in Scribble.
//  Top to bottom: the header (agent name and state, New Chat `aere.agentPane.newChat`, close `aere.agentPane.close`),
//  the tab strip while there is an agent tab to watch (Chat `aere.agentPane.chatTab` | the tab's title
//  `aere.agentPane.watchTab`), other agents' sessions (MCP / command line) as condensed rows, then either the agent
//  chooser (`aere.agentPane.agent.<kind>`, unavailable rows say why), or the transcript, the plan, the permission card,
//  the context chips and the composer (`aere.agentPane.composer`, Send `aere.agentPane.send` / Stop
//  `aere.agentPane.stop`). In Watch mode the body is the agent tab's live page (`aere.agentPane.watch`).
//  Every control is an AppKit view (tests press them with real events). `AgentPaneController` drives it.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// The composer: several lines; Return sends, ⇧Return (or ⌥Return) makes a new line.
final class AgentPaneComposerTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var placeholder = "" { didSet { needsDisplay = true } }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if isReturn, modifiers.isEmpty, !hasMarkedText() {
            onSubmit?()
            return
        }
        if isReturn, modifiers == .shift || modifiers == .option {
            insertNewlineIgnoringFieldEditor(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? AereTheme.nsBodyFont(size: 13),
            .foregroundColor: AereTheme.Swatch.inkFaint.nsColor,
        ]
        let inset = textContainerInset
        let pad = textContainer?.lineFragmentPadding ?? 0
        (placeholder as NSString).draw(at: NSPoint(x: inset.width + pad, y: inset.height), withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

/// One other agent's session (MCP / command line): what it does now, Watch / Take over / Stop; a click on the line
/// shows its last steps.
final class AgentPaneExternalRow: FlippedView {
    let sessionID: AgentSessionID
    let line = ScribbleNSButton(frame: .zero)
    let watchButton = ScribbleNSButton(frame: .zero)
    let takeOverButton = ScribbleNSButton(frame: .zero)
    let stopButton = ScribbleNSButton(frame: .zero)
    private let steps = AgentPaneRowView.label("", font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                                               swatch: .inkSecondary, selectable: false)
    private(set) var isExpanded = false
    var onToggle: (() -> Void)?

    init(sessionID: AgentSessionID, index: Int) {
        self.sessionID = sessionID
        super.init(frame: .zero)
        for (button, id, title) in [(line, "aere.agentPane.external.\(index)", ""),
                                    (watchButton, "aere.agentPane.external.watch.\(index)", "Watch"),
                                    (takeOverButton, "aere.agentPane.external.takeOver.\(index)", "Take over"),
                                    (stopButton, "aere.agentPane.external.stop.\(index)", "Stop")] {
            button.title = title
            button.style = .secondary
            button.seed = AereTheme.seed(for: id)
            button.refusesFirstResponder = true
            ScribbleLabels.identify(button, id, label: title.isEmpty ? "Agent session" : title)
            addSubview(button)
        }
        line.isBordered = false
        line.target = self
        line.action = #selector(toggled)
        steps.isHidden = true
        addSubview(steps)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(summary: String, history: [String]) {
        let title = (isExpanded ? "⌄ " : "› ") + summary
        if line.title != title { line.title = title }
        line.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        steps.stringValue = history.suffix(8).joined(separator: "\n")
        steps.isHidden = !isExpanded || history.isEmpty
    }

    @objc private func toggled() {
        isExpanded.toggle()
        onToggle?()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = 26 + 28
        if !steps.isHidden { h += AgentPaneRowView.textHeight(steps, width: width - 16) + 4 }
        return h
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 24)
        var y: CGFloat = 26
        if !steps.isHidden {
            let h = AgentPaneRowView.textHeight(steps, width: bounds.width - 16)
            steps.frame = NSRect(x: 12, y: y, width: bounds.width - 16, height: h)
            y += h + 4
        }
        var x: CGFloat = 12
        for button in [watchButton, takeOverButton, stopButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: y, width: size.width, height: min(26, size.height))
            x += size.width + 6
        }
    }
}

final class AgentPaneView: ScribbleDrawnView {
    // Header
    let titleLabel = AgentPaneRowView.label("Agent", font: AereTheme.nsTitleFont(size: 15, weight: .bold), selectable: false)
    let statusLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    let newChatButton = ScribbleIconButton(glyph: .plus, identifier: "aere.agentPane.newChat", label: "New Chat")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.agentPane.close", label: "Close Agent Pane")
    // Tabs
    let chatTab = ScribbleNSButton(frame: .zero)
    let watchTab = ScribbleNSButton(frame: .zero)
    // Body
    let unavailableLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    /// (2026-12-11) Under the off note: switches Agents on right here (the same switch as Settings ▸ Agents).
    let turnOnButton = ScribbleNSButton(frame: .zero)
    let chooser = FlippedView()
    private(set) var chooserButtons: [(choice: AgentPaneAgentChoice, button: ScribbleNSButton, reason: NSTextField?)] = []
    let transcript = AgentPaneTranscriptView(frame: .zero)
    let plan = AgentPanePlanView(frame: .zero)
    private(set) var permissionCard: AgentPanePermissionCard?
    private(set) var externalRows: [AgentPaneExternalRow] = []
    private(set) var chipButtons: [AgentPaneChipKind: ScribbleNSButton] = [:]
    let chipHint = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5), swatch: .inkSecondary, selectable: false)
    let composerScroll = NSScrollView()
    let composer: AgentPaneComposerTextView
    let sendButton = ScribbleNSButton(frame: .zero)
    let stopButton = ScribbleNSButton(frame: .zero)
    let escHint = AgentPaneRowView.label("esc stops", font: AereTheme.nsBodyFont(size: 10), swatch: .inkFaint, selectable: false)
    /// The Watch tab's page (the agent tab's live web view, borrowed).
    let watchPane = TabPaneView()

    enum Mode { case chooser, chat, unavailable }
    var mode: Mode = .chooser { didSet { if mode != oldValue { needsLayout = true } } }
    /// The off note shows "Turn on Agents" (Agents are switched off, rather than unavailable for another reason).
    var offersTurnOn = false { didSet { if offersTurnOn != oldValue { needsLayout = true } } }
    var isWatching = false { didSet { if isWatching != oldValue { needsLayout = true } } }
    var showsTabs = false { didSet { if showsTabs != oldValue { needsLayout = true } } }
    /// A turn runs: Stop instead of Send, "esc stops".
    var isTurnRunning = false { didSet { if isTurnRunning != oldValue { needsLayout = true } } }
    private var cardRect: NSRect = .zero

    static let headerHeight: CGFloat = 46
    static let tabsHeight: CGFloat = 32

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        composer = AgentPaneComposerTextView(frame: .zero, textContainer: container)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane", label: "Agent pane")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        ScribbleLabels.identify(statusLabel, "aere.agentPane.status", label: "Agent state")
        for (button, id, title) in [(chatTab, "aere.agentPane.chatTab", "Chat"), (watchTab, "aere.agentPane.watchTab", "Watch")] {
            button.title = title
            button.style = .secondary
            button.seed = AereTheme.seed(for: id)
            button.refusesFirstResponder = true
            ScribbleLabels.identify(button, id, label: title)
        }
        ScribbleLabels.identify(unavailableLabel, "aere.agentPane.unavailable", label: "Agents unavailable")
        turnOnButton.title = "Turn on Agents"
        turnOnButton.style = .primary
        turnOnButton.seed = AereTheme.seed(for: "aere.agentPane.turnOn")
        turnOnButton.refusesFirstResponder = true
        ScribbleLabels.identify(turnOnButton, "aere.agentPane.turnOn", label: "Turn on Agents")
        ScribbleLabels.identify(chooser, "aere.agentPane.chooser", label: "Choose an agent")

        composer.isRichText = false
        composer.importsGraphics = false
        composer.allowsUndo = true
        composer.font = AereTheme.nsBodyFont(size: 13)
        composer.textColor = AereTheme.Swatch.ink.nsColor
        composer.drawsBackground = false
        composer.isAutomaticQuoteSubstitutionEnabled = false
        composer.isAutomaticDashSubstitutionEnabled = false
        composer.isAutomaticTextReplacementEnabled = false
        composer.textContainerInset = NSSize(width: 6, height: 6)
        composer.isVerticallyResizable = true
        composer.isHorizontallyResizable = false
        composer.autoresizingMask = [.width]
        composer.minSize = NSSize(width: 0, height: 0)
        composer.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        ScribbleLabels.identify(composer, "aere.agentPane.composer", label: "Message")
        composerScroll.documentView = composer
        composerScroll.drawsBackground = false
        composerScroll.hasVerticalScroller = true
        composerScroll.autohidesScrollers = true
        composerScroll.borderType = .noBorder

        for (button, id, title, style) in [(sendButton, "aere.agentPane.send", "Send", ScribbleNSButton.Style.primary),
                                           (stopButton, "aere.agentPane.stop", "Stop", .secondary)] {
            button.title = title
            button.style = style
            button.seed = AereTheme.seed(for: id)
            button.refusesFirstResponder = true
            ScribbleLabels.identify(button, id, label: title)
        }
        for kind in AgentPaneChipKind.allCases {
            let chip = ScribbleNSButton(frame: .zero)
            chip.title = kind.title
            chip.style = .secondary
            chip.seed = AereTheme.seed(for: kind.identifier)
            chip.refusesFirstResponder = true
            ScribbleLabels.identify(chip, kind.identifier, label: kind.title)
            chipButtons[kind] = chip
        }
        ScribbleLabels.identify(chipHint, "aere.agentPane.chipHint", label: "What goes with the message")
        ScribbleLabels.identify(watchPane, "aere.agentPane.watch", label: "Agent tab")

        [titleLabel, statusLabel, newChatButton, closeButton, chatTab, watchTab, unavailableLabel, turnOnButton, chooser, transcript, plan,
         chipHint, composerScroll, sendButton, stopButton, escHint, watchPane].forEach(addSubview)
        chipButtons.values.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Content

    func setChoices(_ choices: [AgentPaneAgentChoice], target: AnyObject, action: Selector) {
        chooserButtons.forEach { $0.button.removeFromSuperview(); $0.reason?.removeFromSuperview() }
        chooserButtons = choices.map { choice in
            let button = ScribbleNSButton(frame: .zero)
            button.title = choice.displayName
            button.style = choice.isAvailable ? .primary : .secondary
            // (Agent setup) An agent that one press sets up stays pressable.
            button.isEnabled = choice.isAvailable || choice.needsSetup
            button.seed = AereTheme.seed(for: "aere.agentPane.agent.\(choice.kind.rawValue)")
            button.refusesFirstResponder = true
            button.target = target
            button.action = action
            ScribbleLabels.identify(button, "aere.agentPane.agent.\(choice.kind.rawValue)", label: choice.displayName)
            button.setAccessibilityValue(choice.isAvailable ? "available" : (choice.needsSetup ? "needsSetup" : "unavailable"))
            chooser.addSubview(button)
            var reason: NSTextField?
            if !choice.isAvailable {
                let field = AgentPaneRowView.label(choice.unavailableReason ?? "Not available", font: AereTheme.nsBodyFont(size: 11),
                                                   swatch: .inkSecondary, selectable: false)
                ScribbleLabels.identify(field, "aere.agentPane.agentReason.\(choice.kind.rawValue)", label: field.stringValue)
                chooser.addSubview(field)
                reason = field
            }
            return (choice, button, reason)
        }
        needsLayout = true
    }

    /// (Agent setup) Replaces the line under `kind`'s button ("Setting up…", or why the setup failed) and enables or
    /// disables the button.
    func setChoiceNote(_ kind: AgentPaneAgentKind, _ text: String, buttonEnabled: Bool) {
        guard let entry = chooserButtons.first(where: { $0.choice.kind == kind }) else { return }
        entry.button.isEnabled = buttonEnabled
        if let reason = entry.reason {
            reason.stringValue = text
            reason.setAccessibilityLabel(text)
        }
        needsLayout = true
    }

    func setPermissionCard(_ card: AgentPanePermissionCard?) {
        permissionCard?.removeFromSuperview()
        permissionCard = card
        if let card { addSubview(card) }
        needsLayout = true
    }

    func setExternalRows(_ rows: [AgentPaneExternalRow]) {
        let keep = Set(rows.map { ObjectIdentifier($0) })
        externalRows.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        for row in rows where row.superview !== self { addSubview(row) }
        externalRows = rows
        needsLayout = true
    }

    /// Chips shown (history only when allowed for the agent), on/off.
    func setChips(visible: [AgentPaneChipKind], on: Set<AgentPaneChipKind>, hint: String) {
        for (kind, chip) in chipButtons {
            chip.isHidden = !visible.contains(kind) || mode != .chat
            chip.isCircled = on.contains(kind)
            chip.setAccessibilityValue(on.contains(kind) ? "on" : "off")
        }
        chipHint.stringValue = hint
        needsLayout = true
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let pad: CGFloat = 14
        let inner = max(40, cardRect.width - 2 * pad)
        // Header
        let buttonSize: CGFloat = 28
        closeButton.frame = NSRect(x: cardRect.maxX - 10 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        newChatButton.frame = NSRect(x: closeButton.frame.minX - 4 - buttonSize, y: 10, width: buttonSize, height: buttonSize)
        let titleWidth = max(20, newChatButton.frame.minX - 8 - pad)
        // The status sits beside the title, clear of the title's underline.
        let titleText = min(titleWidth * 0.7, ceil(titleLabel.attributedStringValue.size().width) + 6)
        titleLabel.frame = NSRect(x: pad, y: 12, width: titleText, height: 20)
        statusLabel.frame = NSRect(x: pad + titleText + 6, y: 16, width: max(0, titleWidth - titleText - 6), height: 15)
        var y = Self.headerHeight
        // Tabs
        chatTab.isHidden = !showsTabs
        watchTab.isHidden = !showsTabs
        if showsTabs {
            chatTab.isCircled = !isWatching
            watchTab.isCircled = isWatching
            let chatSize = chatTab.intrinsicContentSize
            chatTab.frame = NSRect(x: pad, y: y, width: chatSize.width, height: 26)
            let watchWidth = min(inner - chatSize.width - 8, watchTab.intrinsicContentSize.width)
            watchTab.frame = NSRect(x: chatTab.frame.maxX + 8, y: y, width: max(40, watchWidth), height: 26)
            y += Self.tabsHeight
        }
        let bodyBottom = cardRect.maxY - 10
        // Watch mode: the live page fills the body.
        watchPane.isHidden = !isWatching
        let chatHidden = isWatching
        if isWatching {
            watchPane.frame = NSRect(x: 6, y: y + 2, width: cardRect.width - 12, height: max(0, bodyBottom - y - 2))
        }
        // Other agents' sessions
        for row in externalRows {
            row.isHidden = chatHidden
            guard !chatHidden else { continue }
            let h = row.height(forWidth: inner)
            row.frame = NSRect(x: pad, y: y, width: inner, height: h)
            y += h + 6
        }
        // Composer block (bottom up)
        let showsComposer = mode == .chat && !chatHidden
        var bottom = bodyBottom
        composerScroll.isHidden = !showsComposer
        sendButton.isHidden = !showsComposer || isTurnRunning
        stopButton.isHidden = !showsComposer || !isTurnRunning
        escHint.isHidden = !showsComposer || !isTurnRunning
        chipHint.isHidden = !showsComposer
        if showsComposer {
            let buttonHeight: CGFloat = 28
            let action = isTurnRunning ? stopButton : sendButton
            let actionSize = action.intrinsicContentSize
            action.frame = NSRect(x: cardRect.maxX - pad - actionSize.width, y: bottom - buttonHeight, width: actionSize.width,
                                  height: buttonHeight)
            escHint.frame = NSRect(x: action.frame.minX - 70, y: bottom - 20, width: 64, height: 14)
            chipHint.frame = NSRect(x: pad, y: bottom - 20, width: max(20, action.frame.minX - pad - 8 - (escHint.isHidden ? 0 : 66)),
                                    height: 14)
            bottom -= buttonHeight + 6
            let composerHeight = min(140, max(58, composer.layoutManager.map { lm -> CGFloat in
                lm.ensureLayout(for: composer.textContainer!)
                return lm.usedRect(for: composer.textContainer!).height + 14
            } ?? 58))
            composerScroll.frame = NSRect(x: pad, y: bottom - composerHeight, width: inner, height: composerHeight)
            composer.frame.size.width = composerScroll.contentSize.width
            bottom -= composerHeight + 6
            // Chips (wrap)
            let visible = AgentPaneChipKind.allCases.compactMap { kind -> ScribbleNSButton? in
                guard let chip = chipButtons[kind], !chip.isHidden else { return nil }
                return chip
            }
            var rowsOfChips: [[ScribbleNSButton]] = [[]]
            var x: CGFloat = 0
            for chip in visible {
                let w = chip.intrinsicContentSize.width
                if x > 0, x + w > inner { rowsOfChips.append([]); x = 0 }
                rowsOfChips[rowsOfChips.count - 1].append(chip)
                x += w + 6
            }
            for row in rowsOfChips.reversed() where !row.isEmpty {
                var cx = pad
                for chip in row {
                    let w = chip.intrinsicContentSize.width
                    chip.frame = NSRect(x: cx, y: bottom - 26, width: w, height: 26)
                    cx += w + 6
                }
                bottom -= 26 + 4
            }
            bottom -= 4
        } else {
            chipButtons.values.forEach { $0.isHidden = true }
        }
        // Permission card above the composer
        if let card = permissionCard {
            card.isHidden = chatHidden
            if !chatHidden {
                let h = card.height(forWidth: inner)
                card.frame = NSRect(x: pad, y: bottom - h, width: inner, height: h)
                bottom -= h + 8
            }
        }
        // Plan
        let planHeight = plan.height(forWidth: inner)
        plan.isHidden = chatHidden || mode != .chat || planHeight == 0
        if !plan.isHidden {
            let h = min(planHeight, max(0, (bottom - y) / 2))
            plan.frame = NSRect(x: pad, y: bottom - h, width: inner, height: h)
            bottom -= h + 8
        }
        // Middle: transcript, chooser or the off note.
        transcript.isHidden = chatHidden || mode != .chat
        chooser.isHidden = chatHidden || mode != .chooser
        unavailableLabel.isHidden = chatHidden || mode != .unavailable
        turnOnButton.isHidden = unavailableLabel.isHidden || !offersTurnOn
        let middle = NSRect(x: pad - 6, y: y, width: inner + 12, height: max(0, bottom - y))
        if !transcript.isHidden { transcript.frame = NSRect(x: 0, y: y, width: cardRect.width, height: max(0, bottom - y)) }
        if !unavailableLabel.isHidden {
            unavailableLabel.frame = NSRect(x: pad, y: y + 12, width: inner, height: AgentPaneRowView.textHeight(unavailableLabel, width: inner))
            if !turnOnButton.isHidden {
                let size = turnOnButton.intrinsicContentSize
                turnOnButton.frame = NSRect(x: pad, y: unavailableLabel.frame.maxY + 12, width: min(inner, size.width), height: size.height)
            }
        }
        if !chooser.isHidden {
            chooser.frame = middle
            var cy: CGFloat = 12
            for (_, button, reason) in chooserButtons {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: 6, y: cy, width: min(middle.width - 12, max(160, size.width)), height: 30)
                cy += 34
                if let reason {
                    let h = AgentPaneRowView.textHeight(reason, width: middle.width - 24)
                    reason.frame = NSRect(x: 14, y: cy - 2, width: middle.width - 24, height: h)
                    cy += h + 6
                }
            }
        }
        needsDisplay = true
    }

    /// Composer text changed (its height may need to grow).
    func composerDidChange() { needsLayout = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentPane")
        ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: seed, dark: dark, anchored: true)
        // Title underline (the pane's one red line while nothing needs the person).
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
        // The composer's box.
        if !composerScroll.isHidden {
            let box = composerScroll.frame.insetBy(dx: -2, dy: -2)
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 8, seed: seed &+ 7, wobble: 0.5, outline: true, anchored: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line * 0.85)
            ctx.strokePath()
        }
    }
}
