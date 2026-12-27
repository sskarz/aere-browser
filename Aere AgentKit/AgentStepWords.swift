//
//  AgentStepWords.swift
//  AereAgentKit
//
//  (Friendly steps, 2026-12-16) What an agent does in plain words. Sanskar found the steps too literal for normal people
//  ("Run  ls -la ~/Desktop"); Claude Code shows a sentence over each call instead. Aere asks nothing extra of any
//  agent (no injected prompt, no changed harness): the sentence comes from what every harness already sends.
//    1. The agent's own words for the step (`summary`, a shell call's `description`), put in the step's tense: "Show working
//       tree status" reads "Showing working tree status" while it runs, "Showed …" after.
//    2. Otherwise Aere's own reading of the call's kind, title, paths and input: "Read Package.swift", "Searched for
//       “TODO”", "Read apple.com/mac", "Listed files" (from `ls -la`), "Ran a command".
//  The call as the agent sent it is kept: faint after a command's sentence, and in the step's details.
//  (2026-12-27) Here, so that the Mac, a Linux host and the iPhone say the same. What only the Mac app knows, the names of Aere's
//  own tools and of a project's, it adds itself (`AgentPaneToolText`).
//

import Foundation

/// A step as it is told of, on the machine where the agent works or on another one.
nonisolated public protocol AgentStepSaid {
    var id: String { get }
    var title: String { get }
    /// ACP's ("read", "execute", "other" …).
    var kind: String { get }
    /// The input, as JSON.
    var detail: String? { get }
    var summary: String? { get }
    /// A project's tool by its name: "Discord: send message".
    var words: String? { get }
    /// Aere's own tool in words, by the Mac that knows it: "open a page".
    var said: String? { get }
    /// The files it touches.
    var stepPaths: [String] { get }
    var tense: AgentStepWords.Tense { get }
    /// It is a helper: an agent that this agent sent.
    var isHelper: Bool { get }
    /// The helper whose step this is.
    var helper: String? { get }
    var began: Date? { get }
    var ended: Date? { get }
}

