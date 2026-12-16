//
//  AgentPaneInlineLinks.swift
//  Aere Browser
//
//  (2026-12-16, thread links and PR chips, like Claude Projects) What an agent writes about a project's threads and
//  GitHub pull requests is drawn as live links in its answer:
//    • a thread ("[Fix export](thread:t3)", or a bare "t3" of this project) gets the thread's state mark (working,
//      needs you, idle, resolved) and opens the thread in the project's panel;
//    • a pull request (its github.com link, "PR 157", "PR #157", or "#157" once GitHub confirms it is a PR) gets a pull
//      mark coloured by its real state (open, draft, merged, closed) and opens the PR in a new tab.
//  Nothing is invented: a thread is linked only when the project has it, a PR's state comes only from the person's own
//  GitHub CLI (`gh`), and with no `gh` (or no answer) the PR is a plain link with a grey mark. "PR 157" is linked only
//  when the chat's folders lead to exactly one GitHub repository (its `origin` remote).
//
//  Every agent's answer goes through the same Markdown renderer, so this works the same for each harness (Claude Code,
//  Codex, Antigravity, Copilot, OpenCode). Aere adds nothing to how an agent runs: the aere-projects skill only says
//  how to name a thread so it shows as a link.
//

import AppKit
import Foundation

// MARK: - What a text refers to (pure)

