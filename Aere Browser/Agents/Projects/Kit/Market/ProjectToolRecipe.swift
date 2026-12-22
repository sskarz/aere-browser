//
//  ProjectToolRecipe.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22, Sanskar's pick "Add once, for every agent") How an MCP server that came in a plugin is
//  started: the plugin's own words, with its blanks still in them.
//
//  A plugin writes `${NAME}` where something of the person's goes (a key), and `${CLAUDE_PLUGIN_ROOT}` where its own files
//  are. Aere fills those in when the server starts, so the recipe that is saved never holds a key. What can be filled in is
//  what Claude Code and Codex document for a plugin's `.mcp.json`; anything else stays as it is written.
//

import AereAgentKit
import Foundation

nonisolated struct ProjectToolRecipe: Codable, Equatable, Sendable {
    /// A program (with its arguments, environment, and the folder of the plugin's it starts in)…
    var command: String?
    var arguments: [String] = []
    var environment: [String: String] = [:]
    /// From the plugin's folder: "" is the plugin's folder itself; nil: it doesn't say.
    var folder: String?
    /// …or a web address with its headers.
    var url: String?
    var headers: [String: String] = [:]

    /// Where the plugin's files are, and where it may keep its own.
    struct Places: Equatable, Sendable {
        var root: String
        var data: String
    }

    private static let rootNames: Set<String> = ["CLAUDE_PLUGIN_ROOT", "PLUGIN_ROOT", "extensionPath"]
    private static let dataNames: Set<String> = ["CLAUDE_PLUGIN_DATA", "PLUGIN_DATA"]
    private static let projectNames: Set<String> = ["CLAUDE_PROJECT_DIR", "workspaceFolder", "workspacePath"]

    /// What every Mac has a value for.
    private static func ownValue(_ name: String) -> String? {
        switch name {
        case "HOME", "PWD": NSHomeDirectory()
        case "USER", "LOGNAME": NSUserName()
        case "TMPDIR": NSTemporaryDirectory()
        case "SHELL": "/bin/zsh"
        case "LANG": "en_US.UTF-8"
        case "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"
        default: nil
        }
    }

    /// "${CLAUDE_PLUGIN_ROOT}/app" and "./app" as "/app", "./app"; nil for one that isn't in the plugin's folder.
    static func inPlugin(_ folder: String) -> String? {
        for name in rootNames where folder.hasPrefix("${\(name)}") { return String(folder.dropFirst(name.count + 3)) }
        return folder.hasPrefix("/") || folder.hasPrefix("~") || folder.contains("${") ? nil : folder
    }

    var isWeb: Bool { url != nil }

    /// Everything a blank can be in.
    private var texts: [String] {
        [command, url].compactMap { $0 } + arguments + environment.sorted { $0.key < $1.key }.map(\.value)
            + headers.sorted { $0.key < $1.key }.map(\.value)
    }

    /// The names of the keys the person has to give, in the order they are used. One the plugin has a value for isn't asked for.
    var keyNames: [String] {
        var names: [String] = []
        for text in texts {
            for blank in Self.blanks(in: text) where blank.fallback == nil && !blank.isPlace && !names.contains(blank.name) { names.append(blank.name) }
        }
        return names
    }

    /// The blanks in where its address leads (not in its path or what follows): an address of the person's own, not a key.
    var addressNames: Set<String> {
        guard let url else { return [] }
        let start = url.range(of: "://")?.upperBound ?? url.startIndex
        let end = url[start...].firstIndex { "/?#".contains($0) } ?? url.endIndex
        return Set(Self.blanks(in: String(url[..<end])).filter { $0.fallback == nil && !$0.isPlace }.map(\.name))
    }

    /// Whose server it is; nil when the person says that, or for a program.
    var host: String? {
        guard let url, addressNames.isEmpty else { return nil }
        return URL(string: Self.filled(url, keys: [:], places: nil))?.host()
    }

    /// For the person: "npx -y some-server", "https://mcp.example.com/mcp".
    var target: String {
        url ?? ([command ?? ""] + arguments).map(AgentToolsDraft.shellQuoted).joined(separator: " ")
    }

    /// What to start. Nil: it can't be (an address that isn't one, or not over https).
    func launch(keys: [String: String], places: Places?, searchPath: String?) -> ProjectToolLaunch? {
        let keys = keys.merging(searchPath.map { ["PATH": $0] } ?? [:]) { own, _ in own }
        func fill(_ text: String) -> String { Self.filled(text, keys: keys, places: places) }
        if let url {
            guard let address = URL(string: fill(url)), ProjectToolLaunch.isWebAddress(address), ProjectToolLaunch.mayReach(address) else { return nil }
            return .web(url: address, headers: headers.mapValues(fill))
        }
        guard var command = command.map(fill), !command.isEmpty else { return nil }
        var start: String?
        if let folder {
            guard let places, let inside = Self.path(folder, in: places.root) else { return nil }
            start = inside
        }
        // "./server" is the plugin's own program: from the folder it starts in, else from the plugin's.
        if !command.hasPrefix("/"), command.contains("/") {
            if command.hasPrefix("~/") {
                command = NSHomeDirectory() + command.dropFirst(1)
            } else {
                guard let places, let program = Self.path(command, in: start ?? places.root, notOutside: places.root) else { return nil }
                command = program
            }
        }
        var environment = environment.mapValues(fill)
        if let places {
            environment["CLAUDE_PLUGIN_ROOT"] = places.root
            environment["CLAUDE_PLUGIN_DATA"] = places.data
        }
        return .program(command: command, arguments: arguments.map(fill), environment: environment, searchPath: searchPath, folder: start)
    }

    /// `path` inside `folder`, or nil when it leads out of `root` (`folder` itself when not named).
    static func path(_ path: String, in folder: String, notOutside root: String? = nil) -> String? {
        let root = URL(fileURLWithPath: root ?? folder, isDirectory: true).standardizedFileURL.path
        let whole = URL(fileURLWithPath: folder + "/" + path).standardizedFileURL.path
        return whole == root || whole.hasPrefix(root + "/") ? whole : nil
    }

    // MARK: Blanks

    struct Blank: Equatable {
        var name: String
        /// `${NAME:-this}`
        var fallback: String?
        /// Aere has it: nobody is asked.
        var isPlace: Bool
        fileprivate var range: Range<String.Index>
    }

    /// Each `${…}` that Aere can fill in.
    static func blanks(in text: String) -> [Blank] {
        var found: [Blank] = []
        var rest = text.startIndex
        while let open = text.range(of: "${", range: rest..<text.endIndex), let close = text.range(of: "}", range: open.upperBound..<text.endIndex) {
            rest = close.upperBound
            var name = String(text[open.upperBound..<close.lowerBound]), fallback: String?
            if let mark = name.range(of: ":-") {
                fallback = String(name[mark.upperBound...])
                name = String(name[..<mark.lowerBound])
            }
            // (Claude Code's own settings of a plugin.)
            for prefix in ["user_config.", "env:"] where name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
            guard name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { continue }
            let isPlace = rootNames.contains(name) || dataNames.contains(name) || projectNames.contains(name) || ownValue(name) != nil
            found.append(Blank(name: name, fallback: fallback, isPlace: isPlace, range: open.lowerBound..<close.upperBound))
        }
        return found
    }

    static func filled(_ text: String, keys: [String: String], places: Places?) -> String {
        var text = text
        for blank in blanks(in: text).reversed() {
            let value: String? = if rootNames.contains(blank.name) { places?.root } else if dataNames.contains(blank.name) { places?.data }
                // It starts outside the project (see `HelperProjectTool`), and works for all of its chats.
                else if projectNames.contains(blank.name) { NSHomeDirectory() }
                else { keys[blank.name].flatMap { $0.isEmpty ? nil : $0 } ?? ownValue(blank.name) ?? blank.fallback }
            if let value { text.replaceSubrange(blank.range, with: value) }
        }
        return text
    }
}
