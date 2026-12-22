//
//  AgentPanePermissionCard.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The agent's own permission question (ACP `session/request_permission`, e.g. "run this
//  command?") as a card in the Agent pane (`aere.agentPane.permissionCard`), above the composer. Guarded like
//  `AgentGrantCardView`: no button answers Return or Esc, presses are ignored for `answerGuardDelay` after the card
//  appears or moves, and the card is never first responder. Buttons are the agent's options,
//  `aere.agentPane.permission.<kind>` (kind = the option's kind, e.g. allow_once, reject_once; a repeated kind gets
//  `.2`). Esc while it is up cancels the turn (the question is answered `.cancelled`), in the pane controller.
//
//  Grants to read / act on sites are NOT asked here: those are Aere's own `AgentGrantCardView` on the agent's tab.
//

import AereAgentKit
import AppKit
import Foundation

final class AgentPanePermissionCard: ScribbleDrawnView {
    /// How long a card ignores its buttons after it appeared or moved (tests lower it, never below zero).
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5

    let request: AgentChatPermissionRequest
    var onAnswer: ((String) -> Void)?
    /// (Decision cards) A question answered with several choices or the person's own words.
    var onWords: (([String]) -> Void)?
    /// (Decision cards) The person's own answer, when the question takes one.
    private(set) var otherField: NSTextField?
    /// (Decision cards) The choices picked so far (several may be).
    private(set) var picked: Set<Int> = []
    private var sendButton: ScribbleNSButton?
    private(set) var ignoredEarlyPresses = 0
    private var shownAt = ProcessInfo.processInfo.systemUptime
    private var lastWindowOrigin: NSPoint?
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var buttons: [(option: AgentChatPermissionRequest.Option, button: ScribbleNSButton)] = []
    private var cardRect: NSRect = .zero

