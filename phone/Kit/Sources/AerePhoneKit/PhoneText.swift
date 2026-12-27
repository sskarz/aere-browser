//
//  PhoneText.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) An agent's answer as blocks to draw, read by the Mac app's own parser. The text is the agent's, so it is
//  never trusted: no HTML, only web and mail links can be pressed, and what a picture named in it may load is its Mac's to say (`PhoneMedia`).
//

import AereAgentKit
import Foundation

public enum PhoneBlock: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// "1.", or nil for a bullet.
        public var number: String?
        public var depth: Int
        /// Nil: it has no checkbox.
        public var isChecked: Bool?
        public var text: String
    }

    case heading(level: Int, String)
    case paragraph(String)
    case list([Item])
    case quote(String)
    case code(language: String, String)
    case table(header: [String], rows: [[String]])
    case rule
    /// Pictures, videos and sounds that stand together.
    case media([PhoneMediaName])

    /// `showsAll`: for what the person is asked to approve (`AgentPaneMarkdownParser.parse`). `findsMedia`: otherwise a picture stays the
    /// text it is written as. While it streams, nothing half written is seen (`AgentPaneStreamingMarkdown`).
    public static func read(_ text: String, isStreaming: Bool = false, showsAll: Bool = false, findsMedia: Bool = false) -> [PhoneBlock] {
        let blocks = AgentPaneMarkdownParser.parse(isStreaming ? AgentPaneStreamingMarkdown.settled(text) : text, finished: !isStreaming, showsAll: showsAll)
        return (findsMedia && !showsAll ? AgentPaneMediaText.pieces(blocks) : blocks.map(AgentPaneMediaText.Piece.block)).map { piece in
            guard case .block(let block) = piece else {
                if case .media(let items) = piece { return .media(items.map(PhoneMediaName.init)) }
                return .media([])
            }
            return switch block {
            case .heading(let level, let text): .heading(level: level, text)
            case .paragraph(let text): .paragraph(text)
            case .list(let items): .list(items.map { Item(number: $0.number, depth: $0.depth, isChecked: $0.checked, text: $0.text) })
            case .quote(let text): .quote(text)
            case .code(let language, let text): .code(language: language, text)
            case .table(let header, let rows, _): .table(header: header, rows: rows)
            case .rule: .rule
            }
        }
    }
}

