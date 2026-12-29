//
//  AgentStepLine.swift
//  AereAgentKit
//
//  (2026-12-27, docs/features/agent-step-line.md) What an agent does now, as one line that changes, instead of a list that grows.
//  No drawing in here: which sentence stands there at a moment, since when, and when it is time to look again. The Mac app
//  (`AgentPaneWorkingView`) and Aere Agents (`WorkLine`) draw it.
//

import Foundation

/// A step as the line sees it.
nonisolated public struct AgentLineStep: Equatable, Sendable {
    public var id: String
    /// "Searching", "the web for", "“ink trails”": the middle goes where there is little room.
    public var verb: String
    public var link: String
    public var rest: String
    public var group: AgentStepWords.Group
    /// It runs: not over, and not waiting for the person.
    public var isOpen: Bool
    /// The agent hasn't said yet what it is ("Using a tool").
    public var isVague: Bool
    /// Nil: nobody knows, as with one from an older Aere on another machine.
    public var began: Date?
    public var ended: Date?

    public init(id: String, verb: String, link: String = "", rest: String, group: AgentStepWords.Group, isOpen: Bool, isVague: Bool = false,
                began: Date? = nil, ended: Date? = nil) {
        self.id = id
        self.verb = verb
        self.link = link
        self.rest = rest
        self.group = group
        self.isOpen = isOpen
        self.isVague = isVague
        self.began = began
        self.ended = ended
    }

    /// `phrase`: by who knows more of the step than its harness said.
    public init(_ step: some AgentStepSaid, phrase: AgentStepWords.Phrase? = nil, group: AgentStepWords.Group? = nil) {
        let phrase = phrase ?? AgentStepWords.phrase(of: step), tense = step.tense
        // One that is over stays in the words it had: no jump to "Searched" and back between two steps.
        let parts = phrase.parts(in: tense == .refused ? .refused : .runs)
        let isHelper = step.isHelper, isKnown = !parts.verb.isEmpty
        self.init(id: step.id, verb: isHelper ? isKnown ? "A helper is \(parts.verb.lowercased())" : "A helper:" : parts.verb,
                  link: parts.link, rest: AgentStepWords.oneLine(AgentStepWords.withoutAddresses(parts.rest), limit: 160), group: group ?? AgentStepWords.group(of: step),
                  isOpen: tense == .runs, isVague: phrase.isVague, began: step.began, ended: step.ended)
    }

    /// What the line needs of a turn's steps: those that run and the one before them. A helper's own steps are only in the list.
    public static func of<Step: AgentStepSaid>(_ steps: [Step], _ make: (Step) -> AgentLineStep = { AgentLineStep($0) }) -> [AgentLineStep] {
        let own = steps.filter { step in step.helper == nil || step.helper == step.id }
        let last = own.indices.last { ![.runs, .waits].contains(own[$0].tense) }
        return own.indices.filter { own[$0].tense == .runs || $0 == last }.map { make(own[$0]) }
    }

    /// The same for a whole turn, from its newest row of steps up. What the agent wrote ends the rows above it: of those only a step that
    /// still runs counts, and only while nothing newer does (some harnesses never say that a step ended).
    public static func add(_ row: [AgentLineStep], isRunning: Bool, above steps: inout [AgentLineStep]) {
        guard !steps.contains(where: \.isOpen) else { return }
        let isNewest = steps.isEmpty
        steps = row.filter { $0.isOpen || isRunning && isNewest } + steps
    }
}

