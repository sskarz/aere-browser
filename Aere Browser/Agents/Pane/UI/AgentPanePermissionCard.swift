//
//  AgentPanePermissionCard.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The agent's own permission question (ACP `session/request_permission`, e.g. "run this
//  command?") as a card in the Agent pane (`aere.agentPane.permissionCard`), above the composer. Guarded like
//  `AgentGrantCardView`: no button answers Return or Esc, presses are ignored for `answerGuardDelay` after the card
//  appears or moves, and the card is never first responder. A numbered row per option of the agent's,
//  `aere.agentPane.permission.<kind>` (kind = the option's kind, e.g. allow_once, reject_once; a repeated kind gets
//  `.2`). Esc while it is up cancels the turn (the question is answered `.cancelled`), in the pane controller.
//
//  (Plan card) A call that asks to approve a plan (`AgentChatToolCall.plan`) shows all of it, drawn like an answer
//  (`AgentPaneApprovalPlanView`): it scrolls when the pane is too short, and the buttons always show.
//
//  The agent's own questions (choices, words) are `AgentPaneQuestionCard`, which shares this card's guard.
//
//  Grants to read / act on sites are NOT asked here: those are Aere's own `AgentGrantCardView` on the agent's tab.
//

import AereAgentKit
import AppKit
import Foundation

class AgentPanePermissionCard: ScribbleDrawnView {
    /// How long a card ignores its buttons after it appeared or moved (tests lower it, never below zero).
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5

    let request: AgentChatPermissionRequest
    var onAnswer: ((String) -> Void)?
    var onAlwaysInProject: (() -> Void)?
    private var alwaysButton: ScribbleNSButton?
    private let alwaysInProjectLabel: String?
    private(set) var ignoredEarlyPresses = 0
    private var shownAt = ProcessInfo.processInfo.systemUptime
    private var lastPlace: NSRect?
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private var detailScroll: NSScrollView?
    private var detailHost: FlippedDrawnView?
    private var buttonsScroll: NSScrollView?
    private var buttonsHost: NSView?
    private var detailIsProse = false
    /// Shows all requested permission grant lines (scrollable when tall) alongside `reason`.
    private var grantWords: NSAttributedString?
    /// Formatted multi-line detail (Aere MCP tools, MCP envelopes, nested JSON, bash pipelines) at base font size.
    private var prettyWords: NSAttributedString?
    /// Complete bounded escaped original payload shown when the user toggles the scrollable Original inspector.
    private var originalWords: NSAttributedString?
    /// Compact toggle between Formatted and Original views inside `detailScroll`.
    private(set) var rawToggleButton: ScribbleNSButton?
    private(set) var isShowingOriginal = false
    /// Dynamic height cap for `detailScroll` when a chat is too short for the default `tallest` budget.
    private var maxDetailScrollHeight: CGFloat?
    /// True when formatting, sanitization, or rendering clipped, failed, or found ambiguous duplicate keys.
    private var isDisplayIncomplete = false
    /// The plan it asks to approve, when it does.
    let planView: AgentPaneApprovalPlanView?
    /// The agent's options, in its order (a question's choices, then Skip: `AgentPaneQuestionCard` sets them).
    var buttons: [(option: AgentChatPermissionRequest.Option, button: ScribbleNSButton)] = []

