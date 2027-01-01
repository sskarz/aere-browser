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
//  What a text refers to is found by `AereInlineRefs`, which the iPhone app uses too.
//

import AppKit
import Foundation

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
    /// How long "GitHub has no such PR" is trusted (a repository the person can't see may become visible).
    static var missingFor: TimeInterval = 1800
    /// At most this many `gh` calls at once.
    static let maxRunning = 3
    /// (Review) At most this many `gh` calls in `budgetWindow`: links can't use up the person's GitHub API quota.
    static var budget = 60
    static let budgetWindow: TimeInterval = 600
    /// At most this many PRs remembered (the oldest answers go first).
    static let maxKnown = 1000

    private static var known: [String: Info] = [:]
    private static var running: Set<String> = []
    private static var waiting: [AereInlineRefs.Pull] = []
    private static var waitingKeys: Set<String> = []
    /// One PR's `gh` call failed (not a "no such PR"): it isn't asked again until then.
    private static var failedUntil: [String: Date] = [:]
    /// When the calls in the budget window started.
    private static var callTimes: [Date] = []
    /// After `gh` couldn't answer at all (not installed, not signed in), nothing is asked until then.
    private static var quietUntil: Date?
    /// `gh` calls made (tests).
    private(set) static var calls = 0

    static func info(_ pull: AereInlineRefs.Pull) -> Info? { known[pull.key] }

    /// The state when known. With `asks` (not while an answer streams), asks `gh` in the background when it isn't
    /// known, or when an open one may have changed.
    static func state(of pull: AereInlineRefs.Pull, asks: Bool = true) -> Info? {
        let info = known[pull.key]
        if asks {
            let age = info.map { Date().timeIntervalSince($0.checkedAt) } ?? .infinity
            let stale: Bool = switch info?.state {
            case .open, .draft: age > openFor
            case .merged, .closed: false
            case nil: info == nil || age > missingFor
            }
            if stale { request(pull) }
        }
        return info
    }

    static func resetForTests() {
        known = [:]
        running = []
        waiting = []
        waitingKeys = []
        failedUntil = [:]
        callTimes = []
        quietUntil = nil
        calls = 0
        testAnswer = nil
        openFor = 120
        missingFor = 1800
        budget = 60
    }

    private static func request(_ pull: AereInlineRefs.Pull) {
        guard !running.contains(pull.key), !waitingKeys.contains(pull.key) else { return }
        if let quietUntil, quietUntil > Date(), testAnswer == nil { return }
        if let until = failedUntil[pull.key], until > Date() { return }
        guard AereSettings.shared.agentsEnabled || testAnswer != nil else { return }
        waiting.append(pull)
        waitingKeys.insert(pull.key)
        startNext()
    }

    private static func startNext() {
        let now = Date()
        callTimes.removeAll { now.timeIntervalSince($0) > budgetWindow }
        while running.count < maxRunning, !waiting.isEmpty {
            guard callTimes.count < budget else {
                // Over budget: the rest wait for a later look (the next time an answer draws them).
                waiting.removeAll()
                waitingKeys.removeAll()
                return
            }
            let pull = waiting.removeFirst()
            waitingKeys.remove(pull.key)
            running.insert(pull.key)
            calls += 1
            callTimes.append(now)
            Task { @MainActor in
                let answer = await ask(pull)
                running.remove(pull.key)
                switch answer {
                case .found(let info):
                    let old = known[pull.key]
                    if known.count >= maxKnown, old == nil,
                       let oldest = known.min(by: { $0.value.checkedAt < $1.value.checkedAt })?.key {
                        known.removeValue(forKey: oldest)
                    }
                    known[pull.key] = info
                    // Only a new state or title draws again (a re-check that finds the same changes nothing).
                    if old?.state != info.state || old?.title != info.title || old == nil { AgentPaneInlineLinks.changed() }
                case .failed:
                    failedUntil[pull.key] = Date().addingTimeInterval(300)
                case .unavailable:
                    // No `gh`, or not signed in: quiet for a while (the links stay, with a grey mark).
                    quietUntil = Date().addingTimeInterval(600)
                    waiting.removeAll()
                    waitingKeys.removeAll()
                }
                startNext()
            }
        }
    }

    private enum Answer {
        case found(Info)
        /// This one call failed (a rate limit, a 5xx, a repository it may not see).
        case failed
        /// `gh` isn't there or isn't signed in.
        case unavailable
    }

    private static func ask(_ pull: AereInlineRefs.Pull) async -> Answer {
        if let testAnswer { return await testAnswer(pull).map(Answer.found) ?? .failed }
        var environment = AgentWorktrees.environment
        guard let gh = AgentDetector.resolve("gh", inPath: environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin") else {
            return .unavailable
        }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        // The owner, name and number come from a pattern of letters, digits and ".-_" only: one argument, no shell.
        // Only standard output is read (`gh api` prints GitHub's answer there, an error's too).
        let result = await AgentDetector.run(gh, ["api", "repos/\(pull.repo.owner)/\(pull.repo.name)/pulls/\(pull.number)",
                                                 "--jq", "{state: .state, draft: .draft, merged: .merged, title: .title}"],
                                             environment: environment, timeout: 20)
        let now = Date()
        if result.status != 0 {
            // GitHub answered that there is no such PR: that is an answer (a "#157" that is an issue stays plain).
            if result.output.contains("Not Found") { return .found(Info(state: nil, title: nil, checkedAt: now)) }
            // gh's exit status 4: not signed in.
            return result.status == 4 || result.launchError != nil ? .unavailable : .failed
        }
        guard let data = result.output.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failed }
        let state: State
        if object["merged"] as? Bool == true { state = .merged }
        else if (object["state"] as? String)?.lowercased() == "closed" { state = .closed }
        else if object["draft"] as? Bool == true { state = .draft }
        else { state = .open }
        return .found(Info(state: state, title: object["title"] as? String, checkedAt: now))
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
    var profileID: UUID? = nil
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
    static func of(_ chat: AgentPaneChat, fallbackProfileID: UUID? = nil) -> AgentPaneLinkContext {
        var folders: [URL] = []
        if let working = chat.workplace.workingFolder ?? chat.workplace.folder { folders.append(working) }
        if let space = chat.projectSpaceID, let project = AereProjects.project(space) {
            for folder in project.folders where !folders.contains(folder.url) { folders.append(folder.url) }
        }
        let profileID = chat.profileID ?? chat.projectSpaceID.flatMap(AereProjects.project)?.profileID ?? fallbackProfileID
        return AgentPaneLinkContext(projectID: chat.projectSpaceID, profileID: profileID, folders: folders)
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

// MARK: - Files

@MainActor
enum AgentPaneFileLinks {
    /// The artifact of this Aere whose kept file `path` is.
    static func artifact(_ path: String) -> (id: UUID, version: Int)? {
        let root = ArtifactFiles.root(storage: AereArtifacts.storage).standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return nil }
        return AereInlineRefs.artifact(inPath: path)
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
    /// (Review) How many answers on show draw links of each project: only those projects' threads are looked at again.
    private static var watchers: [UUID: Int] = [:]

    static func watch(_ project: UUID?, _ delta: Int) {
        guard let project else { return }
        let count = (watchers[project] ?? 0) + delta
        if count > 0 { watchers[project] = count } else { watchers.removeValue(forKey: project); lastThreads.removeValue(forKey: project) }
    }

    /// Marks a run made from `[words](thread:t3)` (its value: "t3").
    static let threadRefKey = NSAttributedString.Key("aere.inline.threadRef")
    /// Marks a run made from `[words](artifact:a23)` (its value: "a23").
    static let artifactRefKey = NSAttributedString.Key("aere.inline.artifactRef")
    /// Marks a run made from `[words](/a/path)` (its value: the path, `AereInlineRefs.filePath`).
    static let fileRefKey = NSAttributedString.Key("aere.inline.fileRef")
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
                for project in Array(lastThreads.keys) where watchers[project] != nil {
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
        AgentPaneArtifactRefs.testArtifacts = nil
    }

    /// Whether `text` may hold anything this draws (cheap; most paragraphs skip `decorate`).
    static func mayHaveRefs(_ text: NSAttributedString) -> Bool {
        let string = text.string
        if string.contains("github.com/") || string.range(of: #"#\d"#, options: .regularExpression) != nil { return true }
        if string.range(of: #"(?i)\b(prs?|pull request)\b"#, options: .regularExpression) != nil { return true }
        if string.range(of: #"\b[ta]\d"#, options: .regularExpression) != nil { return true }
        var found = false
        for key in [threadRefKey, artifactRefKey, fileRefKey] where !found {
            text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, _, stop in
                if value != nil { found = true; stop.pointee = true }
            }
        }
        return found
    }

    /// What a drawn text shows, for telling whether drawing it again changed anything (attachments compare by
    /// identity, so the attributed strings themselves never do): its characters and each link's kind, state and
    /// tooltip (its title).
    static func signature(_ text: NSAttributedString?) -> String? {
        guard let text else { return nil }
        var out = text.string
        text.enumerateAttribute(drawnKey, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let value = value as? String else { return }
            let tip = text.attribute(.toolTip, at: range.location, effectiveRange: nil) as? String ?? ""
            out += "|\(range.location):\(value):\(tip)"
        }
        return out
    }

    /// `text` with its thread and PR references drawn as links with their state marks. Unchanged when it has none.
    /// `asks` false (an answer still streaming): GitHub isn't asked about PRs (a number may still be growing).
    static func decorate(_ text: NSAttributedString, in context: AgentPaneLinkContext, asks: Bool = true) -> NSAttributedString {
        guard text.length > 0, mayHaveRefs(text) else { return text }
        let threads: [String: AgentPaneThreadRefs.Thread] = context.projectID.map { project in
            if let known = lastThreads[project] { return known }
            let now = AgentPaneThreadRefs.threads(in: project)
            lastThreads[project] = now
            install()
            return now
        } ?? [:]
        let hasArtifacts = AgentPaneArtifactRefs.hasCandidate(in: text, key: artifactRefKey)
        if hasArtifacts { AgentPaneArtifactRefs.installObserver() }
        let artifacts = hasArtifacts ? AgentPaneArtifactRefs.artifacts(in: context) : [:]
        let repo = context.repo
        let out = NSMutableAttributedString(attributedString: text)
        var edits: [(NSRange, NSAttributedString)] = []
        let whole = NSRange(location: 0, length: text.length)

        // Links the agent wrote: "[PR 157](https://github.com/…/pull/157)" and "[Fix export](thread:t3)", each one link
        // (and one mark) however its words are styled inside.
        var count = 0
        text.enumerateAttribute(threadRefKey, in: whole) { value, range, _ in
            guard let id = value as? String, let thread = threads[id], count < AereInlineRefs.maxPerBlock else { return }
            count += 1
            let words = (text.string as NSString).substring(with: range)
            edits.append((range, threadLink(thread, words: words, base: text.attributes(at: range.location, effectiveRange: nil))))
        }
        AgentPaneArtifactRefs.apply(to: out, from: text, key: artifactRefKey, artifacts: artifacts, count: &count)
        text.enumerateAttribute(fileRefKey, in: whole) { value, range, _ in
            guard let path = value as? String, let url = AereInlineRefs.address(ofFile: path) else { return }
            // (It keeps its words as they are styled.)
            let artifact = AgentPaneFileLinks.artifact(path)
            out.addAttributes([.link: url, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: AereTheme.Swatch.inkFaint.nsColor,
                               .toolTip: artifact.flatMap { AereArtifacts.artifact($0.id)?.title } ?? path,
                               drawnKey: artifact == nil ? "file:\(path)" : "artifact:\(path)"], range: range)
        }
        text.enumerateAttribute(.link, in: whole) { value, range, _ in
            guard let url = value as? URL, let pull = AereInlineRefs.pull(in: url), count < AereInlineRefs.maxPerBlock else { return }
            count += 1
            let base = text.attributes(at: range.location, effectiveRange: nil)
            var words = (text.string as NSString).substring(with: range)
            if words.contains("github.com/") { words = label(of: pull, repo: repo) }
            edits.append((range, pullLink(pull, words: words, base: base, confirmedOnly: false, asks: asks)
                ?? NSAttributedString(string: words, attributes: base)))
        }

        // Plain words: a bare PR address, "PR 157", "#157", "t3", "a23".
        text.enumerateAttributes(in: whole) { attributes, range, _ in
            guard attributes[.link] == nil, attributes[threadRefKey] == nil, attributes[artifactRefKey] == nil, attributes[fileRefKey] == nil, attributes[codeKey] == nil else { return }
            let piece = (text.string as NSString).substring(with: range)
            for match in AereInlineRefs.scan(piece, threads: !threads.isEmpty, artifacts: !artifacts.isEmpty) where count < AereInlineRefs.maxPerBlock {
                count += 1
                let at = NSRange(location: range.location + match.range.location, length: match.range.length)
                let words = (piece as NSString).substring(with: match.range)
                switch match.found {
                case .pullLink(let pull):
                    if let link = pullLink(pull, words: label(of: pull, repo: repo), base: attributes, confirmedOnly: false, asks: asks) {
                        edits.append((at, link))
                    }
                case .pullNumber(let number):
                    guard let repo else { continue }
                    if let link = pullLink(AereInlineRefs.Pull(repo: repo, number: number), words: words, base: attributes,
                                           confirmedOnly: false, asks: asks) {
                        edits.append((at, link))
                    }
                case .hashNumber(let number):
                    guard let repo else { continue }
                    if let link = pullLink(AereInlineRefs.Pull(repo: repo, number: number), words: words, base: attributes,
                                           confirmedOnly: true, asks: asks) {
                        edits.append((at, link))
                    }
                case .thread(let id):
                    guard let thread = threads[id] else { continue }
                    edits.append((at, threadLink(thread, words: words, base: attributes)))
                case .artifact(let handle):
                    guard let artifact = artifacts[handle] else { continue }
                    edits.append((at, AgentPaneArtifactRefs.link(artifact, words: words, base: attributes)))
                }
            }
        }
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            out.replaceCharacters(in: range, with: replacement)
        }
        return out
    }

    /// "PR 157", or "owner/repo#157" for another repository's.
    static func label(of pull: AereInlineRefs.Pull, repo: AereInlineRefs.Repo?) -> String {
        repo == pull.repo ? "PR \(pull.number)" : "\(pull.repo.slug)#\(pull.number)"
    }

    private static func pullLink(_ pull: AereInlineRefs.Pull, words: String, base: [NSAttributedString.Key: Any],
                                 confirmedOnly: Bool, asks: Bool) -> NSAttributedString? {
        let info = AerePullRequests.state(of: pull, asks: asks)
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
        out.append(gap(attributes))
        out.append(NSAttributedString(string: words, attributes: attributes))
        return out
    }

    private static func threadLink(_ thread: AgentPaneThreadRefs.Thread, words: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let shownTitle = AereInlineRefs.displayTitle(forWords: words, threadTitle: thread.title, threadID: thread.id)
        var attributes = base
        attributes.removeValue(forKey: threadRefKey)
        attributes[.link] = URL(string: "\(AereInlineRefs.threadScheme):\(thread.key.uuidString)")!
        attributes[.underlineStyle] = 0
        attributes[.underlineColor] = NSColor.clear
        attributes[.foregroundColor] = (thread.state == .resolved ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).nsColor
        attributes[.toolTip] = "\(thread.id) · \(thread.title) · \(thread.state.name)"
        attributes[drawnKey] = "thread:\(thread.id):\(thread.state)"
        let font = base[.font] as? NSFont ?? AgentPaneMarkdownStyle.bodyFont
        return hairlineTag(thread: thread, title: shownTitle, font: font, attributes: attributes)
    }

    /// Option B · Hand-Drawn Hairline Tag attachment (card fill, 1.5pt ink border, 7pt radius, hard ink offset shadow,
    /// live state mark, and real thread title — never cryptic bare "tN").
    private static func hairlineTag(thread: AgentPaneThreadRefs.Thread, title: String, font: NSFont,
                                    attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let tagFont = NSFont.systemFont(ofSize: max(11, font.pointSize - 1.25), weight: .semibold)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let measured = (title as NSString).boundingRect(
            with: NSSize(width: 260, height: 100),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: tagFont]
        )
        let textWidth = ceil(min(260, measured.width))
        let iconSide: CGFloat = 12
        let padLeft: CGFloat = 6
        let iconGap: CGFloat = 4.5
        let padRight: CGFloat = 8
        let shadowOffset: CGFloat = thread.state == .resolved ? 1.0 : 1.5
        let tagHeight = ceil(max(19, font.capHeight + 10))
        let tagWidth = ceil(padLeft + iconSide + iconGap + textWidth + padRight)
        let totalSize = NSSize(width: tagWidth + shadowOffset + 1.5, height: tagHeight + shadowOffset + 1.5)

        let image = NSImage(size: totalSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let dark = AereTheme.Swatch.isDark(NSAppearance.currentDrawing())
            let isResolved = thread.state == .resolved
            let pillRect = CGRect(x: 0.75, y: 0.75, width: tagWidth - 0.5, height: tagHeight - 0.5)
            let radius: CGFloat = 7

            // Hard offset shadow (Option B)
            let shadowRect = pillRect.offsetBy(dx: shadowOffset, dy: shadowOffset)
            let shadowPath = CGPath(roundedRect: shadowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            if isResolved {
                ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
            } else if dark {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
            } else {
                ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: false))
            }
            ctx.addPath(shadowPath)
            ctx.fillPath()

            // Card fill + 1.5pt ink border
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.addPath(pillPath)
            ctx.fillPath()

            let borderSwatch: AereTheme.Swatch = isResolved ? .inkSecondary : .ink
            ctx.setStrokeColor(borderSwatch.cgColor(dark: dark))
            ctx.setLineWidth(1.5)
            ctx.addPath(pillPath)
            ctx.strokePath()

            // Tiny live state mark inside pill
            let iconRect = CGRect(x: pillRect.minX + padLeft, y: pillRect.midY - iconSide / 2, width: iconSide, height: iconSide).insetBy(dx: 0.9, dy: 0.9)
            drawThreadMark(state: thread.state, in: iconRect, ctx: ctx, dark: dark)

            // Real thread title
            let textColor = (isResolved ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).nsColor
            let textRect = CGRect(x: pillRect.minX + padLeft + iconSide + iconGap,
                                  y: pillRect.midY - ceil(tagFont.capHeight) / 2 - 2.0,
                                  width: textWidth,
                                  height: ceil(tagFont.ascender - tagFont.descender) + 1)
            (title as NSString).draw(in: textRect, withAttributes: [
                .font: tagFont,
                .foregroundColor: textColor,
                .paragraphStyle: style,
            ])
            return true
        }
        image.accessibilityDescription = "\(title), \(thread.state.name) thread"

        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: floor((font.ascender + font.descender - totalSize.height) / 2),
                                   width: totalSize.width, height: totalSize.height)
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttributes(attributes, range: NSRange(location: 0, length: out.length))
        out.addAttribute(.underlineStyle, value: 0, range: NSRange(location: 0, length: out.length))
        return out
    }

    private static func drawThreadMark(state: AgentPaneThreadRefs.State, in r: CGRect, ctx: CGContext, dark: Bool) {
        let ink: AereTheme.Swatch = switch state {
        case .needsYou: .accent
        case .working: .unread
        case .idle: .inkSecondary
        case .resolved: .inkSecondary
        }
        ctx.saveGState()
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(ink.cgColor(dark: dark))
        ctx.setFillColor(ink.cgColor(dark: dark))
        switch state {
        case .working:
            ctx.setStrokeColor(ink.cgColor(dark: dark).copy(alpha: 0.28) ?? ink.cgColor(dark: dark))
            ctx.strokeEllipse(in: r)
            ctx.setStrokeColor(ink.cgColor(dark: dark))
            let center = CGPoint(x: r.midX, y: r.midY)
            ctx.addArc(center: center, radius: r.width / 2, startAngle: -.pi / 2, endAngle: .pi / 3, clockwise: false)
            ctx.strokePath()
        case .needsYou:
            ctx.strokeEllipse(in: r)
            ctx.fillEllipse(in: r.insetBy(dx: r.width * 0.28, dy: r.height * 0.28))
        case .idle:
            ctx.strokeEllipse(in: r)
            ctx.fillEllipse(in: r.insetBy(dx: r.width * 0.34, dy: r.height * 0.34))
        case .resolved:
            ctx.strokeEllipse(in: r)
            ctx.move(to: CGPoint(x: r.minX + r.width * 0.27, y: r.midY + r.height * 0.02))
            ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.68))
            ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.32))
            ctx.strokePath()
        }
        ctx.restoreGState()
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

    /// Between a mark and its words: a narrow no-break space (a mark never ends a line without its words), no underline.
    private static func gap(_ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var plain = attributes
        // Zero and clear, not absent: the text view underlines a link that says nothing about it.
        plain[.underlineStyle] = 0
        plain[.underlineColor] = NSColor.clear
        return NSAttributedString(string: "\u{202F}", attributes: plain)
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
