//
//  AgentPaneToolText.swift
//  Aere Browser
//
//  (Friendly steps, 2026-12-16) Tool calls in plain words. Sanskar found the trail too literal for normal people
//  ("Run  ls -la ~/Desktop"); Claude Code shows a sentence over each call instead. Aere asks nothing extra of any
//  agent (no injected prompt, no changed harness): the sentence comes from what every harness already sends.
//    1. The agent's own words for the step (`AgentChatToolCall.summary`, a shell call's `description`), put in the
//       step's tense: "Show working tree status" reads "Showing working tree status" while it runs, "Showed …" after.
//    2. Otherwise Aere's own reading of the call's kind, title, paths and input: "Read Package.swift", "Searched for
//       “TODO”", "Visited apple.com", "Listed files" (from `ls -la`), "Ran a command".
//  The call as the agent sent it is kept: faint after a command's sentence, and in the step's details.
//

import AereAgentKit
import Foundation

/// One step as a sentence for people.
enum AgentPaneToolText {
    /// A verb in its three forms ("run": "Run", "Running", "Ran").
    struct Verb: Equatable {
        let base: String
        let ing: String
        let past: String
    }

    /// A sentence: a verb (put in the step's tense) and the rest, or text shown as it is.
    struct Phrase: Equatable {
        var verb: Verb?
        var rest: String

        func text(for call: AgentChatToolCall) -> String {
            guard call.waitsForPermission || call.wasRefused else { return text(for: call.status) }
            guard let verb else { return AgentPaneToolText.asked(text(for: call.status), call) }
            // (Permissions) It runs only once the person says yes, and after a no it never did.
            let start = (call.wasRefused ? "Didn't " : "Waiting to ") + verb.base.lowercased()
            return AgentPaneToolText.capitalized(rest.isEmpty ? start : start + " " + rest)
        }

        func text(for status: AgentChatToolStatus) -> String {
            guard let verb else { return AgentPaneToolText.capitalized(rest) }
            let word: String
            switch status {
            case .pending, .inProgress: word = verb.ing
            case .completed: word = verb.past
            case .failed: word = "Couldn't " + verb.base.lowercased()
            }
            // (Play-test) "List files, show the name and check disk space": every verb of the list in the tense.
            let tail = status == .failed ? rest : AgentPaneToolText.laterVerbs(in: rest, status: status)
            let line = tail.isEmpty ? word : word + " " + tail
            return AgentPaneToolText.capitalized(line)
        }
    }

    /// (Permissions) A step whose words have no verb to put in another form. (Whether a plan was approved is the answer's business.)
    static func asked(_ words: String, _ call: AgentChatToolCall) -> String {
        guard call.plan == nil else { return words }
        return call.waitsForPermission ? "Waiting for you: \(words)" : call.wasRefused ? "Didn't run: \(words)" : words
    }

    /// `rest` with each known verb that starts a later part of a list (after ", ", "and ", "then ") put in the tense.
    static func laterVerbs(in rest: String, status: AgentChatToolStatus) -> String {
        guard rest.contains(",") || rest.contains(" and ") || rest.contains(" then ") else { return rest }
        var words = rest.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for i in words.indices where i > 0 {
            let before = words[i - 1].lowercased()
            let afterComma = words[i - 1].hasSuffix(",") || (i > 1 && words[i - 2].hasSuffix(",") && (before == "and" || before == "then"))
            guard afterComma || before == "and" || before == "then" || before == "&" else { continue }
            let word = words[i].lowercased()
            // (Review) After a bare "and", a word that is as often a noun or adjective ("disk usage and open ports")
            // keeps its form; after a comma it starts a new step of the list.
            if !afterComma, nounLike.contains(word) { continue }
            guard let verb = verbs[word] else { continue }
            let form = status == .completed ? verb.past : verb.ing
            words[i] = words[i].first?.isUppercase == true ? capitalized(form) : form
        }
        return words.joined(separator: " ")
    }