    /// `cwd`: the chat's working folder, which a file's relative path ("../notes.md") is read against.
    init(request: AgentChatPermissionRequest, agentName: String, cwd: String? = nil) {
        self.request = request
        super.init(frame: .zero)
        if let question = request.question {
            setUpQuestion(question, agentName: agentName)
            return
        }
        // (2026-12-14) Aere's own tools (ask_person, start_thread…) and JSON arguments read as words, not raw JSON.
        let shown = AgentPanePermissionText.present(request.toolCall, agentName: agentName, cwd: cwd)
        let title = shown.title
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 14, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        // (Review R3-1) The whole title, when the card shows less of it (a long command).
        let fullTitle = AgentAttentionCaption.singleLine(request.toolCall.title, limit: 4000)
        if !fullTitle.isEmpty, !title.contains(fullTitle) { titleLabel.toolTip = fullTitle }
        detailLabel.stringValue = shown.detail
        detailLabel.font = shown.isProse ? AereTheme.nsBodyFont(size: 12) : NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.maximumNumberOfLines = shown.isProse ? 5 : 3
        detailLabel.isHidden = detailLabel.stringValue.isEmpty
        // (Security audit 2026-12-12) The card shows 240 characters of the command; the rest of a longer one (where a
        // prompt-injected agent could put the harmful part) is in the tooltip, so the person can read all of it first.
        let fullDetail = AgentAttentionCaption.singleLine(request.toolCall.detail ?? "", limit: 4000)
        if fullDetail != detailLabel.stringValue { detailLabel.toolTip = fullDetail }
        [titleLabel, detailLabel].forEach(addSubview)
        var used: [String: Int] = [:]
        for option in request.options.prefix(6) {
            let base = Self.slug(option.kind.isEmpty ? option.id : option.kind)
            used[base, default: 0] += 1
            let id = "aere.agentPane.permission.\(base)\(used[base]! > 1 ? ".\(used[base]!)" : "")"
            let button = ScribbleNSButton(frame: .zero)
            button.title = AgentAttentionCaption.singleLine(option.name, limit: 32)
            button.style = option.kind.hasPrefix("allow") ? .primary : .secondary
            button.seed = AereTheme.seed(for: id)
            ScribbleLabels.identify(button, id, label: button.title)
            button.target = self
            button.action = #selector(pressed(_:))
            button.refusesFirstResponder = true
            addSubview(button)
            buttons.append((option, button))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Questions (Decision cards)

    /// The agent's own question: its choices as buttons (one press answers; several are toggled, then Send), Skip, and
    /// a field for the person's own words when the question takes them. Ids `aere.agentPane.question.choice.<n>`,
    /// `.skip`, `.send`, `.other`.
    private func setUpQuestion(_ question: AgentChatQuestion, agentName: String) {
        // (Review R3-4 / SEC-B2) An MCP server's form says it is the server asking, not the agent.
        let asker = question.source.map { "\(AgentAttentionCaption.singleLine($0, limit: 60)) (a tool \(agentName) uses)" } ?? agentName
        var title = "\(asker) asks: \(AgentAttentionCaption.singleLine(question.text, limit: 300))"
        if let position = question.position { title += " (\(position.index + 1) of \(position.count))" }
        ScribbleLabels.identify(self, "aere.agentPane.permissionCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 14, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 5
        var detail = question.header ?? ""
        if question.multiSelect { detail += detail.isEmpty ? "Pick any." : " · Pick any." }
        detailLabel.stringValue = detail
        detailLabel.font = AereTheme.nsBodyFont(size: 11.5)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.maximumNumberOfLines = 2
        detailLabel.isHidden = detail.isEmpty
        [titleLabel, detailLabel].forEach(addSubview)
        for (index, option) in request.options.enumerated() {
            let isSkip = option.id == AgentChatQuestion.skipID
            let id = isSkip ? "aere.agentPane.question.skip" : "aere.agentPane.question.choice.\(index)"
            let button = ScribbleNSButton(frame: .zero)
            button.title = AgentAttentionCaption.singleLine(option.name, limit: 40)
            button.style = .secondary
            button.seed = AereTheme.seed(for: id)
            button.toolTip = isSkip ? "Don't answer; the agent goes on without it." : (question.options.indices.contains(index) ? question.options[index].detail : nil)
            ScribbleLabels.identify(button, id, label: button.title)
            button.target = self
            button.action = #selector(pressed(_:))
            button.refusesFirstResponder = true
            addSubview(button)
            buttons.append((option, button))
        }
        if question.allowsOther {
            let field = question.isSecret ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
            field.placeholderString = question.options.isEmpty ? "Your answer…" : "Or your own answer…"
            field.font = AereTheme.nsBodyFont(size: 12.5)
            field.identifier = NSUserInterfaceItemIdentifier("aere.agentPane.question.other")
            field.setAccessibilityLabel(field.placeholderString)
            addSubview(field)
            otherField = field
        }
        if question.multiSelect || question.allowsOther {
            let send = ScribbleNSButton(frame: .zero)
            send.title = "Send"
            send.style = .primary
            send.seed = AereTheme.seed(for: "aere.agentPane.question.send")
            ScribbleLabels.identify(send, "aere.agentPane.question.send", label: "Send")
            send.target = self
            send.action = #selector(sendPressed(_:))
            send.refusesFirstResponder = true
            addSubview(send)
            sendButton = send
        }
    }

    /// (Tests) Presses Send.
    func pressSend() { if let sendButton { sendPressed(sendButton) } }

    @objc private func sendPressed(_ sender: ScribbleNSButton) {
        guard let question = request.question, acceptsAnswer else { return }
        var words = picked.sorted().filter { question.options.indices.contains($0) }.map { question.options[$0].label }
        let own = otherField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !own.isEmpty { words.append(own) }
        guard !words.isEmpty else { return NSSound.beep() }
        onWords?(words)
    }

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

    /// Starts the guard again (the card appeared or moved under the pointer).
    func rearmGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    var acceptsAnswer: Bool {
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    @objc private func pressed(_ sender: ScribbleNSButton) {
        guard let match = buttons.first(where: { $0.button === sender }), acceptsAnswer else { return }
        // (Decision cards) Several may be picked: a choice toggles, Send answers.
        if request.question?.multiSelect == true, match.option.id.hasPrefix("choice."), let index = Int(match.option.id.dropFirst(7)) {
            if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
            sender.style = picked.contains(index) ? .primary : .secondary
            sender.setAccessibilityValue(picked.contains(index) ? "picked" : nil)
            return
        }
        onAnswer?(match.option.id)
    }

    /// The height the card needs at `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = max(40, width - 32)
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let detailHeight = detailLabel.isHidden ? 0 : detailLabel.sizeThatFits(NSSize(width: inner, height: 200)).height + 6
        let fieldHeight: CGFloat = otherField == nil ? 0 : 24 + 8
        return 14 + titleHeight + detailHeight + 12 + fieldHeight + buttonRowsHeight(inner: inner) + 14 + AereTheme.shadowOffset
    }

    private var allButtons: [ScribbleNSButton] { buttons.map(\.button) + (sendButton.map { [$0] } ?? []) }

    private func buttonRowsHeight(inner: CGFloat) -> CGFloat { placedButtons(inner: inner).height }

    /// (PR agent commands) Where the buttons go, rows from the left, from (0, 0): a button wider than the card wraps its
    /// words onto more lines (`fittingSize`) rather than being cut off.
    private func placedButtons(inner: CGFloat) -> (frames: [NSRect], height: CGFloat) {
        var frames: [NSRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for button in allButtons {
            let size = button.fittingSize(maxWidth: inner)
            if x > 0, x + size.width > inner { x = 0; y += rowHeight + 6; rowHeight = 0 }
            frames.append(NSRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, frames.isEmpty ? 28 : y + rowHeight)
    }

    override func layout() {
        super.layout()
        if let window {
            let origin = convert(NSPoint.zero, to: nil)
            if let last = lastWindowOrigin, last != origin { rearmGuard() }
            lastWindowOrigin = origin
            _ = window
        }
        let off = AereTheme.shadowOffset
        cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let inner = max(40, cardRect.width - 32)
        var y: CGFloat = 14
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        titleLabel.frame = NSRect(x: 16, y: y, width: inner, height: titleHeight)
        y += titleHeight
        if !detailLabel.isHidden {
            y += 6
            let h = detailLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
            detailLabel.frame = NSRect(x: 16, y: y, width: inner, height: h)
            y += h
        }
        y += 12
        if let otherField {
            otherField.frame = NSRect(x: 16, y: y, width: inner, height: 24)
            y += 24 + 8
        }
        for (button, frame) in zip(allButtons, placedButtons(inner: inner).frames) {
            button.frame = frame.offsetBy(dx: 16, dy: y)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentPane.permissionCard")
        ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: seed, dark: dark, anchored: true)
        let width = min(titleLabel.frame.width, titleLabel.attributedStringValue.size().width + 6)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: width, seed: seed, dark: dark)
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
            all[name] = keys(ProjectMCPTools.definition(name))
        }
        for name in ArtifactMCPTools.artifactTools + [ArtifactMCPTools.statusTool] {
            all[name] = keys(ArtifactMCPTools.definition(name))
        }
        // (2026-12-17) The two listed browser tools.
        for definition in AgentMCPTools.definitions() {
            if let name = definition["name"] as? String { all[name] = keys(definition) }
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
        let kind = call.kind.lowercased()
        // (Play-test) Antigravity marks its MCP calls "execute": then only its exact envelope naming Aere's server, with
        // its own title form ("MCP Tool <name>"), counts.
        if kind == "execute" {
            guard call.title.lowercased().hasPrefix("mcp tool "), let wrapped = mcpEnvelope(call) else { return nil }
            return checked(wrapped.tool, wrapped.arguments)
        }
        guard aereKinds.contains(kind) else { return nil }
        if let wrapped = mcpEnvelope(call) { return checked(wrapped.tool, wrapped.arguments) }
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
        return checked(name, arguments)
    }

    /// (Perf) Compiled once: `aereTool` runs on every redraw of the working line and for every tool step shown.
    private nonisolated static let aereTitlePattern = try? NSRegularExpression(
        pattern: #"^(?:mcp_+aere_+|aere[./]|aere:\s?)?([a-z_]+)(?:\s*\((.*)\)|\s*(\{.*\}))?$"#,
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
    /// Only the whole detail as that one object (review: nothing around it), only Aere's own server ("aere", or "aere_"
    /// and a hex id), only those three keys; the tool's name must be the title's ("MCP Tool <name>" or the bare name).
    static func mcpEnvelope(_ call: AgentChatToolCall) -> (tool: String, arguments: [String: Any])? {
        guard let object = strictJSONObject(call.detail ?? ""),
              Set(object.keys).isSubset(of: ["Arguments", "ServerName", "ToolName"]),
              let server = object["ServerName"] as? String,
              server.range(of: #"^aere(_[0-9a-f]{4,})?$"#, options: .regularExpression) != nil,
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

    static func present(_ call: AgentChatToolCall, agentName: String, cwd: String? = nil) -> Shown {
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
        let what = AgentAttentionCaption.singleLine(isFileCall(call) ? readablePaths(rawTitle, cwd: cwd) : rawTitle, limit: 120)
        let title = "\(agentName) asks: \(what.isEmpty ? "may it go on?" : what)"
        if let arguments, !arguments.isEmpty, jsonObject(in: call.detail ?? "") != nil {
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
        guard aereTool(call) != nil else { return nil }
        let shown = present(call, agentName: "")
        var what = shown.title.trimmingCharacters(in: .whitespaces)
        if what.hasPrefix("wants to ") { what.removeFirst("wants to ".count) }
        if what.hasSuffix(" in Aere") { what.removeLast(" in Aere".count) }
        let detail = shown.detail.components(separatedBy: "\n").first ?? ""
        return detail.isEmpty ? what : "\(what) · \(detail)"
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
        case "message_thread": return "wants to message thread\(thread)"
        case "read_thread": return "wants to read thread\(thread)"
        case "list_threads": return "wants to see the project's threads"
        case "read_reports": return "wants to read the threads' reports"
        case "resolve_thread":
            return ((arguments["reopen"] as? Bool) == true ? "wants to reopen thread" : "wants to resolve thread") + thread
        case "ask_coordinator": return "wants to ask the coordinator something"
        case "report": return "wants to report back to the coordinator" + ((arguments["done"] as? Bool) == true ? " and finish" : "")
        case "create_artifact": return "wants to save an artifact for you"
        case "update_artifact", "edit_artifact":
            return "wants to change " + ((arguments["artifact"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 12) } ?? "an artifact")
        case "list_artifacts": return "wants to see the artifacts"
        case "read_artifact":
            return "wants to read " + ((arguments["artifact"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 12) } ?? "an artifact")
        case ArtifactMCPTools.statusTool: return "wants to set its status line"
        case ProjectMemoryTool.name:
            // (Project memory) Which note, in words.
            let path = (arguments["path"] as? String).map { AgentAttentionCaption.singleLine($0, limit: 60) } ?? ""
            let note = path.hasSuffix(".md") ? " " + (path.components(separatedBy: "/").last ?? path) : ""
            switch (arguments["command"] as? String ?? "").lowercased() {
            case "create": return "wants to save a note\(note) in the project's memory"
            case "str_replace": return "wants to update\(note.isEmpty ? " a note" : note) in the project's memory"
            case "delete": return "wants to remove\(note.isEmpty ? " a note" : note) from the project's memory"
            default: return note.isEmpty ? "wants to read the project's memory" : "wants to read\(note) in the project's memory"
            }
        case "navigate": return "wants to open a page in Aere"
        case "read", "page": return "wants to read the page in Aere"
        case "screenshot": return "wants to take a screenshot in Aere"
        case "browser": return "wants to see your open tabs in Aere"
        case "tabs": return "wants to see its tabs in Aere"
        case "run": return "wants to run JavaScript on a page in Aere"
        case "type", "fill", "select": return "wants to type into a page in Aere"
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
    static func jsonObject(in text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close else { return nil }
        let candidate = String(trimmed[open...close])
        guard candidate.utf8.count <= 64 * 1024,
              let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)) as? [String: Any] else { return nil }
        return object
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
