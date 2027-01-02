//
//  AgentPaneCards.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) Aere's cards in a coordinator chat (`AgentPaneCard`), drawn in Scribble: a
//  thread's permission question ("Needs you · <thread>": Allow once
//  / Always allow in this project / Deny / View thread) and a plan of threads (Start per thread, Start all). They are
//  rows of the transcript, never sent to the agent.
//
//  Identifiers: the card `aere.card.<entry id>` (value: its kind, and "waiting" / the answer for a question), its
//  buttons `aere.card.<entry id>.<action>` (allowOnce, allowAlways, deny, view, open, start.<n>, startAll).
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

final class AgentPaneCardRow: AgentPaneRowView {
    var onAction: ((AgentPaneCard, String) -> Void)?
    /// (2026-12-14) A question answered in the person's own words (its field and Send).
    var onWords: ((AgentPaneCard, [String]) -> Void)?
    /// Supplies project/chat artifacts so `Needs you` question cards automatically link `a2` references.
    var questionArtifacts: (() -> [AgentQuestionArtifact])? {
        didSet {
            if isQuestionCard { apply() }
        }
    }
    /// (Question card) A waiting question's row for the person's own answer (its field `aere.card.<entry id>.otherField`,
    /// its Send `.other`), when it takes one.
    private var ownAnswer: AgentQuestionOwnAnswer?
    var otherField: NSTextField? { ownAnswer?.field }
    private let heading = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), swatch: .inkSecondary, selectable: false)
    private let body = AgentPaneRowView.label("", font: AgentPaneStyle.side.bodyFont, selectable: true)
    var bodyLabel: NSTextField { body }
    private var moreButton: AgentQuestionMoreButton?
    private var artifactRow: AgentQuestionArtifactRow?
    private var threadFooter: AgentQuestionThreadFooter?
    private var clampState = AgentQuestionText.ClampState()
    private var isQuestionCard = false
    private(set) var buttons: [ScribbleNSButton] = []
    /// A plan's rows: logo, title, task, raw task Markdown, and its Start button (or "Started t3").
    private var planRows: [(logo: AgentBrandLogoView, title: NSTextField, task: NSTextField, rawTask: String)] = []
    private var rawQuestionBody = ""
    private var card: AgentPaneCard? { if case .card(let card) = entry.kind { card } else { nil } }
    private var isNeedsYou = false

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        heading.maximumNumberOfLines = 1
        heading.lineBreakMode = .byTruncatingTail
        [heading, body].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        let old = card
        super.update(entry)
        if old != card { apply() }
    }

    override func restyle() {
        super.restyle()
        setFonts()
        needsLayout = true
    }

    /// (Only the fonts: a card drawn anew would lose what is being typed in it.)
    private func setFonts() {
        heading.font = AereTheme.nsBodyFont(size: style.sized(12.5), weight: .semibold)
        // (Question card) A question that waits reads as on its own thread's card.
        if isQuestionCard {
            let font = isNeedsYou ? AereTheme.nsTitleFont(size: style.sized(15), weight: .bold) : AereTheme.nsBodyFont(size: style.tableSize)
            body.allowsEditingTextAttributes = true
            body.attributedStringValue = AgentPaneMarkdownStyle.inline(rawQuestionBody, font: font, color: .ink, style: style)
        } else {
            body.font = AereTheme.nsBodyFont(size: style.tableSize)
        }
        for case let choice as AgentQuestionChoiceButton in buttons { choice.scale = style.scale }
        ownAnswer?.scale = style.scale
        moreButton?.scale = style.scale
        artifactRow?.scale = style.scale
        threadFooter?.scale = style.scale
        for row in planRows {
            row.title.font = AereTheme.nsBodyFont(size: style.tableSize, weight: .semibold)
            row.task.allowsEditingTextAttributes = true
            row.task.attributedStringValue = AgentPaneMarkdownStyle.attributed(row.rawTask, fontSize: style.noteSize,
                                                                               color: .inkSecondary, style: style, showsAll: true)
        }
    }

    private func button(_ title: String, _ action: String, primary: Bool = false) -> ScribbleNSButton {
        let button = ScribbleNSButton.make(title, identifier: "aere.card.\(entry.id).\(action)", style: primary ? .primary : .secondary,
                                           target: self, action: #selector(pressed(_:)))
        button.refusesFirstResponder = true
        button.identifier = NSUserInterfaceItemIdentifier("aere.card.\(entry.id).\(action)")
        return button
    }

    /// The action of each button, by its place in `buttons`.
    private var actions: [String] = []

    private func apply() {
        guard let card else { return }
        rearmGuard()
        buttons.forEach { $0.removeFromSuperview() }
        planRows.forEach { $0.logo.removeFromSuperview(); $0.title.removeFromSuperview(); $0.task.removeFromSuperview() }
        buttons = []
        actions = []
        planRows = []
        ownAnswer?.removeFromSuperview()
        ownAnswer = nil
        moreButton?.removeFromSuperview()
        moreButton = nil
        artifactRow?.removeFromSuperview()
        artifactRow = nil
        threadFooter?.removeFromSuperview()
        threadFooter = nil
        clampState = AgentQuestionText.ClampState()
        isQuestionCard = false
        body.maximumNumberOfLines = 0
        body.lineBreakMode = .byWordWrapping
        body.cell?.truncatesLastVisibleLine = false
        isNeedsYou = false
        var value = ""
        func add(_ title: String, _ action: String, primary: Bool = false) {
            let made = button(title, action, primary: primary)
            addSubview(made)
            buttons.append(made)
            actions.append(action)
        }
        func addRow(_ made: ScribbleNSButton, _ action: String) {
            made.target = self
            made.action = #selector(pressed(_:))
            addSubview(made)
            buttons.append(made)
            actions.append(action)
        }
        switch card.kind {
        case .catchUp(let lines, let away):
            // (Away mode before 2026-12-22, saved chats) `AwaySummaryRow` draws the newer card.
            heading.stringValue = "While you were away · \(away)"
            body.stringValue = lines.map { "• \($0)" }.joined(separator: "\n")
            value = "catchUp"
        case .permission(_, let thread, _, let tool, let kind, let always, let answer):
            isNeedsYou = answer == nil
            heading.stringValue = "\(answer ?? "Needs you") · \(thread)"
            // (2026-12-14) An Aere tool already reads as a sentence ("Wants to ask you something: …").
            body.stringValue = tool.hasPrefix("Wants to ") ? tool : "\(ProjectCoordinator.kindName(kind)): \(tool)"
            // (2026-12-17) Why there's no Always allow, when only another agent's message came after the person's.
            if answer == nil, !always, case .permission(let key, _, let requestID, _, _, _, _) = card.kind,
               let why = ProjectCoordinator.alwaysWithheld(thread: key, requestID: requestID) {
                body.stringValue += "\n" + why
            }
            if answer == nil, kind == RemoteHostCard.planKind {
                add("Read the plan", "view", primary: true)
            } else {
                if answer == nil {
                    add(kind == RemoteHostCard.machineKind ? "Allow in that chat" : "Allow once", "allowOnce", primary: true)
                    if always { add("Always allow in this project", "allowAlways") }
                    add("Deny", "deny")
                }
                add("View thread", "view")
            }
            value = answer == nil ? "waiting" : answer!
        case .question(_, let thread, _, let question, let answer):
            // (Decision cards) The thread's own question: one press answers it when one choice does.
            isQuestionCard = true
            isNeedsYou = answer == nil
            heading.stringValue = "\(answer ?? "Needs you") · \(thread)"
            // (Review R3-4 / SEC-B2) An MCP server's form says it is the server asking, not the thread's agent.
            var text = question.source.map { "\(AgentAttentionCaption.singleLine($0, limit: 60)) (an MCP server) asks: " } ?? ""
            text += question.header.map { "\($0): " } ?? ""
            text += AgentQuestionText.compact(question.text)
            if let position = question.position { text += " (\(position.index + 1) of \(position.count))" }
            if question.multiSelect { text += "\nPick any of: " + question.options.map(\.shownLabel).joined(separator: ", ") }
            rawQuestionBody = text
            body.stringValue = text
            body.lineBreakMode = .byWordWrapping
            let more = AgentQuestionMoreButton(frame: .zero)
            more.target = self
            more.action = #selector(morePressed)
            ScribbleLabels.identify(more, "aere.card.\(entry.id).more", label: clampState.toggleAccessibilityLabel)
            more.isHidden = true
            addSubview(more)
            moreButton = more
            if let linked = AgentQuestionReferences.linkedArtifact(for: question, in: questionArtifacts?() ?? []) {
                let chip = AgentQuestionArtifactRow(artifact: linked, identifier: "aere.card.\(entry.id).artifact")
                chip.onOpen = { [weak self] id in
                    guard let self, let card = self.card else { return }
                    self.onAction?(card, "openArtifact.\(id.uuidString)")
                }
                addSubview(chip)
                artifactRow = chip
            }
            // (A change of the project is only said yes to where all of it shows: in its thread.)
            let oneChoice = !question.multiSelect && !question.isSecret && !question.options.isEmpty && question.change == nil
            // (2026-12-14) The person's own words, here too (the thread's card had the field, this one didn't).
            let ownWords = !question.multiSelect && !question.isSecret && question.allowsOther
            if answer == nil {
                if oneChoice {
                    // (Question card) The same rows as on the thread's own card.
                    for (index, option) in question.options.enumerated() {
                        addRow(AgentQuestionChoiceButton(option, key: .number(index + 1), identifier: "aere.card.\(entry.id).choice.\(index)"),
                               "choice.\(index)")
                    }
                }
                if ownWords {
                    let own = AgentQuestionOwnAnswer(identifier: "aere.card.\(entry.id).otherField", hasChoices: !question.options.isEmpty,
                                                     isSecret: false)
                    own.onReturn = { [weak self] in self?.sendOwnWords() }
                    addSubview(own)
                    ownAnswer = own
                    add("Send", "other", primary: !oneChoice)
                }
                if oneChoice {
                    let skip = AgentQuestionQuietButton(frame: .zero)
                    skip.title = "Skip"
                    skip.toolTip = "Don't answer; the agent goes on without it."
                    ScribbleLabels.identify(skip, "aere.card.\(entry.id).skip", label: "Skip")
                    skip.refusesFirstResponder = true
                    addRow(skip, "skip")
                }
            }
            let needsThreadOnlyAction = answer == nil && !oneChoice && !ownWords
            if !thread.isEmpty {
                let actionTitle = needsThreadOnlyAction
                    ? (question.change == nil ? "Answer in thread ↗" : "View thread ↗")
                    : "View thread ↗"
                let footer = AgentQuestionThreadFooter(
                    threadTitle: thread,
                    identifier: "aere.card.\(entry.id).view",
                    actionTitle: actionTitle,
                    isPrimary: needsThreadOnlyAction
                )
                footer.onViewThread = { [weak self] in
                    guard let self, let card = self.card else { return }
                    self.onAction?(card, "view")
                }
                addSubview(footer)
                threadFooter = footer
            } else if needsThreadOnlyAction {
                add(question.change == nil ? "Answer in thread" : "View thread", "view", primary: true)
            } else if answer != nil || oneChoice || ownWords {
                add("View thread", "view")
            }
            value = answer == nil ? "waiting" : answer!
        case .plan(let items):
            heading.stringValue = "Plan · \(items.count) thread\(items.count == 1 ? "" : "s")"
            body.stringValue = "Nothing starts until you press Start."
            for (index, item) in items.enumerated() {
                let rowLogo = AgentBrandLogoView(logo: AgentBrandLogo.forAgent(item.agent.rawValue), size: 16)
                let title = AgentPaneRowView.label(item.title, font: AereTheme.nsBodyFont(size: style.tableSize, weight: .semibold), selectable: false)
                title.maximumNumberOfLines = 1
                title.lineBreakMode = .byTruncatingTail
                // (Nightly SEC-C4) The whole task (at most `ProjectMCPTools.maxPlanTaskCharacters`): Start sends all of it.
                // Keep newlines and indentation intact so fenced scripts/diffs and multiline lists parse as Markdown blocks.
                let rawTask = Self.sanitizedPlanTask(item.task)
                let task = AgentPaneRowView.label(rawTask, font: AereTheme.nsBodyFont(size: style.noteSize),
                                                  swatch: .inkSecondary, selectable: false)
                task.maximumNumberOfLines = 0
                [rowLogo, title, task].forEach(addSubview)
                planRows.append((rowLogo, title, task, rawTask))
                if let started = item.started {
                    add(started == "…" ? "Starting…" : "Started \(started)", "started.\(index)")
                    buttons.last?.isEnabled = false
                } else {
                    add("Start", "start.\(index)", primary: false)
                }
            }
            if items.contains(where: { $0.started == nil }), items.count > 1 { add("Start all", "startAll", primary: true) }
            value = "plan"
        case .projectServers(let folder, let servers, let answer):
            // (PR MCP servers & skills) Claude Code's own question in Terminal, before it starts this folder's servers.
            isNeedsYou = answer == nil
            let name = PageText.singleLine(URL(fileURLWithPath: folder).lastPathComponent, limit: ClaudeProjectServers.nameLimit)
            heading.stringValue = switch answer {
            case nil: "Needs you · \(name)'s MCP servers"
            case "used": "Using \(name)'s MCP servers"
            case "declined": "Not using \(name)'s MCP servers"
            default: "\(name)'s MCP servers"
            }
            let intro = servers.count == 1 ? "This folder's .mcp.json adds an MCP server to Claude Code. Use it in this chat?"
                : "This folder's .mcp.json adds \(servers.count) MCP servers to Claude Code. Use them in this chat?"
            // (Nightly SEC-G2) One line each, without control or bidi characters: what the card shows is what runs.
            let lines = servers.map { "• \($0.shownName): \($0.shownLine)" }.joined(separator: "\n")
            let after = switch answer {
            case nil: "\nOnly say yes for servers you trust: they run on this Mac. Claude Code remembers the answer for this folder."
            case "used": "\nClaude Code uses them in this folder (as if you said yes in Terminal)."
            case "declined": "\nClaude Code leaves them off in this folder. Turn them on later from /mcp."
            case "notSaved": "\nYour answer couldn't be saved, so Claude Code decides as it would on its own."
            case "elsewhere": "\nAnswered in another chat in this folder."
            case "notAnswered": "\nNot answered: Aere quit first. A new chat here asks again."
            default: "\nNot answered: the chat closed first."
            }
            body.stringValue = (answer == nil ? intro + "\n" : "") + lines + after
            if answer == nil {
                add(servers.count == 1 ? "Use this server" : "Use these servers", "use", primary: true)
                add("Don't", "decline")
            }
            value = answer ?? "waiting"
        case .artifact, .away, .answered, .projectChange, .threadStarted, .asked, .forwarded, .report, .ended, .reportedBack:
            break  // ArtifactCardRow, AwaySummaryRow, AgentPaneAnswersRow and AgentProjectChangeRow draw the first four, ProjectNoteLineRow the rest
        }
        setFonts()
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: heading.stringValue.isEmpty ? body.stringValue : heading.stringValue)
        setAccessibilityValue(value)
        // Became a waiting card, or was answered: listen to the views around it only while it waits.
        if isObservingSurroundings != (isNeedsYou && window != nil) {
            observeSurroundings()
            if isNeedsYou { noteWhereItIs() }
        }
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    /// Re-evaluates only the linked artifact chip (e.g. when a remote host pushes its artifact list after the row mounted).
    func refreshQuestionArtifact() {
        guard isQuestionCard, let card, case .question(_, _, _, let question, _) = card.kind else { return }
        let linked = AgentQuestionReferences.linkedArtifact(for: question, in: questionArtifacts?() ?? [])
        if linked == artifactRow?.artifact { return }
        artifactRow?.removeFromSuperview()
        artifactRow = nil
        if let linked {
            let chip = AgentQuestionArtifactRow(artifact: linked, identifier: "aere.card.\(entry.id).artifact")
            chip.scale = style.scale
            chip.onOpen = { [weak self] id in
                guard let self, let card = self.card else { return }
                self.onAction?(card, "openArtifact.\(id.uuidString)")
            }
            addSubview(chip)
            artifactRow = chip
        }
        needsLayout = true
        onHeightChange?()
    }

    @objc private func morePressed() {
        clampState.toggle()
        moreButton?.apply(clampState)
        needsLayout = true
        onHeightChange?()
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let card, let index = buttons.firstIndex(where: { $0 === sender }) else { return }
        guard actions[index] == "view" || !isNeedsYou || acceptsAnswer else { return }
        if actions[index] == "other" { return sendOwnWords() }
        onAction?(card, actions[index])
    }

    // MARK: Press guard (SEC-B1)

    /// (SEC-B1) The same guard as the thread's own card (`AgentPanePermissionCard`): a waiting permission or question
    /// card ignores its buttons for `AgentPanePermissionCard.answerGuardDelay` after it appeared, changed or moved (new
    /// rows arriving scroll the transcript, and could slide "Always allow in this project" under a press meant for
    /// another card). "View thread" is never held back.
    private var shownAt = ProcessInfo.processInfo.systemUptime
    private var lastWindowOrigin: NSPoint?
    /// Presses ignored by the guard (tests).
    private(set) var ignoredEarlyPresses = 0

    /// Starts the guard again (the card appeared, changed or moved under the pointer).
    func rearmGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    /// (Tests) As if the card had stood still for `seconds` since the guard last started, without waiting that long.
    func ageGuardForTests(by seconds: TimeInterval) { shownAt -= seconds }

    private var acceptsAnswer: Bool {
        noteWhereItIs()
        guard ProcessInfo.processInfo.systemUptime - shownAt >= AgentPanePermissionCard.answerGuardDelay else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    /// Rearms the guard when the card is somewhere else in its window than when last looked at. Looked at whenever the
    /// card or any view around it changes frame or scrolls, so a move starts the guard when it happens: (PR MCP servers
    /// & skills) only the card's own frame and the transcript's scroll were heard, so a move of the pane around it (the
    /// pane sliding in, the window resized) was first seen at the next press, taken for a move just then, and that press
    /// was ignored however long the card had stood still. The look at a press stays as a backstop.
    private func noteWhereItIs() {
        guard window != nil else {
            lastWindowOrigin = nil
            return
        }
        let origin = convert(NSPoint.zero, to: nil)
        if let last = lastWindowOrigin, last != origin { rearmGuard() }
        lastWindowOrigin = origin
    }

    @objc private func surroundingsMoved(_ note: Notification) { noteWhereItIs() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        lastWindowOrigin = nil
        observeSurroundings()
        guard window != nil else { return }
        rearmGuard()
        noteWhereItIs()
    }

    /// Whether this row listens to the views around it now.
    private var isObservingSurroundings = false

    /// (Review) Only a card that waits for an answer listens to every view up to the window's (an answered card has no
    /// press to guard, and a long transcript holds many).
    private func observeSurroundings() {
        let center = NotificationCenter.default
        if isObservingSurroundings {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            isObservingSurroundings = false
        }
        guard window != nil, isNeedsYou else { return }
        isObservingSurroundings = true
        postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(surroundingsMoved(_:)), name: NSView.frameDidChangeNotification, object: self)
        if let clip = enclosingScrollView?.contentView { clip.postsBoundsChangedNotifications = true }
        // Every view up to the window's: a move or scroll of any of them moves the card (a view moved to another place
        // leaves the window for a moment, and this runs again there).
        var around = superview
        while let view = around {
            center.addObserver(self, selector: #selector(surroundingsMoved(_:)), name: NSView.frameDidChangeNotification, object: view)
            center.addObserver(self, selector: #selector(surroundingsMoved(_:)), name: NSView.boundsDidChangeNotification, object: view)
            around = view.superview
        }
    }

    /// Send, or Return in the field.
    private func sendOwnWords() {
        guard let card else { return }
        let words = ownAnswer?.words ?? ""
        guard !words.isEmpty else { return NSSound.beep() }
        onWords?(card, [words])
    }

    /// (Tests) Types `text` in the own-answer field and presses Send.
    func sendOwnAnswer(_ text: String) {
        otherField?.stringValue = text
        sendOwnWords()
    }

    /// The plan's task texts as shown (tests).
    /// Preserves line breaks and indentation for block Markdown while dropping unsafe control and bidi/format scalars.
    static func sanitizedPlanTask(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var out = String.UnicodeScalarView()
        out.reserveCapacity(normalized.unicodeScalars.count)
        for scalar in normalized.unicodeScalars {
            if scalar == "\n" || scalar == "\t" {
                out.append(scalar)
                continue
            }
            let category = scalar.properties.generalCategory
            if category == .lineSeparator || category == .paragraphSeparator {
                out.append("\n")
            } else if category == .control || category == .format {
                continue
            } else {
                out.append(scalar)
            }
        }
        return String(out).trimmingCharacters(in: .newlines)
    }

    var planTaskTexts: [String] { planRows.map(\.task.stringValue) }

    /// The button for `action` (tests).
    func button(for action: String) -> ScribbleNSButton? {
        if let index = actions.firstIndex(of: action) { return buttons[index] }
        if action == "view" { return threadFooter?.viewButton }
        if action == "more" { return moreButton }
        return nil
    }

    // MARK: Layout

    private static let pad: CGFloat = 16
    private static let buttonHeight: CGFloat = 26

    override func height(forWidth width: CGFloat) -> CGFloat { measure(width: width, place: false) }

    override func layout() {
        super.layout()
        noteWhereItIs()
        _ = measure(width: bounds.width, place: true)
    }

    @discardableResult
    private func measure(width: CGFloat, place: Bool) -> CGFloat {
        let inner = max(60, width - 2 * Self.pad)
        var y: CGFloat = 12
        if place { heading.frame = NSRect(x: Self.pad, y: y, width: inner, height: style.room(17)) }
        y += style.room(21)
        let bh: CGFloat
        if isQuestionCard {
            let font = body.font ?? AereTheme.nsTitleFont(size: style.sized(15), weight: .bold)
            let measured = AgentQuestionTextMeasure.measure(body.stringValue, font: font, width: inner, isExpanded: clampState.isExpanded)
            bh = measured.height
            if place {
                body.maximumNumberOfLines = measured.lineLimit
                body.cell?.truncatesLastVisibleLine = measured.lineLimit > 0
                body.frame = NSRect(x: Self.pad, y: y, width: inner, height: bh)
                moreButton?.isHidden = !measured.isTruncated
                moreButton?.apply(clampState)
            }
            y += bh
            if measured.isTruncated, let moreButton {
                let moreSize = moreButton.intrinsicContentSize
                if place { moreButton.frame = NSRect(x: Self.pad, y: y + 2, width: min(inner, moreSize.width), height: moreSize.height) }
                y += moreSize.height + 6
            } else {
                y += 8
            }
            if let artifactRow {
                let chipHeight = artifactRow.preferredHeight
                if place { artifactRow.frame = NSRect(x: Self.pad, y: y, width: inner, height: chipHeight) }
                y += chipHeight + 8
            }
        } else {
            bh = Self.textHeight(body, width: inner)
            if place { body.frame = NSRect(x: Self.pad, y: y, width: inner, height: bh) }
            y += bh + 8
        }
        var planButtons = 0
        let titleHeight = style.room(20)
        for (index, row) in planRows.enumerated() {
            let start = buttons[index]
            let sw = start.intrinsicContentSize.width
            let textWidth = max(40, inner - 22 - sw - 8)
            let th = Self.textHeight(row.task, width: textWidth)
            if place {
                row.logo.frame = NSRect(x: Self.pad, y: y + (titleHeight - 16) / 2, width: 16, height: 16)
                row.title.frame = NSRect(x: Self.pad + 22, y: y, width: textWidth, height: titleHeight)
                row.task.frame = NSRect(x: Self.pad + 22, y: y + titleHeight, width: textWidth, height: th)
                start.frame = NSRect(x: Self.pad + inner - sw, y: y, width: sw, height: Self.buttonHeight)
            }
            y += max(Self.buttonHeight, titleHeight + th) + 8
            planButtons += 1
        }
        // (Question card) A question's choices, a row each, and the row for the person's own words.
        let choices = buttons.compactMap { $0 as? AgentQuestionChoiceButton }
        for choice in choices {
            let height = choice.height(forWidth: inner)
            if place { choice.frame = NSRect(x: Self.pad, y: y, width: inner, height: height) }
            y += height
        }
        if let ownAnswer {
            if place { ownAnswer.frame = NSRect(x: Self.pad, y: y, width: inner, height: ownAnswer.preferredHeight) }
            y += ownAnswer.preferredHeight
        }
        if !choices.isEmpty || ownAnswer != nil { y += 2 }
        // The other buttons flow in rows.
        let placed = planButtons + choices.count
        var x = Self.pad
        var rowTop = y
        for button in buttons.dropFirst(placed) {
            let w = button.intrinsicContentSize.width
            if x + w > Self.pad + inner, x > Self.pad {
                x = Self.pad
                rowTop += Self.buttonHeight + 6
            }
            if place { button.frame = NSRect(x: x, y: rowTop, width: w, height: Self.buttonHeight) }
            x += w + 6
        }
        if buttons.count > placed { y = rowTop + Self.buttonHeight + 4 }
        if let threadFooter {
            let footerHeight = threadFooter.preferredHeight
            y += 4
            if place { threadFooter.frame = NSRect(x: Self.pad, y: y, width: inner, height: footerHeight) }
            y += footerHeight
        }
        return y + 12
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.card.\(entry.id)")
        guard isNeedsYou else { return AgentPaneStyle.drawField(ctx, bounds, dark: dark) }
        let rect = bounds.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: rect, seed: seed, dark: dark, radius: 14, offset: 0, anchored: true)
        // The one red mark: a bar down the card's left edge while it waits on the person.
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 6.4, y: 14))
        ctx.addLine(to: CGPoint(x: 7, y: rect.maxY - 14))
        ctx.strokePath()
    }
}