nonisolated enum AereInlineRefs {
    struct Repo: Hashable, Sendable {
        var owner: String
        var name: String
        var slug: String { "\(owner)/\(name)" }
    }

    struct Pull: Hashable, Sendable {
        var repo: Repo
        var number: Int
        var key: String { "\(repo.slug.lowercased())#\(number)" }
        var url: URL { URL(string: "https://github.com/\(repo.owner)/\(repo.name)/pull/\(number)")! }
    }

    enum Found: Equatable {
        /// A pull request by its address.
        case pullLink(Pull)
        /// "PR 157" / "PR #157" / "pull request 157": a PR of the chat's repository.
        case pullNumber(Int)
        /// "#157": a PR only once GitHub says so.
        case hashNumber(Int)
        /// "t3".
        case thread(String)
    }

    struct Match: Equatable {
        var range: NSRange
        var found: Found
    }

    /// The scheme of a thread link Aere draws ("aere-thread:<thread key>").
    static let threadScheme = "aere-thread"

    private static let pullLink = try! NSRegularExpression(
        pattern: #"https?://(?:www\.)?github\.com/([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100})/pull/(\d{1,7})(?:/[A-Za-z0-9/_-]*)?(?:[?#][^\s)\]]*)?"#)
    private static let pullWords = try! NSRegularExpression(
        pattern: #"(?<![\w#/])(?:PRs?|[Pp]ull [Rr]equest)\s?#?(\d{1,7})\b"#)
    private static let hash = try! NSRegularExpression(pattern: #"(?<![\w#/&])#(\d{1,7})\b(?![-/]\w)"#)
    private static let threadID = try! NSRegularExpression(pattern: #"(?<![\w#/.@-])t(\d{1,3})\b(?![.\-/@]\w)"#)

    /// The thread id a link's address names ("thread:t3", "aere-thread:t3", "#t3"), nil for any other address.
    static func threadID(inLink link: URL) -> String? {
        let scheme = link.scheme?.lowercased()
        let rest: String
        if scheme == "thread" || scheme == "aere-thread" {
            rest = String(link.absoluteString.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if scheme == nil, let fragment = link.fragment, link.path.isEmpty {
            rest = fragment
        } else {
            return nil
        }
        let id = rest.lowercased()
        guard id.count >= 2, id.count <= 4, id.hasPrefix("t"), Int(id.dropFirst()) != nil else { return nil }
        return id
    }

    /// The pull request a github.com address names (nil: not a PR address).
    static func pull(in url: URL) -> Pull? {
        let text = url.absoluteString
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = pullLink.firstMatch(in: text, range: range), match.range.location == 0,
              let number = Int((text as NSString).substring(with: match.range(at: 3))) else { return nil }
        let ns = text as NSString
        return Pull(repo: Repo(owner: ns.substring(with: match.range(at: 1)), name: trimmedRepoName(ns.substring(with: match.range(at: 2)))),
                    number: number)
    }

    /// Every reference in `text`, in order, never overlapping (a PR link wins over the "#157" inside it).
    static func scan(_ text: String, threads: Bool) -> [Match] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var found: [Match] = []
        func free(_ range: NSRange) -> Bool { !found.contains { NSIntersectionRange($0.range, range).length > 0 } }
        if text.contains("github.com/") {
            for match in pullLink.matches(in: text, range: all) {
                guard let number = Int(ns.substring(with: match.range(at: 3))) else { continue }
                let repo = Repo(owner: ns.substring(with: match.range(at: 1)), name: trimmedRepoName(ns.substring(with: match.range(at: 2))))
                found.append(Match(range: match.range, found: .pullLink(Pull(repo: repo, number: number))))
            }
        }
        if text.range(of: "pr", options: .caseInsensitive) != nil || text.range(of: "pull", options: .caseInsensitive) != nil {
            for match in pullWords.matches(in: text, range: all) where free(match.range) {
                if let number = Int(ns.substring(with: match.range(at: 1))) {
                    found.append(Match(range: match.range, found: .pullNumber(number)))
                }
            }
        }
        if text.contains("#") {
            for match in hash.matches(in: text, range: all) where free(match.range) {
                if let number = Int(ns.substring(with: match.range(at: 1))) {
                    found.append(Match(range: match.range, found: .hashNumber(number)))
                }
            }
        }
        if threads, text.contains("t") {
            for match in threadID.matches(in: text, range: all) where free(match.range) {
                found.append(Match(range: match.range, found: .thread("t" + ns.substring(with: match.range(at: 1)))))
            }
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// The GitHub repository of a git remote address (https, ssh or scp-like), nil for anything else.
    static func repo(fromRemote remote: String) -> Repo? {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "ssh://", "git://", "git+ssh://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) {
            text = String(text[text.index(after: at)...])
        }
        let lower = text.lowercased()
        let rest: Substring
        if lower.hasPrefix("github.com:") || lower.hasPrefix("github.com/") {
            rest = text.dropFirst("github.com/".count)
        } else if lower.hasPrefix("www.github.com/") {
            rest = text.dropFirst("www.github.com/".count)
        } else {
            return nil
        }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]), name = trimmedRepoName(String(parts[1]))
        guard !owner.isEmpty, !name.isEmpty, owner.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              name.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else { return nil }
        return Repo(owner: owner, name: name)
    }

    private static func trimmedRepoName(_ name: String) -> String {
        var name = name
        if name.lowercased().hasSuffix(".git") { name = String(name.dropLast(4)) }
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }
}

// MARK: - Pull request states (the person's `gh`)

@MainActor
enum AerePullRequests {
    enum State: String, Equatable, Sendable {
        case open, draft, merged, closed
        var name: String {
            switch self {
            case .open: "Open"
            case .draft: "Draft"
            case .merged: "Merged"
            case .closed: "Closed"
            }
        }
    }

    struct Info: Equatable, Sendable {
        /// nil: GitHub has no such PR (a "#157" that is an issue, or a wrong number).
        var state: State?
        var title: String?
        var checkedAt: Date
    }

    /// (Tests) Answers instead of `gh` (nil: no answer, as with no `gh`).
    static var testAnswer: ((AereInlineRefs.Pull) async -> Info?)?
    /// How long an open or draft PR's state is trusted before it is asked again.
    static var openFor: TimeInterval = 120
    /// At most this many `gh` calls at once.
    static let maxRunning = 3

    private static var known: [String: Info] = [:]
    private static var running: Set<String> = []
    private static var waiting: [AereInlineRefs.Pull] = []
    /// After `gh` couldn't answer (not installed, not signed in), nothing is asked until then.
    private static var quietUntil: Date?
    /// `gh` calls made (tests).
    private(set) static var calls = 0

    static func info(_ pull: AereInlineRefs.Pull) -> Info? { known[pull.key] }

    /// The state when known; asks `gh` (in the background) when it isn't, or when an open one may have changed.
    static func state(of pull: AereInlineRefs.Pull) -> Info? {
        let info = known[pull.key]
        let stale = info.map { ($0.state == .open || $0.state == .draft) && Date().timeIntervalSince($0.checkedAt) > openFor } ?? true
        if stale { request(pull) }
        return info
    }

    static func resetForTests() {
        known = [:]
        running = []
        waiting = []
        quietUntil = nil
        calls = 0
        testAnswer = nil
        openFor = 120
    }

    private static func request(_ pull: AereInlineRefs.Pull) {
        guard !running.contains(pull.key), !waiting.contains(pull) else { return }
        if let quietUntil, quietUntil > Date(), testAnswer == nil { return }
        guard AereSettings.shared.agentsEnabled || testAnswer != nil else { return }
        waiting.append(pull)
        startNext()
    }

    private static func startNext() {
        while running.count < maxRunning, !waiting.isEmpty {
            let pull = waiting.removeFirst()
            running.insert(pull.key)
            calls += 1
            Task { @MainActor in
                let answer = await ask(pull)
                running.remove(pull.key)
                if let answer {
                    // Only a new state or title draws the links again; the same answer just counts as fresh.
                    let old = known[pull.key]
                    known[pull.key] = answer
                    if old == nil || old?.state != answer.state || old?.title != answer.title { AgentPaneInlineLinks.changed() }
                } else if testAnswer == nil {
                    // No `gh`, not signed in, or offline: quiet for a while (the links stay, with a grey mark).
                    quietUntil = Date().addingTimeInterval(600)
                    waiting.removeAll()
                }
                startNext()
            }
        }
    }

    private static func ask(_ pull: AereInlineRefs.Pull) async -> Info? {
        if let testAnswer { return await testAnswer(pull) }
        var environment = AgentWorktrees.environment
        guard let gh = AgentDetector.resolve("gh", inPath: environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin") else {
            return nil
        }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        // The owner, name and number come from a pattern of letters, digits and ".-_" only: one argument, no shell.
        let result = await AgentDetector.run(gh, ["api", "repos/\(pull.repo.owner)/\(pull.repo.name)/pulls/\(pull.number)",
                                                 "--jq", "{state: .state, draft: .draft, merged: .merged, title: .title}"],
                                             environment: environment, timeout: 20, includeErrors: true)
        let now = Date()
        if result.status != 0 {
            // GitHub answered that there is no such PR: that is an answer (a "#157" that is an issue stays plain).
            return result.output.contains("Not Found") || result.output.contains("HTTP 404") ? Info(state: nil, title: nil, checkedAt: now) : nil
        }
        guard let data = result.output.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let state: State
        if object["merged"] as? Bool == true { state = .merged }
        else if (object["state"] as? String)?.lowercased() == "closed" { state = .closed }
        else if object["draft"] as? Bool == true { state = .draft }
        else { state = .open }
        return Info(state: state, title: object["title"] as? String, checkedAt: now)
    }
}

// MARK: - Repositories of folders (their `origin` remote)

@MainActor
enum AereFolderRepos {
    private static var known: [String: AereInlineRefs.Repo?] = [:]
    private static var running: Set<String> = []
    /// (Tests) The repository of a folder instead of asking git.
    static var testRepo: ((URL) -> AereInlineRefs.Repo?)?

    static func resetForTests() {
        known = [:]
        running = []
        testRepo = nil
    }

    /// The folder's GitHub repository when known (`.some(nil)`: it has none); asks git in the background when not.
    static func repo(of folder: URL) -> AereInlineRefs.Repo?? {
        if let testRepo { return .some(testRepo(folder)) }
        let path = folder.standardizedFileURL.path
        if let found = known[path] { return .some(found) }
        guard !running.contains(path) else { return nil }
        running.insert(path)
        Task { @MainActor in
            let result = await AgentDetector.run("/usr/bin/git", ["-C", path, "remote", "get-url", "origin"],
                                                 environment: AgentWorktrees.environment, timeout: 10)
            let repo = result.status == 0 ? AereInlineRefs.repo(fromRemote: result.output) : nil
            known[path] = .some(repo)
            running.remove(path)
            // Answers draw "PR 157" as a link now, and the threads panel's "#157" chips open it.
            if repo != nil { AgentPaneInlineLinks.changed(); ProjectSpaces.changed() }
        }
        return nil
    }
}

// MARK: - Where an answer was written

/// What an answer's links are resolved against: its project (threads) and its folders (the repository of "PR 157").
struct AgentPaneLinkContext: Equatable {
    var projectID: UUID?
    var folders: [URL] = []

    /// The one GitHub repository of the folders (nil: none known yet, or more than one).
    @MainActor
    var repo: AereInlineRefs.Repo? {
        var found: Set<AereInlineRefs.Repo> = []
        for folder in folders {
            if case .some(.some(let repo)) = AereFolderRepos.repo(of: folder) { found.insert(repo) }
        }
        return found.count == 1 ? found.first : nil
    }

    /// The context of `chat`: its project (threads link only there) and every folder it or its project works in.
    @MainActor
    static func of(_ chat: AgentPaneChat) -> AgentPaneLinkContext {
        var folders: [URL] = []
        if let working = chat.workplace.workingFolder ?? chat.workplace.folder { folders.append(working) }
        if let space = chat.projectSpaceID, let project = AereProjects.project(space) {
            for folder in project.folders where !folders.contains(folder.url) { folders.append(folder.url) }
        }
        return AgentPaneLinkContext(projectID: chat.projectSpaceID, folders: folders)
    }
}

// MARK: - Threads of a project

@MainActor
enum AgentPaneThreadRefs {
    enum State: Equatable {
        case working, needsYou, idle, resolved
        var name: String {
            switch self {
            case .working: "Working"
            case .needsYou: "Needs you"
            case .idle: "Idle"
            case .resolved: "Resolved"
            }
        }
    }

    struct Thread: Equatable {
        var key: UUID
        var id: String
        var title: String
        var state: State
    }

    /// (Tests) The threads of a project instead of the live ones.
    static var testThreads: ((UUID) -> [Thread])?

    /// The project's threads by id ("t3"), live and saved, as the threads panel lists them.
    static func threads(in projectID: UUID) -> [String: Thread] {
        if let testThreads { return Dictionary(testThreads(projectID).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        var out: [String: Thread] = [:]
        let live = ProjectSpaces.threads(in: projectID).filter { !ProjectDeletion.isHidden(thread: $0.projectKey) }
        for chat in live {
            guard let id = ProjectSpaces.threadID(of: chat) else { continue }
            let state: State
            if ProjectChatStore.record(chat.projectKey)?.resolved == true {
                state = .resolved
            } else {
                switch ProjectSpaces.status(of: chat).kind {
                case .needsYou: state = .needsYou
                case .working, .starting, .waiting: state = .working
                default: state = .idle
                }
            }
            out[id] = Thread(key: chat.projectKey, id: id, title: ProjectSpaces.title(of: chat), state: state)
        }
        let liveKeys = Set(live.map(\.projectKey))
        for record in ProjectChatStore.records(in: projectID)
            where record.role == .thread && !liveKeys.contains(record.key) && !ProjectDeletion.isHidden(thread: record.key) {
            guard let number = record.number, out["t\(number)"] == nil else { continue }
            out["t\(number)"] = Thread(key: record.key, id: "t\(number)", title: record.title ?? AereAgent(kind: record.kind).displayName,
                                       state: record.resolved ? .resolved : .idle)
        }
        return out
    }

    /// The thread a link opens ("aere-thread:<key>").
    static func key(in url: URL) -> UUID? {
        guard url.scheme?.lowercased() == AereInlineRefs.threadScheme else { return nil }
        return UUID(uuidString: String(url.absoluteString.drop(while: { $0 != ":" }).dropFirst()))
    }
}

// MARK: - Drawing them

@MainActor
enum AgentPaneInlineLinks {
    /// A thread's or a PR's state changed, or a folder's repository became known: answers draw their links again.
    static let didChangeNotification = Notification.Name("aere.agentPane.inlineLinks.didChange")
    private static var scheduled = false
    private static var observer: NSObjectProtocol?
    /// The last threads seen per project (a project change that leaves them as they were draws nothing again).
    private static var lastThreads: [UUID: [String: AgentPaneThreadRefs.Thread]] = [:]

    /// Marks a run made from `[words](thread:t3)` (its value: "t3").
    static let threadRefKey = NSAttributedString.Key("aere.inline.threadRef")
    /// Marks inline `code` (never linked).
    static let codeKey = NSAttributedString.Key("aere.inline.code")
    /// Marks what this file drew (a test reads what it is).
    static let drawnKey = NSAttributedString.Key("aere.inline.drawn")

    static func changed() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            scheduled = false
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    /// Projects' threads changing (state, title, a new one) is passed on, only when what a link shows changed.
    static func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                var moved = false
                for project in Array(lastThreads.keys) {
                    let now = AgentPaneThreadRefs.threads(in: project)
                    if now != lastThreads[project] { lastThreads[project] = now; moved = true }
                }
                if moved { changed() }
            }
        }
    }

    static func resetForTests() {
        lastThreads = [:]
        AgentPaneThreadRefs.testThreads = nil
    }

    /// Whether `text` may hold anything this draws (cheap; most paragraphs skip `decorate`).
    nonisolated static func mayHaveRefs(_ text: NSAttributedString) -> Bool {
        let string = text.string
        if string.contains("github.com/") || string.contains("#") { return true }
        if string.range(of: "pr", options: .caseInsensitive) != nil || string.range(of: "pull", options: .caseInsensitive) != nil { return true }
        var thread = false
        text.enumerateAttribute(threadRefKey, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { thread = true; stop.pointee = true }
        }
        if thread { return true }
        return string.contains(where: { $0 == "t" || $0 == "T" })
    }

    /// `text` with its thread and PR references drawn as links with their state marks. Unchanged when it has none.
    static func decorate(_ text: NSAttributedString, in context: AgentPaneLinkContext) -> NSAttributedString {
        guard text.length > 0, mayHaveRefs(text) else { return text }
        let threads: [String: AgentPaneThreadRefs.Thread] = context.projectID.map { project in
            if let known = lastThreads[project] { return known }
            let now = AgentPaneThreadRefs.threads(in: project)
            lastThreads[project] = now
            install()
            return now
        } ?? [:]
        let repo = context.repo
        let out = NSMutableAttributedString(attributedString: text)
        var edits: [(NSRange, NSAttributedString)] = []
        let whole = NSRange(location: 0, length: text.length)

        // Links the agent wrote: "[PR 157](https://github.com/…/pull/157)" and "[Fix export](thread:t3)".
        text.enumerateAttributes(in: whole) { attributes, range, _ in
            if let id = attributes[threadRefKey] as? String {
                guard let thread = threads[id] else { return }
                let words = (text.string as NSString).substring(with: range)
                edits.append((range, threadLink(thread, words: words, base: attributes)))
            } else if let url = attributes[.link] as? URL, let pull = AereInlineRefs.pull(in: url) {
                var words = (text.string as NSString).substring(with: range)
                if words.contains("github.com/") { words = label(of: pull, repo: repo) }
                edits.append((range, pullLink(pull, words: words, base: attributes, confirmedOnly: false) ?? NSAttributedString(string: words, attributes: attributes)))
            }
        }

        // Plain words: a bare PR address, "PR 157", "#157", "t3".
        text.enumerateAttributes(in: whole) { attributes, range, _ in
            guard attributes[.link] == nil, attributes[threadRefKey] == nil, attributes[codeKey] == nil else { return }
            let piece = (text.string as NSString).substring(with: range)
            for match in AereInlineRefs.scan(piece, threads: !threads.isEmpty) {
                let at = NSRange(location: range.location + match.range.location, length: match.range.length)
                let words = (piece as NSString).substring(with: match.range)
                switch match.found {
                case .pullLink(let pull):
                    if let link = pullLink(pull, words: label(of: pull, repo: repo), base: attributes, confirmedOnly: false) { edits.append((at, link)) }
                case .pullNumber(let number):
                    guard let repo else { continue }
                    if let link = pullLink(AereInlineRefs.Pull(repo: repo, number: number), words: words, base: attributes, confirmedOnly: false) {
                        edits.append((at, link))
                    }
                case .hashNumber(let number):
                    guard let repo else { continue }
                    if let link = pullLink(AereInlineRefs.Pull(repo: repo, number: number), words: words, base: attributes, confirmedOnly: true) {
                        edits.append((at, link))
                    }
                case .thread(let id):
                    guard let thread = threads[id] else { continue }
                    edits.append((at, threadLink(thread, words: words, base: attributes)))
                }
            }
        }
        guard !edits.isEmpty else { return text }
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            out.replaceCharacters(in: range, with: replacement)
        }
        return out
    }

    /// Whether two drawings of the same piece show the same links (words, states, titles). Marks and colours are new
    /// objects each time, so the attributed strings themselves never compare equal.
    static func same(_ a: NSAttributedString?, _ b: NSAttributedString?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        guard a.string == b.string else { return false }
        func links(_ text: NSAttributedString) -> [String] {
            var out: [String] = []
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                guard let drawn = attributes[drawnKey] as? String else { return }
                out.append("\(range.location)|\(drawn)|\(attributes[.link] ?? "")|\(attributes[.toolTip] ?? "")")
            }
            return out
        }
        return links(a) == links(b)
    }

    /// "PR 157", or "owner/repo#157" for another repository's.
    static func label(of pull: AereInlineRefs.Pull, repo: AereInlineRefs.Repo?) -> String {
        repo == pull.repo ? "PR \(pull.number)" : "\(pull.repo.slug)#\(pull.number)"
    }

    private static func pullLink(_ pull: AereInlineRefs.Pull, words: String, base: [NSAttributedString.Key: Any],
                                 confirmedOnly: Bool) -> NSAttributedString? {
        let info = AerePullRequests.state(of: pull)
        if let info, info.state == nil { return nil }  // GitHub has no such PR
        if confirmedOnly && info == nil { return nil }  // "#157": only once it is known to be a PR
        var attributes = base
        attributes[.link] = pull.url
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        attributes[.underlineColor] = AereTheme.Swatch.inkFaint.nsColor
        attributes[.foregroundColor] = AereTheme.Swatch.ink.nsColor
        let state = info?.state
        var tip = "\(pull.repo.slug)#\(pull.number)"
        if let state { tip += " · \(state.name)" }
        if let title = info?.title, !title.isEmpty { tip += " · \(title)" }
        attributes[.toolTip] = tip
        attributes[drawnKey] = "pr:\(pull.number):\(state?.rawValue ?? "unknown")"
        let font = base[.font] as? NSFont ?? AgentPaneMarkdownStyle.bodyFont
        let out = NSMutableAttributedString(attributedString: mark(.pull(state), font: font, attributes: attributes))
        out.append(NSAttributedString(string: "\u{2009}" + words, attributes: attributes))
        return out
    }

    private static func threadLink(_ thread: AgentPaneThreadRefs.Thread, words: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var attributes = base
        attributes.removeValue(forKey: threadRefKey)
        attributes[.link] = URL(string: "\(AereInlineRefs.threadScheme):\(thread.key.uuidString)")!
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        attributes[.underlineColor] = AereTheme.Swatch.accent.nsColor.withAlphaComponent(0.55)
        attributes[.foregroundColor] = AereTheme.Swatch.ink.nsColor
        attributes[.toolTip] = "\(thread.id) · \(thread.title) · \(thread.state.name)"
        attributes[drawnKey] = "thread:\(thread.id):\(thread.state)"
        let font = base[.font] as? NSFont ?? AgentPaneMarkdownStyle.bodyFont
        let out = NSMutableAttributedString(attributedString: mark(.thread(thread.state), font: font, attributes: attributes))
        out.append(NSAttributedString(string: "\u{2009}" + words, attributes: attributes))
        return out
    }

    // MARK: Marks

    enum Mark: Equatable {
        case thread(AgentPaneThreadRefs.State)
        case pull(AerePullRequests.State?)
    }

    /// GitHub's state colours, a little softer on Aere's paper.
    static func color(of state: AerePullRequests.State?) -> AereTheme.Swatch {
        switch state {
        case .open: AereTheme.Swatch(light: 0x2D7A46, dark: 0x6BC58A)
        case .merged: AereTheme.Swatch(light: 0x7547C2, dark: 0xB392F0)
        case .closed: AereTheme.Swatch.accent
        case .draft, nil: AereTheme.Swatch.inkSecondary
        }
    }

    private static func mark(_ kind: Mark, font: NSFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let side = ceil(font.capHeight + 4)
        let attachment = NSTextAttachment()
        attachment.image = image(kind, side: side)
        attachment.bounds = NSRect(x: 0, y: floor((font.capHeight - side) / 2), width: side, height: side)
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttributes(attributes, range: NSRange(location: 0, length: out.length))
        out.addAttribute(.underlineStyle, value: 0, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// The mark, drawn when shown (so it follows light and dark).
    static func image(_ kind: Mark, side: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let dark = AereTheme.Swatch.isDark(NSAppearance.currentDrawing())
            let r = rect.insetBy(dx: 1.2, dy: 1.2)
            ctx.setLineWidth(1.2)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            switch kind {
            case .thread(let state):
                let ink: AereTheme.Swatch = state == .needsYou ? .accent : (state == .resolved ? .ink : .inkSecondary)
                ctx.setStrokeColor(ink.cgColor(dark: dark))
                ctx.setFillColor(ink.cgColor(dark: dark))
                switch state {
                case .working:
                    // A ring with three dots: talking.
                    ctx.strokeEllipse(in: r)
                    let d = max(1.4, r.width / 8)
                    for i in -1...1 {
                        let x = r.midX + CGFloat(i) * r.width / 4.2
                        ctx.fillEllipse(in: CGRect(x: x - d / 2, y: r.midY - d / 2, width: d, height: d))
                    }
                case .needsYou:
                    ctx.strokeEllipse(in: r)
                    ctx.fillEllipse(in: r.insetBy(dx: r.width * 0.3, dy: r.height * 0.3))
                case .idle:
                    ctx.strokeEllipse(in: r)
                case .resolved:
                    ctx.strokeEllipse(in: r)
                    ctx.move(to: CGPoint(x: r.minX + r.width * 0.28, y: r.midY + r.height * 0.02))
                    ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.68))
                    ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.32))
                    ctx.strokePath()
                }
            case .pull(let state):
                let ink = color(of: state)
                ctx.setStrokeColor(ink.cgColor(dark: dark))
                let dot = r.width * 0.28
                // Left: a branch line with a dot at each end; right: the PR's dot, an arc into the line (merged), a
                // line up to the top with a crossing (closed) or a dashed line (draft).
                let left = CGRect(x: r.minX, y: r.minY, width: dot, height: dot)
                let bottom = CGRect(x: r.minX, y: r.maxY - dot, width: dot, height: dot)
                let right = CGRect(x: r.maxX - dot, y: r.maxY - dot, width: dot, height: dot)
                ctx.strokeEllipse(in: left)
                ctx.strokeEllipse(in: bottom)
                ctx.move(to: CGPoint(x: left.midX, y: left.maxY))
                ctx.addLine(to: CGPoint(x: bottom.midX, y: bottom.minY))
                ctx.strokePath()
                ctx.strokeEllipse(in: right)
                switch state {
                case .merged:
                    ctx.move(to: CGPoint(x: left.midX, y: left.maxY + 0.5))
                    ctx.addQuadCurve(to: CGPoint(x: right.midX, y: right.minY), control: CGPoint(x: right.midX, y: left.maxY))
                    ctx.strokePath()
                case .draft, nil:
                    ctx.setLineDash(phase: 0, lengths: [1.2, 1.6])
                    ctx.move(to: CGPoint(x: right.midX, y: right.minY))
                    ctx.addLine(to: CGPoint(x: right.midX, y: r.minY + 0.6))
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                case .closed:
                    let x = right.midX, y = r.minY + dot * 0.9, s = dot * 0.7
                    ctx.move(to: CGPoint(x: x - s, y: y - s)); ctx.addLine(to: CGPoint(x: x + s, y: y + s))
                    ctx.move(to: CGPoint(x: x + s, y: y - s)); ctx.addLine(to: CGPoint(x: x - s, y: y + s))
                    ctx.strokePath()
                case .open:
                    ctx.move(to: CGPoint(x: right.midX, y: right.minY))
                    ctx.addLine(to: CGPoint(x: right.midX, y: r.minY + dot * 0.8))
                    ctx.addLine(to: CGPoint(x: left.maxX + 1.2, y: r.minY + dot * 0.8))
                    ctx.strokePath()
                    // The arrow head into the branch.
                    ctx.move(to: CGPoint(x: left.maxX + 3, y: r.minY + dot * 0.8 - 2))
                    ctx.addLine(to: CGPoint(x: left.maxX + 1.2, y: r.minY + dot * 0.8))
                    ctx.addLine(to: CGPoint(x: left.maxX + 3, y: r.minY + dot * 0.8 + 2))
                    ctx.strokePath()
                }
            }
            return true
        }
        image.accessibilityDescription = switch kind {
        case .thread(let state): state.name
        case .pull(let state): state?.name ?? "Pull request"
        }
        return image
    }
}
