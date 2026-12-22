//
//  AgentPaneQuestionCard.swift
//  Aere Browser
//
//  (Question card, 2026-12-22) An agent's own question to the person ("Stacked sheets"): a raised sheet in the message
//  box's place with a row per choice, a row for the person's own words, and Skip. Questions of the same form that still
//  wait show as sheets behind it. With several choices allowed the rows are ticked and Next sends them. ‹ › go back to an
//  earlier question and forward again; the agent gets every answer together at the end.
//
//  It is a `AgentPanePermissionCard` (`aere.agentPane.permissionCard`) and keeps its guard: presses and keys are ignored
//  for `answerGuardDelay` after it appears or moves. Keys: a number or ↑ ↓ only puts the mark on a choice, Return picks the
//  marked one, any other key takes the mark away, so typing meant for something else never answers. ⌘Return sends what is
//  picked or typed. Esc stops the turn, as on every card (the pane's controller).
//
//  Identifiers: `aere.agentPane.question.choice.<n>`, `.skip`, `.send`, `.other` (the field), `.back`, `.forward`.
//

import AereAgentKit
import AppKit
import SwiftUI

final class AgentPaneQuestionCard: AgentPanePermissionCard {
    let question: AgentChatQuestion
    /// Several choices, or the person's own words.
    var onWords: (([String]) -> Void)?
    /// Back to the question before (`.back`), or on without changing this answer (`.keep`).
    var onMove: ((AgentChatPermissionAnswer) -> Void)?
    /// The choices picked so far (several may be), or the one picked before the person came back to the question.
    private(set) var picked: Set<Int> = []
    /// The choice the keyboard's mark is on.
    private(set) var marked: Int?
    /// Answered: it only stands here until the form's next question comes (`AgentPaneController.showPermissionCard`).
    var isSettled = false