    /// Verbs that are as often nouns or adjectives.
    static let nounLike: Set<String> = ["open", "set", "list", "test", "check", "use", "view", "watch", "count", "sort",
                                        "change", "update", "run", "stop", "start", "build", "format", "search", "look",
                                        "print", "push", "pull", "review", "kill", "load", "save", "fix", "copy", "stage",
                                        "pack", "lint", "try", "wait", "move"]

    /// Titles some harnesses give a step before they know what it is (Claude Code's first report of a shell call or a
    /// new file); they read as the kind's own sentence until the real title comes.
    static let placeholderTitles: Set<String> = ["terminal", "preparing file…", "preparing file...", "read file", "tool", "edit", "fetch"]

    // MARK: Verbs

    /// Verbs a step's description often starts with ("List", "Show", "Check"…). Words not here leave the agent's
    /// sentence as it wrote it.
    static let verbs: [String: Verb] = {
        let table: [(String, String, String)] = [
            ("add", "adding", "added"), ("analyze", "analyzing", "analyzed"), ("apply", "applying", "applied"),
            ("build", "building", "built"), ("change", "changing", "changed"), ("check", "checking", "checked"),
            ("clean", "cleaning", "cleaned"), ("clone", "cloning", "cloned"), ("commit", "committing", "committed"),
            ("compare", "comparing", "compared"), ("compile", "compiling", "compiled"), ("confirm", "confirming", "confirmed"),
            ("copy", "copying", "copied"), ("count", "counting", "counted"), ("create", "creating", "created"),
            ("delete", "deleting", "deleted"), ("download", "downloading", "downloaded"), ("edit", "editing", "edited"),
            ("extract", "extracting", "extracted"), ("fetch", "fetching", "fetched"), ("find", "finding", "found"),
            ("fix", "fixing", "fixed"), ("format", "formatting", "formatted"), ("generate", "generating", "generated"),
            ("get", "getting", "got"), ("inspect", "inspecting", "inspected"), ("install", "installing", "installed"),
            ("kill", "killing", "killed"), ("launch", "launching", "launched"), ("lint", "linting", "linted"),
            ("list", "listing", "listed"), ("load", "loading", "loaded"), ("locate", "locating", "located"),
            ("look", "looking", "looked"), ("make", "making", "made"), ("move", "moving", "moved"),
            ("open", "opening", "opened"), ("pack", "packing", "packed"), ("unpack", "unpacking", "unpacked"), ("print", "printing", "printed"), ("pull", "pulling", "pulled"),
            ("push", "pushing", "pushed"), ("read", "reading", "read"), ("remove", "removing", "removed"),
            ("rename", "renaming", "renamed"), ("restart", "restarting", "restarted"), ("review", "reviewing", "reviewed"),
            ("run", "running", "ran"), ("save", "saving", "saved"), ("search", "searching", "searched"),
            ("see", "seeing", "saw"), ("set", "setting", "set"), ("show", "showing", "showed"),
            ("sort", "sorting", "sorted"), ("stage", "staging", "staged"), ("start", "starting", "started"), ("stop", "stopping", "stopped"),
            ("switch", "switching", "switched"), ("test", "testing", "tested"), ("try", "trying", "tried"),
            ("update", "updating", "updated"), ("upgrade", "upgrading", "upgraded"), ("use", "using", "used"),
            ("verify", "verifying", "verified"), ("view", "viewing", "viewed"), ("visit", "visiting", "visited"),
            ("wait", "waiting", "waited"), ("watch", "watching", "watched"), ("write", "writing", "wrote"),
        ]
        return Dictionary(uniqueKeysWithValues: table.map { ($0.0, Verb(base: $0.0, ing: $0.1, past: $0.2)) })
    }()

    static func verb(_ base: String) -> Verb { verbs[base] ?? Verb(base: base, ing: base + "ing", past: base + "ed") }

    // MARK: The sentence

    /// The step as a sentence in its tense.
    static func line(for call: AgentChatToolCall) -> String {
        AgentAttentionCaption.singleLine(phrase(for: call).text(for: call), limit: 160)
    }

