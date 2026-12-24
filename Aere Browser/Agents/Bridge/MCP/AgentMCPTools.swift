//
//  AgentMCPTools.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) The tool list the bridge offers (MCP `tools/list`, the command line's commands): the 12
//  browser tools named like Anthropic's browser toolset, then batch, console, network, inspect, handoff and run. One-line
//  descriptions and terse JSON Schemas whose property names are exactly `AgentStep`'s coding keys (plus the bridge's
//  `inline` on read / screenshot), so a call's arguments decode straight into an `AgentStep`. (2026-12-12) Then the
//  user-context tools browser, page and history: the agent looks up what the user has open, reads or visited instead
//  of the Agent pane sending it with a message. Budget (docs): the 12 ≤ 1,500 tokens, all 21 ≤ 2,300 (they measured
//  ≈ 1,808), tokens estimated as compact JSON bytes / 3.5.
//  (2026-12-17, lean agent tools PR 2) `tools/list` offers only two browser tools, like Ardia's: `browser_script` (a
//  script whose `aere.*` calls are the commands, run by `aere script`) and `browser_act` (one command in the command
//  line's grammar, parsed by `AgentBridgeCLI.parse`, so MCP and the CLI can't drift apart). The 21 tools above are no
//  longer listed but still answer `tools/call` for one release (hidden aliases), so chats started before keep working.
//

import Foundation