public enum PhoneText {
    public static func mayOpen(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased()) }

    /// `text` with every character that wouldn't show, or that turns the text around, written out: "⟨U+202E⟩". For what the
    /// person is asked to allow.
    public static func visible(_ text: String) -> String {
        RemoteAskText.visible(text)
    }

    /// What Copy and Share give of a message or an answer.
    public static func shared(_ text: String) -> String { AgentPaneMediaText.shared(text) }

    /// A line of an answer as `AttributedString(markdown:)` reads all of its links.
    public static func markdown(_ line: String) -> String { AgentPaneMarkdownAddress.spelledOut(line) }

    /// "t3" when that thread of the project sent the message, not the person.
    public static func thread(sending entry: RemoteEntry) -> String? { AereInlineRefs.threadLabel(from: entry.from) }

    /// A link without the name and password that may stand before its site: "https://bank.example@evil.example" looks like the bank's.
    public static func withoutName(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() != "mailto" else { return url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        (parts.user, parts.password) = (nil, nil)
        return parts.url
    }

    /// Where a link leads that somebody else wrote, as a question.
    public static func site(_ url: URL) -> String {
        url.scheme?.lowercased() == "mailto" ? "Write an email?" : "Open \(visible(url.host() ?? "this link"))?"
    }

    /// All of it, as far as it fits.
    public static func address(_ url: URL) -> String {
        let whole = url.absoluteString
        return visible(whole.count > 300 ? whole.prefix(300) + "\u{2026}" : whole)
    }

    /// The names of a message's files that aren't shown themselves.
    public static func files(of entry: RemoteEntry, showsMedia: Bool) -> [String] {
        var names = entry.files ?? []
        for one in showsMedia ? entry.media ?? [] : [] { if let index = names.firstIndex(of: one.words) { names.remove(at: index) } }
        return names
    }

    /// One step of an agent's work, in the words that say most.
    public static func step(_ tool: RemoteTool) -> String {
        let text = [tool.summary, tool.words, tool.title].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        return RemoteNames.oneLine(text ?? "Used a tool")
    }

    /// The same among the steps of a chat, with how the person's permission for it stands: in the Mac's words, where it says them.
    public static func line(_ tool: RemoteTool) -> String {
        if let line = tool.line.map({ RemoteNames.oneLine(visible($0)) }), !line.isEmpty { return line }
        let ours = handsOn(tool), what = ours?.what ?? step(tool)
        return (ours == nil ? "" : "Aere: ") + (tool.waitsForPermission ? "Waiting for you: \(what)" : tool.wasRefused && tool.plan == nil ? "Didn\u{2019}t run: \(what)" : what)
    }

    /// One of Aere's own tools that gives words to another agent. `key`: where in its input they are.
    private static func handsOn(_ tool: RemoteTool) -> (what: String, key: String)? {
        let title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // (Claude Code's, Codex's and OpenCode's names for them. A command can have any title.)
        guard tool.kind != "execute", let start = ["mcp__aere__", "aere.", "aere_"].first(where: title.hasPrefix) else { return nil }
        return switch title.dropFirst(start.count) {
        case "start_thread": ("start a thread", "task")
        case "message_thread": ("message a thread", "text")
        case "ask_coordinator": ("ask the coordinator something", "question")
        case "report": ("report back to the coordinator", "text")
        default: nil
        }
    }

    /// What stands under an opened step's line.
    public struct Opened: Equatable, Sendable {
        public var line: String
        /// What it gave to another agent.
        public var handedOn: String?
        /// The call as the agent sent it, where the line doesn't say it.
        public var call: String?
        public var output: String?
    }

    public static func opened(_ tool: RemoteTool) -> Opened {
        let line = Self.line(tool), title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ours = handsOn(tool) {
            let input = (tool.detail?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let words = (input?[ours.key] as? String).map { visible($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            // What Aere answers is for the agent, unless it didn't work.
            return Opened(line: words.isEmpty ? line : line.components(separatedBy: " \u{00B7} ")[0], handedOn: words.isEmpty ? nil : words, output: tool.isFailure ? output(tool) : nil)
        }
        let isSaid = title.isEmpty || line.localizedCaseInsensitiveContains(title) || tool.kind != "execute" && tool.line?.hasPrefix("Aere: ") == true
        return Opened(line: line, call: isSaid ? nil : title, output: output(tool))
    }

    /// What the agent did before that Mac's Aere was started again: only its words are left (`ProjectChatStore.savedStepsPrefix`).
    public static func savedSteps(_ entry: RemoteEntry) -> String? {
        let start = "Earlier: "
        return entry.kind == "notice" && entry.text.hasPrefix(start) ? String(entry.text.dropFirst(start.count)) : nil
    }

    /// Nothing runs in these steps until the person allows one.
    public static func waitsForPermission(_ entry: RemoteEntry) -> Bool {
        guard let activity = entry.activity, activity.isRunning else { return false }
        return runs(activity)?.waitsForPermission ?? false
    }

    /// "now", "5m ago". That Mac's clock may be a little ahead: never "in 0s".
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(date) < 60 ? "now" : date.formatted(Date.RelativeFormatStyle(presentation: .numeric, unitsStyle: .narrow))
    }

    /// A chat's entries for people (`PhoneChatRow` puts them on the page). `isOver`: no turn runs (`isOver(_:)`).
    public static func shown(_ entries: [RemoteEntry], isOver: Bool = false) -> [RemoteEntry] {
        var shown = entries.filter { $0.isOnCard != true && $0.from != RemoteEntry.cardAnswers }
        // Steps with something below them are over, unless one of them still runs. (An older Aere on the Mac says they run until the turn ends.)
        for index in shown.indices where shown[index].activity?.isRunning == true && (isOver || index < shown.count - 1 && shown[index].activity.flatMap(runs) == nil) {
            shown[index].activity?.isRunning = false
        }
        return shown
    }

    /// No turn runs in the chat.
    public static func isOver(_ state: RemoteChatState) -> Bool { state.turnSeconds == nil && ["ready", "resting", "failed"].contains(state.status) }

    /// The step that runs, else one that waits for the person's permission.
    private static func runs(_ activity: RemoteActivity) -> RemoteTool? { activity.tools.last(where: \.runs) ?? activity.tools.last(where: \.waitsForPermission) }

    /// What Aere told an agent that took over from another. Nil: it is something else, or has a message in it too.
    public static func pickUp(_ entry: RemoteEntry) -> AgentPickUp? {
        // (Only from Aere itself: a message of another agent's can begin with the same words.)
        guard entry.kind == "user", let from = entry.from, from.hasPrefix("your chat with ") || from.hasSuffix(" (hand-off)") || from.hasPrefix("Aere · "), let note = AgentPickUp(note: entry.text) else { return nil }
        return AgentPickUp.end(in: entry.text).map { entry.text[$0...].allSatisfy(\.isWhitespace) } ?? true ? note : nil
    }

    /// The agent before, "Claude Code", where another one took over. Nil: `entry` is something else.
    public static func agentBefore(_ entry: RemoteEntry) -> String? {
        if let before = pickUp(entry)?.agent { return before }
        let start = "your chat with "
        guard entry.kind == "user", let from = entry.from, from.hasPrefix(start), from.count > start.count else { return nil }
        return String(from.dropFirst(start.count))
    }

    /// The agent that took over there: a chat can go from one to the next more than once. `now`: the chat's own.
    public static func agentAfter(_ entry: RemoteEntry, in entries: [RemoteEntry], now: String?) -> String? {
        entries.drop { $0.id != entry.id }.dropFirst().lazy.compactMap(agentBefore).first ?? now
    }

    /// What the person has to do at the Mac, where nothing here can answer it: its browser waits for a site, or a folder brings tools
    /// of its own. Nil: nothing, or it is a question with a page.
    public static func waitsAtTheMac(_ state: RemoteChatState) -> String? {
        guard state.status == "needsYou", state.ask == nil else { return nil }
        let what = state.line.split(separator: "\u{00B7}", maxSplits: 1).dropFirst().first?.trimmingCharacters(in: .whitespaces) ?? ""
        return what.isEmpty ? "Its browser asks about a site, a download or a sign-in." : what
    }

    /// A turn runs there, or waits for its place: there is something to stop. Not for work left in the background, nor for a question
    /// after the turn.
    public static func canStop(_ state: RemoteChatState) -> Bool { state.turnSeconds != nil || state.status == "waiting" }

    /// Where the agent that asks works: "Mac mini, app \u{00B7} own copy". What its project does with new threads says nothing of this one, so
    /// `line` (`RemoteProject.folderLine`) gives only the folder's name, for a chat whose Mac didn't say.
    public static func place(of state: RemoteChatState?, line: String?, on mac: String) -> String {
        var place = state?.folder.map { ($0 as NSString).lastPathComponent } ?? line?.components(separatedBy: " \u{00B7} ")[0] ?? ""
        if state?.folder != nil, state?.isOwnCopy == true { place += " \u{00B7} own copy" }
        return place.isEmpty ? mac : "\(mac), \(place)"
    }

    /// The end of what a step printed, where it says how it went.
    public static func output(_ tool: RemoteTool, lines most: Int = 12) -> String? {
        let text = (tool.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        return (lines.count > most ? "\u{2026}\n" : "") + lines.suffix(most).joined(separator: "\n")
    }

    /// "4 steps", "Thought for 12 s, 4 steps": an activity that is over, when the Mac sent no words for it.
    public static func activity(_ entry: RemoteEntry) -> String {
        guard let activity = entry.activity else { return entry.text }
        if activity.isRunning { return runs(activity).map(line) ?? "Thinking" }
        if !entry.text.isEmpty { return entry.text }
        let count = activity.tools.count + max(0, activity.dropped)
        return count == 0 ? "Thought about it" : count == 1 ? "1 step" : "\(count) steps"
    }
}

extension RemoteTool {
    /// It failed, for the person to see: a plan that they sent back, and what they didn't allow, only failed for the agent.
    public var isFailure: Bool { status == "failed" && plan == nil && !wasRefused }
}

extension RemoteNames {
    public static func oneLine(_ text: String, limit: Int = 200) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "\u{2026}" : line
    }
}

/// What changed in a file, as lines.
public struct PhoneDiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case same, removed, added, skipped }
    public var kind: Kind
    public var text: String

    public static func lines(_ change: RemoteTool.Change) -> [PhoneDiffLine] {
        change.isPatch == true ? patch(change.new) : lines(old: change.old, new: change.new)
    }

    /// What went and what came, with a little of what is around it. Long unchanged parts are left out.
    public static func lines(old: String?, new: String, around: Int = 2) -> [PhoneDiffLine] {
        let before = split(old ?? ""), after = split(new)
        // Byte by byte: Swift takes an \u{E9} and an e with an accent behind it for the same.
        func isSame(_ a: Line, _ b: Line) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
        var start = 0
        while start < min(before.count, after.count), isSame(before[start], after[start]) { start += 1 }
        var end = 0
        while end < min(before.count, after.count) - start, isSame(before[before.count - 1 - end], after[after.count - 1 - end]) { end += 1 }
        var lines: [PhoneDiffLine] = []
        func add(_ kind: Kind, _ some: some Sequence<Line>) { lines += some.map { PhoneDiffLine(kind: kind, text: String($0.text)) } }
        let removed = before[start..<before.count - end], added = after[start..<after.count - end]
        if start > around { lines.append(.init(kind: .skipped, text: "\u{2026}")) }
        add(.same, before[max(0, start - around)..<start])
        let between = changes(Array(removed), Array(added), around: around, isSame: isSame)
        lines += between.lines
        add(.same, after[(after.count - end)..<min(after.count, after.count - end + around)])
        if end > around { lines.append(.init(kind: .skipped, text: "\u{2026}")) }
        // Nothing of it shows in the lines above.
        if old != nil {
            let ends = Set(between.removed.compactMap(\.end)), newEnds = Set(between.added.compactMap(\.end))
            func differs(_ a: Line, _ b: Line) -> Bool { a.end != nil && b.end != nil && a.end != b.end }
            let differ = zip(before.prefix(start), after.prefix(start)).contains(where: differs) || zip(before.suffix(end), after.suffix(end)).contains(where: differs)
            if differ || between.same.contains(where: differs) || (!ends.isEmpty && !newEnds.isEmpty && ends != newEnds) { lines.append(.init(kind: .skipped, text: "Line ends change (Windows or Mac)")) }
        }
        return lines
    }

    /// The part between the first and the last line that changed: what stays the same in it stands there once.
    private static func changes(_ before: [Line], _ after: [Line], around: Int, isSame: (Line, Line) -> Bool)
        -> (lines: [PhoneDiffLine], removed: [Line], added: [Line], same: [(Line, Line)]) {
        // Finding them takes long in very long parts: those show all that went, then all that came.
        guard !before.isEmpty, !after.isEmpty, before.count + after.count <= 2_000 else {
            let lines = before.map { PhoneDiffLine(kind: .removed, text: String($0.text)) } + after.map { PhoneDiffLine(kind: .added, text: String($0.text)) }
            return (lines, before, after, [])
        }
        var gone = Set<Int>(), new = Set<Int>()
        for change in after.difference(from: before, by: isSame) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): new.insert(offset)
            }
        }
        var lines: [PhoneDiffLine] = [], same: [(Line, Line)] = [], old = 0, now = 0
        while old < before.count || now < after.count {
            while gone.contains(old) {
                lines.append(.init(kind: .removed, text: String(before[old].text)))
                old += 1
            }
            while new.contains(now) {
                lines.append(.init(kind: .added, text: String(after[now].text)))
                now += 1
            }
            var run: [PhoneDiffLine] = []
            while old < before.count, now < after.count, !gone.contains(old), !new.contains(now) {
                same.append((before[old], after[now]))
                run.append(.init(kind: .same, text: String(after[now].text)))
                old += 1
                now += 1
            }
            lines += run.count > 2 * around + 1 ? run.prefix(around) + [.init(kind: .skipped, text: "\u{2026}")] + run.suffix(around) : run
        }
        return (lines, gone.sorted().map { before[$0] }, new.sorted().map { after[$0] }, same)
    }

    /// `end`: nil after the last line, which has none.
    private typealias Line = (text: Substring, end: Character?)

    /// Windows' "\r\n" is one character of its own.
    private static func split(_ text: String) -> [Line] {
        guard !text.isEmpty else { return [] }
        var lines: [Line] = [], rest = text[...]
        while let at = rest.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            lines.append((rest[..<at], rest[at]))
            rest = rest[rest.index(after: at)...]
        }
        return lines + [(rest, nil)]
    }

    /// A patch as `diff -u` writes it: a sign before each line. Every line stands there, and one without a sign as it came.
    public static func patch(_ text: String) -> [PhoneDiffLine] {
        var all = split(text)
        while all.last?.text.isEmpty == true { all.removeLast() }
        return all.map { line in
            switch line.text.first {
            case "+": PhoneDiffLine(kind: .added, text: String(line.text.dropFirst()))
            case "-": PhoneDiffLine(kind: .removed, text: String(line.text.dropFirst()))
            case " ": PhoneDiffLine(kind: .same, text: String(line.text.dropFirst()))
            case nil: PhoneDiffLine(kind: .same, text: "")
            default: PhoneDiffLine(kind: .skipped, text: String(line.text))
            }
        }
    }
}
