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
//  picked or typed. ← → are ‹ ›. Esc stops the turn, as on every card (the pane's controller); so does the Stop button,
//  which is here while the message box and its own are not.
//
//  Identifiers: `aere.agentPane.question.choice.<n>`, `.skip`, `.send`, `.other` (the field), `.back`, `.forward`, `.stop`.
//

import AereAgentKit
import AppKit
import SwiftUI

/// What was ticked or typed on a question and not sent when the person went back to the one before. In memory only.
struct AgentPaneQuestionDraft: Equatable {
    var picked: Set<Int>
    var words: String
}

final class AgentPaneQuestionCard: AgentPanePermissionCard {
    let question: AgentChatQuestion
    /// Several choices, or the person's own words.
    var onWords: (([String]) -> Void)?
    /// Back to the question before (`.back`, with what isn't sent yet here), or on without changing this answer (`.keep`).
    var onMove: ((AgentChatPermissionAnswer, AgentPaneQuestionDraft?) -> Void)?
    var onStop: (() -> Void)?
    /// Opens the artifact referenced by this question (Option A inline row).
    var onOpenArtifact: ((UUID) -> Void)?
    /// Jumps straight to the thread behind this question (quiet bottom footer).
    var onViewThread: (() -> Void)?
    /// Fired when the card expands/collapses (`More…` / `Less`) so the pane re-lays out smoothly.
    var onHeightChange: (() -> Void)?
    /// The agent's turn waits on it. A question Aere asked for an agent (`ask_person`) holds nothing up, so the message box
    /// stays under it.
    var holdsTurn = true
    /// It is where the message box was, so it has the Stop button.
    var standsForBox = false { didSet { if standsForBox != oldValue { needsLayout = true } } }
    /// The choices picked so far (several may be), or the one picked before the person came back to the question.
    private(set) var picked: Set<Int> = []
    /// The choice the keyboard's mark is on.
    private(set) var marked: Int?
    /// Answered: it only stands here until the form's next question comes (`AgentPaneController.showPermissionCard`).
    var isSettled = false
    /// Option A linked artifact (nil when the question names none). Updated in place if host inventory changes.
    private(set) var linkedArtifact: AgentQuestionArtifact?
    /// Origin thread title for the bottom footer bar (nil outside a thread / when omitted).
    let threadTitle: String?
    /// Clamp/expand state for verbose multi-line question text.
    private(set) var clampState = AgentQuestionText.ClampState()
    var isQuestionExpanded: Bool { clampState.isExpanded }
    private(set) var isQuestionTruncated = false