nonisolated public struct AgentStepLine {
    /// So long a sentence stays at least: quick steps don't flicker.
    public static let hold: TimeInterval = 0.8
    /// So long the last step's sentence stays after its end, before the playful words come.
    public static let rest: TimeInterval = 1.3
    /// From then on a step's own seconds show.
    public static let clockFrom: TimeInterval = 3

    public struct Shown: Equatable, Sendable {
        /// The same key: the same sentence.
        var key: String
        public var verb: String
        public var link = ""
        public var rest = ""
        /// So many others go on beside it.
        public var more = 0
        /// Playful words, in the pen's own hand.
        public var isByHand = false
        /// It waits for the person: the pen rests.
        public var isStill = false
        var from: Date?
        var to: Date?
        fileprivate var isSeveral: Bool { key.hasPrefix("several ") }

        /// All of it, for who hears it.
        public var sentence: String { [verb, link, rest, others()].filter { !$0.isEmpty }.joined(separator: " ") }

        /// "and 2 more steps", behind the name: where that is cut, this stays whole. `isShort`: "and 2 more".
        public func others(isShort: Bool = false) -> String { more == 0 ? "" : "and \(more) more" + (isShort ? "" : more == 1 ? " step" : " steps") }

        /// "16 s". Nil: too short to say, or nobody knows.
        public func clock(at now: Date) -> String? {
            guard !isStill, let from else { return nil }
            let seconds = (to ?? now).timeIntervalSince(from)
            return seconds < AgentStepLine.clockFrom ? nil : AgentStepWords.clock(AgentStepWords.whole(seconds))
        }
    }

    /// What goes on at a moment.
    public struct Work: Equatable, Sendable {
        public var steps: [AgentLineStep] = []
        /// It waits: "Waiting for you".
        public var waiting: String?
        /// When the turn began.
        public var began: Date?
        /// Said instead of playful words while there is no step to name ("Reading what t2 found").
        public var instead: String?

        public init(steps: [AgentLineStep] = [], waiting: String? = nil, began: Date? = nil, instead: String? = nil) {
            self.steps = steps
            self.waiting = waiting
            self.began = began
            self.instead = instead
        }
    }

    public private(set) var shown: Shown?
    private var shownAt = Date.distantPast
    /// The step it is about.
    private var step: String?
    /// How many of one kind ran at once, at most, until only one did or another kind came.
    private var peak = 0, peakGroup: AgentStepWords.Group?
    /// Since when only one of them runs.
    private var lastSince: Date?
    /// When a step last ran, for one that doesn't say when it ended.
    private var ranAt = Date.distantPast
    private var phrase = 0, phraseAt = Date.distantPast
    /// When a step without a name was first seen.
    private var vagueSince: [String: Date] = [:]
    private var lookedAt = Date.distantPast

    public init() {}

    /// What stands there now, and when to look again if nothing happens before. `playful`: the next words.
    public mutating func look(at now: Date, _ work: Work, holding seconds: TimeInterval, playful: () -> String) -> (shown: Shown, again: Date) {
        // (The clock was put back: nothing it remembers has a time any more.)
        if now < lookedAt { self = AgentStepLine() }
        lookedAt = now
        var again = now.addingTimeInterval(seconds)
        func look(at date: Date) { if date > now { again = min(again, date) } }
        // (Playful words stay as long as any: gone within a blink, they'd be a flicker.)
        var want: Shown, isAtOnce = shown?.isStill ?? true
        if let waiting = work.waiting {
            want = Shown(key: "waits " + waiting, verb: waiting, isStill: true)
            isAtOnce = true
        } else {
            // One without a name yet: the last sentence stays a moment longer.
            vagueSince = vagueSince.filter { id, _ in work.steps.contains { $0.id == id && $0.isOpen && $0.isVague } }
            let open = work.steps.filter { step in
                guard step.isOpen, step.isVague else { return step.isOpen }
                let named = (vagueSince[step.id] ?? step.began ?? now).addingTimeInterval(Self.rest)
                if vagueSince[step.id] == nil { vagueSince[step.id] = step.began ?? now }
                look(at: named)
                return named <= now
            }
            let group = open.count > 1 && open.allSatisfy { $0.group == open[0].group } ? open[0].group : nil
            peak = group != nil && group == peakGroup ? max(peak, open.count) : open.count
            peakGroup = group
            if let first = open.first {
                ranAt = now
                let isLastOfSeveral = open.count == 1 && shown?.isSeveral == true
                lastSince = isLastOfSeveral ? lastSince ?? now : nil
                if isLastOfSeveral, let shown, let named = lastSince?.addingTimeInterval(Self.hold), named > now {
                    // (Often they end within a blink of each other: the last one isn't named for that.)
                    look(at: named)
                    want = shown
                } else {
                    want = says(open, first: first)
                }
            } else if let last = work.steps.last(where: { !$0.isOpen }), let until = rests(last), until > now {
                look(at: until)
                // Several of a kind that ended together keep their number.
                if let shown, shown.isSeveral {
                    want = shown
                    want.to = last.ended ?? ranAt
                } else {
                    want = Shown(key: "step \(last.id) \(last.verb) \(last.rest)", verb: last.verb, link: last.link, rest: last.rest, from: last.began, to: last.ended ?? ranAt)
                    step = last.id
                }
            } else if let instead = work.instead {
                want = Shown(key: "instead " + instead, verb: instead, isByHand: true, from: work.began)
            } else {
                if shown?.key.hasPrefix("playful ") != true || now.timeIntervalSince(phraseAt) >= seconds {
                    phrase += 1
                    phraseAt = now
                    want = Shown(key: "playful \(phrase)", verb: playful(), isByHand: true, from: work.began)
                } else {
                    want = shown ?? Shown(key: "", verb: "")
                    want.from = work.began
                }
                look(at: phraseAt.addingTimeInterval(seconds))
            }
        }
        if let shown, want.key != shown.key, !isAtOnce, now.timeIntervalSince(shownAt) < Self.hold {
            look(at: shownAt.addingTimeInterval(Self.hold))
            // (The playful words it asked for weren't seen.)
            if want.key.hasPrefix("playful ") { phraseAt = .distantPast }
            want = shown
        }
        if want.key != shown?.key { shownAt = now }
        shown = want
        if !want.isStill, want.to == nil, let from = want.from {
            // Its next whole second.
            let gone = max(0, now.timeIntervalSince(from))
            look(at: from.addingTimeInterval(gone < Self.clockFrom ? Self.clockFrom : gone.rounded(.down) + 1))
        }
        return (want, again)
    }

    /// Until then the sentence of a step that is over stays.
    private func rests(_ last: AgentLineStep) -> Date? {
        // (A helper works for minutes: when it is done, that is over.)
        guard last.group != .helper, !last.isVague else { return nil }
        let ended = last.ended ?? (last.id == step ? ranAt : nil)
        return ended?.addingTimeInterval(Self.rest)
    }

    /// The one on show stays until it ends, then the one that has run longest is named.
    private mutating func says(_ open: [AgentLineStep], first: AgentLineStep) -> Shown {
        let oldest = open.min { ($0.began ?? .distantPast) < ($1.began ?? .distantPast) } ?? first
        let one = open.first { $0.id == step } ?? oldest
        step = one.id
        if open.count > 1, open.allSatisfy({ $0.group == one.group }) {
            let words = AgentStepWords.several(one.group, peak)
            return Shown(key: "several \(one.group) \(peak)", verb: words.verb, link: words.link, rest: words.rest, from: oldest.began)
        }
        let more = open.count - 1
        return Shown(key: "step \(one.id) \(one.verb) \(one.rest)" + (more > 0 ? " +\(more)" : ""), verb: one.verb, link: one.link,
                     rest: one.rest, more: more, from: one.began)
    }
}
