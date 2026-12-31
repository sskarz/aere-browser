//
//  PhoneChatRows.swift
//  AerePhoneKit
//
//  (2026-12-27, docs/features/iphone-look.md) How a chat's entries stand on the page, by the Mac's rules (`ProjectNoteLine`,
//  `AgentPaneTranscriptView.joinSteps`): what goes between the coordinator and its threads is one quiet line, the steps around it fold
//  into it, and what one agent wrote to another isn't shown where the answer to it is. The Mac app's own code hangs on AppKit: a
//  change to its rules goes here too.
//

import AereAgentKit
import Foundation

/// One quiet line about the coordinator and its threads: "Started Fix the login test", "Asked Photo grid: which sizes?".
public struct PhoneNoteLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case started, asked, forwarded, reported
        /// "Finished", "Failed" ..., without a report.
        case ended(how: String)
        /// A thread wrote to the coordinator.
        case wrote
        /// The coordinator was told about threads whose own line isn't right above.
        case caughtUp
        /// In a thread's own chat: it told the coordinator.
        case told(at: Date)
    }

    public struct Thread: Equatable, Sendable {
        /// Its chat. Nil: nobody knows which.
        public var id: UUID?
        /// "t3". Empty: it has none.
        public var label: String
        public var title: String
        /// What it said, or was asked.
        public var words: String
        public var name: String { title.isEmpty ? label : title }
        /// Its name as it is drawn: an agent may have written it.
        public var shown: String { RemoteNames.oneLine(PhoneText.visible(name), limit: 120) }

        /// `named`: "t3 \u{00B7} Fix the CSS", as the cards have it.
        init(id: UUID?, named: String, words: String) {
            self.id = id
            self.words = words
            let parts = named.components(separatedBy: " \u{00B7} ")
            let isLabel = AereInlineRefs.threadLabel(from: "thread " + parts[0]) != nil
            label = isLabel ? parts[0] : ""
            title = isLabel ? parts.dropFirst().joined(separator: " \u{00B7} ") : named
        }

        func isSame(_ other: Thread) -> Bool {
            if let id, let theirs = other.id { return id == theirs }
            return label.isEmpty && other.label.isEmpty ? title == other.title : label == other.label
        }
    }

    public enum Piece: Equatable, Sendable { case words(String), thread(Thread) }

    public var kind: Kind
    public var threads: [Thread]

    /// Sent by this chat.
    public var isOutgoing: Bool {
        switch kind {
        case .started, .asked, .forwarded, .told: true
        case .reported, .ended, .wrote, .caughtUp: false
        }
    }

    // MARK: What it says

    /// `how` of a thread whose plan the person declined.
    static let planDeclined = "Plan declined"
    /// And of one that reported that it can't go on.
    static let stuck = "Stuck"

    /// The line as it is drawn. No words for what its arrow says: that something came in, or went out. `most`: so many names, and how
    /// many more there are.
    public func pieces(most: Int = .max) -> [Piece] {
        let shown = threads.prefix(max(1, most)), more = threads.count - shown.count
        var names = shown.enumerated().flatMap { index, thread -> [Piece] in
            index == 0 ? [.thread(thread)] : [.words(index == threads.count - 1 ? " and " : ", "), .thread(thread)]
        }
        if more > 0 { names.append(.words(" +\(more)")) }
        return switch kind {
        case .started: [.words("Started ")] + names
        case .asked: [.words(asked)] + names + said
        case .forwarded, .reported: names
        case .wrote: names + said
        case .ended(let how): names + [.words(ended(how))]
        case .caughtUp: threads.isEmpty ? [.words("Caught up on its threads")] : [.words("Caught up on ")] + names
        case .told(let date): [.words((most == 1 ? "Reported back" : "Reported back to the coordinator") + " \u{00B7} " + date.formatted(date: .omitted, time: .shortened))]
        }
    }

    /// All of it, for who hears it.
    public var spoken: String {
        let line = pieces().map { switch $0 { case .words(let words): words; case .thread(let thread): thread.shown } }.joined()
        return switch kind {
        case .forwarded: "Forwarded your message to " + line
        case .reported: line + " reported back"
        default: line
        }
    }

    /// What it leaves to a press: a report, or words the line may cut.
    public var hasMore: Bool { threads.count > 1 || threads.contains { !words(of: $0).isEmpty } }

    /// What stands under a thread's name in the open line.
    public func words(of thread: Thread) -> String {
        switch kind {
        case .started, .forwarded, .caughtUp, .told: ""
        case .asked, .reported, .ended, .wrote: thread.words.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// A report can be long, and all of it is in its thread. What was asked, and what a thread wrote, stands nowhere else.
    public var cutsWords: Bool { if case .ended = kind { true } else { kind == .reported } }

    /// An answer to another project's coordinator goes the same way as a question. (A thread always has its label.)
    private var asked: String { threads.allSatisfy(\.label.isEmpty) ? "Wrote to " : "Asked " }

    private var said: [Piece] {
        guard threads.count == 1 else { return [] }
        let words = RemoteNames.oneLine(PhoneText.visible(threads[0].words))
        return words.isEmpty ? [] : [.words(": " + words)]
    }

    private func ended(_ how: String) -> String {
        let isOne = threads.count == 1
        if how == Self.planDeclined { return isOne ? " waits for you: you declined its plan" : " wait for you: you declined their plans" }
        guard how == "Failed" || how == Self.stuck else { return " \(how.lowercased()) without a report" }
        let why = isOne ? RemoteNames.oneLine(PhoneText.visible(threads[0].words)) : ""
        let what = how != Self.stuck ? " failed" : isOne ? " is stuck" : " are stuck"
        return why.isEmpty ? what : what + ": " + why
    }

    // MARK: Which entry is one

    /// What the coordinator wrote while other threads still worked, by entry id (the Mac's `ProjectNoteLine.foldedAnswers`): the line opens it.
    static func foldedAnswers(_ entries: [RemoteEntry]) -> Set<Int> {
        var folded: Set<Int> = [], folds = false
        for entry in entries {
            if entry.kind == "user" { folds = entry.foldsAnswer == true } else if folds, entry.kind == "agent" { folded.insert(entry.id) }
            // (It asked the person in that turn: what it says to the answer is for them.)
            if folds, entry.kind == "card", case .answered? = RemoteCard(entry)?.kind { folds = false }
        }
        return folded
    }

    /// Nil: `entry` is something else. `inCoordinator`: other chats leave a thread's message out.
    static func of(_ entry: RemoteEntry, inCoordinator: Bool) -> PhoneNoteLine? {
        if entry.kind == "user" {
            if entry.from == RemoteEntry.threadUpdates {
                var threads: [Thread] = []
                for line in entry.text.split(separator: "\n") where line.hasPrefix("- t") {
                    let thread = Thread(id: nil, named: String(line.dropFirst(2).prefix { $0 != " " }), words: "")
                    if !thread.label.isEmpty, !threads.contains(where: thread.isSame) { threads.append(thread) }
                }
                return PhoneNoteLine(kind: .caughtUp, threads: threads)
            }
            guard inCoordinator, let label = PhoneText.thread(sending: entry) else { return nil }
            return PhoneNoteLine(kind: .wrote, threads: [Thread(id: nil, named: label, words: entry.text)])
        }
        guard entry.kind == "card", let card = RemoteCard(entry) else { return nil }
        func line(_ kind: Kind, _ id: UUID?, _ named: String, _ words: String = "") -> PhoneNoteLine { PhoneNoteLine(kind: kind, threads: [Thread(id: id, named: named, words: words)]) }
        return switch card.kind {
        case .started(let thread, let label, let title): line(.started, thread, label.isEmpty ? title : "\(label) \u{00B7} \(title)")
        case .wrote(let thread, let name, let text): line(text == nil ? .forwarded : .asked, thread, name, text ?? "")
        case .report(let thread, let from, let text, let how): line(how.map { .ended(how: $0) } ?? .reported, thread, from, text)
        case .reportedBack(let date): PhoneNoteLine(kind: .told(at: date), threads: [])
        default: nil
        }
    }

    /// The line of each entry that has one, by its place. A note that isn't there is part of a line above: notes one after the other (the
    /// agent's steps may stand between) that say the same share one, and what Aere tells the coordinator about threads named right above
    /// is said already. `thread`: the project's, for one that no card names.
    static func lines(_ notes: [Int: PhoneNoteLine], in entries: [RemoteEntry], thread: (String) -> (id: UUID, title: String)?) -> [Int: PhoneNoteLine] {
        var found: [Int: PhoneNoteLine] = [:], run: [Int] = []
        /// By the label only, with the name a card further up gave it.
        var known: [String: Thread] = [:]
        func named(_ one: Thread) -> Thread {
            var one = one
            if let before = known[one.label] { (one.id, one.title) = (before.id, before.title) } else if let there = thread(one.label) { (one.id, one.title) = (there.id, there.title) }
            return one
        }
        let folded = foldedAnswers(entries)
        for (index, entry) in entries.enumerated() where !PhoneChatRow.isSteps(entry) && !folded.contains(entry.id) {
            guard var note = notes[index] else {
                run = []
                continue
            }
            defer { if entry.kind == "card" { for thread in note.threads where !thread.label.isEmpty { known[thread.label] = thread } } }
            if let first = run.first, found[first]?.isOutgoing != note.isOutgoing { run = [] }
            switch note.kind {
            case .caughtUp:
                let above = run.flatMap { found[$0]?.threads ?? [] }
                if above.isEmpty || !note.threads.allSatisfy({ one in above.contains(where: one.isSame) }) {
                    note.threads = note.threads.map(named)
                    found[index] = note
                }
                // (What comes next is a new turn's.)
                run = []
            case .wrote:
                // Always one of its own: its words stand nowhere else.
                note.threads = note.threads.map(named)
                found[index] = note
                run.append(index)
            default:
                // Asked twice: two lines, so that neither question goes missing.
                if let shared = run.last(where: { found[$0]?.kind == note.kind }), let one = note.threads.first, note.kind != .asked || found[shared]?.threads.contains(where: one.isSame) == false {
                    if let at = found[shared]?.threads.firstIndex(where: one.isSame) { found[shared]?.threads[at] = one } else { found[shared]?.threads.append(one) }
                } else {
                    found[index] = note
                    run.append(index)
                }
            }
        }
        return found
    }
}

/// What stands on a chat's page, from top to bottom.
public struct PhoneChatRow: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// `isUnder`: "Stopped." right below what the person wrote stands with it.
        case entry(RemoteEntry, isUnder: Bool)
        /// `steps`: what the agent did around it, and what it wrote about it while other threads still worked.
        case note(PhoneNoteLine, steps: [RemoteEntry])
        /// The first line of a thread that no message of the person's began.
        case startedBy(String)
        /// One or more consecutive resolved permission history entries folded into a single Whisper Fold Line (`a8` Option A).
        case permissionHistory([PermissionHistory.Item])
    }

    /// The entry's.
    public let id: Int
    public var kind: Kind
    /// To the row above.
    public var gap: Double = 0
    /// The steps its agent is at: the line at the end of the chat says them (`PhoneWork`), and here is only the list, once it is open.
    public var isLive = false

    /// The person's own message, which the coordinator sent on to a thread.
    public static let forwarded = "the coordinator, forwarding your message"

    /// A coordinator's own words to its thread.
    static let relay = "the coordinator"

    /// What another agent wrote to this one: the person reads the answer.
    static func isRelay(_ entry: RemoteEntry) -> Bool {
        entry.kind == "user" && (entry.from == relay || entry.from == "the coordinator's plan" || PhoneText.thread(sending: entry) != nil)
    }

    /// `entries`: what `PhoneText.shown` left. `isWhole`: it is all of the chat, from its start. `live`: the steps under way
    /// (`PhoneWork.live`). `open`: the steps that the person opened there; those stay in a row of their own, and open.
    public static func rows(_ entries: [RemoteEntry], inCoordinator: Bool, isWhole: Bool, live: Int? = nil, open: Set<Int> = [], thread: (String) -> (id: UUID, title: String)?) -> [PhoneChatRow] {
        let notes = Dictionary(uniqueKeysWithValues: entries.enumerated().compactMap { index, entry in PhoneNoteLine.of(entry, inCoordinator: inCoordinator).map { (index, $0) } })
        let lines = PhoneNoteLine.lines(notes, in: entries, thread: thread)
        let folded = inCoordinator ? PhoneNoteLine.foldedAnswers(entries) : []
        var rows: [PhoneChatRow] = [], run: [Int] = [], permRun: [PermissionHistory.Item] = []
        func closePermRun() {
            guard !permRun.isEmpty else { return }
            rows.append(PhoneChatRow(id: permRun[0].id, kind: .permissionHistory(permRun)))
            permRun = []
        }
        /// Steps and lines that follow each other: the first line has the steps of all.
        func close() {
            defer { run = [] }
            let apart = run.filter { entries[$0].kind == "activity" && (entries[$0].id == live || open.contains(entries[$0].id)) }
            run.removeAll(where: apart.contains)
            defer { rows += apart.map { PhoneChatRow(id: entries[$0].id, kind: .entry(entries[$0], isUnder: false), isLive: entries[$0].id == live) } }
            let own = run.filter { lines[$0] != nil }, steps = run.map { entries[$0] }.filter(isSteps)
            for index in own { if let line = lines[index] { rows.append(PhoneChatRow(id: entries[index].id, kind: .note(line, steps: index == own.first ? steps : []))) } }
            if own.isEmpty { rows += steps.map { PhoneChatRow(id: $0.id, kind: .entry($0, isUnder: false)) } }
        }
        // (A Mac can say something before the first message. Not where it says that earlier ones are gone.)
        let first = entries.firstIndex { $0.kind == "user" }.flatMap { first in isWhole && !entries[..<first].contains(where: isCut) ? first : nil }
        // A turn whose answer is folded: the first line of what it is about has its steps, until a card comes, and all it wrote.
        var firstLine: Int?, owner: Int?, ownsSteps = false, passedFolded = false, held: [Int: [RemoteEntry]] = [:]
        for (index, entry) in entries.enumerated() {
            if let perm = Self.permissionHistoryItem(entry) {
                close()
                (firstLine, ownsSteps) = (nil, false)
                if let prev = permRun.last, !PermissionHistory.shouldFold(perm, with: prev) {
                    closePermRun()
                }
                permRun.append(perm)
                continue
            }
            if entry.kind == "user" {
                owner = inCoordinator && entry.foldsAnswer == true ? (lines[index] == nil ? firstLine : index) : nil
                ownsSteps = owner != nil
            }
            if let owner, folded.contains(entry.id) || ownsSteps && isSteps(entry) && entry.id != live && !open.contains(entry.id) {
                closePermRun()
                held[owner, default: []].append(entry)
            } else if isSteps(entry) || notes[index] != nil {
                closePermRun()
                if let line = lines[index] {
                    // (The next note's, after a folded turn.)
                    if passedFolded { close() }
                    passedFolded = false
                    if firstLine == nil, !line.isOutgoing { firstLine = index }
                }
                run.append(index)
                if entry.kind == "user", entry.from == RemoteEntry.threadUpdates { (firstLine, passedFolded) = (nil, owner != nil) }
            } else if !inCoordinator, isRelay(entry) {
                guard index == first else { continue }
                closePermRun()
                close()
                rows.append(PhoneChatRow(id: entry.id, kind: .startedBy(entry.from == "the coordinator's plan" ? "Started from the coordinator\u{2019}s plan" : "Started by the coordinator")))
            } else {
                closePermRun()
                close()
                (firstLine, ownsSteps) = (nil, false)
                let isUnder = entry.kind == "notice" && entry.isProblem != true && rows.last?.part == .person
                rows.append(PhoneChatRow(id: entry.id, kind: .entry(entry, isUnder: isUnder)))
            }
        }
        closePermRun()
        close()
        for index in rows.indices { if case .note(let line, let steps) = rows[index].kind, let own = entries.firstIndex(where: { $0.id == rows[index].id }), let more = held[own] { rows[index].kind = .note(line, steps: steps + more) } }
        // (Folded, the steps under way take no room.)
        for index in rows.indices.dropFirst() where !rows[index].isLive || open.contains(rows[index].id) { rows[index].gap = gap(from: rows[index - 1].part, to: rows[index].part) }
        return rows
    }

    /// The Mac's words where it let go of earlier messages (`ProjectChatStore.trimmedNotice`, `AgentPaneChat.trimmedNotePrefix`).
    private static func isCut(_ entry: RemoteEntry) -> Bool { entry.kind == "notice" && ["Earlier messages", "\u{2026} Earlier lines"].contains(where: entry.text.hasPrefix) }

    // MARK: The space between them

    enum Part { case person, line, answer, small, divider, card }

    /// Converts a resolved permission history entry (never an active pending prompt) into a `PermissionHistory.Item`.
    public static func permissionHistoryItem(_ entry: RemoteEntry) -> PermissionHistory.Item? {
        if entry.kind == "card", let card = RemoteCard(entry),
           case .permission(let thread, let title, let tool, let answer?, let isHeld) = card.kind {
            return PermissionHistory.item(id: entry.id, thread: thread, threadTitle: title, tool: tool,
                                          toolKind: isHeld ? "held" : nil, answer: answer)
        }
        if entry.kind == "notice", entry.isProblem != true {
            return PermissionHistory.item(fromNotice: entry.text, id: entry.id)
        }
        return nil
    }

    var part: Part {
        guard case .entry(let entry, _) = kind else {
            switch kind {
            case .note, .permissionHistory: return .line
            case .startedBy: return .divider
            case .entry: return .card
            }
        }
        return switch entry.kind {
        case "user": entry.from == nil || entry.from == Self.forwarded ? .person : PhoneText.agentBefore(entry) != nil ? .line : .card
        case "activity": .line
        case "agent": .answer
        case "card": if case .away? = RemoteCard(entry)?.kind { .divider } else { .card }
        default: Self.isSteps(entry) ? .line : .small
        }
    }

    static func isSteps(_ entry: RemoteEntry) -> Bool { entry.kind == "activity" || PhoneText.savedSteps(entry) != nil }

    /// The space to a message that comes below the last of `rows`.
    public static func gapToMessage(below rows: [PhoneChatRow]) -> Double { rows.last.map { gap(from: $0.part, to: .person) } ?? 0 }

    /// The Mac's (`AgentPaneStyle.gap`). A line there is only as high as its words, here also as a finger needs it: that much is taken off.
    static func gap(from above: Part, to part: Part) -> Double {
        let air = 11.0
        switch (above, part) {
        case (.line, .line): return 0
        case (.person, .person), (.person, .small): return 8
        case (.divider, _), (_, .divider), (.person, _), (_, .person): return above == .line || part == .line ? 28 - air : 28
        case (.line, _): return 8 - air
        case (_, .line): return 20 - air
        case (_, .small), (.answer, .answer): return 12
        default: return 16
        }
    }
}