/// One step as a sentence for people.
nonisolated public enum AgentStepWords {
    public enum Tense: Equatable, Sendable {
        case runs, done, failed
        /// For the person's permission.
        case waits
        /// The person, or the agent's own check, didn't allow it.
        case refused
        /// The turn ended before it did.
        case stopped
    }

    /// A verb in its three forms ("run": "Run", "Running", "Ran").
    public struct Verb: Equatable, Sendable {
        public let base: String
        public let ing: String
        public let past: String
    }

    /// A sentence: a verb (put in the step's tense) and the rest, or text shown as it is.
    public struct Phrase: Equatable, Sendable {
        public var verb: Verb?
        /// What stands between the verb and the name: "the web for". A narrow line leaves it out.
        public var link = ""
        public var rest: String
        /// The agent hasn't said yet what it is: "a tool".
        public var isVague = false
        /// What the step deletes besides: never left unsaid ("Listing files and deleting build").
        public var deletes: String?

        public init(verb: Verb?, link: String = "", rest: String, isVague: Bool = false) {
            self.verb = verb
            self.link = link
            self.rest = rest
            self.isVague = isVague
        }

        public func text(in tense: Tense) -> String {
            guard let verb else { return asked(capitalized(rest) + also(tense), tense) }
            // (Play-test) "List files, show the name and check disk space": every verb of the list in the tense.
            let tail = tense == .runs || tense == .done ? laterVerbs(in: rest, isDone: tense == .done) : rest
            return capitalized([Self.start(verb, tense), link, tail].filter { !$0.isEmpty }.joined(separator: " ")) + also(tense)
        }

        private func also(_ tense: Tense) -> String {
            guard let deletes else { return "" }
            return " and \(tense == .runs || tense == .stopped ? "deleting" : tense == .done ? "deleted" : "delete") \(deletes)"
        }

        /// The sentence in the parts that change by themselves on the one line, while it runs or right after it.
        public func parts(in tense: Tense) -> (verb: String, link: String, rest: String) {
            guard let verb else { return ("", "", asked(capitalized(rest) + also(tense), tense)) }
            return (capitalized(Self.start(verb, tense)), link, tense == .runs ? laterVerbs(in: rest, isDone: false) + also(tense) : rest + also(tense))
        }

        private static func start(_ verb: Verb, _ tense: Tense) -> String {
            switch tense {
            case .runs: verb.ing
            case .done: verb.past
            case .failed: "Couldn't " + verb.base
            // (Permissions) It runs only once the person says yes, and after a no it never did.
            case .waits: "Waiting to " + verb.base
            case .refused: "Didn't " + verb.base
            case .stopped: "Stopped " + verb.ing
            }
        }
    }

    /// A step whose words have no verb to put in another form.
    public static func asked(_ words: String, _ tense: Tense) -> String {
        switch tense {
        case .waits: "Waiting for you: \(words)"
        case .refused: "Didn't run: \(words)"
        case .stopped: "Stopped: \(words)"
        case .runs, .done, .failed: words
        }
    }

    /// `rest` with each known verb that starts a later part of a list (after ", ", "and ", "then ") put in the tense.
    public static func laterVerbs(in rest: String, isDone: Bool) -> String {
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
            let form = isDone ? verb.past : verb.ing
            words[i] = words[i].first?.isUppercase == true ? capitalized(form) : form
        }
        return words.joined(separator: " ")
    }

    /// Verbs that are as often nouns or adjectives.
    public static let nounLike: Set<String> = ["open", "set", "list", "test", "check", "use", "view", "watch", "count", "sort",
                                        "change", "update", "run", "stop", "start", "build", "format", "search", "look",
                                        "print", "push", "pull", "review", "kill", "load", "save", "fix", "copy", "stage",
                                        "pack", "lint", "try", "wait", "move"]

    /// Titles some harnesses give a step before they know what it is (Claude Code's first report of a shell call or a
    /// new file); they read as the kind's own sentence until the real title comes.
    public static let placeholderTitles: Set<String> = ["terminal", "preparing file…", "preparing file...", "read file", "tool", "edit", "fetch"]

    // MARK: Verbs

    /// Verbs a step's description often starts with ("List", "Show", "Check"…). Words not here leave the agent's
    /// sentence as it wrote it.
    public static let verbs: [String: Verb] = {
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

    public static func verb(_ base: String) -> Verb { verbs[base] ?? Verb(base: base, ing: base + "ing", past: base + "ed") }

    // MARK: The sentence

    /// The step as a sentence in its tense.
    public static func sentence(_ step: some AgentStepSaid) -> String { oneLine(phrase(of: step).text(in: step.tense), limit: 160) }

    public static func phrase(of step: some AgentStepSaid) -> Phrase {
        if let words = step.said.map({ oneLine($0, limit: 160) }), !words.isEmpty { return said(words) }
        // (Review) Only a shell or task step's `description` says what the step is for; another tool's (an issue's
        // body for a tracker's "create issue") is its content.
        if step.kind == "execute" || step.kind == "think" || step.isHelper,
           let summary = step.summary.map({ oneLine($0, limit: 160) }), !summary.isEmpty {
            guard step.kind == "execute", !["delet", "remov", "clean", "trash"].contains(where: summary.lowercased().contains) else { return described(summary) }
            let command = step.detail.flatMap { jsonObject(in: $0) }.flatMap { string($0, ["command", "CommandLine"]) } ?? step.title
            guard let deleted = deleted(programs(in: shellCommand(command))) else { return described(summary) }
            // (Cut before it, so that it always stands there.)
            var phrase = described(oneLine(summary, limit: 100))
            phrase.deletes = deleted
            return phrase
        }
        // (Project tools) "Used Discord: send message".
        if let words = step.words { return Phrase(verb: verb("use"), rest: words) }
        let fullTitle = oneLine(step.title, limit: 300)
        let title = placeholderTitles.contains(fullTitle.lowercased()) ? "" : fullTitle
        // The input is parsed only for the kinds that read it (it can be 4 KB of JSON).
        func input() -> [String: Any] { step.detail.flatMap { jsonObject(in: $0) } ?? [:] }
        // (OpenCode) It calls MCP tools from code of its own, all under one name: the code says which. The code comes a moment
        // after the name.
        if title.lowercased() == "execute", ["execute", "other", ""].contains(step.kind) {
            guard let code = string(input(), ["code"]) else { return Phrase(verb: verb("run"), rest: "a script", isVague: true) }
            return script(code)
        }
        // Tools of the agents' own that come with their raw names: Antigravity's question, Claude Code's look for a tool.
        switch title.lowercased() {
        case "ask_question", "run ask_question": return Phrase(verb: verb("ask"), rest: "you a question")
        case "toolsearch": return Phrase(verb: verb("search"), rest: "for tools")
        case "todowrite", "todoread": return Phrase(verb: verb("update"), rest: "its to-do list")
        default: break
        }
        // (OpenCode) Its web tools come as "other".
        if isWeb(step, title) { return web(title, input: input()) }
        switch step.kind {
        case "read":
            return file(step, title: title, verb: "read", dropping: ["read "], fallback: "a file")
        case "edit":
            let lower = title.lowercased()
            let base = lower.hasPrefix("write ") || lower.hasPrefix("create ") ? "write" : "edit"
            return file(step, title: title, verb: base, dropping: ["edit ", "write ", "create ", "change "], fallback: "files")
        case "delete":
            return file(step, title: title, verb: "delete", dropping: ["delete "], fallback: "files")
        case "move":
            return file(step, title: title, verb: "move", dropping: ["move "], fallback: "files")
        case "search":
            if let query = string(input(), ["pattern", "query", "glob", "regex"]) ?? quoted(title) {
                return Phrase(verb: verb("search"), link: "for", rest: "“\(oneLine(query, limit: 60))”")
            }
            return Phrase(verb: verb("search"), rest: "files", isVague: true)
        case "execute":
            // (Antigravity) Its MCP calls come as "execute" titled "MCP Tool <name>".
            if title.lowercased().hasPrefix("mcp tool ") { return mcp(title) }
            return command(title)
        case "think":
            return title.isEmpty ? Phrase(verb: nil, rest: "Thought it over") : words(title)
        case "mcp":
            return mcp(title)
        case "switch_mode":
            return title.isEmpty ? Phrase(verb: verb("switch"), rest: "modes") : Phrase(verb: nil, rest: title)
        default:
            if title.lowercased().hasPrefix("mcp__") || title.lowercased().hasPrefix("mcp tool ") { return mcp(title) }
            return title.isEmpty ? Phrase(verb: verb("use"), rest: "a tool", isVague: true) : words(title)
        }
    }

    /// Code that calls one tool reads as that tool ("Using linear: list issues"), other code as a script.
    private static func script(_ code: String) -> Phrase {
        if code.range(of: #"\baere[_.]\w+\s*\("#, options: .regularExpression) != nil { return Phrase(verb: verb("use"), rest: "Aere’s tools") }
        let called = Set<String>(code.matches(of: #/\btools\.([A-Za-z]\w{0,40})\.([A-Za-z]\w{0,60})\s*\(/#).map { "\(capitalized(String($0.1))): \($0.2.replacing("_", with: " "))" })
        guard called.count == 1, let one = called.first else { return Phrase(verb: verb("run"), rest: "a script") }
        return Phrase(verb: verb("use"), rest: one)
    }

    private static func isWebSearch(_ title: String) -> Bool {
        let name = title.lowercased().filter { $0.isLetter }
        return name == "websearch" || name.hasPrefix("exawebsearch") || title.lowercased().hasPrefix("web search")
    }

    private static func isWeb(_ step: some AgentStepSaid, _ title: String) -> Bool {
        step.kind == "fetch" || ["other", ""].contains(step.kind) && (isWebSearch(title) || title.lowercased() == "webfetch")
    }

    /// The agent's own words, such as its question ("Which **lamp**…"), without the marks of formatting.
    private static func words(_ title: String) -> Phrase { Phrase(verb: nil, rest: withoutMarks(title)) }

    /// What one of Aere's own tools does: "open a page", "click on a page".
    public static func said(_ words: String) -> Phrase {
        let parts = words.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first, let verb = aereVerbs[first] ?? verbs[first] else { return Phrase(verb: nil, rest: words) }
        return Phrase(verb: verb, rest: parts.count > 1 ? parts[1] : "")
    }

    /// Theirs only: another agent's "Type check" or "Report …" starts with no verb.
    private static let aereVerbs: [String: Verb] = Dictionary(uniqueKeysWithValues: [
        ("ask", "asking", "asked"), ("click", "clicking", "clicked"), ("message", "messaging", "messaged"), ("pick", "picking", "picked"),
        ("point", "pointing", "pointed"), ("press", "pressing", "pressed"), ("reopen", "reopening", "reopened"), ("report", "reporting", "reported"),
        ("resolve", "resolving", "resolved"), ("suggest", "suggesting", "suggested"), ("take", "taking", "took"), ("type", "typing", "typed"),
    ].map { ($0.0, Verb(base: $0.0, ing: $0.1, past: $0.2)) })

    /// The agent's own sentence: its first word put in tense when it's a verb Aere knows.
    public static func described(_ summary: String) -> Phrase {
        let words = summary.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = words.first, let verb = knownVerb(first) else { return Phrase(verb: nil, rest: summary) }
        return Phrase(verb: verb, rest: words.count > 1 ? words[1] : "")
    }

    /// A verb Aere knows, from its base form or its "-s" form ("Lists", "Fetches", "Copies": OpenCode's style).
    public static func knownVerb(_ word: String) -> Verb? {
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
    private static func file(_ step: some AgentStepSaid, title: String, verb base: String, dropping prefixes: [String],
                             fallback: String) -> Phrase {
        let distinct = Set(step.stepPaths.filter { !$0.isEmpty })
        if distinct.count > 1 { return Phrase(verb: verb(base), rest: "\(distinct.count) files") }
        if let path = distinct.first { return Phrase(verb: verb(base), rest: lastPart(path)) }
        var rest = title.replacingOccurrences(of: "`", with: "")
        var dropped = false
        // (Some send only the tool's name first: "Read".)
        for prefix in prefixes where (rest.lowercased() + " ").hasPrefix(prefix) {
            rest = String(rest.dropFirst(prefix.count))
            dropped = true
            break
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { return Phrase(verb: verb(base), rest: fallback, isVague: true) }
        if !dropped, rest.contains(" ") { return Phrase(verb: nil, rest: rest) }
        let first = rest.components(separatedBy: " (").first ?? rest
        return Phrase(verb: verb(base), rest: first.contains(", ") ? first : lastPart(first))
    }

    /// The last part of a path ("/a/b/File.swift" → "File.swift"; a name stays).
    public static func lastPart(_ path: String) -> String {
        if path.contains("://") { return page(path) ?? "a page" }
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        let last = (trimmed as NSString).lastPathComponent
        return oneLine(last.isEmpty ? path : last, limit: 80)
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

    /// What a web step looks for: nil when it reads a page.
    private static func webQuery(_ title: String, input: [String: Any]) -> String? {
        let lower = title.lowercased()
        return string(input, ["query", "q", "objective"]) ?? (["search", "web search", "exa web search"].contains(where: lower.hasPrefix) ? quoted(title) ?? afterColon(title) : nil)
    }

    /// A web step: a search ("Search: q", `Search "q"`) or a page ("Fetch https://…").
    private static func web(_ title: String, input: [String: Any]) -> Phrase {
        if let query = webQuery(title, input: input) { return Phrase(verb: verb("search"), link: "the web for", rest: "“\(oneLine(query, limit: 60))”") }
        let link = string(input, ["url"]) ?? title.split(separator: " ").map(String.init).first { $0.contains("://") }
        if let link, let page = page(link) { return Phrase(verb: verb("read"), rest: page) }
        if isWebSearch(title) { return Phrase(verb: verb("search"), rest: "the web", isVague: true) }
        return Phrase(verb: verb("look"), rest: "on the web", isVague: true)
    }

    /// An address as a person reads it: "learn.chatgpt.com/docs/agents". Never what may be a key: a name and password before the
    /// site, what follows "?" or "#", and a long part of letters and digits.
    public static func page(_ link: String) -> String? {
        // (What was cut inside may be a password whose "@" is gone, or a key without its end. No site's name is that long.)
        let isCut = link.hasSuffix("…")
        guard let parts = URLComponents(string: isCut ? String(link.dropLast()) : link), var host = parts.host, !host.isEmpty, host.count <= 253,
              !isCut || !parts.path.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = parts.path.prefix { $0 != ";" }
        var folders = path.split(separator: "/").map(String.init)
        if isCut, path.count == parts.path.count, !path.hasSuffix("/") { folders[folders.count - 1] = "" }
        let shown = folders.prefix { !$0.isEmpty && !mayBeKey($0) }
        return oneLine(([host] + shown + (shown.count < folders.count ? ["…"] : [])).joined(separator: "/"), limit: 100)
    }

    /// `text` with each address as `page` says it.
    public static func withoutAddresses(_ text: String) -> String {
        text.contains("://") ? text.replacing(#/[A-Za-z][A-Za-z0-9+.\-]*:\/\/[^\s"'<>“”‘’]+/#) { page(String($0.output)) ?? "a page" } : text
    }

    private static func mayBeKey(_ part: String) -> Bool {
        part.split(whereSeparator: { "-_.~ ".contains($0) }).contains { $0.count >= 20 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }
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
        return name.isEmpty ? Phrase(verb: verb("use"), rest: "a tool", isVague: true) : Phrase(verb: verb("use"), rest: name)
    }

    // MARK: Commands

    /// A shell line without its wrapper (`/bin/zsh -lc 'ls -la'` → `ls -la`) or backticks.
    public static func shellCommand(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("`"), text.hasSuffix("`"), text.count > 1 { text = String(text.dropFirst().dropLast()) }
        let words = text.split(separator: " ", maxSplits: 2).map(String.init)
        if words.count == 3, ["sh", "bash", "zsh"].contains(lastPart(words[0])), words[1].hasPrefix("-"), words[1].contains("c") {
            let inner = commands(in: words[2])
            return inner.count == 1 && inner[0].words.count == 1 && !inner[0].isPart ? inner[0].words[0] : words[2]
        }
        return text
    }

    /// One command of a shell line, its words without the quotes.
    private struct Command {
        var words: [String] = []
        /// The file that what it prints goes to.
        var writes: String?
        /// There is more to it than its words: an arrow to a file, or brackets around it.
        var isPart = false
    }

    /// The commands of a shell line and their words, without the quotes, which may change inside a word
    /// (`-g '"'!b'"'` in a shell's `-c`). A line that was cut may end inside a quote. What follows a line with `<<` is text.
    private static func commands(in line: String) -> [Command] {
        var out = [Command()], word: String?, quote: Character?, hasText = false
        /// The next word is a file: where the output goes, or another one.
        var file: Bool?
        func endWord() {
            guard let done = word else { return }
            word = nil
            guard let isOutput = file else { return out[out.count - 1].words.append(done) }
            file = nil
            if isOutput, !done.hasPrefix("/dev/") { out[out.count - 1].writes = done }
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
            case ("<", nil), (">", nil), ("&", nil) where next != "&" || rest.first == ">":
                // (The 2 of "2>" belongs to the arrow: that is no output.)
                let number = word.flatMap { !$0.isEmpty && $0.allSatisfy(\.isNumber) ? $0 : nil }
                if number != nil { word = nil }
                endWord()
                var arrow = String(next)
                while let more = rest.first, "<>&|-".contains(more) { arrow.append(rest.removeFirst()) }
                if arrow.hasPrefix("<<"), !arrow.hasPrefix("<<<") { hasText = true }
                file = arrow.contains(">") && !arrow.hasSuffix("&") && (number ?? "1") == "1"
                out[out.count - 1].isPart = true
            case (";", nil), ("&", nil), ("|", nil), ("\n", nil), ("(", nil), (")", nil):
                endWord()
                file = nil
                if next == "\n", hasText { rest = "" }
                out.append(Command(isPart: "()".contains(next)))
            case (_, nil) where next.isWhitespace: endWord()
            default: word = (word ?? "") + String(next)
            }
        }
        endWord()
        return out.filter { !$0.words.isEmpty || $0.isPart }
    }

    /// (Security review N5, SEC-E3) Whether a shell step's input holds the same command as the one shown (`literal`): its
    /// `command` (`CommandLine`) is that line, at most inside a plain shell's `-c` / `-lc`. A cut title ("…"), a cut or
    /// unparsable input, a command that isn't one string (an argv array), one with line breaks (shown as one line, a
    /// second command can read as the first one's comment), in backticks or run by another program all say no, so the
    /// input stays on show. Other fields of the input (`cwd`, a timeout) aren't compared.
    public static func inputRepeats(_ literal: String, detail: String?) -> Bool {
        guard let detail, let input = jsonObject(in: detail),
              let command = (input["command"] as? String) ?? (input["CommandLine"] as? String) else { return false }
        let lineBreaks = CharacterSet.newlines.union(.controlCharacters)
        guard command.trimmingCharacters(in: .whitespacesAndNewlines).rangeOfCharacter(from: lineBreaks) == nil else { return false }
        let line = oneLine(command)
        if line == literal { return true }
        let words = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3, ["sh", "bash", "zsh", "/bin/sh", "/bin/bash", "/bin/zsh"].contains(words[0]),
              ["-c", "-lc"].contains(words[1]) else { return false }
        return shellCommand(line) == literal
    }

    /// A step's input as far as it is shown: its first `limit` characters, saying how much more there is.
    public static func shownInput(_ detail: String, limit: Int) -> String {
        let rest = detail.count - limit
        return rest > 0 ? detail.prefix(limit) + "\n… \(rest) more characters" : detail
    }

    /// Aere's reading of a shell line: its main command (after `cd …`, `env`, assignments) in plain words.
    public static func command(_ title: String) -> Phrase {
        let line = shellCommand(title)
        guard !line.isEmpty else { return Phrase(verb: verb("run"), rest: "a command", isVague: true) }
        if isAereCommand(line) { return Phrase(verb: verb("use"), rest: "the browser") }
        let programs = programs(in: line)
        guard let first = programs.first else { return Phrase(verb: verb("run"), rest: "a command") }
        var phrase = commandPhrase(first.name, first.args, writes: first.writes)
        guard let deleted = deleted(programs) else { return phrase }
        if deletes(first) { return Phrase(verb: verb("delete"), rest: deleted) }
        phrase.deletes = deleted
        return phrase
    }

    private typealias Program = (name: String, args: [String], writes: String?)

    /// The programs a line runs, without what only prepares them (`cd …`, `env`, assignments).
    private static func programs(in line: String) -> [Program] {
        commands(in: String(line.prefix(4_096))).compactMap { command in
            let words = command.words.drop {
                ["env", "sudo", "time", "nohup", "do", "then", "else", "{", "!"].contains($0) || ($0.contains("=") && !$0.hasPrefix("-"))
            }
            guard let name = words.first.map(lastPart), !["cd", "export", "source", "set"].contains(name) else { return nil }
            return (name, Array(words.dropFirst()), command.writes)
        }
    }

    private static let deleters: Set<String> = ["rm", "rmdir", "trash", "unlink", "shred"]

    private static func deletes(_ program: Program) -> Bool {
        let args = program.args
        /// (Not a name it looks for, or a commit's words.)
        func has(_ isIt: (String, String) -> Bool) -> Bool { zip(args, args.dropFirst()).contains(where: isIt) }
        return switch program.name {
        case "xargs": args.contains(where: deleters.contains)
        case "find", "fd": args.contains("-delete") || has { ["-exec", "-execdir", "-ok", "-x", "-X"].contains($0) && deleters.contains($1) }
        case "git": has { $0 == "clean" && $1.hasPrefix("-") }
        default: deleters.contains(program.name)
        }
    }

    /// What they delete, wherever in the line that stands. Nil: nothing.
    private static func deleted(_ programs: [Program]) -> String? {
        let all = programs.filter(deletes)
        guard let one = all.first else { return nil }
        let names = one.args.filter { !$0.hasPrefix("-") }
        // (A name that the shell fills in says nothing.)
        guard all.count == 1, names.count == 1, deleters.contains(one.name), !names[0].contains(where: { "$*".contains($0) }) else { return "files" }
        return oneLine(lastPart(names[0]), limit: 40)
    }

    private static func commandPhrase(_ program: String, _ args: [String], writes: String?) -> Phrase {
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
        if let writes, ["cat", "echo", "printf"].contains(program) { return Phrase(verb: verb("write"), rest: lastPart(writes)) }
        if program == "tee", let path = plain.first { return Phrase(verb: verb("write"), rest: lastPart(path)) }
        func target(_ fallback: String) -> String { plain.last.map(lastPart) ?? fallback }
        switch program {
        case "ls", "tree", "eza", "exa": return Phrase(verb: verb("list"), rest: "files")
        case "cat", "head", "tail", "less", "more", "bat", "nl": return Phrase(verb: verb("read"), rest: target("a file"))
        case "rg" where args.contains("--files"): return Phrase(verb: verb("list"), rest: "files")
        case "grep", "rg", "ag", "ack", "egrep", "fgrep":
            return plain.first.map { Phrase(verb: verb("search"), link: "for", rest: "“\(oneLine($0, limit: 60))”") }
                ?? Phrase(verb: verb("search"), rest: "files")
        case "find", "fd", "mdfind", "locate": return Phrase(verb: verb("find"), rest: "files")
        case "mkdir": return Phrase(verb: verb("make"), rest: "a folder")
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
            // (With `-c` the word is the code itself.)
            if !args.contains(where: { ["-c", "-e", "-lc"].contains($0) }), let script = plain.first, script.contains(".") || script.contains("/") { return Phrase(verb: verb("run"), rest: lastPart(script)) }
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
            if args.contains("-i") { return Phrase(verb: verb("edit"), rest: target("a file")) }
            // (Its first word says what it does.)
            return Phrase(verb: verb("read"), rest: plain.count > 1 ? target("a file") : "text")
        default: return Phrase(verb: verb("run"), rest: "a command")
        }
    }

    /// (2026-12-14) A shell step that runs Aere's own command line (`aere read`, `~/bin/aere click 3`): the agent is
    /// using the browser, not "running a command".
    public static func isAereCommand(_ title: String) -> Bool {
        // Each command of the line (split at ;, &&, ||, |), its first word (after `env` / assignments): `aere` or a path
        // ending in /aere, then a command (not mcp or help).
        let commands = title.lowercased().replacingOccurrences(of: "`", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ";&|\n"))
        for command in commands {
            var words = command.split(separator: " ").map(String.init)
            while let first = words.first, first == "env" || first.contains("=") || first == "$" || first.hasSuffix(":")
                    || ["run", "running", "ran", "command"].contains(first) { words.removeFirst() }
            guard let first = words.first, first == "aere" || first.hasSuffix("/aere"), words.count > 1 else { continue }
            if !["mcp", "--help", "-h", "help", "--version"].contains(words[1]) { return true }
        }
        return false
    }

    // MARK: A turn's steps in one line

    public enum Group: Sendable { case web, page, read, change, command, script, search, tool, think, helper, aere, memory, earlier, ask, threads, artifacts }

    public static func group(of step: some AgentStepSaid) -> Group {
        if step.isHelper { return .helper }
        let title = oneLine(step.title, limit: 300).lowercased()
        if step.said != nil || title.hasPrefix("aere.") || title.hasPrefix("mcp__aere__") { return .aere }
        if step.words != nil { return .tool }
        if title == "execute", ["execute", "other", ""].contains(step.kind) {
            switch phrase(of: step).rest {
            case "Aere’s tools": return .aere
            case "a script": return .script
            default: return .tool
            }
        }
        if isWeb(step, title) { return isWebSearch(title) || webQuery(title, input: step.detail.flatMap { jsonObject(in: $0) } ?? [:]) != nil ? .web : .page }
        switch step.kind {
        case "execute": return title.hasPrefix("mcp tool ") ? .tool : isAereCommand(shellCommand(title)) ? .aere : .command
        case "read": return .read
        case "edit", "delete", "move": return .change
        case "search": return .search
        case "think": return .think
        default: return .tool
        }
    }

    /// Steps of these groups, each with how many of it: "Ran 2 commands, read 3 files".
    public static func summary(of groups: [Group], dropped: Int = 0) -> String? {
        let count = groups.count + dropped
        guard count > 0 else { return nil }
        if dropped > 0 { return "Used \(count) tools" }
        var counted: [(group: Group, count: Int)] = []
        for group in groups {
            if let index = counted.firstIndex(where: { $0.group == group }) { counted[index].count += 1 } else { counted.append((group, 1)) }
        }
        let shown = counted.prefix(3).map { past($0.group, $0.count) }.joined(separator: ", ")
        let rest = counted.dropFirst(3).reduce(0) { $0 + $1.count }
        return capitalized(rest > 0 ? "\(shown) and \(rest) more step\(rest == 1 ? "" : "s")" : shown)
    }

    private static func past(_ group: Group, _ n: Int) -> String {
        func many(_ one: String, _ several: String) -> String { n == 1 ? one : "\(n) \(several)" }
        let times = n == 1 ? "" : " \(n) times"
        return switch group {
        case .web: "searched the web" + times
        case .page: "read " + many("a web page", "web pages")
        case .read: "read " + many("a file", "files")
        case .change: "changed " + many("a file", "files")
        case .command: "ran " + many("a command", "commands")
        case .script: "ran " + many("a script", "scripts")
        case .search: "searched " + (n == 1 ? "once" : "\(n) times")
        case .tool: "used " + many("a tool", "tools")
        case .think: "planned " + (n == 1 ? "once" : "\(n) times")
        case .helper: "had " + many("a helper", "helpers")
        case .aere: "used the browser" + times
        case .memory: "used Aere's memory" + times
        case .earlier: "looked up the earlier chat" + times
        case .ask: "asked you " + many("a question", "questions")
        case .threads: "worked with the project's threads" + times
        case .artifacts: "worked on artifacts" + times
        }
    }

    /// Several of a kind at once: "Searching the web for", "4 things".
    public static func several(_ group: Group, _ n: Int) -> (verb: String, link: String, rest: String) {
        switch group {
        case .web: ("Searching", "the web for", "\(n) things")
        case .page: ("Reading", "", "\(n) web pages")
        case .read: ("Reading", "", "\(n) files")
        case .change: ("Changing", "", "\(n) files")
        case .command: ("Running", "", "\(n) commands")
        case .script: ("Running", "", "\(n) scripts")
        case .search: ("Searching", "for", "\(n) things")
        case .helper: ("\(n) helpers", "", "at work")
        case .artifacts: ("Working", "on", "\(n) artifacts")
        case .aere, .tool, .think, .memory, .earlier, .ask, .threads: ("Using", "", "\(n) tools")
        }
    }

    /// A run of steps that is over, in its line: what was done, then what went wrong and how long it all took.
    /// `done`: nil when it was nothing. `thought`: how long it thought, said when nobody knows how long the steps took.
    public static func line(done: String?, steps: Int, failed: Int, refused: Int, seconds: Int?, thought: Int?) -> String {
        // One step that failed already says so ("Couldn't run the tests").
        let parts = [done,
                     failed > 0 && steps > 1 ? "\(failed) failed" : nil,
                     refused > 0 && steps > 1 ? refused == steps ? "\(refused) steps weren't allowed" : "\(refused) not allowed" : nil,
                     steps > 0 && (seconds ?? 0) > 0 ? seconds.map(clock) : thought.map { "thought \($0) s" }]
        return capitalized(parts.compactMap { $0 }.joined(separator: " · "))
    }

    /// "14 s", "1:14", "1:02:09".
    public static func clock(_ seconds: Int) -> String {
        let all = max(0, seconds), (hours, minutes, rest) = (all / 3600, all / 60 % 60, all % 60)
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        return all < 60 ? "\(all) s" : hours == 0 ? "\(minutes):\(two(rest))" : "\(hours):\(two(minutes)):\(two(rest))"
    }

    /// From the first of `steps` to the last that ended. Nil: nobody knows, or it is under a second.
    public static func seconds(of steps: [some AgentStepSaid]) -> Int? {
        guard let from = steps.compactMap(\.began).min(), let to = steps.compactMap(\.ended).max(), to.timeIntervalSince(from) >= 1 else { return nil }
        return whole(to.timeIntervalSince(from))
    }

    /// Whole seconds. (Another machine may send any number as a time.)
    static func whole(_ seconds: TimeInterval) -> Int { Int(min(max(seconds, 0), 1e9)) }

    /// Each step by its place, a helper's own right under it.
    public static func ordered(_ steps: [some AgentStepSaid]) -> [Int] {
        guard steps.contains(where: { $0.helper != nil }) else { return Array(steps.indices) }
        let helpers = Set(steps.map(\.id))
        var under: [String: [Int]] = [:], own: [Int] = []
        for (index, step) in steps.enumerated() {
            if let helper = step.helper, helper != step.id, helpers.contains(helper) { under[helper, default: []].append(index) } else { own.append(index) }
        }
        var out: [Int] = []
        func add(_ index: Int) {
            out.append(index)
            under.removeValue(forKey: steps[index].id)?.forEach(add)
        }
        own.forEach(add)
        // (Two that name each other: they stand at the end.)
        return out + under.values.joined().sorted()
    }

    // MARK: Text

    /// `text` without the marks around `code` and **bold** words, for a label that shows none. Only pairs go, and nothing else
    /// does (a link keeps its address: the person has to see it).
    public static func withoutMarks(_ text: String) -> String {
        guard text.contains("`") || text.contains("**") else { return text }
        return text.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*(?=\S)([^*]+?)(?<=\S)\*\*"#, with: "$1", options: .regularExpression)
    }

    /// One line without control, format (bidi, zero-width) or line-separator characters, runs of blanks collapsed;
    /// truncated to `limit` characters when given.
    public static func oneLine(_ text: String, limit: Int? = nil) -> String {
        if let limit, let head = head(text, limit: limit) { return head }
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: out += " "
            default: out.unicodeScalars.append(scalar)
            }
        }
        let flat = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        guard let limit, flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }

    /// (Perf) `oneLine(text, limit:)` of a long text from its head only: the line is decided by its first `limit + 1`
    /// characters, so a 4,000-character tool output or a 20,000-character thought isn't folded whole for a 600-character
    /// line (the Agent pane's activity rows do this for every tool on every redraw while a turn runs). Looks at the first
    /// `2 * limit + 64` scalars; nil when the text is shorter or that head doesn't decide the line (runs of blanks or
    /// long grapheme clusters filled it): the caller then folds the whole text, as before.
    private static func head(_ text: String, limit: Int) -> String? {
        guard limit > 0 else { return nil }
        let scalars = text.unicodeScalars
        guard let end = scalars.index(scalars.startIndex, offsetBy: 2 * limit + 64, limitedBy: scalars.endIndex),
              end < scalars.endIndex else { return nil }
        // The same scalar-for-scalar replacement as below, over the head only.
        var folded = String.UnicodeScalarView()
        for scalar in scalars[..<end] {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: folded.append(" ")
            default: folded.append(scalar)
            }
        }
        let head = String(folded)
        // Every character of the head but its last is a character of the whole text's fold (the last may go on past
        // the head). Blanks between words become one, none at the start (split + join, built as it goes).
        guard let last = head.indices.last else { return nil }
        var flat = ""
        var blank = false
        for character in head[..<last] {
            if character == " " {
                blank = true
                continue
            }
            if blank, !flat.isEmpty { flat.append(" ") }
            blank = false
            flat.append(character)
        }
        guard flat.count > limit else { return nil }
        return String(flat.prefix(limit - 1)) + "…"
    }

    /// The JSON object in `text` (the whole text, or from its first "{" to its last "}"), nil when there is none.
    public static func jsonObject(in text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close else { return nil }
        let candidate = String(trimmed[open...close])
        guard candidate.utf8.count <= 64 * 1024,
              let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)) as? [String: Any] else { return nil }
        return object
    }

    /// Output without the Markdown fence some harnesses wrap it in ("```console … ```").
    public static func withoutFences(_ output: String) -> String {
        var lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") else { return output }
        lines.removeFirst()
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    public static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