    /// The call as the agent sent it, when the sentence hides it (a command, an unusual title); nil when the sentence
    /// already says it.
    static func literal(for call: AgentChatToolCall) -> String? {
        let raw = AgentAttentionCaption.singleLine(call.title, limit: 300)
        guard !placeholderTitles.contains(raw.lowercased()) else { return nil }
        let title = call.kind == "execute" ? shellCommand(raw) : raw
        guard !title.isEmpty else { return nil }
        let shown = line(for: call)
        if call.kind != "execute", shown == capitalized(AgentAttentionCaption.singleLine(AgentAttentionCaption.withoutMarks(title), limit: 160)) { return nil }
        return shown.caseInsensitiveCompare(title) == .orderedSame || shown.hasSuffix(title) ? nil : title
    }

    static func phrase(for call: AgentChatToolCall) -> Phrase {
        // (Review) Only a shell or task step's `description` says what the step is for; another tool's (an issue's
        // body for a tracker's "create issue") is its content.
        if call.kind == "execute" || call.kind == "think",
           let summary = call.summary.map({ AgentAttentionCaption.singleLine($0, limit: 160) }), !summary.isEmpty {
            return described(summary)
        }
        // (Project tools) "Used Discord: send message".
        if let words = ProjectToolNames.words(for: call) { return Phrase(verb: verb("use"), rest: words) }
        let fullTitle = AgentAttentionCaption.singleLine(call.title, limit: 300)
        let title = placeholderTitles.contains(fullTitle.lowercased()) ? "" : fullTitle
        // The input is parsed only for the kinds that read it (it can be 4 KB of JSON).
        func input() -> [String: Any] { call.detail.flatMap { AgentPanePermissionText.jsonObject(in: $0) } ?? [:] }
        // (OpenCode) It calls MCP tools from code of its own, all under one name: the code says whose they are.
        if title.lowercased() == "execute", let code = string(input(), ["code"]) {
            return code.range(of: #"\baere[_.]\w+\s*\("#, options: .regularExpression) == nil
                ? Phrase(verb: verb("run"), rest: "a script") : Phrase(verb: verb("use"), rest: "Aere’s tools")
        }
        // Tools of the agents' own that come with their raw names: Antigravity's question, Claude Code's look for a tool.
        switch title.lowercased() {
        case "ask_question", "run ask_question": return Phrase(verb: verb("ask"), rest: "you a question")
        case "toolsearch": return Phrase(verb: verb("search"), rest: "for tools")
        default: break
        }
        switch call.kind {
        case "read":
            return file(call, title: title, verb: "read", dropping: ["read "], fallback: "a file")
        case "edit":
            let lower = title.lowercased()
            let base = lower.hasPrefix("write ") || lower.hasPrefix("create ") ? "write" : "edit"
            return file(call, title: title, verb: base, dropping: ["edit ", "write ", "create ", "change "], fallback: "files")
        case "delete":
            return file(call, title: title, verb: "delete", dropping: ["delete "], fallback: "files")
        case "move":
            return file(call, title: title, verb: "move", dropping: ["move "], fallback: "files")
        case "search":
            if let query = string(input(), ["pattern", "query", "glob", "regex"]) ?? quoted(title) {
                return Phrase(verb: verb("search"), rest: "for “\(AgentAttentionCaption.singleLine(query, limit: 60))”")
            }
            return Phrase(verb: verb("search"), rest: "files")
        case "fetch":
            return web(title, input: input())
        case "execute":
            // (Antigravity) Its MCP calls come as "execute" titled "MCP Tool <name>".
            if title.lowercased().hasPrefix("mcp tool ") { return mcp(title) }
            return command(title)
        case "think":
            return title.isEmpty ? Phrase(verb: nil, rest: "Thought it over") : words(title)
        case "mcp":
            return mcp(title)
        case "switch_mode" where call.plan != nil:
            // (No verb: whether it was approved is the answer's business.)
            return Phrase(verb: nil, rest: call.plan.flatMap { AgentPanePlanText.title($0) }.map { "Plan: \($0)" } ?? "Plan")
        case "switch_mode":
            return title.isEmpty ? Phrase(verb: verb("switch"), rest: "modes") : Phrase(verb: nil, rest: title)
        default:
            if title.lowercased().hasPrefix("mcp__") || title.lowercased().hasPrefix("mcp tool ") { return mcp(title) }
            return title.isEmpty ? Phrase(verb: verb("use"), rest: "a tool") : words(title)
        }
    }

    /// The agent's own words, such as its question ("Which **lamp**…"), without the marks of formatting.
    private static func words(_ title: String) -> Phrase { Phrase(verb: nil, rest: AgentAttentionCaption.withoutMarks(title)) }

    /// The agent's own sentence: its first word put in tense when it's a verb Aere knows.
    static func described(_ summary: String) -> Phrase {
        let words = summary.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = words.first, let verb = knownVerb(first) else { return Phrase(verb: nil, rest: summary) }
        return Phrase(verb: verb, rest: words.count > 1 ? words[1] : "")
    }

    /// A verb Aere knows, from its base form or its "-s" form ("Lists", "Fetches", "Copies": OpenCode's style).
    static func knownVerb(_ word: String) -> Verb? {
        let lower = word.lowercased()
        if let verb = verbs[lower] { return verb }
        if lower.hasSuffix("ies"), let verb = verbs[String(lower.dropLast(3)) + "y"] { return verb }
        if lower.hasSuffix("es"), let verb = verbs[String(lower.dropLast(2))] { return verb }
        if lower.hasSuffix("s"), let verb = verbs[String(lower.dropLast())] { return verb }
        return nil
    }

    /// The file a step touches (its paths, or its title without the verb, cut to the last part of the path: "Read
    /// /a/b/File.swift (1 - 40)" → "File.swift"); several read "3 files". A title that is already a sentence of the
    /// harness's own, with no path, is kept whole (`keep`).
    private static func file(_ call: AgentChatToolCall, title: String, verb base: String, dropping prefixes: [String],
                             fallback: String) -> Phrase {
        let paths = call.paths.isEmpty ? call.diffs.map(\.path) : call.paths
        let distinct = Set(paths.filter { !$0.isEmpty })
        if distinct.count > 1 { return Phrase(verb: verb(base), rest: "\(distinct.count) files") }
        if let path = distinct.first { return Phrase(verb: verb(base), rest: lastPart(path)) }
        var rest = title.replacingOccurrences(of: "`", with: "")
        var dropped = false
        for prefix in prefixes where rest.lowercased().hasPrefix(prefix) {
            rest.removeFirst(prefix.count)
            dropped = true
            break
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { return Phrase(verb: verb(base), rest: fallback) }
        if !dropped, rest.contains(" ") { return Phrase(verb: nil, rest: rest) }
        let first = rest.components(separatedBy: " (").first ?? rest
        return Phrase(verb: verb(base), rest: first.contains(", ") ? first : lastPart(first))
    }

    /// The last part of a path ("/a/b/File.swift" → "File.swift"; a name stays).
    static func lastPart(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        let last = (trimmed as NSString).lastPathComponent
        return AgentAttentionCaption.singleLine(last.isEmpty ? path : last, limit: 80)
    }

    private static func string(_ input: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = input[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty { return value }
        }
        return nil
    }

    /// The text between the title's first pair of quotes or backticks.
    private static func quoted(_ title: String) -> String? {
        for (open, close) in [("\"", "\""), ("“", "”"), ("`", "`"), ("'", "'")] {
            guard let start = title.range(of: open), let end = title.range(of: close, range: start.upperBound..<title.endIndex),
                  start.upperBound < end.lowerBound else { continue }
            return String(title[start.upperBound..<end.lowerBound])
        }
        return nil
    }

    /// A web step: a search ("Search: q", `Search "q"`) or a page ("Fetch https://…").
    private static func web(_ title: String, input: [String: Any]) -> Phrase {
        let lower = title.lowercased()
        if let query = string(input, ["query"]) ?? (lower.hasPrefix("search") || lower.hasPrefix("web search") ? quoted(title) ?? afterColon(title) : nil) {
            return Phrase(verb: verb("search"), rest: "the web for “\(AgentAttentionCaption.singleLine(query, limit: 60))”")
        }
        let link = string(input, ["url"]) ?? title.split(separator: " ").map(String.init).first { $0.contains("://") }
        if let link, let host = URL(string: link)?.host() {
            return Phrase(verb: verb("visit"), rest: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        return Phrase(verb: verb("look"), rest: "on the web")
    }

    private static func afterColon(_ title: String) -> String? {
        guard let colon = title.firstIndex(of: ":") else { return nil }
        let rest = title[title.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    /// An MCP tool ("mcp__github__list_issues", "github.list_issues", "MCP Tool list_issues"): "Used list issues".
    private static func mcp(_ title: String) -> Phrase {
        var name = title
        if name.lowercased().hasPrefix("mcp tool ") { name.removeFirst("mcp tool ".count) }
        if name.hasPrefix("mcp__") { name = name.components(separatedBy: "__").dropFirst(2).joined(separator: " ") }
        else if name.hasPrefix("mcp_") { name = name.components(separatedBy: "_").dropFirst(2).joined(separator: " ") }
        else if let dot = name.lastIndex(of: "."), !name.contains(" ") { name = String(name[name.index(after: dot)...]) }
        name = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? Phrase(verb: verb("use"), rest: "a tool") : Phrase(verb: verb("use"), rest: name)
    }

    // MARK: Commands

    /// A shell line without its wrapper (`/bin/zsh -lc 'ls -la'` → `ls -la`) or backticks.
    static func shellCommand(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("`"), text.hasSuffix("`"), text.count > 1 { text = String(text.dropFirst().dropLast()) }
        let words = text.split(separator: " ", maxSplits: 2).map(String.init)
        if words.count == 3, ["sh", "bash", "zsh"].contains(lastPart(words[0])), words[1].hasPrefix("-"), words[1].contains("c") {
            let inner = commands(in: words[2])
            return inner.count == 1 && inner[0].count == 1 ? inner[0][0] : words[2]
        }
        return text
    }

    /// The commands of a shell line and their words, without the quotes, which may change inside a word
    /// (`-g '"'!b'"'` in a shell's `-c`). A line that was cut may end inside a quote.
    private static func commands(in line: String) -> [[String]] {
        var out: [[String]] = [[]], word: String?, quote: Character?
        func endWord() {
            if let done = word { out[out.count - 1].append(done) }
            word = nil
        }
        var rest = line[...]
        while let next = rest.popFirst() {
            switch (next, quote) {
            case ("'", "'"), ("\"", "\""): quote = nil
            case ("'", nil), ("\"", nil):
                quote = next
                word = word ?? ""
            case ("\\", nil): word = (word ?? "") + String(rest.popFirst() ?? next)
            case ("\\", "\""):
                let escaped = rest.first.map { "\"\\$`".contains($0) } == true ? rest.removeFirst() : next
                word = (word ?? "") + String(escaped)
            case (";", nil), ("&", nil), ("|", nil), ("\n", nil):
                endWord()
                out.append([])
            case (_, nil) where next.isWhitespace: endWord()
            default: word = (word ?? "") + String(next)
            }
        }
        endWord()
        return out.filter { !$0.isEmpty }
    }

    /// (Security review N5, SEC-E3) Whether a shell step's input holds the same command as the one shown (`literal`): its
    /// `command` (`CommandLine`) is that line, at most inside a plain shell's `-c` / `-lc`. A cut title ("…"), a cut or
    /// unparsable input, a command that isn't one string (an argv array), one with line breaks (shown as one line, a
    /// second command can read as the first one's comment), in backticks or run by another program all say no, so the
    /// input stays on show. Other fields of the input (`cwd`, a timeout) aren't compared.
    static func inputRepeats(_ literal: String, detail: String?) -> Bool {
        guard let detail, let input = AgentPanePermissionText.jsonObject(in: detail),
              let command = (input["command"] as? String) ?? (input["CommandLine"] as? String) else { return false }
        let lineBreaks = CharacterSet.newlines.union(.controlCharacters)
        guard command.trimmingCharacters(in: .whitespacesAndNewlines).rangeOfCharacter(from: lineBreaks) == nil else { return false }
        let line = AgentAttentionCaption.singleLine(command)
        if line == literal { return true }
        let words = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3, ["sh", "bash", "zsh", "/bin/sh", "/bin/bash", "/bin/zsh"].contains(words[0]),
              ["-c", "-lc"].contains(words[1]) else { return false }
        return shellCommand(line) == literal
    }

    /// A step's input as far as it is shown: its first `limit` characters, saying how much more there is.
    static func shownInput(_ detail: String, limit: Int) -> String {
        let rest = detail.count - limit
        return rest > 0 ? detail.prefix(limit) + "\n… \(rest) more characters" : detail
    }

    /// Aere's reading of a shell line: its main command (after `cd …`, `env`, assignments) in plain words.
    static func command(_ title: String) -> Phrase {
        let line = shellCommand(title)
        guard !line.isEmpty else { return Phrase(verb: verb("run"), rest: "a command") }
        if AgentPaneChat.isAereCommand(line) { return Phrase(verb: verb("use"), rest: "the browser") }
        for command in commands(in: line) {
            var words = command
            while let first = words.first, first == "env" || first == "sudo" || first == "time" || first == "nohup"
                    || (first.contains("=") && !first.hasPrefix("-")) { words.removeFirst() }
            guard let first = words.first else { continue }
            let program = lastPart(first)
            if program == "cd" || program == "export" || program == "source" || program == "set" { continue }
            return commandPhrase(program, Array(words.dropFirst()))
        }
        return Phrase(verb: verb("run"), rest: "a command")
    }

    private static func commandPhrase(_ program: String, _ args: [String]) -> Phrase {
        // Plain words (no flags, nor the value of a flag that takes one: `git -C dir`, `rg -t swift`, `head -n 20`).
        let valued: Set<String>
        switch program {
        case "git": valued = ["-C", "-c"]
        case "rg", "grep", "egrep", "fgrep", "ag", "ack": valued = ["-t", "-T", "-g", "--type", "--glob", "-m", "-A", "-B", "-C"]
        case "head", "tail": valued = ["-n", "-c"]
        default: valued = []
        }
        var plain: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext { skipNext = false; continue }
            if arg.hasPrefix("-") { skipNext = valued.contains(arg); continue }
            plain.append(arg)
        }
        let sub = plain.first ?? ""
        // A redirect writes a file (`cat > notes.md << 'EOF'`, `echo hi >> log.txt`).
        if let arrow = args.firstIndex(where: { $0 == ">" || $0 == ">>" }), arrow + 1 < args.count,
           ["cat", "echo", "printf", "tee"].contains(program) {
            return Phrase(verb: verb("write"), rest: lastPart(args[arrow + 1]))
        }
        if program == "tee", let path = plain.first { return Phrase(verb: verb("write"), rest: lastPart(path)) }
        func target(_ fallback: String) -> String { plain.last.map(lastPart) ?? fallback }
        switch program {
        case "ls", "tree", "eza", "exa": return Phrase(verb: verb("list"), rest: "files")
        case "cat", "head", "tail", "less", "more", "bat", "nl": return Phrase(verb: verb("read"), rest: target("a file"))
        case "rg" where args.contains("--files"): return Phrase(verb: verb("list"), rest: "files")
        case "grep", "rg", "ag", "ack", "egrep", "fgrep":
            return plain.first.map { Phrase(verb: verb("search"), rest: "for “\(AgentAttentionCaption.singleLine($0, limit: 60))”") }
                ?? Phrase(verb: verb("search"), rest: "files")
        case "find", "fd", "mdfind", "locate": return Phrase(verb: verb("find"), rest: "files")
        case "mkdir": return Phrase(verb: verb("make"), rest: "a folder")
        case "rm", "rmdir", "trash": return Phrase(verb: verb("delete"), rest: plain.count == 1 ? target("files") : "files")
        case "cp", "rsync", "ditto": return Phrase(verb: verb("copy"), rest: "files")
        case "mv": return Phrase(verb: verb("move"), rest: "files")
        case "touch": return Phrase(verb: verb("create"), rest: target("a file"))
        case "curl", "wget", "http", "xh":
            let host = plain.compactMap { URL(string: $0)?.host() }.first
            return Phrase(verb: verb("download"), rest: host.map { "from \($0)" } ?? "from the web")
        case "git":
            switch sub {
            case "status": return Phrase(verb: verb("check"), rest: "the changes")
            case "diff": return Phrase(verb: verb("look"), rest: "at the changes")
            case "log", "show", "blame": return Phrase(verb: verb("read"), rest: "the history")
            case "commit": return Phrase(verb: verb("save"), rest: "a commit")
            case "push": return Phrase(verb: verb("push"), rest: "changes")
            case "pull", "fetch": return Phrase(verb: verb("get"), rest: "the latest changes")
            case "clone": return Phrase(verb: verb("download"), rest: "a project")
            case "checkout", "switch": return Phrase(verb: verb("switch"), rest: "branches")
            case "add": return Phrase(verb: verb("stage"), rest: "changes")
            default: return Phrase(verb: verb("run"), rest: sub.isEmpty ? "git" : "git \(sub)")
            }
        case "gh": return Phrase(verb: verb("use"), rest: "GitHub")
        case "npm", "pnpm", "yarn", "bun", "pip", "pip3", "brew", "cargo", "swift", "go", "gem", "uv", "poetry":
            if ["install", "i", "add", "ci", "sync"].contains(sub) { return Phrase(verb: verb("install"), rest: "packages") }
            if sub == "test" || args.contains(where: { $0 == "test" || $0.hasPrefix("test:") }) { return Phrase(verb: verb("run"), rest: "the tests") }
            if sub == "build" || args.contains("build") { return Phrase(verb: verb("build"), rest: "the project") }
            if sub == "run" || sub == "start" || sub == "dev" { return Phrase(verb: verb("run"), rest: "the project") }
            return Phrase(verb: verb("run"), rest: program)
        case "xcodebuild", "make", "cmake", "gradle", "ninja", "tsc", "swiftc", "clang", "gcc":
            return args.contains("test") ? Phrase(verb: verb("run"), rest: "the tests") : Phrase(verb: verb("build"), rest: "the project")
        case "pytest", "jest", "vitest", "rspec": return Phrase(verb: verb("run"), rest: "the tests")
        case "python", "python3", "node", "ruby", "perl", "bash", "sh", "zsh", "deno", "osascript":
            if let script = plain.first, script.contains(".") || script.contains("/") { return Phrase(verb: verb("run"), rest: lastPart(script)) }
            return Phrase(verb: verb("run"), rest: "a script")
        case "echo", "printf": return Phrase(verb: verb("print"), rest: "a message")
        case "pwd": return Phrase(verb: verb("check"), rest: "the current folder")
        case "whoami", "id": return Phrase(verb: verb("check"), rest: "the user name")
        case "hostname", "scutil", "uname", "sw_vers", "system_profiler": return Phrase(verb: verb("check"), rest: "this computer")
        case "df": return Phrase(verb: verb("check"), rest: "free disk space")
        case "du": return Phrase(verb: verb("check"), rest: "folder sizes")
        case "ps", "top", "pgrep", "lsof": return Phrase(verb: verb("check"), rest: "running programs")
        case "kill", "pkill", "killall": return Phrase(verb: verb("stop"), rest: "a program")
        case "which", "type", "whereis", "command": return Phrase(verb: verb("look"), rest: "up a program")
        case "date", "cal": return Phrase(verb: verb("check"), rest: "the date")
        case "open": return Phrase(verb: verb("open"), rest: target("a file"))
        case "sleep": return Phrase(verb: verb("wait"), rest: "a moment")
        case "diff", "cmp": return Phrase(verb: verb("compare"), rest: "files")
        case "wc": return Phrase(verb: verb("count"), rest: "lines")
        case "chmod", "chown": return Phrase(verb: verb("change"), rest: "file permissions")
        case "zip", "gzip": return Phrase(verb: verb("pack"), rest: "files")
        case "unzip", "gunzip": return Phrase(verb: verb("unpack"), rest: "files")
        case "tar": return Phrase(verb: verb(args.contains { ($0.hasPrefix("-") && $0.contains("x")) || $0.hasPrefix("x") } ? "unpack" : "pack"), rest: "files")
        case "jq": return Phrase(verb: verb("read"), rest: "JSON")
        case "sed", "awk":
            return args.contains("-i") ? Phrase(verb: verb("edit"), rest: target("a file")) : Phrase(verb: verb("read"), rest: target("a file"))
        default: return Phrase(verb: verb("run"), rest: "a command")
        }
    }

    // MARK: A turn's steps in one line

    /// The folded trail's line: "Ran 2 commands, read 3 files" (one step: its sentence, "Showed free disk space").
    static func summary(of tools: [AgentChatToolCall], dropped: Int) -> String? {
        let count = tools.count + dropped
        guard count > 0 else { return nil }
        if dropped > 0 { return "Used \(count) tools" }
        if tools.count == 1, let only = tools.first {
            return AgentPanePermissionText.stepLine(only).map { "Aere: " + AgentAttentionCaption.singleLine($0, limit: 150) } ?? line(for: only)
        }
        var groups: [(key: String, count: Int)] = []
        for call in tools {
            let key = group(call)
            if let index = groups.firstIndex(where: { $0.key == key }) { groups[index].count += 1 } else { groups.append((key, 1)) }
        }
        let parts = groups.map { words($0.key, $0.count) }
        let shown = parts.prefix(3).joined(separator: ", ")
        let rest = groups.dropFirst(3).reduce(0) { $0 + $1.count }
        return capitalized(rest > 0 ? "\(shown) and \(rest) more step\(rest == 1 ? "" : "s")" : shown)
    }

    private static func group(_ call: AgentChatToolCall) -> String {
        // (Project memory) Its calls aren't the browser.
        if AgentPanePermissionText.aereTool(call) == ProjectMemoryTool.name { return "memory" }
        // (2026-12-18 play-test) Nor are the project's thread tools ("Used the browser 2 times" for resolve_thread) or
        // artifacts.
        let tool = AgentPanePermissionText.aereTool(call)
        if let tool {
            if tool == ProjectMCPTools.askTool { return "ask" }
            if tool == EarlierChatTool.name { return "earlier" }
            if ProjectMCPTools.coordinatorTools.contains(tool) || ProjectMCPTools.threadTools.contains(tool) { return "threads" }
            if ArtifactMCPTools.handles(tool) { return "artifacts" }
        }
        if tool != nil || call.title.lowercased().hasPrefix("aere.") { return "aere" }
        switch call.kind {
        case "execute": return AgentPaneChat.isAereCommand(shellCommand(call.title).lowercased()) ? "aere" : "command"
        case "read": return "read"
        case "edit", "delete", "move": return "change"
        case "search": return "search"
        case "fetch": return "web"
        case "think": return "think"
        default: return "tool"
        }
    }

    private static func words(_ group: String, _ n: Int) -> String {
        func many(_ one: String, _ several: String) -> String { n == 1 ? one : "\(n) \(several)" }
        switch group {
        case "aere": return "used the browser" + (n == 1 ? "" : " \(n) times")
        case "memory": return "used Aere's memory" + (n == 1 ? "" : " \(n) times")
        case "earlier": return "looked up the earlier chat" + (n == 1 ? "" : " \(n) times")
        case "ask": return "asked you " + many("a question", "questions")
        case "threads": return "worked with the project's threads" + (n == 1 ? "" : " \(n) times")
        case "artifacts": return "worked on artifacts" + (n == 1 ? "" : " \(n) times")
        case "command": return "ran " + many("a command", "commands")
        case "read": return "read " + many("a file", "files")
        case "change": return "changed " + many("a file", "files")
        case "search": return "searched " + (n == 1 ? "once" : "\(n) times")
        case "web": return "looked at " + many("a web page", "web pages")
        case "think": return "planned " + (n == 1 ? "once" : "\(n) times")
        default: return "used " + many("a tool", "tools")
        }
    }

    /// Output without the Markdown fence some harnesses wrap it in ("```console … ```").
    static func withoutFences(_ output: String) -> String {
        var lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") else { return output }
        lines.removeFirst()
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