    private let logo: AgentBrandLogoView
    private let askerLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), selectable: false)
    private let topicLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    private let positionLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12, weight: .medium), swatch: .inkSecondary, selectable: false)
    private let questionLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 17, weight: .bold), selectable: false)
    private let hintLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    private(set) var choices: [AgentQuestionChoiceButton] = []
    private let ownAnswer: AgentQuestionOwnAnswer?
    private let skipButton = AgentQuestionQuietButton(frame: .zero)
    private let sendButton = ScribbleNSButton(frame: .zero)
    private let backButton: ScribbleIconButton
    private let forwardButton: ScribbleIconButton
    /// The question and its rows: they scroll when the pane is too short for all of them.
    private let scroll = AgentPaneInnerScrollView()
    private let document = FlippedView(frame: .zero)

    /// The person's own answer, when the question takes one.
    var otherField: NSTextField? { ownAnswer?.field }

    init(request: AgentChatPermissionRequest, question: AgentChatQuestion, agentName: String, logo: AgentBrandLogo?) {
        self.question = question
        // (Review R3-4 / SEC-B2) An MCP server's form says it is the server asking, not the agent: its name, no logo.
        self.logo = AgentBrandLogoView(logo: question.source == nil ? logo : nil, size: Self.logoSide)
        ownAnswer = question.allowsOther ? AgentQuestionOwnAnswer(identifier: "aere.agentPane.question.other", hasChoices: !question.options.isEmpty,
                                                                  isSecret: question.isSecret) : nil
        backButton = ScribbleIconButton(glyph: .back, identifier: "aere.agentPane.question.back", label: "Previous question")
        forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.agentPane.question.forward", label: "Next question")
        super.init(request: request, agentName: agentName)
        focusRingType = .none
        let source = question.source.map { AgentAttentionCaption.singleLine($0, limit: 60) }
        let text = AgentAttentionCaption.singleLine(question.text, limit: 1_200)
        var title = "\(source.map { "\($0) (a tool \(agentName) uses)" } ?? agentName) asks: \(text)"
        if let position = question.position { title += " (\(position.index + 1) of \(position.count))" }
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)

        askerLabel.stringValue = "\(source ?? agentName) asks"
        let topic = [source == nil ? nil : "a tool \(agentName) uses", question.header.map { AgentAttentionCaption.singleLine($0, limit: 80) }]
            .compactMap { $0 }.joined(separator: " · ")
        topicLabel.stringValue = topic == text ? "" : topic
        positionLabel.stringValue = question.position.map { "\($0.index + 1) of \($0.count)" } ?? ""
        for label in [askerLabel, topicLabel, positionLabel, hintLabel] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        positionLabel.alignment = .center
        questionLabel.stringValue = text
        [self.logo, askerLabel, topicLabel, hintLabel].forEach(addSubview)
        setUpArrows()
        setUpRows()
        setUpFooter()
        showEarlierAnswer()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Setting up

    private func setUpArrows() {
        guard question.position != nil else { return }
        for button in [backButton, forwardButton] {
            button.target = self
            button.action = #selector(arrowPressed(_:))
            button.refusesFirstResponder = true
            button.lineWidth = 1.5
            addSubview(button)
        }
        backButton.isEnabled = question.canGoBack
        forwardButton.isEnabled = question.wasAnswered
        addSubview(positionLabel)
    }

    private func setUpRows() {
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        addSubview(scroll)
        document.addSubview(questionLabel)
        for (index, choice) in question.options.enumerated() {
            let row = AgentQuestionChoiceButton(choice, key: question.multiSelect ? .box : .number(index + 1),
                                                identifier: "aere.agentPane.question.choice.\(index)")
            row.target = self
            row.action = #selector(choicePressed(_:))
            document.addSubview(row)
            choices.append(row)
        }
        // The request's options are the choices, then Skip.
        buttons = zip(request.options, choices).map { ($0, $1) }
        guard let ownAnswer else { return }
        ownAnswer.onReturn = { [weak self] in self?.pressSend() }
        ownAnswer.onType = { [weak self] in self?.refresh() }
        ownAnswer.onUp = choices.isEmpty ? nil : { [weak self] in self?.markFromField() }
        ownAnswer.onFocus = { [weak self] _ in self?.keyboardMoved() }
        document.addSubview(ownAnswer)
    }

    private func setUpFooter() {
        skipButton.title = "Skip"
        skipButton.toolTip = "Don't answer; the agent goes on without it."
        ScribbleLabels.identify(skipButton, "aere.agentPane.question.skip", label: "Skip")
        skipButton.action = #selector(skipPressed(_:))
        sendButton.style = .primary
        sendButton.seed = AereTheme.seed(for: "aere.agentPane.question.send")
        ScribbleLabels.identify(sendButton, "aere.agentPane.question.send", label: "Send")
        sendButton.action = #selector(sendPressed(_:))
        for button in [skipButton, sendButton] {
            button.target = self
            button.refusesFirstResponder = true
            addSubview(button)
        }
        if let skip = request.options.first(where: { $0.id == AgentChatQuestion.skipID }) { buttons.append((skip, skipButton)) }
    }

    /// Back at a question answered before: that answer stands picked (never a secret's or an MCP server's).
    private func showEarlierAnswer() {
        var own: [String] = []
        for label in question.earlierAnswer ?? [] {
            if let index = question.options.firstIndex(where: { $0.label == label }) { picked.insert(index) } else { own.append(label) }
        }
        otherField?.stringValue = own.joined(separator: " ")
        startingPicks = picked
        startingWords = ownAnswer?.words ?? ""
    }

    private var startingPicks: Set<Int> = []
    private var startingWords = ""

    // MARK: What it says now

    /// What Next or Send would give: the ticked choices and the person's own words.
    private var words: [String] {
        let ticked = question.multiSelect ? picked.sorted().map { question.options[$0].label } : []
        let own = ownAnswer?.words ?? ""
        return own.isEmpty ? ticked : ticked + [own]
    }

    /// One press on a choice answers it, so Next only shows when there is something else to send.
    private var showsSend: Bool { question.multiSelect || question.options.isEmpty || !(ownAnswer?.words.isEmpty ?? true) }

    private func refresh() {
        for (index, choice) in choices.enumerated() {
            choice.isPicked = picked.contains(index)
            choice.isMarked = marked == index
        }
        let count = words.count
        let verb = question.isLast ? "Send" : "Next"
        sendButton.title = question.multiSelect && count > 0 ? "\(verb) · \(count) picked" : verb
        sendButton.setAccessibilityLabel(sendButton.title)
        sendButton.isHidden = !showsSend
        sendButton.isEnabled = count > 0
        sendButton.alphaValue = count > 0 ? 1 : 0.45
        needsLayout = true
    }

    /// What the footer says, the longest that fits first.
    private var hints: [String] {
        if question.wasAnswered, question.hidesAnswer { return ["› keeps your earlier answer"] }
        let send = question.isLast ? "to send" : "to go on"
        if question.options.isEmpty || ownAnswer?.isFocused == true { return ["⏎ \(send)"] }
        let pick = question.multiSelect ? "Pick any" : "Pick one"
        guard hasKeyboard else { return [pick] }
        return question.multiSelect ? ["\(pick) · ↑ ↓ to move · ⏎ to tick · ⌘⏎ \(send)", "\(pick) · ⌘⏎ \(send)", pick]
            : ["\(pick) · ↑ ↓ to move · ⏎ to pick", "↑ ↓ ⏎ to pick", pick]
    }

    // MARK: Answering

    override var acceptsAnswer: Bool { !isSettled && super.acceptsAnswer }

    @objc private func choicePressed(_ sender: AgentQuestionChoiceButton) {
        guard let index = choices.firstIndex(where: { $0 === sender }) else { return }
        pick(index)
    }

    private func pick(_ index: Int) {
        guard question.options.indices.contains(index), acceptsAnswer else { return }
        guard question.multiSelect else {
            // Another choice than before: the row shows it while the next question comes.
            picked = [index]
            refresh()
            onAnswer?("choice.\(index)")
            return
        }
        if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
        refresh()
    }

    @objc private func skipPressed(_ sender: NSButton) {
        guard acceptsAnswer else { return }
        onAnswer?(AgentChatQuestion.skipID)
    }

    @objc private func sendPressed(_ sender: NSButton) { pressSend() }

    /// Next / Send, Return in the field, ⌘Return.
    func pressSend() {
        guard acceptsAnswer else { return }
        let words = words
        guard !words.isEmpty else { return NSSound.beep() }
        onWords?(words)
    }

    @objc private func arrowPressed(_ sender: NSButton) {
        guard acceptsAnswer else { return }
        if sender === backButton {
            guard question.canGoBack else { return }
            onMove?(.back)
        } else if question.wasAnswered {
            // Changed since: that is the answer now, not the one from before.
            let isChanged = picked != startingPicks || (ownAnswer?.words ?? "") != startingWords
            if isChanged { pressSend() } else { onMove?(.keep) }
        }
    }

    // MARK: Keys

    /// The card takes the keyboard only when the message box had it (`AgentPaneController`), or from a click on it.
    override var acceptsFirstResponder: Bool { !isSettled }

    /// Where the keyboard goes on this card: the field when an answer can only be typed.
    var keyboardTarget: NSView { question.options.isEmpty ? otherField ?? self : self }

    private var hasKeyboard: Bool { window?.firstResponder === self }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        // (The window's first responder changes after this.)
        DispatchQueue.main.async { [weak self] in self?.keyboardMoved() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        mark(nil)
        DispatchQueue.main.async { [weak self] in self?.keyboardMoved() }
        return super.resignFirstResponder()
    }

    private func keyboardMoved() {
        needsLayout = true
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if !isSettled { window?.makeFirstResponder(keyboardTarget) }
    }

    private func mark(_ index: Int?) {
        guard marked != index else { return }
        marked = index
        refresh()
        if let index { choices[index].scrollToVisible(choices[index].bounds) }
    }

    /// ↑ in the field: the keyboard goes back to the choices, on the last one.
    private func markFromField() {
        guard !choices.isEmpty else { return }
        window?.makeFirstResponder(self)
        mark(choices.count - 1)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        // Tab moves on and Esc stops the turn, as everywhere.
        if !modifiers.isEmpty || event.keyCode == Key.tab || event.keyCode == Key.escape { return super.keyDown(with: event) }
        // Typing that was under way when the card came up answers nothing: keys count once it has stopped for a moment.
        guard !isSettled, isGuardOver else { return rearmGuard() }
        switch event.keyCode {
        case Key.down:
            let next = marked.map { $0 + 1 } ?? 0
            if next < choices.count {
                mark(next)
            } else if let otherField {
                window?.makeFirstResponder(otherField)
            }
        case Key.up:
            guard !choices.isEmpty else { return }
            mark(max(0, (marked ?? choices.count) - 1))
        case Key.enter, Key.keypadEnter:
            // Held down from before: not a press on this question.
            if let marked, !event.isARepeat { pick(marked) }
        default:
            if let number = event.charactersIgnoringModifiers.flatMap({ Int($0) }), choices.indices.contains(number - 1) {
                mark(number - 1)
            } else {
                mark(nil)
            }
        }
    }

    private enum Key {
        static let tab: UInt16 = 48, escape: UInt16 = 53, enter: UInt16 = 36, keypadEnter: UInt16 = 76, down: UInt16 = 125, up: UInt16 = 126
    }

    /// ⌘Return, with the keyboard on the card or in its field.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.type == .keyDown, modifiers == .command, event.keyCode == Key.enter || event.keyCode == Key.keypadEnter,
              (window?.firstResponder as? NSView)?.isDescendant(of: self) == true else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat, showsSend { pressSend() }
        return true
    }

    // MARK: Layout

    /// Room in the card's frame round the sheet for its shadow; the pointer passes through it.
    static let margins = NSEdgeInsets(top: 8, left: 10, bottom: 14, right: 10)
    private static let logoSide: CGFloat = 17
    private static let pad: CGFloat = 14
    private static let headerHeight: CGFloat = 28
    private static let footerHeight: CGFloat = 34
    private static let peekStep: CGFloat = 7
    private static let peekInset: CGFloat = 14
    private static let radius: CGFloat = 18

    /// The sheets behind it: questions of the form still to come (at most two show).
    var sheetsBehind: Int { question.position.map { min(2, max(0, $0.count - $0.index - 1)) } ?? 0 }

    private var sheetRect: NSRect {
        let top = Self.margins.top + CGFloat(sheetsBehind) * Self.peekStep
        return NSRect(x: Self.margins.left, y: top, width: max(1, bounds.width - Self.margins.left - Self.margins.right),
                      height: max(1, bounds.height - top - Self.margins.bottom))
    }

    private static func inner(_ width: CGFloat) -> CGFloat { max(60, width - margins.left - margins.right - 2 * pad) }

    /// Everything but the question and its rows.
    private var fixedHeight: CGFloat {
        Self.margins.top + CGFloat(sheetsBehind) * Self.peekStep + 10 + Self.headerHeight + 4 + 6 + Self.footerHeight + 10 + Self.margins.bottom
    }

    /// The whole frame's height at `width`, both with the margins.
    override func height(forWidth width: CGFloat) -> CGFloat { fixedHeight + placeRows(width: Self.inner(width), place: false) }

    @discardableResult
    private func placeRows(width: CGFloat, place: Bool) -> CGFloat {
        let textHeight = AgentPaneRowView.textHeight(questionLabel, width: width - 2)
        // (A label draws its words 2 pt in from its sides.)
        if place { questionLabel.frame = NSRect(x: -1, y: 0, width: width, height: textHeight) }
        var y = textHeight + 8
        for choice in choices {
            let height = choice.height(forWidth: width)
            if place { choice.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height
        }
        if let ownAnswer {
            if place { ownAnswer.frame = NSRect(x: 0, y: y, width: width, height: ownAnswer.preferredHeight) }
            y += ownAnswer.preferredHeight
        }
        return y
    }

    override func layout() {
        super.layout()
        noteWhereItIs()
        let sheet = sheetRect
        let left = sheet.minX + Self.pad, width = Self.inner(bounds.width), right = left + width
        layOutHeader(y: sheet.minY + 10, left: left, right: right)

        let top = sheet.minY + 10 + Self.headerHeight + 4
        let footerY = sheet.maxY - 10 - Self.footerHeight
        scroll.frame = NSRect(x: left, y: top, width: width, height: max(1, footerY - 6 - top))
        document.frame = NSRect(x: 0, y: 0, width: width, height: placeRows(width: width, place: true))

        // Footer, from the right.
        var x = right
        if !sendButton.isHidden {
            let size = sendButton.intrinsicContentSize
            sendButton.frame = NSRect(x: x - size.width, y: footerY, width: size.width, height: size.height)
            x -= size.width + 4
        }
        let skip = skipButton.intrinsicContentSize
        skipButton.frame = NSRect(x: x - skip.width, y: footerY + 1, width: skip.width, height: skip.height)
        x -= skip.width + 8
        let room = x - left
        let hint = hints.first { ceil(($0 as NSString).size(withAttributes: [.font: hintLabel.font as Any]).width) + 6 <= room }
        if hintLabel.stringValue != hint ?? "" { hintLabel.stringValue = hint ?? "" }
        hintLabel.frame = NSRect(x: left - 2, y: footerY + 8, width: max(0, room), height: 16)
        needsDisplay = true
    }

    private func layOutHeader(y: CGFloat, left: CGFloat, right: CGFloat) {
        var x = left, end = right
        if question.position != nil {
            let side: CGFloat = 24, middle = y + (Self.headerHeight - side) / 2
            let width = ceil(positionLabel.attributedStringValue.size().width) + 6
            forwardButton.frame = NSRect(x: end - side + 4, y: middle, width: side, height: side)
            positionLabel.frame = NSRect(x: forwardButton.frame.minX - width, y: y + 6, width: width, height: 16)
            backButton.frame = NSRect(x: positionLabel.frame.minX - side, y: middle, width: side, height: side)
            end = backButton.frame.minX - 6
        }
        if logo.logo != nil {
            logo.frame = NSRect(x: x, y: y + (Self.headerHeight - Self.logoSide) / 2, width: Self.logoSide, height: Self.logoSide)
            x += Self.logoSide + 6
        }
        let asker = min(max(0, end - x), ceil(askerLabel.attributedStringValue.size().width) + 5)
        askerLabel.frame = NSRect(x: x, y: y + 6, width: asker, height: 17)
        let topicX = x + asker + 4
        topicLabel.isHidden = topicLabel.stringValue.isEmpty || end - topicX < 40
        topicLabel.frame = NSRect(x: topicX, y: y + 6, width: max(0, end - topicX), height: 17)
    }

    /// The margins belong to what is under them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, sheetRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentPane.permissionCard")
        let sheet = sheetRect
        // A soft shadow (the ink of light mode, in dark mode too: a shadow is never chalk).
        let ink = AereTheme.Swatch.ink.resolved(dark: false)
        let shape = CGPath(roundedRect: sheet, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
        for (drop, blur, alpha) in [(CGFloat(1), CGFloat(3), dark ? CGFloat(0.4) : 0.1), (5, 12, dark ? 0.6 : 0.2)] {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur, color: ink.withAlphaComponent(alpha).cgColor)
            ctx.addPath(shape)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.restoreGState()
        }
        // The questions still to come, the furthest first; the sheet covers all but their tops.
        for step in stride(from: sheetsBehind, to: 0, by: -1) {
            let behind = NSRect(x: sheet.minX + CGFloat(step) * Self.peekInset, y: sheet.minY - CGFloat(step) * Self.peekStep,
                                width: max(1, sheet.width - 2 * CGFloat(step) * Self.peekInset), height: min(60, sheet.height))
            ScribbleCardPainter.drawCard(ctx, rect: behind, seed: seed &+ step, dark: dark, radius: Self.radius - 2, offset: 0,
                                         lineWidth: 1.4, anchored: true)
        }
        ScribbleCardPainter.drawCard(ctx, rect: sheet, seed: seed, dark: dark, radius: Self.radius, offset: 0, anchored: true)
    }

    // MARK: Motion

    /// It rises into place; a form's next question comes forward from the sheets behind. (Reduce Motion: it is just there.)
    func arrive(fromBehind: Bool) {
        guard !AereTheme.reduceMotion, window != nil else { return }
        wantsLayer = true
        guard let layer else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = fromBehind ? -Self.peekStep : 10
        rise.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromBehind ? 0.5 : 0
        fade.toValue = 1
        let both = CAAnimationGroup()
        both.animations = [rise, fade]
        both.duration = AereMotion.Timing.peekIn
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(both, forKey: "question.arrive")
    }
}