// MARK: - At work

/// What stands at the end of a chat while its agent works.
public enum PhoneWork: Equatable, Sendable {
    /// A turn runs: what `AgentStepLine` makes its line of. `what`: the same in short, where the line is only playful words.
    case turn(AgentStepLine.Work, what: String)
    /// No turn runs: it starts, waits for its place, or works in the background.
    case waits(String)

    /// Nil: nothing works. `began`: when the turn did, by this phone's clock.
    public static func of(_ state: RemoteChatState, entries: [RemoteEntry], began: Date? = nil) -> PhoneWork? {
        // (Asked beside its work, it goes on with that: `RemoteAsk.holdsTurn`.)
        let goesOn = state.ask?.holdsTurn == false && state.turnSeconds != nil
        guard state.ask == nil || goesOn, goesOn || ["working", "starting", "waiting"].contains(state.status) else { return nil }
        guard goesOn || state.status == "working", state.turnSeconds != nil else { return .waits(state.line.isEmpty ? "Working" : state.line) }
        if let last = entries.last, PhoneText.waitsForPermission(last) { return .turn(.init(waiting: "Waiting for you"), what: "waiting for you") }
        let ahead = began.flatMap { began in state.turnBegan.map { began.timeIntervalSince($0) } }
        let steps = steps(entries, ahead: ahead), reading = reading(entries)
        let what = reading?.lowercased() ?? (entries.last?.kind == "agent" ? "writing" : steps.contains(where: \.isOpen) ? "working" : "thinking")
        return .turn(.init(steps: steps, began: began, instead: reading), what: what)
    }