nonisolated enum AgentMCPTools {
    static let core: [AgentTool] = [.navigate, .read, .find, .click, .type, .fill, .select, .key, .scroll, .wait, .tabs, .screenshot]
    static let extra: [AgentTool] = [.batch, .console, .network, .inspect, .handoff, .run, .hover, .drag]
    /// (2026-12-12) The user's own context.
    static let user: [AgentTool] = [.browser, .page, .history]
    static var all: [AgentTool] { core + extra + user }

    static let scriptTool = "browser_script"
    static let actTool = "browser_act"
    /// What `tools/list` offers (the 21 above answer `tools/call` too, unlisted).
    static let listedNames = [scriptTool, actTool]
    /// `browser_script`'s time limit, seconds: under Codex's default 60 s MCP tool timeout (the helper's own default,
    /// from a shell, is 90).
    static let scriptTimeout: Double = 50
    static let maxScriptTimeout: Double = 600

    /// Which browser: another Mac's of the user's (docs/features/your-machines.md). Only in chats that have one.
    static let onKey = "on"

    /// The two listed browser tools. `otherMacs`: those whose browser the chat may use too.
    static func definitions(otherMacs: [String] = []) -> [[String: Any]] {
        guard !otherMacs.isEmpty else { return ownDefinitions() }
        let names = otherMacs.prefix(4).map { AgentUntrustedText.line($0, limit: 60) }.joined(separator: ", ")
        return ownDefinitions().map { definition in
            var definition = definition
            guard var schema = definition["inputSchema"] as? [String: Any], var properties = schema["properties"] as? [String: Any] else { return definition }
            properties[onKey] = ["type": "string", "description": "only to show the user a page on their other Mac: \(names)"]
            schema["properties"] = properties
            definition["inputSchema"] = schema
            return definition
        }
    }

    private static func ownDefinitions() -> [[String: Any]] {
        [
            [
                "name": scriptTool,
                "description": "Run JavaScript whose aere.* calls are Aere's commands, in order: "
                    + "aere.navigate(url), aere.read() (the whole page), aere.read(\"main\"), aere.rows() (a table or CSV as objects), "
                    + "aere.click(ref), aere.type(ref, text, {submit: true}), aere.fill({ref: value}) (lists and checkboxes too), "
                    + "aere.find(words), aere.wait(\"text\", \"Done\"), aere.drag(ref, onto, {after: true}), … A ref, or "
                    + "a name, which outlasts a reload or redraw: "
                    + "aere.click('button \"Edit\" in \"Order 7\"'). Calls return text and throw on failure. Only what you "
                    + "print() or return comes back.",
                "inputSchema": ["type": "object",
                                "properties": ["code": string, "timeout": ["type": "number", "description": "seconds, default 50"]] as [String: Any],
                                "required": ["code"]] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true],
            ],
            [
                "name": actTool,
                "description": "Run one Aere command: navigate, read, rows, find, click, type, fill, select, key, scroll, hover, "
                    + "drag, wait, tabs, screenshot, console, network, inspect, handoff, browser, page, history; help lists their "
                    + "arguments. navigate returns the page.",
                "inputSchema": ["type": "object",
                                "properties": ["command": ["type": "string", "description": "e.g. click"],
                                               "args": ["type": "array", "items": string, "description": "e.g. [\"b7\"]"] as [String: Any],
                                               "tab": string, "inline": bool] as [String: Any],
                                "required": ["command"]] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true],
            ],
        ]
    }

    /// `browser_act`'s arguments as a command line: `command` (a word, or a whole line when `args` is missing) and its
    /// `args`, with `tab` as `--tab=` before them. Throws `invalidArguments`.
    static func actArgv(_ arguments: [String: Any]) throws -> [String] {
        guard let command = (arguments["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else {
            throw AgentError(code: .invalidArguments, message: "browser_act needs a command, e.g. {\"command\":\"click\",\"args\":[\"b7\"]}.",
                             nextStep: "Call browser_act with command \"help\" for the list.")
        }
        var words: [String]
        if let raw = arguments["args"] {
            guard let list = raw as? [Any] else {
                throw AgentError(code: .invalidArguments, message: "browser_act: args is a list of strings.", nextStep: nil)
            }
            words = [command]
            for item in list {
                switch item {
                case let text as String: words.append(text)
                case let number as NSNumber where CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID(): words.append(number.stringValue)
                default: throw AgentError(code: .invalidArguments, message: "browser_act: args is a list of strings.", nextStep: nil)
                }
            }
        } else {
            words = try commandWords(command)
        }
        if let tab = arguments["tab"] as? String, !tab.isEmpty { words.insert("--tab=" + tab, at: 1) }
        return words
    }

    /// A command line split into words: spaces separate, "…" and '…' quote, a backslash escapes the next character
    /// (outside single quotes).
    static func commandWords(_ line: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                inWord = true
            } else if character == "\\", quote != "'" {
                escaped = true
                inWord = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inWord = true
            } else if character.isWhitespace {
                if inWord { words.append(current) }
                current = ""
                inWord = false
            } else {
                current.append(character)
                inWord = true
            }
        }
        guard quote == nil, !escaped else {
            throw AgentError(code: .invalidArguments, message: "browser_act: the command has an unclosed quote.",
                             nextStep: "Pass the arguments as args, a list of strings.")
        }
        if inWord { words.append(current) }
        return words
    }

    private static let string: [String: Any] = ["type": "string"]
    private static let bool: [String: Any] = ["type": "boolean"]
    private static let number: [String: Any] = ["type": "number"]
    private static let integer: [String: Any] = ["type": "integer"]

    static func description(_ tool: AgentTool) -> String {
        switch tool {
        case .navigate: "Open a URL in your tab (newTab for another)."
        case .read: "Snapshot the page as text with refs like b7; ref narrows (an L ref unfolds a list), mode picks detail."
        case .find: "Find elements matching words; returns refs, or the collapsed toggle hiding a match."
        case .click: "Click an element by ref; double clicks twice."
        case .hover: "Rest the pointer on an element."
        case .drag: "Drag an element (ref) onto another (to), or before / after it (place)."
        case .type: "Type text into a field; submit presses Enter, append adds to the end, replace names the words to change."
        case .fill: "Fill several fields at once."
        case .select: "Choose options (or files) of a select / file input."
        case .key: "Press a key, e.g. Enter, Escape, Meta+A."
        case .scroll: "Scroll the page or an element."
        case .wait: "Wait for navigation, quiet, text, ref or time."
        case .tabs: "List your tabs."
        case .screenshot: "Picture of the page or an element; boxes numbers refs."
        case .batch: #"Run steps in order on one tab; one diff back. A step is a tool's arguments plus "tool", e.g. {"tool":"click","ref":"b7"}."#
        case .console: "Console log since a sequence number."
        case .network: "Network log since a sequence number."
        case .inspect: "Developer details of an element."
        case .handoff: "Ask the user to take over (log in, CAPTCHA), then continue."
        case .run: "Run JavaScript in Aere's agent world (needs the user's permission)."
        case .browser: "What the user has open: their front tab, its window's other tabs and any selected text."
        case .page: "Text of the page the user is looking at (Aere asks the user first)."
        case .history: "Search the user's browsing history by words (Aere asks the user first)."
        }
    }

    /// `properties`, `required` of a tool's input schema.
    static func schema(_ tool: AgentTool) -> (properties: [String: Any], required: [String]) {
        switch tool {
        case .navigate: (["url": string, "newTab": bool, "tab": string], ["url"])
        case .read: (["ref": string, "mode": ["enum": AgentSnapshotMode.allCases.map(\.rawValue)], "inline": bool, "tab": string], [])
        case .find: (["query": string, "tab": string], ["query"])
        case .click: (["ref": string, "double": bool, "tab": string], ["ref"])
        case .hover: (["ref": string, "tab": string], ["ref"])
        case .drag: (["ref": string, "to": string, "place": ["enum": ["before", "after"]], "tab": string], ["ref", "to"])
        case .type: (["ref": string, "text": string, "submit": bool, "append": bool, "replace": string, "tab": string], ["ref", "text"])
        case .fill: (["fields": ["type": "array", "items": ["type": "object", "properties": ["ref": string, "value": string]]],
                      "tab": string], ["fields"])
        case .select: (["ref": string, "values": ["type": "array", "items": string], "tab": string], ["ref", "values"])
        case .key: (["key": string, "tab": string], ["key"])
        case .scroll: (["direction": ["enum": ["up", "down", "left", "right"]], "ref": string, "amount": number, "tab": string],
                       ["direction"])
        case .wait: (["wait": ["type": "object", "properties": ["kind": ["enum": ["navigation", "quiet", "text", "ref", "time"]],
                                                                 "value": string]],
                      "timeout": number, "tab": string], ["wait"])
        case .tabs: ([:], [])
        case .screenshot: (["ref": string, "boxes": bool, "inline": bool, "tab": string], [])
        case .batch: (["steps": ["type": "array", "items": ["type": "object", "properties": ["tool": string], "required": ["tool"]]],
                       "tab": string], ["steps"])
        case .console, .network: (["since": integer, "tab": string], [])
        case .inspect: (["ref": string, "tab": string], ["ref"])
        case .handoff: (["tab": string], [])
        case .run: (["js": string, "tab": string], ["js"])
        case .browser, .page: ([:], [])
        case .history: (["query": string, "limit": integer], [])
        }
    }

    static func definition(_ tool: AgentTool) -> [String: Any] {
        let (properties, required) = schema(tool)
        var input: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { input["required"] = required }
        return [
            "name": tool.rawValue,
            "description": description(tool),
            "inputSchema": input,
            "annotations": ["readOnlyHint": tool.isReadOnly, "destructiveHint": !tool.isReadOnly, "openWorldHint": true],
        ]
    }

    /// The old one-tool-per-command definitions (no longer listed; tests and the permission card's words use them).
    static func definitions(_ tools: [AgentTool]) -> [[String: Any]] { tools.map(definition) }

    /// Compact JSON bytes / 3.5, rounded up (the budget's estimate).
    static func estimatedTokens(_ object: Any) -> (bytes: Int, tokens: Int) {
        let bytes = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]).count) ?? 0
        return (bytes, Int((Double(bytes) / 3.5).rounded(.up)))
    }

    /// `AgentStep`'s coding keys (what a step may carry).
    static let stepKeys: Set<String> = ["tool", "tab", "ref", "url", "text", "submit", "fields", "values", "key", "direction",
                                        "amount", "wait", "timeout", "query", "mode", "boxes", "since", "js", "newTab", "steps",
                                        "limit", "double", "to", "place", "append", "replace"]
    static let batchStepExample = #"{"tool":"click","ref":"b7"}"#

    /// One `batch` step as an `AgentStep` (#1553). A step is that tool's arguments plus `"tool"`; the shapes agents
    /// reach for first are taken too, because each has one meaning: `{"click":{"ref":"b7"}}`, a `type` / `name` /
    /// `action` / `command` key in place of `tool`, the arguments wrapped in `args` / `arguments` / `input` / `params` /
    /// `parameters`, and `value` for type's `text` or select's `values`. Anything else unknown is refused with the
    /// step's number: a key the decoder used to drop made a silent no-op step (a real Codex run "filled" nothing and
    /// never pressed Save).
    static func batchStep(_ raw: Any, index: Int) throws -> AgentStep {
        let label = "batch: step \(index + 1)"
        func refuse(_ message: String) -> AgentError {
            AgentError(code: .invalidArguments, message: "\(label) \(message)",
                       nextStep: "Give each step its tool's arguments plus \"tool\", e.g. \(batchStepExample).")
        }
        guard var object = raw as? [String: Any] else { throw refuse("isn't an object.") }
        if object["tool"] == nil {
            for alias in ["type", "name", "action", "command"] {
                if let name = object[alias] as? String, AgentTool(rawValue: name) != nil {
                    object.removeValue(forKey: alias)
                    object["tool"] = name
                    break
                }
            }
        }
        if object["tool"] == nil, object.count == 1, let only = object.first, AgentTool(rawValue: only.key) != nil {
            guard let inner = only.value as? [String: Any] else { throw refuse("\(only.key) needs its arguments as an object.") }
            object = inner
            object["tool"] = only.key
        }
        for wrapper in ["args", "arguments", "input", "params", "parameters"] {
            guard let inner = object[wrapper] as? [String: Any] else { continue }
            object.removeValue(forKey: wrapper)
            for (key, value) in inner where object[key] == nil { object[key] = value }
        }
        object.removeValue(forKey: "inline")
        guard let name = object["tool"] as? String else { throw refuse("has no \"tool\".") }
        guard let tool = AgentTool(rawValue: name) else { throw refuse("names no tool: \(name).") }
        if tool == .batch { throw refuse("is a batch; batches don't nest.") }
        if let value = object["value"] {
            if tool == .type, object["text"] == nil, let text = value as? String {
                object["text"] = text
                object.removeValue(forKey: "value")
            } else if tool == .select, object["values"] == nil {
                if let text = value as? String { object["values"] = [text] } else { object["values"] = value }
                object.removeValue(forKey: "value")
            }
        }
        let unknown = Set(object.keys).subtracting(stepKeys).sorted()
        if !unknown.isEmpty { throw refuse("(\(name)) has unknown \(unknown.count == 1 ? "key" : "keys") \(unknown.joined(separator: ", ")).") }
        object.removeValue(forKey: "tool")
        do {
            return try step(tool: tool, arguments: object).step
        } catch let error as AgentError {
            throw AgentError(code: error.code, message: "\(label): \(error.message)", nextStep: error.nextStep)
        }
    }

    /// A call's arguments as an `AgentStep` (`inline` is the bridge's and is taken out). Throws `invalidArguments`.
    static func step(tool: AgentTool, arguments: [String: Any]) throws -> (step: AgentStep, inline: Bool) {
        var object = arguments
        let inline = object.removeValue(forKey: "inline") as? Bool ?? false
        if tool == .batch {
            guard let steps = object["steps"] as? [Any] else {
                throw AgentError(code: .invalidArguments, message: "batch needs steps (an array).",
                                 nextStep: "Give each step its tool's arguments plus \"tool\", e.g. \(batchStepExample).")
            }
            let parsed = try steps.enumerated().map { try batchStep($0.element, index: $0.offset) }
            object["steps"] = [Any]()
            var whole = try decode(tool: .batch, object: object)
            whole.steps = parsed
            return (whole, inline)
        }
        return (try decode(tool: tool, object: object), inline)
    }

    private static func decode(tool: AgentTool, object arguments: [String: Any]) throws -> AgentStep {
        var object = arguments
        object["tool"] = tool.rawValue
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            throw AgentError(code: .invalidArguments, message: "The arguments aren't JSON.", nextStep: nil)
        }
        do {
            return try JSONDecoder().decode(AgentStep.self, from: data)
        } catch let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context),
                let DecodingError.dataCorrupted(context) {
            let path = context.codingPath.map(\.stringValue).filter { !$0.isEmpty }.joined(separator: ".")
            throw AgentError(code: .invalidArguments, message: "\(tool.rawValue): bad value for \(path.isEmpty ? "the arguments" : path).",
                             nextStep: "Check the tool's input schema.")
        } catch let DecodingError.keyNotFound(key, context) {
            let path = (context.codingPath.map(\.stringValue) + [key.stringValue]).filter { !$0.isEmpty }.joined(separator: ".")
            throw AgentError(code: .invalidArguments, message: "\(tool.rawValue): \(path) is missing.",
                             nextStep: "Check the tool's input schema.")
        } catch {
            throw AgentError(code: .invalidArguments, message: "\(tool.rawValue): \(error.localizedDescription)",
                             nextStep: "Check the tool's input schema.")
        }
    }
}