    /// How the chat is drawn: the card's words are as big as the chat's.
    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            resize()
            needsLayout = true
            needsDisplay = true
            superview?.needsLayout = true
        }
    }
    /// A held card's words at their usual size, with their own fonts.
    private var heldWords: NSAttributedString?

    /// The words again at the chat's size.
    func resize() {
        titleLabel.font = AereTheme.nsBodyFont(size: style.sized(15), weight: .semibold)
        if let heldWords { detailLabel.attributedStringValue = style.sized(heldWords) }
        else if let grantWords { detailLabel.attributedStringValue = style.sized(grantWords) }
        else if isShowingOriginal, let originalWords { detailLabel.attributedStringValue = style.sized(originalWords) }
        else if let prettyWords { detailLabel.attributedStringValue = style.sized(prettyWords) }
        else { detailLabel.font = detailFont }
        for case let button as AgentQuestionChoiceButton in buttons.map(\.button) { button.scale = style.scale }
        if let planView {
            var plan = AgentPaneStyle.side
            plan.scale = style.scale
            planView.markdown.style = plan
            planView.needsLayout = true
        }
    }

    private var detailFont: NSFont {
        detailIsProse ? AereTheme.nsBodyFont(size: style.sized(13.5)) : .monospacedSystemFont(ofSize: style.sized(12), weight: .regular)
    }

    /// Room in the card's frame round the sheet for its shadow; the pointer passes through it.
    static let margins = NSEdgeInsets(top: 8, left: 10, bottom: 14, right: 10)
    static let radius: CGFloat = 18
    private static let pad: CGFloat = 16
    /// The card itself.
    var sheetRect: NSRect {
        let margins = Self.margins
        return NSRect(x: margins.left, y: margins.top, width: max(1, bounds.width - margins.left - margins.right),
                      height: max(1, bounds.height - margins.top - margins.bottom))
    }

    /// `cwd`: the chat's working folder, which a file's relative path ("../notes.md") is read against.
    init(request: AgentChatPermissionRequest, agentName: String, cwd: String? = nil, alwaysInProject: String? = nil) {
        self.request = request
        alwaysInProjectLabel = alwaysInProject
        // Enforce independent byte limits on title, detail, input, and plan BEFORE any legacy parsing or plan view creation.
        let limits = PermissionDetailFormatter.Limits.default
        let titleTooLarge = request.toolCall.title.utf8.count > limits.maxInputBytes
        let detailTooLarge = (request.toolCall.detail ?? "").utf8.count > limits.maxInputBytes
        let inputTooLarge = (request.toolCall.input ?? "").utf8.count > limits.maxInputBytes
        let planTooLarge = (request.toolCall.plan ?? "").utf8.count > limits.maxInputBytes
        let anySourceTooLarge = titleTooLarge || detailTooLarge || inputTooLarge || planTooLarge
        planView = (request.question == nil && !request.isHeld && request.machine == nil && !anySourceTooLarge)
            ? request.toolCall.plan.map { AgentPaneApprovalPlanView(plan: $0, rest: AgentPanePlanText.rest(request.toolCall)) }
            : nil
        super.init(frame: .zero)
        // (Question card) `AgentPaneQuestionCard` draws a question.
        guard request.question == nil else { return }
        if request.isHeld {
            showHeld(agentName: agentName, cwd: cwd, anySourceTooLarge: anySourceTooLarge, limits: limits)
            return
        }
        if let machine = request.machine {
            showMachine(machine)
            return
        }

        if !anySourceTooLarge, let grantLines = AgentPanePermissionText.permissionGrantLines(request.toolCall) {
            showPermissionGrant(agentName: agentName, lines: grantLines)
            return
        }
        if request.toolCall.isInputCut && request.toolCall.goesFurther && request.toolCall.kind == "other" {
            showPermissionGrant(agentName: agentName, lines: "")
            return
        }
        let boundedTitle = PermissionDetailFormatter.sanitizeBounded(
            request.toolCall.title,
            preserveNewlines: false,
            maxOutputScalars: 4_000,
            maxInputBytes: limits.maxInputBytes
        )
        let sourceDetail = planView != nil ? "" : (request.toolCall.input ?? request.toolCall.detail ?? request.toolCall.plan ?? "")
        let boundedDetail = PermissionDetailFormatter.sanitizeBounded(
            sourceDetail,
            preserveNewlines: true,
            maxOutputScalars: limits.maxOutputChars,
            maxInputBytes: limits.maxInputBytes
        )
        // (2026-12-14) Aere's own tools (ask_person, start_thread…) and JSON arguments read as words, not raw JSON.
        let shown: AgentPanePermissionText.Shown
        if anySourceTooLarge {
            shown = .init(title: "\(agentName) asks: \(boundedTitle.text.isEmpty ? "may it go on?" : boundedTitle.text)", detail: boundedDetail.text, isProse: false)
        } else {
            shown = AgentPanePermissionText.present(request.toolCall, agentName: agentName, cwd: cwd)
        }
        let title = shown.title
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        // (Play-test) Three lines hid the end of an ordinary command, the part that may matter most.
        titleLabel.maximumNumberOfLines = Self.mostLines
        titleLabel.toolTip = boundedTitle.text.isEmpty || title.contains(boundedTitle.text) ? title : boundedTitle.text
        detailLabel.stringValue = shown.detail
        detailIsProse = shown.isProse
        detailLabel.font = detailFont
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.maximumNumberOfLines = shown.isProse ? 5 : Self.mostLines
        // (Play-test) What doesn't fit ends in "…", so it shows that there is more (the scrollable Original inspector has all of it).
        [titleLabel, detailLabel].forEach { $0.cell?.truncatesLastVisibleLine = true }
        detailLabel.isHidden = detailLabel.stringValue.isEmpty
        if planView == nil, let rich = AgentPanePermissionText.richDetail(for: request.toolCall, cwd: cwd, limits: limits, compactDetail: shown.detail) {
            isDisplayIncomplete = anySourceTooLarge || rich.isIncomplete || boundedTitle.wasTruncated || boundedDetail.wasTruncated
            detailIsProse = false
            let renderedText = NSMutableAttributedString(attributedString: rich.attributed)
            if isDisplayIncomplete && !renderedText.string.contains("can’t be allowed here") {
                renderedText.append(NSAttributedString(string: "\nThere is more to it (or it is ambiguous), so it can’t be allowed here.", attributes: [
                    .font: AereTheme.nsBodyFont(size: 12, weight: .semibold),
                    .foregroundColor: AereTheme.Swatch.warningText.nsColor,
                ]))
            }
            detailLabel.attributedStringValue = renderedText
            detailLabel.maximumNumberOfLines = 0
            detailLabel.lineBreakMode = .byCharWrapping
            detailLabel.isHidden = false
            prettyWords = renderedText
            let rawText = boundedDetail.text.isEmpty ? rich.tooltip : boundedDetail.text
            let rawAttr = NSMutableAttributedString(string: rawText, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: AereTheme.Swatch.ink.nsColor,
            ])
            if boundedDetail.wasTruncated {
                rawAttr.append(NSAttributedString(string: "\nThere is more to it than Aere can show, so it can’t be allowed here.", attributes: [
                    .font: AereTheme.nsBodyFont(size: 12, weight: .semibold),
                    .foregroundColor: AereTheme.Swatch.warningText.nsColor,
                ]))
            }
            originalWords = rawAttr
            detailLabel.toolTip = rawText
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            let host = FlippedDrawnView(frame: .zero)
            host.addSubview(detailLabel)
            scroll.documentView = host
            detailScroll = scroll
            detailHost = host
            if !rawText.isEmpty && rawText != renderedText.string {
                let toggle = ScribbleNSButton(frame: .zero)
                toggle.title = "Original"
                toggle.target = self
                toggle.action = #selector(toggleOriginalPressed)
                ScribbleLabels.identify(toggle, "aere.agentPane.permission.toggleRaw", label: "Show original payload")
                rawToggleButton = toggle
                addSubview(toggle)
            }
            [titleLabel, scroll].forEach(addSubview)
            addButtons()
            return
        }
        isDisplayIncomplete = anySourceTooLarge || boundedDetail.wasTruncated || boundedTitle.wasTruncated
        if isDisplayIncomplete && !detailLabel.stringValue.contains("can’t be allowed here") {
            let notice = "There is more to it than Aere can show, so it can’t be allowed here."
            detailLabel.stringValue = detailLabel.stringValue.isEmpty ? notice : detailLabel.stringValue + "\n" + notice
            detailLabel.isHidden = false
        }
        detailLabel.toolTip = boundedDetail.text.isEmpty ? shown.detail : boundedDetail.text
        [titleLabel, detailLabel].forEach(addSubview)
        if let planView { addSubview(planView) }
        addButtons()
    }

    /// (2026-12-27) What the agent's own reviewer refused (`AgentChatHeld`): what it was, all of it, and the reviewer's reason.
    private func showHeld(agentName: String, cwd: String?, anySourceTooLarge: Bool, limits: PermissionDetailFormatter.Limits) {
        let call = request.toolCall, title = "\(agentName) held this back"
        let boundedTitle = PermissionDetailFormatter.sanitizeBounded(
            call.title,
            preserveNewlines: false,
            maxOutputScalars: 4_000,
            maxInputBytes: limits.maxInputBytes
        )
        if anySourceTooLarge {
            let boundedSource = PermissionDetailFormatter.sanitizeBounded(
                call.input ?? call.detail ?? call.plan ?? "",
                preserveNewlines: true,
                maxOutputScalars: limits.maxOutputChars,
                maxInputBytes: limits.maxInputBytes
            )
            isDisplayIncomplete = true
            ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
            setAccessibilityValue(boundedTitle.text)
            titleLabel.stringValue = title
            titleLabel.font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
            titleLabel.textColor = AereTheme.Swatch.ink.nsColor
            let words = NSMutableAttributedString(string: boundedSource.text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: AereTheme.Swatch.ink.nsColor,
            ])
            words.append(NSAttributedString(string: (words.length > 0 ? "\n" : "") + "There is more to it than Aere can show, so it can’t be allowed here.", attributes: [
                .font: AereTheme.nsBodyFont(size: 13), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ]))
            detailLabel.attributedStringValue = words
            detailLabel.maximumNumberOfLines = Self.mostLines
            detailLabel.cell?.truncatesLastVisibleLine = true
            heldWords = words
            detailLabel.toolTip = boundedSource.text
            [titleLabel, detailLabel].forEach(addSubview)
            addButtons()
            return
        }
        // (Without a reason `detail` is what it would send.)
        let what = AgentPanePermissionText.held(call, cwd: cwd), why = AgentPanePermissionText.strictJSONObject(call.detail ?? "") == nil ? call.detail : nil
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(what)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        // The tooltip has all of it, or says that nobody has.
        let whole = AgentAttentionCaption.singleLine(what), isCut = call.isInputCut || call.areChangesCut
        let words = NSMutableAttributedString(string: AgentAttentionCaption.singleLine(what, limit: 600), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        if let why, !why.isEmpty {
            let apart = NSMutableParagraphStyle()
            apart.paragraphSpacingBefore = 6
            words.append(NSAttributedString(string: "\n" + AgentAttentionCaption.singleLine(why, limit: 400), attributes: [
                .font: AereTheme.nsBodyFont(size: 13), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor, .paragraphStyle: apart,
            ]))
        }
        detailLabel.attributedStringValue = words
        detailLabel.maximumNumberOfLines = Self.mostLines
        detailLabel.cell?.truncatesLastVisibleLine = true
        if isCut {
            words.append(NSAttributedString(string: "\nThere is more to it than Aere can show, so it can’t be allowed here.", attributes: [
                .font: AereTheme.nsBodyFont(size: 13), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ]))
            detailLabel.attributedStringValue = words
        }
        heldWords = words
        detailLabel.toolTip = [whole, why.map { AgentAttentionCaption.singleLine($0) }].compactMap { $0 }.joined(separator: "\n\n")
        [titleLabel, detailLabel].forEach(addSubview)
        addButtons()
    }

    /// (Agents on other machines, 2026-12-29) Aere's own question: a yes is to a whole shell there, which the card says; the command is only
    /// the first of them.
    private func showMachine(_ name: String) {
        let title = "Let this chat work on \(name)?", line = "Commands there run as you, without asking."
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(name)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = Self.mostLines
        let words = NSMutableAttributedString(string: line, attributes: [
            .font: AereTheme.nsBodyFont(size: 13.5), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        if let command = request.toolCall.detail, !command.isEmpty {
            let apart = NSMutableParagraphStyle()
            apart.paragraphSpacingBefore = 6
            words.append(NSAttributedString(string: "\n" + AgentAttentionCaption.singleLine(RemoteAskText.visible(command), limit: 600), attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: AereTheme.Swatch.ink.nsColor, .paragraphStyle: apart,
            ]))
        }
        detailLabel.attributedStringValue = words
        detailLabel.maximumNumberOfLines = Self.mostLines
        detailLabel.cell?.truncatesLastVisibleLine = true
        detailLabel.toolTip = request.toolCall.detail.map { AgentAttentionCaption.singleLine(RemoteAskText.visible($0)) }
        [titleLabel, detailLabel].forEach(addSubview)
        addButtons()
    }

    /// Shows the full requested `fileSystem`/`network` grant lines alongside any untrusted `reason`.
    /// Nothing is truncated; long grants scroll inside `detailScroll`, and cut requests only offer reject options.
    private func showPermissionGrant(agentName: String, lines: String) {
        let call = request.toolCall
        let title = "\(agentName) asks: \(call.title)"
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title + "\n" + lines)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsBodyFont(size: 15, weight: .semibold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = Self.mostLines
        let words = NSMutableAttributedString(string: lines, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        if call.detailIsReason, let rawReason = call.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !rawReason.isEmpty {
            let reason = AgentPaneChat.displayText(rawReason)
            if !reason.isEmpty {
                let apart = NSMutableParagraphStyle()
                if words.length > 0 { apart.paragraphSpacingBefore = 6 }
                words.append(NSAttributedString(string: (words.length > 0 ? "\n" : "") + reason, attributes: [
                    .font: AereTheme.nsBodyFont(size: 13),
                    .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
                    .paragraphStyle: apart,
                ]))
            }
        }
        if call.isInputCut || call.areChangesCut {
            let apart = NSMutableParagraphStyle()
            if words.length > 0 { apart.paragraphSpacingBefore = 6 }
            words.append(NSAttributedString(string: (words.length > 0 ? "\n" : "") + "There is more to it than Aere can show, so it can’t be allowed here.", attributes: [
                .font: AereTheme.nsBodyFont(size: 13),
                .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
                .paragraphStyle: apart,
            ]))
        }
        detailLabel.attributedStringValue = words
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byCharWrapping
        detailLabel.isHidden = false
        grantWords = words
        detailLabel.toolTip = words.string
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let host = FlippedDrawnView(frame: .zero)
        host.addSubview(detailLabel)
        scroll.documentView = host
        detailScroll = scroll
        detailHost = host
        [titleLabel, scroll].forEach(addSubview)
        addButtons()
    }

    var detailMaximumNumberOfLines: Int { detailLabel.maximumNumberOfLines }
    var detailDisplayedText: String { detailLabel.attributedStringValue.string }

    private func addButtons() {
        let onlyReject = request.toolCall.isInputCut || request.toolCall.areChangesCut || isDisplayIncomplete
        let visibleOptions = onlyReject
            ? request.options.filter { $0.kind.hasPrefix("reject") }
            : request.options
        let showsAlways = alwaysInProjectLabel != nil && visibleOptions.contains(where: { $0.kind == "allow_once" })
        let useScroll = visibleOptions.count + (showsAlways ? 1 : 0) > 6
        let container: NSView
        if useScroll {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            let host = FlippedDrawnView(frame: .zero)
            scroll.documentView = host
            addSubview(scroll)
            buttonsScroll = scroll
            buttonsHost = host
            container = host
        } else {
            container = self
        }
        var used: [String: Int] = [:]
        var addedAlways = false
        func addAlwaysButton() {
            guard !addedAlways, let alwaysInProjectLabel, visibleOptions.contains(where: { $0.kind == "allow_once" }) else { return }
            addedAlways = true
            let id = "aere.agentPane.permission.alwaysInProject"
            let button = AgentQuestionChoiceButton(.init(label: ""), key: .number(buttons.count + 1), identifier: id)
            button.minHeight = Self.rowHeight
            button.title = alwaysInProjectLabel
            ScribbleLabels.identify(button, id, label: alwaysInProjectLabel)
            button.target = self
            button.action = #selector(pressed(_:))
            container.addSubview(button)
            alwaysButton = button
            buttons.append((.init(id: "aere.alwaysInProject", name: alwaysInProjectLabel, kind: "always_in_project"), button))
        }
        for option in visibleOptions {
            if option.kind.hasPrefix("reject") { addAlwaysButton() }
            let base = Self.slug(option.kind.isEmpty ? option.id : option.kind)
            used[base, default: 0] += 1
            let id = "aere.agentPane.permission.\(base)\(used[base]! > 1 ? ".\(used[base]!)" : "")"
            // (docs/design/cards-and-buttons.md) A row per answer, as on a question's card. The words are the agent's own, marks and
            // all: what is allowed is never shown shortened by one.
            let button = AgentQuestionChoiceButton(.init(label: ""), key: .number(buttons.count + 1), identifier: id)
            button.minHeight = Self.rowHeight
            button.title = AgentAttentionCaption.singleLine(option.name, limit: 90)
            // (Play-test) All of a longer one ("Yes, allow all edits in kettle-notes").
            let fullName = AgentAttentionCaption.singleLine(option.name, limit: 4000)
            if fullName != button.title { button.toolTip = fullName }
            ScribbleLabels.identify(button, id, label: button.title)
            button.target = self
            button.action = #selector(pressed(_:))
            container.addSubview(button)
            buttons.append((option, button))
            if option.kind == "allow_once" { addAlwaysButton() }
        }
        addAlwaysButton()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func slug(_ text: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_-")
        let lowered = text.lowercased().map { allowed.contains($0) ? $0 : "_" }
        return String(String(lowered).prefix(32))
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    /// Starts the guard again (the card appeared or moved under the pointer).
    func rearmGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    /// Starts the guard again when the card is somewhere else in its window than at the last layout.
    func noteWhereItIs() {
        guard window != nil else { return }
        // All of it: when the card fills the chat, only its bottom moves, with the buttons.
        let place = convert(bounds, to: nil)
        if let last = lastPlace, last != place { rearmGuard() }
        lastPlace = place
    }

    /// Whether the guard's time is over.
    var isGuardOver: Bool { ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay }

    var acceptsAnswer: Bool {
        guard isGuardOver else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        if let alwaysButton, sender === alwaysButton {
            guard acceptsAnswer else { return }
            onAlwaysInProject?()
            return
        }
        guard let match = buttons.first(where: { $0.button === sender }), acceptsAnswer else { return }
        var option = match.option
        // (Screen and terminal) A device that uses this screen lets this chat work on another Mac, never all of them from now on: that is a setting of the
        // person's (`RemoteSettingsView.picked`).
        if request.machine != nil, option.kind == "allow_always", !ScreenHands.isPersonHere, let once = request.options.first(where: { $0.kind == "allow_once" }) { option = once }
        onAnswer?(option.id)
    }

    /// The margins belong to what is under them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, sheetRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    private static func inner(_ width: CGFloat) -> CGFloat { max(40, width - margins.left - margins.right - 2 * pad) }

    /// The whole frame's height at `width`, both with the margins.
    func height(forWidth width: CGFloat) -> CGFloat {
        heightWithoutPlan(forWidth: width) + (planView.map { $0.height(forWidth: Self.inner(width)) + Self.planGap } ?? 0)
    }

    /// The most room its words are measured in.
    private static let tallest: CGFloat = 200
    /// Above a plan.
    private static let planGap: CGFloat = 10
    /// The least of a plan that shows, however short the pane is.
    private static let leastPlan: CGFloat = 60

    @objc func toggleOriginalPressed() {
        guard let originalWords, let prettyWords else { return }
        isShowingOriginal.toggle()
        detailLabel.attributedStringValue = style.sized(isShowingOriginal ? originalWords : prettyWords)
        rawToggleButton?.title = isShowingOriginal ? "Formatted" : "Original"
        ScribbleLabels.identify(rawToggleButton!, "aere.agentPane.permission.toggleRaw", label: isShowingOriginal ? "Show formatted detail" : "Show original payload")
        detailScroll?.contentView.scroll(to: .zero)
        needsLayout = true
        superview?.needsLayout = true
    }

    private func heightWithoutPlan(forWidth width: CGFloat) -> CGFloat {
        let inner = Self.inner(width)
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: Self.tallest * max(1, style.scale))).height
        let detailHeight: CGFloat
        if detailLabel.isHidden {
            detailHeight = 0
        } else if detailScroll != nil {
            let full = detailLabel.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height
            let cap = maxDetailScrollHeight ?? (Self.tallest * max(1, style.scale))
            detailHeight = min(full, cap) + 6
        } else {
            detailHeight = detailLabel.sizeThatFits(NSSize(width: inner, height: Self.tallest * max(1, style.scale))).height + 6
        }
        let toggleHeight: CGFloat = rawToggleButton == nil ? 0 : 24
        let buttonsHeight = placedButtons(inner: inner).height
        let shownButtons = buttonsScroll != nil ? min(buttonsHeight, Self.maxButtonsHeight) : buttonsHeight
        return Self.margins.top + 14 + titleHeight + detailHeight + toggleHeight + 14 + shownButtons + 14 + Self.margins.bottom
    }

    private static let maxButtonsHeight: CGFloat = 240

    /// The most lines of a command, and the fewest in a chat too low for them.
    private static let mostLines = 8, leastLines = 3
    /// The least height of an answer's face.
    private static let rowHeight: CGFloat = 36
    /// The chat is too low for a row per answer: they stand beside each other.
    private var isLow = false

    /// Its frame at the bottom of `room`: the sheet as wide as `room`, the margins outside it.
    func frame(over room: NSRect) -> NSRect {
        let margins = Self.margins, width = room.width + margins.left + margins.right
        if request.question == nil, planView == nil { fitLines(width: width, height: room.height + margins.bottom) }
        var tall = height(forWidth: width)
        // Never past the top of the chat: a question's rows, or a plan, scroll then.
        if request.question != nil { tall = min(tall, max(120, room.height) + margins.bottom) }
        if planView != nil {
            // A plan gets more of a low chat when its answers stand beside each other.
            isLow = false
            if heightWithoutPlan(forWidth: width) + Self.planGap + 2 * Self.leastPlan > room.height + margins.bottom { isLow = true }
            tall = min(tall, max(heightWithoutPlan(forWidth: width) + Self.planGap + Self.leastPlan, room.height + margins.bottom))
        }
        return NSRect(x: room.minX - margins.left, y: room.maxY + margins.bottom - tall, width: width, height: tall)
    }

    /// (PR agent commands) Where the answers go, from (0, 0): one under the other, as wide as the card, or beside each other in
    /// a low chat. One wider than the card wraps its words onto more lines (`fittingSize`) rather than being cut off.
    private func placedButtons(inner: CGFloat) -> (frames: [NSRect], height: CGFloat) {
        var frames: [NSRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for button in buttons.map(\.button) {
            if !isLow, let row = button as? AgentQuestionChoiceButton {
                let height = row.height(forWidth: inner)
                frames.append(NSRect(x: 0, y: y, width: inner, height: height))
                y += height
                continue
            }
            let size = button.fittingSize(maxWidth: inner)
            if x > 0, x + size.width > inner { x = 0; y += rowHeight; rowHeight = 0 }
            frames.append(NSRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        // (Above and below its face a row has room: the gap between two, and more than the card's bottom needs.)
        return (frames, frames.isEmpty ? 28 : y + rowHeight - AgentQuestionFace.below + 2)
    }

    /// As many lines as the chat has room for: the beginning of a command never goes past its top. The tooltips have the rest.
    private func fitLines(width: CGFloat, height: CGFloat) {
        maxDetailScrollHeight = nil
        let labels = detailScroll != nil
            ? [(titleLabel, Self.mostLines)]
            : [(titleLabel, Self.mostLines), (detailLabel, detailIsProse ? 5 : Self.mostLines)]
        for low in [false, true] {
            isLow = low
            for lines in stride(from: Self.mostLines, through: Self.leastLines, by: -1) {
                for (label, most) in labels where label.maximumNumberOfLines != min(lines, most) { label.maximumNumberOfLines = min(lines, most) }
                if self.height(forWidth: width) <= height { return }
            }
        }
        if detailScroll != nil {
            let over = self.height(forWidth: width) - height
            if over > 0 {
                let full = detailLabel.sizeThatFits(NSSize(width: Self.inner(width), height: .greatestFiniteMagnitude)).height
                let cap = min(full, Self.tallest * max(1, style.scale))
                maxDetailScrollHeight = max(Self.leastDetailScroll, cap - over)
            }
        }
    }

    private static let leastDetailScroll: CGFloat = 28

    override func layout() {
        super.layout()
        guard request.question == nil else { return }
        noteWhereItIs()
        let inner = Self.inner(bounds.width), left = sheetRect.minX + Self.pad
        var y = sheetRect.minY + 14
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: Self.tallest * max(1, style.scale))).height
        titleLabel.frame = NSRect(x: left, y: y, width: inner, height: titleHeight)
        y += titleHeight
        if !detailLabel.isHidden {
            y += 6
            if let detailScroll, let detailHost {
                let full = detailLabel.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height
                let cap = maxDetailScrollHeight ?? (Self.tallest * max(1, style.scale))
                let h = min(full, cap)
                let docHeight = max(h, full)
                let wasEmpty = detailScroll.bounds.isEmpty
                detailScroll.frame = NSRect(x: left, y: y, width: inner, height: h)
                detailHost.frame = NSRect(x: 0, y: 0, width: inner, height: docHeight)
                detailLabel.frame = NSRect(x: 0, y: 0, width: inner, height: docHeight)
                detailScroll.hasVerticalScroller = full > h + 0.5
                if wasEmpty { detailScroll.contentView.scroll(to: .zero) }
                y += h
                if let rawToggleButton {
                    y += 4
                    let size = rawToggleButton.fittingSize(maxWidth: inner)
                    rawToggleButton.frame = NSRect(x: left, y: y, width: size.width, height: 20)
                    y += 20
                }
            } else {
                let h = detailLabel.sizeThatFits(NSSize(width: inner, height: Self.tallest * max(1, style.scale))).height
                detailLabel.frame = NSRect(x: left, y: y, width: inner, height: h)
                y += h
            }
        }
        let placed = placedButtons(inner: inner)
        if let planView {
            // What the rest leaves: the buttons stand at the card's bottom.
            y += Self.planGap
            planView.frame = NSRect(x: left, y: y, width: inner, height: max(1, sheetRect.maxY - 14 - placed.height - 14 - y))
            y = planView.frame.maxY
        }
        y += 14
        if let buttonsScroll, let buttonsHost {
            let shown = min(placed.height, max(Self.rowHeight, sheetRect.maxY - 14 - y))
            buttonsScroll.frame = NSRect(x: left, y: y, width: inner, height: shown)
            buttonsHost.frame = NSRect(x: 0, y: 0, width: inner, height: max(shown, placed.height))
            buttonsScroll.hasVerticalScroller = placed.height > shown + 0.5
            for (button, frame) in zip(buttons, placed.frames) {
                button.button.frame = frame
            }
        } else {
            for (button, frame) in zip(buttons, placed.frames) {
                button.button.frame = frame.offsetBy(dx: left, dy: y)
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        drawShadow(ctx, dark: dark)
        ScribbleCardPainter.drawCard(ctx, rect: sheetRect, seed: Self.seed, dark: dark, radius: Self.radius, offset: 0, anchored: true,
                                     line: request.isHeld ? .accent : .ink)
    }

    static let seed = AereTheme.seed(for: "aere.agentPane.permissionCard")

    /// A soft shadow, picked for this card against the theme's rule. Light mode's ink in dark mode too: a shadow is never
    /// chalk.
    func drawShadow(_ ctx: CGContext, dark: Bool) {
        let ink = AereTheme.Swatch.ink.resolved(dark: false)
        let shape = CGPath(roundedRect: sheetRect, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
        for (drop, blur, alpha) in [(CGFloat(1), CGFloat(3), dark ? CGFloat(0.4) : 0.1), (5, 12, dark ? 0.6 : 0.2)] {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur, color: ink.withAlphaComponent(alpha).cgColor)
            ctx.addPath(shape)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    // MARK: Motion

    /// How much of a sheet behind a question shows.
    static let peekStep: CGFloat = 7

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

/// (2026-12-14, chat UI while agents work) What a permission card says for a tool call. Agents that ask before every
/// MCP tool (Antigravity) sent Aere's own tools as their raw name and JSON ("mcp_aere_ask_person {"question":…}"):
/// those now read as a sentence ("Antigravity wants to ask you something") with the question under it, and any other
/// call whose input is a JSON object shows it as "key: value" lines. Nothing is hidden: the whole input stays in the
/// detail's tooltip (security audit 2026-12-12).
enum AgentPanePermissionText {
    struct Shown: Equatable {
        var title: String
        var detail: String
        /// The detail is words (body font), not a command (mono).
        var isProse: Bool
    }

    /// Aere's own project and artifact tools and the arguments each takes, read from the tools' own definitions
    /// (`ProjectMCPTools.definition`, `ArtifactMCPTools.definition`). (Beta 34 fix) This was a hand-kept copy that fell
    /// behind: `report` gained `done`, so a thread's real report ({"text": …, "done": true}) no longer counted as Aere's
    /// and Antigravity's card showed its raw JSON.
    static let aereToolArguments: [String: Set<String>] = {
        func keys(_ definition: [String: Any]) -> Set<String> {
            let schema = definition["inputSchema"] as? [String: Any]
            return Set((schema?["properties"] as? [String: Any] ?? [:]).keys)
        }
        var all: [String: Set<String>] = [:]
        for name in ProjectMCPTools.coordinatorTools + ProjectMCPTools.threadTools + [ProjectMCPTools.askTool, ProjectMemoryTool.name]
            + ProjectMemoryTidy.chatTools {
            all[name] = keys(ProjectMCPTools.definition(name, forCoordinator: true))
        }
        for name in ArtifactMCPTools.artifactTools + [ArtifactMCPTools.statusTool] {
            all[name] = keys(ArtifactMCPTools.definition(name))
        }
        all[EarlierChatTool.name] = keys(EarlierChatTool.definition())
        // (2026-12-17) The two listed browser tools.
        for definition in AgentMCPTools.definitions() {
            if let name = definition["name"] as? String { all[name] = keys(definition).union([AgentMCPTools.onKey]) }
        }
        return all
    }()

    /// Kinds a call to an Aere tool can have (an agent marks an MCP call "other", "mcp" or nothing). (Review) A shell
    /// command, edit, delete, move or fetch is never shown as an Aere tool, whatever its title says.
    private static let aereKinds: Set<String> = ["", "other", "mcp", "think"]

    /// The Aere tool `call` is: its whole title is the tool's name, maybe with Aere's prefix ("mcp_aere_ask_person",
    /// "mcp__aere__ask_person", "aere.ask_person", "aere/ask_person", Claude Code's "aere: ask_person") and its arguments in brackets or braces after it,
    /// its kind is an MCP call's, and its arguments are only ones that tool takes. Anything else: nil (the card shows
    /// the title and input as they are).
    static func aereTool(_ call: AgentChatToolCall) -> String? {
        aereToolCall(call)?.tool
    }

    /// The Aere tool `call` is and its strictly parsed arguments (from Antigravity's envelope, `detail`, or `title`).
    static func aereToolCall(_ call: AgentChatToolCall) -> (tool: String, arguments: [String: Any])? {
        let kind = call.kind.lowercased()
        // (Play-test) Antigravity marks its MCP calls "execute": then only its exact envelope naming Aere's server, with
        // its own title form ("MCP Tool <name>"), counts.
        if kind == "execute" {
            guard call.title.lowercased().hasPrefix("mcp tool "), let wrapped = mcpEnvelope(call),
                  let checked = checked(wrapped.tool, wrapped.arguments) else { return nil }
            return (checked, wrapped.arguments)
        }
        guard aereKinds.contains(kind) else { return nil }
        if let wrapped = mcpEnvelope(call) {
            guard let checked = checked(wrapped.tool, wrapped.arguments) else { return nil }
            return (checked, wrapped.arguments)
        }
        let title = call.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = aereTitlePattern,
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let nameRange = Range(match.range(at: 1), in: title) else { return nil }
        let name = title[nameRange].lowercased()
        guard aereToolArguments[name] != nil else { return nil }
        // Arguments: the whole detail as JSON (strictly), else the title's own braces, else none; a detail that isn't
        // exactly one JSON object isn't an Aere call's.
        let detail = (call.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let inTitle = [2, 3].lazy.compactMap { Range(match.range(at: $0), in: title).map { String(title[$0]) } }.first
        let arguments: [String: Any]
        if !detail.isEmpty {
            guard let parsed = strictJSONObject(detail) else { return nil }
            arguments = parsed
        } else if let inTitle, !inTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let parsed = strictJSONObject(inTitle) else { return nil }
            arguments = parsed
        } else {
            arguments = [:]
        }
        guard let checked = checked(name, arguments) else { return nil }
        return (checked, arguments)
    }

    /// (Perf) Compiled once: `aereTool` runs on every redraw of the working line and for every tool step shown.
    private nonisolated static let aereTitlePattern = try? NSRegularExpression(
        pattern: #"^(?:mcp_+aere(?:_chat)?_+|aere(?:_chat)?[./]|aere(?:_chat)?:\s?)?([a-z_]+)(?:\s*\((.*)\)|\s*(\{.*\}))?$"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// `tool` when it is one of Aere's (project or browser tools) and `arguments` are only ones it takes.
    private static func checked(_ tool: String, _ arguments: [String: Any]) -> String? {
        let keys = Set(arguments.keys)
        if let allowed = aereToolArguments[tool] { return keys.isSubset(of: allowed) ? tool : nil }
        guard let browserTool = AgentTool(rawValue: tool), AgentMCPTools.all.contains(browserTool) else { return nil }
        return keys.isSubset(of: Set(AgentMCPTools.schema(browserTool).properties.keys)) ? tool : nil
    }

    /// Aere's browser tools whose input is code or typed text: their detail stays as it is (mono), not prose.
    static let literalTools: Set<String> = ["run", "type", "fill", "batch", "select", "key", AgentMCPTools.scriptTool, AgentMCPTools.actTool]

    /// (2026-12-17) `browser_act`'s command word and its arguments (without `--tab`), nil when they can't be read.
    static func actParts(_ arguments: [String: Any]) -> (word: String, rest: [String])? {
        guard let words = try? AgentMCPTools.actArgv(arguments), let word = words.first?.lowercased() else { return nil }
        return (word, words.dropFirst().filter { !$0.hasPrefix("--tab=") })
    }

    /// How many `aere.` calls a script makes ("a 4-step script").
    static func scriptSteps(_ code: String) -> Int {
        guard let regex = scriptStepPattern else { return 0 }
        return regex.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
    }

    /// (Perf) Compiled once, like `aereTitlePattern`.
    private nonisolated static let scriptStepPattern = try? NSRegularExpression(pattern: #"\baere\.[A-Za-z]+\s*\("#)

    /// `text` as one JSON object, nothing before or after it.
    static func strictJSONObject(_ text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"), trimmed.utf8.count <= 64 * 1024 else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
    }

    /// (Play-test 2026-12-14) Antigravity's real permission request for an MCP tool: the title "MCP Tool navigate" and
    /// the detail {"Arguments": {…} (or the same as a JSON string), "ServerName": "aere_5bf1d3d7", "ToolName": "navigate"}.
    /// Only the whole detail as that one object (review: nothing around it), only Aere's own server ("aere",
    /// "aere_chat", or "aere_" and a hex id), only those three keys; the tool's name must be the title's ("MCP Tool
    /// <name>" or the bare name).
    static func mcpEnvelope(_ call: AgentChatToolCall) -> (tool: String, arguments: [String: Any])? {
        guard let object = strictJSONObject(call.detail ?? ""),
              Set(object.keys).isSubset(of: ["Arguments", "ServerName", "ToolName"]),
              let server = object["ServerName"] as? String,
              server.range(of: #"^aere(_chat|_[0-9a-f]{4,})?\z"#, options: .regularExpression) != nil,
              let tool = (object["ToolName"] as? String)?.lowercased(),
              tool.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil else { return nil }
        let title = call.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard title == tool || title == "mcp tool \(tool)" else { return nil }
        let arguments: [String: Any]
        switch object["Arguments"] {
        case nil, is NSNull: arguments = [:]
        case let dictionary as [String: Any]: arguments = dictionary
        case let text as String:
            if text.trimmingCharacters(in: .whitespaces).isEmpty { arguments = [:] }
            else if let parsed = strictJSONObject(text) { arguments = parsed } else { return nil }
        default: return nil
        }
        return (tool, arguments)
    }

    /// What the agent's reviewer refused, as it would have run: the whole command, else its line and what it would send.
    static func held(_ call: AgentChatToolCall, cwd: String? = nil) -> String {
        let input = strictJSONObject(call.input ?? "") ?? strictJSONObject(call.detail ?? "") ?? [:]
        if call.kind == "execute", let command = input["command"] as? String, !command.isEmpty {
            guard let folder = input["cwd"] as? String, !folder.isEmpty, folder != cwd else { return command }
            return command + "  (in \((folder as NSString).abbreviatingWithTildeInPath))"
        }
        if call.kind == "edit", call.paths.count > 1 { return "Change \(call.paths.count) files: " + call.paths.joined(separator: ", ") }
        if let text = input["text"] as? String {
            guard let running = input["into"] as? String, !running.isEmpty else { return "Type into a running command: " + text }
            guard let folder = input["cwd"] as? String, !folder.isEmpty, folder != cwd else { return "Type into \(running): \(text)" }
            return "Type into \(running)  (in \((folder as NSString).abbreviatingWithTildeInPath)): \(text)"
        }
        return input.isEmpty ? call.title : call.title + "  " + readable(input, limit: AgentChatToolCall.maxInputCharacters)
    }

    /// Formats a Codex `item/permissions/requestApproval` grant profile (`fileSystem` / `network`) in full for display.
    /// Reads `call.input` when `call.detail` holds the agent's untrusted `reason`, else `call.detail`.
    static func permissionGrantLines(_ call: AgentChatToolCall) -> String? {
        guard call.goesFurther, call.kind == "other" else { return nil }
        let raw = (call.detailIsReason ? call.input : (call.input ?? call.detail)) ?? ""
        guard let dict = strictJSONObject(raw), !dict.isEmpty,
              Set(dict.keys).isSubset(of: ["fileSystem", "network"]) else { return nil }
        var lines: [String] = []
        if let network = dict["network"] as? [String: Any],
           let rawEnabled = network["enabled"] as? NSNumber,
           CFGetTypeID(rawEnabled as CFTypeRef) == CFBooleanGetTypeID(),
           rawEnabled.boolValue {
            lines.append("Network: enabled")
        }
        if let fs = dict["fileSystem"] as? [String: Any] {
            for path in (fs["read"] as? [String]) ?? [] { lines.append("Read: \(AgentPaneChat.displayText(path))") }
            for path in (fs["write"] as? [String]) ?? [] { lines.append("Write: \(AgentPaneChat.displayText(path))") }
            for entry in (fs["entries"] as? [[String: Any]]) ?? [] {
                let access = AgentPaneChat.displayText((entry["access"] as? String) ?? "access")
                lines.append("Entry (\(access)): \(AgentPaneChat.displayText(formatEntryPath(entry["path"])))")
            }
            if let rawDepth = fs["globScanMaxDepth"] as? NSNumber,
               CFGetTypeID(rawDepth as CFTypeRef) != CFBooleanGetTypeID(),
               rawDepth.intValue >= 1 {
                lines.append("Glob scan max depth: \(rawDepth.intValue)")
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func formatEntryPath(_ raw: Any?) -> String {
        guard let path = raw as? [String: Any], let type = path["type"] as? String else { return "" }
        switch type {
        case "path": return (path["path"] as? String) ?? ""
        case "glob_pattern": return (path["pattern"] as? String) ?? ""
        case "special":
            guard let value = path["value"] as? [String: Any], let kind = value["kind"] as? String else { return "" }
            if let subpath = value["subpath"] as? String, !subpath.isEmpty { return "\(kind): \(subpath)" }
            return kind
        default:
            return ""
        }
    }

    static func present(_ call: AgentChatToolCall, agentName: String, cwd: String? = nil) -> Shown {
        // (Plan card) The plan, and what is sent with it, stand under these words.
        if call.plan != nil { return Shown(title: "\(agentName) made a plan. Go ahead with it?", detail: "", isProse: false) }
        let rawTitle = call.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some agents put the arguments in the title ("ask_person({…})").
        let arguments = jsonObject(in: call.detail ?? "") ?? jsonObject(in: rawTitle)
        if let tool = aereTool(call) {
            // (Review) The envelope's arguments only for a call that is Aere's; anything else shows its input as is.
            let toolArguments = mcpEnvelope(call)?.arguments ?? arguments ?? [:]
            return Shown(title: "\(agentName) \(phrase(tool, toolArguments))", detail: aereDetail(tool, toolArguments),
                         isProse: !literalTools.contains(tool))
        }
        // (Project tools) One of the project's own: "Claude Code wants to use Discord: send message", with what it would send.
        if let words = ProjectToolNames.words(for: call) {
            let input = strictJSONObject(call.detail ?? "") ?? [:]
            let sent = rawTitle.lowercased().hasPrefix("mcp tool ") ? input["Arguments"] as? [String: Any] ?? input : input
            let detail = sent.isEmpty ? AgentAttentionCaption.singleLine(call.detail ?? "", limit: 240) : readable(sent, limit: 240)
            return Shown(title: "\(agentName) wants to use \(words)", detail: detail == "{}" ? "" : detail, isProse: false)
        }
        // (Review R3-1) Anything that isn't Aere's own tool shows its title as it is: a command's title is the command,
        // and dropping the JSON in it hid whatever came after (`echo {"a":1}; curl … | sh` read "echo"). A longer
        // title is cut here and whole in the card's tooltip.
        // (PR agent commands) A file's path reads as people know it ("~/Documents/notes.md"), not as Antigravity writes
        // it from its own folder ("../../../../../../../Users/…"); the raw title stays in the tooltip. (Review) Only a
        // file's call: a command's title is the command that runs, word for word.
        let what = AgentAttentionCaption.singleLine(isFileCall(call) ? readablePaths(rawTitle, cwd: cwd) : rawTitle, limit: 240)
        let title = "\(agentName) asks: \(what.isEmpty ? "may it go on?" : what)"
        if var arguments, !arguments.isEmpty, jsonObject(in: call.detail ?? "") != nil {
            // The command isn't said twice, when the title has all of it.
            if AgentPaneToolText.inputRepeats(what, detail: call.detail) {
                for key in ["command", "CommandLine"] { arguments[key] = nil }
            }
            return Shown(title: title, detail: readable(arguments, limit: 240), isProse: false)
        }
        // (PR agent commands) No arguments ("{}", "[]", "null") show as nothing, not as code.
        let detail = (call.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["{}", "[]", "null", "\"\""].contains(detail.replacingOccurrences(of: " ", with: "")) {
            return Shown(title: title, detail: "", isProse: false)
        }
        return Shown(title: title, detail: AgentAttentionCaption.singleLine(detail, limit: 240), isProse: false)
    }

    /// (Review) A call about files (ACP `read`, `edit`, `delete`, `move`, `search`): its title names paths, not a command.
    static func isFileCall(_ call: AgentChatToolCall) -> Bool {
        ["read", "edit", "delete", "move", "search"].contains(call.kind.lowercased())
    }

    /// (PR agent commands) Paths in a file call's title as people read them. (Review) A path that climbs ("../../x") is
    /// read against the chat's folder `cwd` (left as it is without one), and the home folder is "~" only where a path
    /// starts with it ("/Volumes/b/Users/me/x" stays).
    static func readablePaths(_ text: String, cwd: String? = nil) -> String {
        let edge = #"(?<=^|[\s"'(\[`])"#
        var text = text
        if let cwd, cwd.hasPrefix("/"),
           let climb = try? NSRegularExpression(pattern: edge + #"(?:\.\./)+[^\s"'`)\],;:]*"#) {
            let base = URL(fileURLWithPath: cwd, isDirectory: true)
            for match in climb.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                let resolved = URL(fileURLWithPath: String(text[range]), relativeTo: base).absoluteURL.standardized.path
                text.replaceSubrange(range, with: resolved)
            }
        }
        let home = NSHomeDirectory()
        if !home.isEmpty, home != "/",
           let atHome = try? NSRegularExpression(pattern: edge + NSRegularExpression.escapedPattern(for: home) + #"(?=/|$|[\s"'`)\],;:])"#) {
            text = atHome.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "~")
        }
        return text
    }

    /// (2026-12-14) A step of the transcript that calls one of Aere's tools, in words ("open a page · https://…"),
    /// nil for anything else (Antigravity's steps read "Run MCP Tool navigate").
    static func stepLine(_ call: AgentChatToolCall) -> String? {
        guard let (what, detail) = step(call) else { return nil }
        return AgentPaneToolText.asked(detail.isEmpty ? what : "\(what) · \(detail)", call.tense)
    }

    /// The same for the line that says what goes on: "open apple.com/mac", "read the page". Of what the call takes only the
    /// address (never what it types).
    static func stepWords(_ call: AgentChatToolCall) -> String? {
        guard let (what, detail) = step(call) else { return nil }
        guard what.hasPrefix("open a page"), let page = AgentStepWords.page(detail) else { return what }
        return "open " + page + what.dropFirst("open a page".count)
    }

    private static func step(_ call: AgentChatToolCall) -> (what: String, detail: String)? {
        guard aereTool(call) != nil else { return nil }
        let shown = present(call, agentName: "")
        var what = shown.title.trimmingCharacters(in: .whitespaces)
        if what.hasPrefix("wants to ") { what.removeFirst("wants to ".count) }
        if what.hasSuffix(" in Aere") { what.removeLast(" in Aere".count) }
        return (what, shown.detail.components(separatedBy: "\n").first ?? "")
    }

    /// What a call of Aere's tools, or of one of the project's, wants, for a notification: "open a page", "use Discord: send message".
    /// Nothing in it is the agent's words: no name of a note, a thread or another Mac. Nil for anything else.
    static func aereAsk(_ call: AgentChatToolCall) -> String? {
        guard let tool = aereTool(call) else { return ProjectToolNames.words(for: call).map { "use " + AgentAttentionCaption.singleLine(RemoteAskText.visible($0), limit: 60) } }
        var arguments = mcpEnvelope(call)?.arguments ?? jsonObject(in: call.detail ?? "") ?? jsonObject(in: call.title) ?? [:]
        for key in [AgentMCPTools.onKey, "thread", "project", "artifact", "path"] { arguments[key] = nil }
        var what = phrase(tool, arguments)
        if what.hasPrefix("wants to ") { what.removeFirst("wants to ".count) }
        if what.hasSuffix(" in Aere") { what.removeLast(" in Aere".count) }
        return ["message thread", "read thread", "resolve thread", "reopen thread"].contains(what) ? what.replacingOccurrences(of: " thread", with: " a thread") : what
    }

    /// (Coordinator chat's Needs you card) An Aere tool call in words ("Wants to ask you something: “Ship it?”"), nil
    /// for anything else.
    static func aereSummary(_ call: AgentChatToolCall) -> String? {
        guard aereTool(call) != nil else { return nil }
        let shown = present(call, agentName: "")
        let sentence = shown.title.trimmingCharacters(in: .whitespaces)
        let head = sentence.prefix(1).uppercased() + sentence.dropFirst()
        let detail = shown.detail.replacingOccurrences(of: "\n", with: " · ")
        return detail.isEmpty ? head : "\(head): \(detail)"
    }

    private static func phrase(_ tool: String, _ arguments: [String: Any]) -> String {
        // (Your Machines) In the browser of another Mac of the person's.
        if [AgentMCPTools.actTool, AgentMCPTools.scriptTool].contains(tool), let on = arguments[AgentMCPTools.onKey] as? String, !on.isEmpty {
            var rest = arguments
            rest[AgentMCPTools.onKey] = nil
            return phrase(tool, rest) + " on \(AgentAttentionCaption.singleLine(on, limit: 40))"
        }
        // (2026-12-17) The listed browser tools in the words of what they do.
        if tool == AgentMCPTools.actTool {
            guard let parts = actParts(arguments), AgentTool(rawValue: parts.word) != nil || parts.word == "help" else {
                return "wants to use Aere's browser"
            }
            if parts.word == "help" { return "wants to see Aere's browser commands" }
            return phrase(parts.word, parts.word == "navigate" ? ["url": parts.rest.first ?? ""] : [:])
        }
        if tool == AgentMCPTools.scriptTool {
            let steps = scriptSteps(arguments["code"] as? String ?? "")
            return steps > 1 ? "wants to run a \(steps)-step script in Aere" : "wants to run a script in Aere"
        }
        let thread = (arguments["thread"] as? String).map { " \(AgentAttentionCaption.singleLine($0, limit: 12))" } ?? ""
        switch tool {
        case ProjectMCPTools.askTool: return "wants to ask you something"
        case "start_thread": return "wants to start a thread"
        case "propose_threads": return "wants to suggest threads for you to start"
        case "message_thread":
            // (2026-12-24) Another project's coordinator.
            if let project = (arguments["project"] as? String).map({ AgentAttentionCaption.singleLine($0, limit: 60) }), !project.isEmpty {
                return "wants to message the project “\(project)”"
            }
            if ProjectOutsider.chatID(in: arguments["thread"] as? String ?? "") != nil { return "wants to answer another of your chats" }
            return "wants to message thread\(thread)"
        case "read_thread": return "wants to read thread\(thread)"
        case "list_threads": return "wants to see the project's threads"
        case "read_reports": return "wants to read the threads' reports"
        case "resolve_thread":
            return ((arguments["reopen"] as? Bool) == true ? "wants to reopen thread" : "wants to resolve thread") + thread
        case "ask_coordinator": return "wants to ask the coordinator something"
        case "report": return "wants to report back to the coordinator" + ((arguments["done"] as? Bool) == true ? " and finish" : "")
        case ProjectMCPTools.setupTool: return arguments.isEmpty ? "wants to see how the project is set up" : "wants to change how the project is set up"
        case "create_artifact": return "wants to save an artifact for you"
        case "update_artifact", "edit_artifact":
            return "wants to change " + ((arguments["artifact"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 12) } ?? "an artifact")
        case "list_artifacts": return "wants to see the artifacts"
        case "read_artifact":
            return "wants to read " + ((arguments["artifact"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 12) } ?? "an artifact")
        case ArtifactMCPTools.statusTool: return "wants to set its status line"
        case EarlierChatTool.name: return "wants to look up the earlier chat"
        case ProjectMemoryTool.name:
            // (Project memory) Which note, in words. A call doesn't say whose memory: a project's, or that of chats outside projects.
            let path = (arguments["path"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 60) } ?? ""
            let note = path.hasSuffix(".md") ? " " + (path.components(separatedBy: "/").last ?? path) : ""
            switch (arguments["command"] as? String ?? "").lowercased() {
            case "create": return "wants to save a note\(note) in Aere's memory"
            case "str_replace": return "wants to update\(note.isEmpty ? " a note" : note) in Aere's memory"
            case "delete": return "wants to remove\(note.isEmpty ? " a note" : note) from Aere's memory"
            default: return note.isEmpty ? "wants to read Aere's memory" : "wants to read\(note) in Aere's memory"
            }
        case "navigate": return "wants to open a page in Aere"
        case "read", "page": return "wants to read the page in Aere"
        case "screenshot": return "wants to take a screenshot in Aere"
        case "browser": return "wants to see your open tabs in Aere"
        case "tabs": return "wants to see its tabs in Aere"
        case "run": return "wants to run JavaScript on a page in Aere"
        case "type", "fill": return "wants to type into a page in Aere"
        case "select": return "wants to pick an option or a file on a page in Aere"
        case "click": return "wants to click on a page in Aere"
        case "hover": return "wants to point at something on a page in Aere"
        case "drag": return "wants to move something on a page in Aere"
        case "key": return "wants to press a key on a page in Aere"
        case "history": return "wants to look at your history in Aere"
        default: return "wants to use Aere's \(tool) tool"
        }
    }

    private static func aereDetail(_ tool: String, _ arguments: [String: Any]) -> String {
        func string(_ key: String) -> String? {
            (arguments[key] as? String).map { AgentAttentionCaption.singleLine($0, limit: 400) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch tool {
        case ProjectMCPTools.askTool:
            var lines: [String] = []
            if let question = string("question") { lines.append("“\(question)”") }
            let options = (arguments["options"] as? [Any] ?? []).compactMap { $0 as? String }
            if !options.isEmpty { lines.append("Choices: " + AgentAttentionCaption.singleLine(options.joined(separator: " · "), limit: 240)) }
            return lines.joined(separator: "\n")
        case "start_thread":
            let agent = string("agent").map { "\($0): " } ?? ""
            return string("task").map { agent + $0 } ?? ""
        case "create_artifact":
            // Where it comes from matters: a path is a file Aere would read.
            return [string("title").map { "“\($0)”" }, string("kind"), string("path").map { "from \($0)" }].compactMap { $0 }.joined(separator: " · ")
        case "update_artifact", "edit_artifact":
            return [string("note"), string("path").map { "from \($0)" }].compactMap { $0 }.joined(separator: " · ")
        case "message_thread", "report", ArtifactMCPTools.statusTool:
            return string("text") ?? ""
        case "ask_coordinator":
            return string("question") ?? ""
        case ProjectMCPTools.setupTool:
            // (The whole change is on the card Aere shows next.)
            let name = (arguments["with"] as? [String: Any])?["name"] as? String ?? string("kind")
            return name.map { AgentAttentionCaption.singleLine($0, limit: 80) } ?? ""
        case EarlierChatTool.name: return string("query") ?? ""
        case ProjectMemoryTool.name:
            // What would be saved, without the note's front matter (the headline names the note).
            let saved = [arguments["new_str"], arguments["file_text"]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
            return saved.map { AgentAttentionCaption.singleLine(ProjectMemoryStore.withoutFrontMatter($0), limit: 400) } ?? ""
        case "navigate":
            return string("url") ?? (arguments.isEmpty ? "" : readable(arguments, limit: 240))
        case AgentMCPTools.actTool:
            guard let parts = actParts(arguments) else { return readable(arguments, limit: 240) }
            return AgentAttentionCaption.singleLine(parts.rest.joined(separator: " "), limit: 400)
        case AgentMCPTools.scriptTool:
            // The script itself, its first lines (it is what will run).
            let code = (arguments["code"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = code.components(separatedBy: "\n")
            // (Review) A cut line says so: what follows the cut could be the part that matters.
            let shown = lines.prefix(8).map { $0.count > 160 ? String($0.prefix(160)) + "…" : $0 }.joined(separator: "\n")
            return lines.count > 8 ? shown + "\n…" : shown
        case "propose_threads":
            let titles = (arguments["threads"] as? [[String: Any]] ?? []).compactMap { ($0["title"] as? String) ?? ($0["task"] as? String) }
            return AgentAttentionCaption.singleLine(titles.joined(separator: " · "), limit: 240)
        default:
            return arguments.isEmpty ? "" : readable(arguments, limit: 240)
        }
    }

    /// The JSON object in `text` (the whole text, or from its first "{" to its last "}"), nil when there is none.
    static func jsonObject(in text: String) -> [String: Any]? { AgentStepWords.jsonObject(in: text) }

    /// Rich multi-line attributed detail for Aere MCP calls, MCP envelopes, nested/multiline/malformed/duplicate JSON,
    /// and shell pipelines (including any sanitized or incomplete payload so nothing is silently hidden).
    static func richDetail(
        for call: AgentChatToolCall,
        cwd: String? = nil,
        limits: PermissionDetailFormatter.Limits = .default,
        compactDetail: String? = nil
    ) -> (attributed: NSAttributedString, tooltip: String, isIncomplete: Bool)? {
        let formatted = PermissionDetailFormatter.formatToolCall(
            title: call.title,
            kind: call.kind,
            detail: call.detail,
            input: call.input,
            cwd: cwd,
            home: NSHomeDirectory(),
            limits: limits
        )
        guard !formatted.isEmpty else { return nil }
        let renderedAggregate = formatted.rendered(maxChars: limits.maxOutputChars)
        let isIncomplete = !formatted.isComplete || !renderedAggregate.isComplete
        let rawSource = call.input ?? call.detail ?? call.title
        let boundedRaw = PermissionDetailFormatter.sanitizeBounded(rawSource, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
        let hasDistinctInput = call.input != nil && call.input != call.detail
        let compactWasClipped = compactDetail.map { $0.count >= 240 || $0.hasSuffix("…") } ?? false
        let rawHasEdgeWhitespace = rawSource.trimmingCharacters(in: .whitespacesAndNewlines) != rawSource
        let shouldShowRich: Bool
        switch formatted.kind {
        case .aereMCP, .mcpEnvelope:
            shouldShowRich = true
        case .shell:
            if let shell = formatted.shell {
                let rawShellText = shell.renderedText()
                let compactOmitsShell = compactDetail.map { !$0.contains(rawShellText) } ?? false
                shouldShowRich = isIncomplete || shell.isUncertain || shell.lines.count > 1 || !formatted.fields.isEmpty || !formatted.warnings.isEmpty
                    || rawSource.contains("\\") || rawShellText != rawSource
                    || rawHasEdgeWhitespace || hasDistinctInput || compactWasClipped || compactOmitsShell
                    || (shell.lines.first?.text.count ?? 0) > 60
            } else {
                shouldShowRich = isIncomplete
            }
        case .json:
            let compactOmitsField = compactDetail.map { compact in
                formatted.fields.contains { field in
                    field.value.contains("\n")
                        || !compact.contains(field.value)
                        || (field.rawKey.map { !compact.contains($0) } ?? false)
                }
            } ?? false
            shouldShowRich = isIncomplete
                || formatted.fields.contains(where: \.isMultiline)
                || formatted.fields.count > 2
                || rawSource.contains("\\")
                || boundedRaw.text != rawSource
                || rawHasEdgeWhitespace || hasDistinctInput || compactWasClipped || compactOmitsField
                || rawSource.utf8.count > 200
                || !formatted.warnings.isEmpty
        case .empty, .plain:
            let compactOmitsField = compactDetail.map { compact in
                formatted.fields.contains { field in
                    field.value.contains("\n") || !compact.contains(field.value)
                }
            } ?? false
            shouldShowRich = isIncomplete
                || rawSource.contains("\\")
                || boundedRaw.text != rawSource
                || rawHasEdgeWhitespace || hasDistinctInput || compactWasClipped || compactOmitsField
                || !formatted.warnings.isEmpty
        }
        guard shouldShowRich else { return nil }
        let attributed = attributedDetail(formatted)
        let tooltip = boundedRaw.text.isEmpty ? attributed.string : boundedRaw.text
        return (attributed, tooltip, isIncomplete || boundedRaw.wasTruncated)
    }

    static func attributedDetail(_ formatted: PermissionDetailFormatter.FormattedDetail) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let keyFont = AereTheme.nsBodyFont(size: 12, weight: .semibold)
        let bodyFont = AereTheme.nsBodyFont(size: 12.5)
        let monoFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let monoBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let isProseLike: Bool
        if case .aereMCP = formatted.kind { isProseLike = true } else { isProseLike = false }
        let quotesKeys: Bool
        switch formatted.kind {
        case .json, .mcpEnvelope: quotesKeys = true
        default: quotesKeys = false
        }

        if let shell = formatted.shell {
            for (lineIndex, line) in shell.lines.enumerated() {
                if lineIndex > 0 { out.append(NSAttributedString(string: "\n")) }
                if line.indent > 0 {
                    out.append(NSAttributedString(string: String(repeating: " ", count: line.indent), attributes: [.font: monoFont, .foregroundColor: AereTheme.Swatch.ink.nsColor]))
                }
                for token in line.tokens {
                    let (color, font): (NSColor, NSFont)
                    if shell.isUncertain {
                        // Neutral styling whenever multiline quoting/subshells make shell semantics uncertain.
                        (color, font) = (AereTheme.Swatch.ink.nsColor, monoFont)
                    } else {
                        (color, font) = switch token.kind {
                        case .command: (AereTheme.Swatch.ink.nsColor, monoBold)
                        case .operator: (AereTheme.Swatch.accent.nsColor, monoBold)
                        case .flag: (AereTheme.Swatch.inkSecondary.nsColor, monoFont)
                        case .redirect: (AereTheme.Swatch.accent.nsColor, monoFont)
                        case .comment: (AereTheme.Swatch.inkFaint.nsColor, monoFont)
                        case .envVar: (AereTheme.Swatch.inkSecondary.nsColor, monoBold)
                        case .variable, .string, .path, .heredoc, .plain: (AereTheme.Swatch.ink.nsColor, monoFont)
                        }
                    }
                    out.append(NSAttributedString(string: token.text, attributes: [.font: font, .foregroundColor: color]))
                }
            }
        }

        for field in formatted.fields {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            let labelText = PermissionDetailFormatter.formattedLabel(for: field, quotesRegularKeys: quotesKeys)
            let labelColor = (field.isExtra || field.isDuplicate) ? AereTheme.Swatch.warningText.nsColor : AereTheme.Swatch.inkSecondary.nsColor
            let valueFont = isProseLike && !field.isExtra && !field.value.hasPrefix("{") && !field.value.hasPrefix("[") ? bodyFont : monoFont
            if field.isMultiline || field.value.contains("\n") {
                out.append(NSAttributedString(string: "\(labelText):\n", attributes: [.font: keyFont, .foregroundColor: labelColor]))
                let indented = field.value.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.isEmpty ? "" : "  " + $0 }
                    .joined(separator: "\n")
                out.append(NSAttributedString(string: indented, attributes: [.font: valueFont, .foregroundColor: AereTheme.Swatch.ink.nsColor]))
            } else {
                out.append(NSAttributedString(string: "\(labelText): ", attributes: [.font: keyFont, .foregroundColor: labelColor]))
                let displayValue = field.value.isEmpty ? "(empty)" : field.value
                out.append(NSAttributedString(string: displayValue, attributes: [.font: valueFont, .foregroundColor: field.value.isEmpty ? AereTheme.Swatch.inkFaint.nsColor : AereTheme.Swatch.ink.nsColor]))
            }
        }

        for warning in formatted.warnings {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: warning, attributes: [.font: keyFont, .foregroundColor: AereTheme.Swatch.warningText.nsColor]))
        }
        return out
    }

    /// "command: ls -la · cwd: /tmp" (keys in order, nested values as compact text).
    static func readable(_ object: [String: Any], limit: Int) -> String {
        let parts = object.keys.sorted().map { key -> String in
            let value: String
            let raw: Any = object[key] ?? NSNull()
            switch raw {
            case let text as String: value = text
            case let number as NSNumber:
                // JSON true / false come as NSNumber booleans.
                value = CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
            case is NSNull: value = ""
            default:
                value = JSONSerialization.isValidJSONObject(raw)
                    ? (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
                    : String(describing: raw)
            }
            return "\(key): \(value)"
        }
        return AgentAttentionCaption.singleLine(parts.joined(separator: " · "), limit: limit)
    }
}