    /// The steps its agent is at, the last thing in the chat, where the line at the end says them, or what waits for the person there.
    /// `isCurrent`: its Mac is there. (While it isn't, there is no such line.)
    public static func live(_ state: RemoteChatState, entries: [RemoteEntry], isCurrent: Bool = true) -> RemoteEntry? {
        let isSaid = if case .turn? = of(state, entries: entries) { isCurrent } else { state.ask.map { $0.holdsTurn != false } ?? (PhoneText.waitsAtTheMac(state) != nil) }
        return isSaid ? entries.last.flatMap { $0.activity?.isRunning == true ? $0 : nil } : nil
    }

    /// The coordinator's turn is about what its threads just said, and it hasn't written anything yet.
    private static func reading(_ entries: [RemoteEntry]) -> String? {
        var wrote = false
        for entry in entries.reversed() {
            if entry.kind == "agent", !entry.text.isEmpty { wrote = true }
            if wrote, entry.kind == "card", case .answered? = RemoteCard(entry)?.kind { return nil }
            guard entry.kind == "user" else { continue }
            // (What is folded away doesn't show: it still reads.)
            if wrote, entry.foldsAnswer != true { return nil }
            guard entry.from == RemoteEntry.threadUpdates, let count = PhoneNoteLine.of(entry, inCoordinator: true)?.threads.count, count > 0 else { return nil }
            return count == 1 ? "Reading a report" : "Reading \(count) reports"
        }
        return nil
    }