    private let logo: AgentBrandLogoView
    private let askerLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), selectable: false)
    private let topicLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    let positionLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12, weight: .medium), swatch: .inkSecondary, selectable: false)
    let questionLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 17, weight: .bold), selectable: false)
    private let rawQuestionText: String
    let moreButton = AgentQuestionMoreButton(frame: .zero)
    private(set) var artifactRow: AgentQuestionArtifactRow?
    private(set) var threadFooter: AgentQuestionThreadFooter?
    private let hintLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    private(set) var choices: [AgentQuestionChoiceButton] = []
    private let ownAnswer: AgentQuestionOwnAnswer?
    private let skipButton = AgentQuestionQuietButton(frame: .zero)
    private let sendButton = ScribbleNSButton(frame: .zero)
    private let backButton: ScribbleIconButton
    private let forwardButton: ScribbleIconButton
    private let stopButton = AgentPaneRoundButton(glyph: .stop, identifier: "aere.agentPane.question.stop", label: "Stop (esc)")
    /// The question and its rows: they scroll when the pane is too short for all of them.
    private let scroll = AgentPaneInnerScrollView()
    private let document = AgentQuestionRowsView(frame: .zero)

    /// The full compacted question text displayed by this card (untruncated for expansion).
    var questionText: String { questionLabel.stringValue }
    /// The person's own answer, when the question takes one.
    var otherField: NSTextField? { ownAnswer?.field }

    init(request: AgentChatPermissionRequest, question: AgentChatQuestion, agentName: String, logo: AgentBrandLogo?, draft: AgentPaneQuestionDraft? = nil,
         linkedArtifact: AgentQuestionArtifact? = nil, threadTitle: String? = nil) {
        self.question = question
        self.linkedArtifact = linkedArtifact
        let cleanThread = threadTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.threadTitle = cleanThread?.isEmpty == true ? nil : cleanThread
        // (Review R3-4 / SEC-B2) An MCP server's form says it is the server asking, not the agent: its name, no logo.
        self.logo = AgentBrandLogoView(logo: question.source == nil ? logo : nil, size: Self.logoSide)
        ownAnswer = question.allowsOther ? AgentQuestionOwnAnswer(identifier: "aere.agentPane.question.other", hasChoices: !question.options.isEmpty,
                                                                  isSecret: question.isSecret) : nil
        backButton = ScribbleIconButton(glyph: .back, identifier: "aere.agentPane.question.back", label: "Previous question")
        forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.agentPane.question.forward", label: "Next question")
        // Keep the full compacted question text for display/measurement so `More…` reveals everything,
        // including on standalone questions with no thread footer. Cap only the VoiceOver summary label.
        let fullText = AgentQuestionText.compact(AgentAttentionCaption.withoutMarks(question.text))
        rawQuestionText = fullText
        super.init(request: request, agentName: agentName)
        focusRingType = .none
        let source = question.source.map { AgentAttentionCaption.singleLine($0, limit: 60) }
        let summaryText = AgentQuestionText.singleLine(String(AgentMessageReply.stripMarkdown(fullText).prefix(1_200)))
        var title = "\(source.map { "\($0) (a tool \(agentName) uses)" } ?? agentName) asks: \(summaryText)"
        if let position = question.position { title += " (\(position.index + 1) of \(position.count))" }
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)

        askerLabel.stringValue = "\(source ?? agentName) asks"
        let topic = [source == nil ? nil : "a tool \(agentName) uses", question.header.map { AgentAttentionCaption.singleLine($0, limit: 80) }]
            .compactMap { $0 }.joined(separator: " · ")
        topicLabel.stringValue = topic == fullText ? "" : topic
        positionLabel.stringValue = question.position.map { "\($0.index + 1) of \($0.count)" } ?? ""
        for label in [askerLabel, topicLabel, positionLabel, hintLabel] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        positionLabel.alignment = .center
        questionLabel.allowsEditingTextAttributes = true
        questionLabel.attributedStringValue = AgentPaneMarkdownStyle.inline(fullText, font: AereTheme.nsTitleFont(size: 17, weight: .bold), color: .ink)
        questionLabel.lineBreakMode = .byWordWrapping
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        ScribbleLabels.identify(moreButton, "aere.agentPane.question.more", label: clampState.toggleAccessibilityLabel)
        moreButton.isHidden = true
        if let linkedArtifact {
            let row = AgentQuestionArtifactRow(artifact: linkedArtifact)
            row.onOpen = { [weak self] id in self?.onOpenArtifact?(id) }
            artifactRow = row
        }
        if let threadTitle = self.threadTitle {
            let footer = AgentQuestionThreadFooter(threadTitle: threadTitle)
            footer.onViewThread = { [weak self] in self?.onViewThread?() }
            threadFooter = footer
        }
        [self.logo, askerLabel, topicLabel, hintLabel].forEach(addSubview)
        if let threadFooter { addSubview(threadFooter) }
        setUpArrows()
        setUpRows()
        setUpFooter()
        showEarlierAnswer()
        if let draft {
            picked = draft.picked.filter(question.options.indices.contains)
            otherField?.stringValue = draft.words
        }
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
        document.addSubview(moreButton)
        if let artifactRow { document.addSubview(artifactRow) }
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
        stopButton.target = self
        stopButton.action = #selector(stopPressed(_:))
        addSubview(stopButton)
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
    /// Ticked or typed since the question came up.
    private var isChanged: Bool { picked != startingPicks || (ownAnswer?.words ?? "") != startingWords }
    /// › goes on when there is an answer to go on with: the one from before, or a new one.
    private var canGoForward: Bool { question.wasAnswered && (!isChanged || !words.isEmpty) }

    // MARK: What it says now

    /// What Next or Send would give: the ticked choices and the person's own words.
    private var words: [String] {
        let ticked = question.multiSelect ? picked.sorted().map { question.options[$0].label } : []
        let own = ownAnswer?.words ?? ""
        return own.isEmpty ? ticked : ticked + [own]
    }

    /// What is ticked or typed here and not sent, for an answer written in the message box: it goes with that one. (Not an answer from
    /// before in the field: the new one is instead of it.)
    var wordsBesideMessage: [String] {
        let own = ownAnswer?.words ?? ""
        return (question.multiSelect ? picked.sorted().map { question.options[$0].label } : []) + (own.isEmpty || own == startingWords ? [] : [own])
    }

    /// It has been up long enough to be read: a message sent the moment it came was written for something else. (Unlike `isGuardOver`, not
    /// again each time the card moves: it does with every line written in the box.)
    var isOldEnough: Bool { ProcessInfo.processInfo.systemUptime - cameUpAt >= Self.answerGuardDelay }
    private let cameUpAt = ProcessInfo.processInfo.systemUptime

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
        forwardButton.isEnabled = canGoForward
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

    @objc private func arrowPressed(_ sender: NSButton) { if sender === backButton { goBack() } else { goForward() } }

    private func goBack() {
        guard question.canGoBack, acceptsAnswer else { return }
        // (SEC-B2) A secret that wasn't sent is not kept anywhere.
        onMove?(.back, isChanged && !question.isSecret ? AgentPaneQuestionDraft(picked: picked, words: ownAnswer?.words ?? "") : nil)
    }

    private func goForward() {
        guard canGoForward, acceptsAnswer else { return }
        // Changed since: that is the answer now, not the one from before.
        if isChanged { pressSend() } else { onMove?(.keep, nil) }
    }

    /// (An answered card that waits for the next question can still be stopped.)
    @objc private func stopPressed(_ sender: NSButton) {
        if isGuardOver { onStop?() }
    }

    @objc private func morePressed() { toggleQuestionExpanded() }

    /// Expands or collapses clamped question text and asks the pane to lay out smoothly.
    func toggleQuestionExpanded() {
        guard isQuestionTruncated else { return }
        clampState.toggle()
        moreButton.apply(clampState)
        needsLayout = true
        superview?.needsLayout = true
        onHeightChange?()
    }

    /// Updates the Option A artifact chip in place without disturbing picks, draft text, or expansion state.
    func setLinkedArtifact(_ artifact: AgentQuestionArtifact?) {
        guard artifact != linkedArtifact else { return }
        linkedArtifact = artifact
        artifactRow?.removeFromSuperview()
        artifactRow = nil
        if let artifact {
            let row = AgentQuestionArtifactRow(artifact: artifact)
            row.scale = style.scale
            row.onOpen = { [weak self] id in self?.onOpenArtifact?(id) }
            document.addSubview(row)
            artifactRow = row
        }
        needsLayout = true
        superview?.needsLayout = true
        onHeightChange?()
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
        guard let index else { return }
        choices[index].scrollToVisible(choices[index].bounds)
        // (VoiceOver) The keyboard stays on the card, so the choice says itself.
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested, userInfo: [
            .announcement: "\(index + 1). \(choices[index].accessibilityLabel() ?? choices[index].title)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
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
        case Key.left: goBack()
        case Key.right: goForward()
        case Key.enter, Key.keypadEnter:
            // Held down from before: not a press on this question.
            if let marked, !event.isARepeat { pick(marked) }
        default:
            // A number in the middle of typed words ("use option 2") is no pick.
            let isTyping = event.timestamp - lastTypedAt < Self.answerGuardDelay
            if !isTyping, let number = event.charactersIgnoringModifiers.flatMap({ Int($0) }), choices.indices.contains(number - 1) {
                mark(number - 1)
            } else {
                lastTypedAt = event.timestamp
                mark(nil)
            }
        }
    }

    /// The last key that wasn't for the card.
    private var lastTypedAt: TimeInterval = 0

    private enum Key {
        static let tab: UInt16 = 48, escape: UInt16 = 53, enter: UInt16 = 36, keypadEnter: UInt16 = 76, down: UInt16 = 125, up: UInt16 = 126
        static let left: UInt16 = 123, right: UInt16 = 124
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

    private static let logoSide: CGFloat = 17
    private static let pad: CGFloat = 14
    private var headerHeight: CGFloat { max(28, style.room(28)) }
    private static let footerHeight: CGFloat = 34
    private static let peekInset: CGFloat = 14

    override func resize() {
        super.resize()
        askerLabel.font = AereTheme.nsBodyFont(size: style.sized(12.5), weight: .semibold)
        topicLabel.font = AereTheme.nsBodyFont(size: style.sized(12.5))
        positionLabel.font = AereTheme.nsBodyFont(size: style.sized(12), weight: .medium)
        questionLabel.attributedStringValue = AgentPaneMarkdownStyle.inline(rawQuestionText, font: AereTheme.nsTitleFont(size: style.sized(17), weight: .bold), color: .ink, style: style)
        moreButton.scale = style.scale
        artifactRow?.scale = style.scale
        threadFooter?.scale = style.scale
        hintLabel.font = AereTheme.nsBodyFont(size: style.sized(11.5))
        choices.forEach { $0.scale = style.scale }
        ownAnswer?.scale = style.scale
    }

    /// The sheets behind it: questions of the form still to come (at most two show).
    var sheetsBehind: Int { question.position.map { min(2, max(0, $0.count - $0.index - 1)) } ?? 0 }

    override var sheetRect: NSRect {
        let top = Self.margins.top + CGFloat(sheetsBehind) * Self.peekStep
        return NSRect(x: Self.margins.left, y: top, width: max(1, bounds.width - Self.margins.left - Self.margins.right),
                      height: max(1, bounds.height - top - Self.margins.bottom))
    }

    private static func inner(_ width: CGFloat) -> CGFloat { max(60, width - margins.left - margins.right - 2 * pad) }

    private var footerThreadHeight: CGFloat { threadFooter.map { $0.preferredHeight + 6 } ?? 0 }

    /// Everything but the question and its rows.
    private var fixedHeight: CGFloat {
        Self.margins.top + CGFloat(sheetsBehind) * Self.peekStep + 10 + headerHeight + 4 + 6 + Self.footerHeight + footerThreadHeight + 10 + Self.margins.bottom
    }

    /// The whole frame's height at `width`, both with the margins.
    override func height(forWidth width: CGFloat) -> CGFloat { fixedHeight + placeRows(width: Self.inner(width), place: false) }

    @discardableResult
    private func placeRows(width: CGFloat, place: Bool) -> CGFloat {
        let font = questionLabel.font ?? AereTheme.nsTitleFont(size: style.sized(17), weight: .bold)
        let measured = AgentQuestionTextMeasure.measure(questionLabel.stringValue, font: font, width: width - 2,
                                                        isExpanded: clampState.isExpanded)
        let textHeight = measured.height
        if place {
            isQuestionTruncated = measured.isTruncated
            questionLabel.maximumNumberOfLines = measured.lineLimit
            questionLabel.cell?.truncatesLastVisibleLine = measured.lineLimit > 0
            // (A label draws its words 2 pt in from its sides.)
            questionLabel.frame = NSRect(x: -1, y: 0, width: width, height: textHeight)
            moreButton.isHidden = !measured.isTruncated
            moreButton.apply(clampState)
        }
        var y = textHeight
        if measured.isTruncated {
            let moreSize = moreButton.intrinsicContentSize
            if place { moreButton.frame = NSRect(x: 0, y: y + 2, width: min(width, moreSize.width), height: moreSize.height) }
            y += moreSize.height + 6
        } else {
            y += 8
        }
        if let artifactRow {
            let chipHeight = artifactRow.preferredHeight
            if place { artifactRow.frame = NSRect(x: 0, y: y, width: width, height: chipHeight) }
            y += chipHeight + 8
        }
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

        let top = sheet.minY + 10 + headerHeight + 4
        let threadH = threadFooter?.preferredHeight ?? 0
        let footerBottom = sheet.maxY - 10 - (threadH > 0 ? threadH + 6 : 0)
        let footerY = footerBottom - Self.footerHeight
        scroll.frame = NSRect(x: left, y: top, width: width, height: max(1, footerY - 6 - top))
        document.frame = NSRect(x: 0, y: 0, width: width, height: placeRows(width: width, place: true))
        if let threadFooter {
            threadFooter.frame = NSRect(x: left, y: sheet.maxY - 10 - threadH, width: width, height: threadH)
        }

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
        stopButton.isHidden = !standsForBox
        let side = AgentPaneRoundButton.side
        stopButton.frame = NSRect(x: left - 2, y: footerY + 1, width: side, height: side)
        let hintX = standsForBox ? left + side + 6 : left
        let room = x - hintX
        let hint = hints.first { ceil(($0 as NSString).size(withAttributes: [.font: hintLabel.font as Any]).width) + 6 <= room }
        if hintLabel.stringValue != hint ?? "" { hintLabel.stringValue = hint ?? "" }
        hintLabel.frame = NSRect(x: hintX - 2, y: footerY + 16 - style.room(16) / 2, width: max(0, room), height: style.room(16))
        needsDisplay = true
    }

    private func layOutHeader(y: CGFloat, left: CGFloat, right: CGFloat) {
        var x = left, end = right
        let line = style.room(17), lineY = y + ((headerHeight - line) / 2).rounded()
        if question.position != nil {
            let side: CGFloat = 24, middle = y + (headerHeight - side) / 2
            let width = ceil(positionLabel.intrinsicContentSize.width) + 4
            forwardButton.frame = NSRect(x: end - side + 4, y: middle, width: side, height: side)
            positionLabel.frame = NSRect(x: forwardButton.frame.minX - width, y: lineY, width: width, height: style.room(16))
            backButton.frame = NSRect(x: positionLabel.frame.minX - side, y: middle, width: side, height: side)
            end = backButton.frame.minX - 6
        }
        if logo.logo != nil {
            logo.frame = NSRect(x: x, y: y + (headerHeight - Self.logoSide) / 2, width: Self.logoSide, height: Self.logoSide)
            x += Self.logoSide + 6
        }
        let asker = min(max(0, end - x), ceil(askerLabel.attributedStringValue.size().width) + 5)
        askerLabel.frame = NSRect(x: x, y: lineY, width: asker, height: line)
        let topicX = x + asker + 4
        topicLabel.isHidden = topicLabel.stringValue.isEmpty || end - topicX < 40
        topicLabel.frame = NSRect(x: topicX, y: lineY, width: max(0, end - topicX), height: line)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Its plain words are the card itself, so dragging on them never moves the window.
        let hit = super.hitTest(point)
        return [logo, askerLabel, topicLabel, positionLabel, hintLabel].contains { $0 === hit } ? self : hit
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sheet = sheetRect
        drawShadow(ctx, dark: dark)
        // The questions still to come, the furthest first; the sheet covers all but their tops.
        for step in stride(from: sheetsBehind, to: 0, by: -1) {
            let behind = NSRect(x: sheet.minX + CGFloat(step) * Self.peekInset, y: sheet.minY - CGFloat(step) * Self.peekStep,
                                width: max(1, sheet.width - 2 * CGFloat(step) * Self.peekInset), height: min(60, sheet.height))
            ScribbleCardPainter.drawCard(ctx, rect: behind, seed: Self.seed &+ step, dark: dark, radius: Self.radius - 2, offset: 0,
                                         lineWidth: 1.4, anchored: true)
        }
        ScribbleCardPainter.drawCard(ctx, rect: sheet, seed: Self.seed, dark: dark, radius: Self.radius, offset: 0, anchored: true)
    }
}

/// The question and its rows, in the card's scroll view. Dragging on them never moves the window.
private final class AgentQuestionRowsView: FlippedView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // The question's words.
        return hit is NSTextField && hit?.superview === self ? self : hit
    }
}
