//
//  PhoneAsk.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) What an agent wants to be allowed, as the phone shows it before the person says yes. All of it, word for
//  word: a command isn't shortened, characters that don't show are written out, and what the Mac itself sent only in part
//  can't be allowed from here.
//

import AereAgentKit
import Foundation

public struct PhoneAsk: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        /// A command, an address, a tool's input.
        case code(String)
        case change(path: String, lines: [PhoneDiffLine])
        /// A plan to approve, as Markdown.
        case plan(String)
        /// Said about it: "Also: timeout: 600000".
        case note(String)
    }

    /// "run this", for "Let it run this?".
    public var verb: String
    public var parts: [Part] = []
    /// The agent's own words for it.
    public var why: String?
    /// It didn't come whole.
    public var isCut = false
    /// Structured, sanitized, pretty-formatted detail for UI rendering across iPhone and Duo.
    public var formattedDetail = PermissionDetailFormatter.FormattedDetail(kind: .empty)
    public static let alwaysInProjectKind = "always_in_project"
    public static let alwaysInProjectTitle = "Always allow in this project"

    /// Once first, then what allows it for good. Of a plan in the agent's order.
    public var allow: [RemoteAsk.Option] = []
    /// Synthetic "Always allow in this project" option offered only when the Mac host explicitly advertises eligibility (`offersAlways == true`)
    /// and this payload is whole, non-plan, non-question, non-held, non-machine, and carries an `allow_once` option.
    public var alwaysInProject: RemoteAsk.Option?
    /// `allow` options in display order, placing `alwaysInProject` right after the first `allow_once` (matching `AgentPanePermissionCard`).
    public var allowButtons: [RemoteAsk.Option] {
        guard let alwaysInProject else { return allow }
        var result: [RemoteAsk.Option] = []
        var inserted = false
        for option in allow {
            result.append(option)
            if !inserted, option.kind == "allow_once" {
                result.append(alwaysInProject)
                inserted = true
            }
        }
        if !inserted { result.append(alwaysInProject) }
        return result
    }
    /// True when `optionID` is an affirmative answer offered by this card (`allow` or `alwaysInProject`).
    public func allows(_ optionID: String) -> Bool {
        allow.contains { $0.id == optionID } || alwaysInProject?.id == optionID
    }
    /// All usable reject options (`reject_once` first, then `reject_always`), never dropping `decline`/`cancel`.
    public var denyOptions: [RemoteAsk.Option] = []
    public var deny: RemoteAsk.Option? { denyOptions.first }
    /// Its answers say what comes after the plan ("Yes, manually approve edits"), so they keep the agent's words.
    public var isPlan: Bool { parts.contains { if case .plan = $0 { true } else { false } } }
    /// The agent's own reviewer refused it, and the agent went on without it.
    public var isHeld = false
    /// This answer allows more than this one time.
    public static func lasts(_ option: RemoteAsk.Option) -> Bool { option.kind != "allow_once" }
    /// True when `option` is the Mac-scoped "Always allow in this project" action rather than a harness-wide `allow_always`.
    public static func isAlwaysInProject(_ option: RemoteAsk.Option) -> Bool {
        option.id == RemoteAsk.alwaysInProjectID && option.kind == alwaysInProjectKind
    }
    /// Builds the remote `.answer` request for tapping an option on `ask`.
    public static func answerRequest(id: String, chat: UUID, ask: RemoteAsk, optionID: String?, words: [String]? = nil) -> RemoteRequest {
        .answer(id: id, chat: chat, request: ask.id, option: optionID, words: words)
    }
    /// Aere there asks whether the chat may work on this machine.
    public var machine: String?
    /// Something was left out of `allow`.
    public var hasMoreOnTheMac = false

    /// Where the Mac cuts a title (`AgentChatText.line`); a cut just after a word loses the space too. What else it cuts it says
    /// itself (`RemoteTool.isCut`).
    static let titleLimit = 299

    /// `takesLasting`: that Mac lets a phone allow it for good (`PhoneLink.takesFreeModes`).
    public init(_ ask: RemoteAsk, takesLasting: Bool = false) {
        let limits = PermissionDetailFormatter.Limits.default
        var tool = ask.tool
        // Bound title, detail, input, and plan independently BEFORE any legacy parsing or trimming.
        let titleTooLarge = tool.title.utf8.count > limits.maxInputBytes
        let detailTooLarge = (tool.detail ?? "").utf8.count > limits.maxInputBytes
        let inputTooLarge = (tool.input ?? "").utf8.count > limits.maxInputBytes
        let planTooLarge = (tool.plan ?? "").utf8.count > limits.maxInputBytes
        let anySourceTooLarge = titleTooLarge || detailTooLarge || inputTooLarge || planTooLarge
        let hasWholePlan = (detailTooLarge || inputTooLarge || planTooLarge) ? false : tool.takePlanFromDetail()
        let title = titleTooLarge ? "" : tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = detailTooLarge ? "" : (tool.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let machine = ask.machine {
            // Aere's own question, in Aere's words.
            (verb, self.machine) = ("work there", PhoneText.visible(machine))
            let boundedDetail = PermissionDetailFormatter.sanitizeBounded(tool.detail ?? "", preserveNewlines: true, preserveEmojiJoiners: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            parts = [.note("Commands there run as you, without asking.")] + (boundedDetail.text.isEmpty ? [] : [.code(boundedDetail.text)])
            isCut = tool.isCut == true || detailTooLarge || boundedDetail.wasTruncated
            answers(ask, takesLasting)
            return
        }
        // With a reason in `detail` (Codex), the input stands apart.
        let sourceWhole = tool.input ?? tool.detail ?? ""
        let wholeTooLarge = inputTooLarge || detailTooLarge || sourceWhole.utf8.count > limits.maxInputBytes
        let whole = wholeTooLarge ? "" : sourceWhole.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleBounded = PermissionDetailFormatter.sanitizeBounded(tool.title, preserveNewlines: false, preserveEmojiJoiners: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
        let safeTitle = titleBounded.text
        var input = wholeTooLarge ? nil : RemoteAskText.object(whole)
        let reason = (!detailTooLarge && !inputTooLarge && tool.input != nil && RemoteAskText.object(detail) == nil && !Self.looksLikeJSON(detail)) ? detail : ""
        let kind = tool.kind.lowercased()
        verb = switch kind {
        case "execute": "run this"
        case "edit": "change this"
        case "delete": "delete this"
        case "move": "move this"
        case "read": "read this"
        case "search": "search for this"
        case "fetch": "open this"
        default: "do this"
        }
        isHeld = ask.isHeld == true
        isCut = tool.isCut == true || !hasWholePlan || anySourceTooLarge || titleBounded.wasTruncated
        if tool.plan != nil { verb = "go ahead with its plan" }
        why = (!reason.isEmpty ? reason : tool.summary ?? input?["description"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { rawWhy -> String? in
                guard !rawWhy.isEmpty else { return nil }
                let bounded = PermissionDetailFormatter.sanitizeBounded(rawWhy, preserveNewlines: true, preserveEmojiJoiners: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
                if bounded.wasTruncated { isCut = true }
                return bounded.text
            }

        // The page says where the chat works.
        if ask.isHere == true { input?["cwd"] = nil }
        // Run the duplicate-preserving, byte-bounded formatter BEFORE any legacy command extraction.
        var formatted = PermissionDetailFormatter.formatToolCall(
            title: tool.title,
            kind: kind,
            detail: tool.detail,
            input: tool.input,
            limits: limits
        )
        // Omit redundant `cwd` from authoritative shell siblings when the page already says where the chat works.
        if ask.isHere == true, formatted.kind == .shell {
            formatted.fields.removeAll { $0.rawKey == "cwd" }
        }
        formattedDetail = formatted
        let renderedAggregate = formattedDetail.rendered(maxChars: limits.maxOutputChars)
        let isAuthoritativeFormattedComplete = formattedDetail.isComplete && renderedAggregate.isComplete
        let isExecuteAmbiguous = kind == "execute" && !isAuthoritativeFormattedComplete
        let hasArgvArray: Bool
        if kind == "execute", let input, let matching = RemoteAskText.commandNames.compactMap({ input[$0] }).first, matching is [String] {
            hasArgvArray = true
        } else {
            hasArgvArray = false
        }
        let command = (kind == "execute" && !isExecuteAmbiguous && !hasArgvArray) ? RemoteAskText.command(in: input) : nil
        let usesAuthoritativeShell = kind == "execute" && formattedDetail.kind == .shell && !formattedDetail.fields.isEmpty
        let grantLines = (kind == "other" && !wholeTooLarge && isAuthoritativeFormattedComplete) ? Self.permissionGrantLines(from: whole) : nil
        let isFormattedMCP: Bool
        switch formattedDetail.kind {
        case .aereMCP, .mcpEnvelope: isFormattedMCP = tool.plan == nil && grantLines == nil
        default: isFormattedMCP = false
        }
        if isFormattedMCP {
            if case .aereMCP = formattedDetail.kind, let prettyVerb = formattedDetail.verb {
                verb = prettyVerb
            }
            if !isAuthoritativeFormattedComplete { isCut = true }
            if !renderedAggregate.text.isEmpty {
                parts.append(.code(renderedAggregate.text))
            } else if !safeTitle.isEmpty {
                parts.append(.code(safeTitle))
            }
        } else if isExecuteAmbiguous || hasArgvArray || usesAuthoritativeShell {
            if !isAuthoritativeFormattedComplete { isCut = true }
            if !renderedAggregate.text.isEmpty {
                parts.append(.code(renderedAggregate.text))
            } else if !safeTitle.isEmpty {
                parts.append(.code(safeTitle))
            }
            if usesAuthoritativeShell, let command, !Self.folded(command).hasPrefix(Self.folded(title)), !safeTitle.isEmpty {
                parts.append(.note("It calls this: " + safeTitle))
            }
        } else if let command {
            let boundedCommand = PermissionDetailFormatter.sanitizeBounded(command, preserveNewlines: true, preserveEmojiJoiners: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            if boundedCommand.wasTruncated { isCut = true }
            parts.append(.code(boundedCommand.text))
            for name in RemoteAskText.commandNames { input?[name] = nil }
            input?["description"] = nil
            if !Self.folded(command).hasPrefix(Self.folded(title)), !safeTitle.isEmpty { parts.append(.note("It calls this: " + safeTitle)) }
        } else if let grantLines {
            // Codex `item/permissions/requestApproval`: always show requested fileSystem/network paths in full, never hidden behind `reason`.
            parts.append(.code(grantLines))
            input = nil
        } else if let plan = tool.plan, !planTooLarge {
            parts.append(.plan(PhoneText.visible(plan.replacingOccurrences(of: "\r\n", with: "\n"))))
            // Where the agent keeps it.
            input?["planFilePath"] = nil
        } else {
            if !safeTitle.isEmpty { parts.append(.code(tool.words.map { PhoneText.visible($0) + "\n" + safeTitle } ?? safeTitle)) }
            // A shell's command only in the title has lost its line breaks there: "a # b" may be two lines.
            if title.count >= Self.titleLimit || (kind == "execute" && input == nil) { isCut = true }
        }
        for change in tool.changes ?? [] {
            let lines = PhoneDiffLine.lines(change).map { PhoneDiffLine(kind: $0.kind, text: PhoneText.visible($0.text)) }
            parts.append(.change(path: PhoneText.visible(change.path), lines: lines))
        }
        if isFormattedMCP || isExecuteAmbiguous || hasArgvArray || usesAuthoritativeShell {
            // Already rendered cleanly above via `formattedDetail` (including both shell and sibling fields).
        } else if let input, grantLines == nil {
            // The changes show what these say.
            let shown: Set<String> = tool.changes?.isEmpty == false ? ["old_string", "new_string", "content", "file_path", "edits", "patch"] : []
            let remaining = input.keys.sorted().filter { !shown.contains($0) }
            let needsPrettyJSON = tool.plan == nil && command == nil && (
                !isAuthoritativeFormattedComplete
                    || remaining.contains { key in Self.needsPrettyJSONValue(input[key]) }
            )
            if needsPrettyJSON {
                if !isAuthoritativeFormattedComplete { isCut = true }
                if !renderedAggregate.text.isEmpty { parts.append(.code(renderedAggregate.text)) }
            } else {
                let lines = remaining.map { "\($0): \(Self.text(input[$0]))" }
                if !lines.isEmpty, tool.plan != nil { parts.append(.note("Sent with the plan:")) }
                if !lines.isEmpty { parts.append(command == nil ? .code(PhoneText.visible(lines.joined(separator: "\n"))) : .note("Also: " + PhoneText.visible(lines.joined(separator: ", ")))) }
            }
        } else if grantLines == nil, !sourceWhole.isEmpty, !["{}", "[]", "null", "\"\""].contains(whole), whole != title {
            // Codex puts its reason here when it changes files.
            if wholeTooLarge || whole.hasPrefix("{") || whole.hasPrefix("[") {
                if !isAuthoritativeFormattedComplete { isCut = true }
                parts.append(renderedAggregate.text.isEmpty ? .note(PhoneText.visible(whole)) : .code(renderedAggregate.text))
            } else {
                let boundedWhole = PermissionDetailFormatter.sanitizeBounded(sourceWhole, preserveNewlines: true, preserveEmojiJoiners: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
                if boundedWhole.wasTruncated { isCut = true }
                parts.append(.note(boundedWhole.text))
            }
        }
        if parts.isEmpty || (kind == "edit" && input == nil && tool.changes?.isEmpty != false) { isCut = true }

        answers(ask, takesLasting)
    }

    /// "Let it run this?". `agent`: its name, where there is room for it.
    public func heading(_ agent: String = "It") -> String {
        if let machine { return "Let this chat work on \(machine)?" }
        return isHeld ? "\(agent) held this back" : "Let it \(verb)?"
    }

    private mutating func answers(_ ask: RemoteAsk, _ takesLasting: Bool) {
        let hasReservedCollision = ask.options.contains { $0.id == RemoteAsk.alwaysInProjectID }
        let usable = ask.options.filter { $0.id != RemoteAsk.alwaysInProjectID && RemotePhoneLimits.mayAnswer(kind: $0.kind) }
        let once = usable.filter { $0.kind == "allow_once" }, lasting = takesLasting ? usable.filter { $0.kind == "allow_always" } : []
        allow = isCut ? [] : ask.tool.plan != nil ? usable.filter { once.contains($0) || lasting.contains($0) } : once + lasting
        // Policy: expose harness-provided `allow_always` options whenever the host supports lasting remote approvals
        // (`takesLasting`, always true on current Mac hosts) AND expose Mac-scoped "Always allow in this project"
        // whenever the host advertises `offersAlways == true` (including coordinator/agent-initiated normal turns).
        // Retain genuine safety guards only: never offer permanent approval on truncated/cut payloads where the person
        // cannot inspect the full command/input, or on plans, questions, reviewer-held actions, machine grants,
        // missing allow_once options, or reserved option ID collisions.
        let canOfferAlwaysInProject = ask.offersAlways == true
            && !isCut
            && ask.question == nil
            && !isPlan
            && ask.tool.plan == nil
            && !isHeld
            && ask.machine == nil
            && !once.isEmpty
            && !hasReservedCollision
        alwaysInProject = canOfferAlwaysInProject
            ? RemoteAsk.Option(id: RemoteAsk.alwaysInProjectID, name: Self.alwaysInProjectTitle, kind: Self.alwaysInProjectKind)
            : nil
        var seenDeny = Set<String>()
        denyOptions = (usable.filter { $0.kind == "reject_once" } + usable.filter { $0.kind == "reject_always" })
            .filter { seenDeny.insert($0.id).inserted }
        hasMoreOnTheMac = isCut || ask.options.contains { option in
            option.id == RemoteAsk.alwaysInProjectID
                || (option.kind.hasPrefix("allow") && !once.contains(option) && !lasting.contains(option))
                || (option.kind.hasPrefix("reject") && !denyOptions.contains(option))
        }
    }

    private struct PermissionGrant: Decodable {
        struct Network: Decodable {
            var enabled: Bool?
        }
        struct FileSystem: Decodable {
            struct Entry: Decodable {
                struct EntryPath: Decodable {
                    struct SpecialValue: Decodable {
                        var kind: String?
                        var subpath: String?
                    }
                    var type: String
                    var path: String?
                    var pattern: String?
                    var value: SpecialValue?
                }
                var access: String?
                var path: EntryPath?
            }
            var read: [String]?
            var write: [String]?
            var entries: [Entry]?
            var globScanMaxDepth: Int?
        }
        var network: Network?
        var fileSystem: FileSystem?
    }

    /// Validates every nested key set so unknown fields can never be silently hidden behind the formatted view.
    private static func hasOnlyKnownGrantKeys(_ dict: [String: Any]) -> Bool {
        guard !dict.isEmpty, Set(dict.keys).isSubset(of: ["fileSystem", "network"]) else { return false }
        if let rawNetwork = dict["network"] {
            guard let network = rawNetwork as? [String: Any],
                  Set(network.keys).isSubset(of: ["enabled"]) else { return false }
        }
        if let rawFS = dict["fileSystem"] {
            guard let fs = rawFS as? [String: Any],
                  Set(fs.keys).isSubset(of: ["read", "write", "entries", "globScanMaxDepth"]) else { return false }
            if let rawEntries = fs["entries"] {
                guard let entries = rawEntries as? [[String: Any]] else { return false }
                for entry in entries {
                    guard Set(entry.keys).isSubset(of: ["access", "path"]),
                          let access = entry["access"] as? String,
                          !access.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let path = entry["path"] as? [String: Any],
                          let type = path["type"] as? String else { return false }
                    switch type {
                    case "path":
                        guard Set(path.keys).isSubset(of: ["type", "path"]),
                              let value = path["path"] as? String,
                              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                    case "glob_pattern":
                        guard Set(path.keys).isSubset(of: ["type", "pattern"]),
                              let value = path["pattern"] as? String,
                              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                    case "special":
                        guard Set(path.keys).isSubset(of: ["type", "value"]),
                              let value = path["value"] as? [String: Any],
                              Set(value.keys).isSubset(of: ["kind", "subpath"]),
                              let kind = value["kind"] as? String,
                              !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                        if let subpath = value["subpath"], !(subpath is String) { return false }
                    default:
                        return false
                    }
                }
            }
        }
        return true
    }

    /// Formats a Codex `item/permissions/requestApproval` grant profile (`fileSystem` / `network`) in full.
    /// Returns `nil` if any unknown key, unknown path type, empty path, or invalid `globScanMaxDepth` is present
    /// so `PhoneAsk` falls back to showing the full raw JSON.
    static func permissionGrantLines(from raw: String) -> String? {
        guard let dict = RemoteAskText.object(raw), hasOnlyKnownGrantKeys(dict),
              let data = raw.data(using: .utf8),
              let grant = try? JSONDecoder().decode(PermissionGrant.self, from: data) else { return nil }
        var lines: [String] = []
        if grant.network?.enabled == true { lines.append("Network: enabled") }
        if let fs = grant.fileSystem {
            for path in fs.read ?? [] { lines.append("Read: \(PhoneText.visible(path))") }
            for path in fs.write ?? [] { lines.append("Write: \(PhoneText.visible(path))") }
            for entry in fs.entries ?? [] {
                guard let access = entry.access, let formatted = formatEntryPath(entry.path) else { return nil }
                lines.append("Entry (\(PhoneText.visible(access))): \(PhoneText.visible(formatted))")
            }
            if let depth = fs.globScanMaxDepth {
                guard depth >= 1 else { return nil }
                lines.append("Glob scan max depth: \(depth)")
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func formatEntryPath(_ path: PermissionGrant.FileSystem.Entry.EntryPath?) -> String? {
        guard let path else { return nil }
        switch path.type {
        case "path":
            guard let value = path.path, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        case "glob_pattern":
            guard let value = path.pattern, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        case "special":
            guard let kind = path.value?.kind, !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if let subpath = path.value?.subpath, !subpath.isEmpty { return "\(kind): \(subpath)" }
            return kind
        default: return nil
        }
    }

    private static func needsPrettyJSONValue(_ value: Any?) -> Bool {
        switch value {
        case let text as String:
            return text.contains("\n") || text.contains("\"")
        case let dict as [String: Any]:
            if dict.count > 1 { return true }
            return dict.values.contains { $0 is [String: Any] || $0 is [Any] || ($0 as? String)?.contains("\n") == true }
        case let array as [Any]:
            return array.count > 3 || array.contains { $0 is [String: Any] || $0 is [Any] || ($0 as? String)?.contains("\n") == true }
        default:
            return false
        }
    }

    private static func looksLikeJSON(_ text: String) -> Bool { text.hasPrefix("{") || text.hasPrefix("[") }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