    /// As the Mac has them (`AgentPaneChat.stepsUnderWay`). `ahead`: how far this phone's clock is ahead of that machine's.
    private static func steps(_ entries: [RemoteEntry], ahead: TimeInterval?) -> [AgentLineStep] {
        func here(_ date: Date?) -> Date? { date.flatMap { date in ahead.map(date.addingTimeInterval) } }
        var steps: [AgentLineStep] = []
        for entry in entries.reversed() {
            if entry.kind == "user" { break }
            if let activity = entry.activity {
                guard activity.isRunning || activity.tools.contains(where: \.runs) else { continue }
                let row = AgentLineStep.of(activity.tools).map { step in
                    var step = step
                    (step.began, step.ended) = (here(step.began), here(step.ended))
                    return step
                }
                AgentLineStep.add(row, isRunning: activity.isRunning, above: &steps)
            } else if case .artifact(let artifact)? = RemoteCard(entry)?.kind, artifact.state == "making" {
                AgentLineStep.add([AgentLineStep(id: "artifact \(entry.id)", verb: "Making", rest: "an artifact", group: .artifacts, isOpen: true)], isRunning: true, above: &steps)
            }
        }
        return steps
    }
}

extension PhoneText {
    /// The first part of a long message and how many lines are left out, by the Mac's measure (`AgentPastedText.folded`). Nil: it shows whole.
    public static func folded(_ text: String, lines most: Int = 12, characters: Int = 1200) -> (shown: String, hiddenLines: Int)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        guard lines.count > most + 2 || text.count > characters + 200 else { return nil }
        var shown = lines.prefix(most).joined(separator: "\n"), isCut = false
        if shown.count > characters {
            let cut = shown.prefix(characters), atWord = cut.lastIndex(where: \.isWhitespace).map { cut[..<$0] } ?? cut
            shown = String(atWord.count > characters / 2 ? atWord : cut)
            isCut = true
        }
        shown = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        let hidden = lines.count - shown.split(omittingEmptySubsequences: false) { $0.isNewline }.count
        return (shown + (isCut ? "\u{2026}" : "\n\u{2026}"), max(0, hidden))
    }
}
