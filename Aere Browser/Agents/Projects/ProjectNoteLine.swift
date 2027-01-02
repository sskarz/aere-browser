//
//  ProjectNoteLine.swift
//  Aere Browser
//
//  (2026-12-16, project page like Claude Projects) "Passing notes": in a coordinator chat, what goes between the
//  coordinator and its threads is one quiet line each, not a card of text: "Started 4 threads t1 t2 t3 t4", "Asked t3: …",
//  "t3 and t4 reported back", "t2 · Title finished without a report", "t3 · Title: …" (its question). The thread names open
//  the thread.
//
//  Only the drawing: the chat's entries (a card per report, Aere's message with the thread updates), the saved
//  transcript and everything the agent gets stay exactly as they were. `lines` says which entries share a line.
//
//  Identifiers: the line `aere.note.<entry id>` (value: what it says; `aere.agentPane.message.<entry id>` for Aere's own
//  message), a thread's name in it `aere.card.<entry id>.open` (the entry of that thread's own card).
//

import AereAgentKit
import AppKit
import Foundation

struct ProjectNoteLine: Equatable {
    enum Kind: Equatable {
        case started, asked, forwarded, reported
        case ended(how: String)
        /// A thread wrote to the coordinator (`ask_coordinator`, `message_thread`).
        case wrote
        /// Aere told the coordinator about threads whose own line is further up (or that have none).
        case caughtUp
        /// In a thread's own chat: it told the coordinator.
        case told(at: Date)
    }

    struct Thread: Equatable {
        /// The entry that names it, and its card (what opens it; nil: only a name).
        var entry: Int
        var card: AgentPaneCard?
        /// "t3" ("" when it has none) and "Fix the CSS".
        var label: String
        var title: String
        /// What it said, or was asked.
        var words: String

        var name: String { label.isEmpty ? title : label }
        var fullName: String { label.isEmpty || title.isEmpty ? name : "\(label) · \(title)" }
        /// (Roomier project page) The thread's own name, as its row in the panel has it.
        var plainName: String { title.isEmpty ? label : title }

        /// "t3 · Fix the CSS" as it stands in the cards.
        init(entry: Int, card: AgentPaneCard?, named: String, words: String) {
            self.entry = entry
            self.card = card
            self.words = words
            let parts = named.components(separatedBy: " · ")
            if let first = parts.first, Self.isLabel(first) {
                label = first
                title = parts.dropFirst().joined(separator: " · ")
            } else {
                label = ""
                title = named
            }
        }

        static func isLabel(_ text: String) -> Bool {
            text.first == "t" && text.count > 1 && text.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
        }

        func isSame(_ other: Thread) -> Bool {
            if let key = card?.noteThread, let theirs = other.card?.noteThread { return key == theirs }
            return name == other.name
        }
    }

    enum Piece: Equatable {
        case text(String)
        case thread(Thread, full: Bool)
    }

    var kind: Kind
    var threads: [Thread]

    /// Sent by this chat: from the coordinator to its threads, or a thread's report.
    var isOutgoing: Bool {
        switch kind {
        case .started, .asked, .forwarded, .told: true
        case .reported, .ended, .wrote, .caughtUp: false
        }
    }

    // MARK: Which entries share a line

    /// The line each note entry draws, by its place in `entries`; a note entry that isn't there is part of an earlier
    /// line. Notes one after the other (the agent's steps may sit between) that say the same thing share one line, and
    /// Aere's message to the coordinator is part of the lines right above it when they name its threads.
    /// `threads`: the project's, for one that no card names (the person started it, or its card was trimmed away).
    static func lines(_ entries: [AgentPaneEntry], threads: () -> [String: AgentPaneThreadRefs.Thread] = { [:] }) -> [Int: ProjectNoteLine] {
        var known: [String: AgentPaneThreadRefs.Thread]?
        func project() -> [String: AgentPaneThreadRefs.Thread] {
            let all = known ?? threads()
            known = all
            return all
        }
        var found: [Int: ProjectNoteLine] = [:]
        var run: [Int] = []
        let folded = foldedAnswers(entries)
        for (index, entry) in entries.enumerated() {
            if case .activity = entry.kind { continue }
            if folded.contains(entry.id) { continue }
            guard let note = note(of: entry) else {
                run = []
                continue
            }
            if let first = run.first, found[first]?.isOutgoing != note.isOutgoing { run = [] }
            if note.kind == .caughtUp {
                let above = run.flatMap { found[$0]?.threads ?? [] }
                if above.isEmpty || !note.threads.allSatisfy({ thread in above.contains { $0.isSame(thread) } }) {
                    var line = note
                    line.threads = line.threads.map { named($0, before: index, in: entries, or: project) }
                    found[index] = line
                }
                run = []  // what comes next is a new turn's
            } else if note.kind == .wrote {
                // Always a line of its own: its words go nowhere else.
                found[index] = ProjectNoteLine(kind: .wrote, threads: note.threads.map { named($0, before: index, in: entries, or: project) })
                run.append(index)
            } else if let shared = run.last(where: { found[$0]?.kind == note.kind }), let thread = note.threads.first,
                      // Asked twice: two lines, so neither question goes missing.
                      note.kind != .asked || found[shared]?.threads.contains(where: { $0.isSame(thread) }) == false {
                if let at = found[shared]?.threads.firstIndex(where: { $0.isSame(thread) }) {
                    found[shared]?.threads[at] = thread
                } else {
                    found[shared]?.threads.append(thread)
                }
            } else {
                found[index] = note
                run.append(index)
            }
        }
        return found
    }

    /// (2026-12-29, one message when the work is done) What the coordinator wrote while other threads still worked, by entry id: its
    /// note is marked so (`AgentPaneEntry.foldsAnswer`). The note's line opens it.
    static func foldedAnswers(_ entries: [AgentPaneEntry]) -> Set<Int> {
        var folded: Set<Int> = [], folds = false
        for entry in entries {
            switch entry.kind {
            case .user: folds = entry.foldsAnswer
            // (It asked the person in that turn: what it says to the answer is for them.)
            case .card(let card): if case .answered = card.kind { folds = false }
            case .agent where folds: folded.insert(entry.id)
            default: continue
            }
        }
        return folded
    }

    /// Whether `entry` is drawn as (part of) a note line. A thread's message is one in the coordinator's chat only: other
    /// chats leave it out (`AgentPaneTranscriptView.hidesRelays`).
    static func isNote(_ entry: AgentPaneEntry, inCoordinator: Bool) -> Bool {
        switch entry.kind {
        case .user: entry.from == AgentPaneChat.aereNoteSource || inCoordinator && AereInlineRefs.threadLabel(from: entry.from) != nil
        case .card(let card): card.isNote
        default: false
        }
    }

    /// The line of `entry` alone.
    static func note(of entry: AgentPaneEntry) -> ProjectNoteLine? {
        switch entry.kind {
        case .user(let message, _) where entry.from == AgentPaneChat.aereNoteSource:
            var threads: [Thread] = []
            for line in message.split(separator: "\n") where line.hasPrefix("- t") {
                let thread = Thread(entry: entry.id, card: nil, named: String(line.dropFirst(2).prefix { $0 != " " }), words: "")
                if !thread.label.isEmpty, !threads.contains(where: { $0.isSame(thread) }) { threads.append(thread) }
            }
            return ProjectNoteLine(kind: .caughtUp, threads: threads)
        case .user(let message, _):
            guard let label = AereInlineRefs.threadLabel(from: entry.from) else { return nil }
            return ProjectNoteLine(kind: .wrote, threads: [Thread(entry: entry.id, card: nil, named: label, words: message)])
        case .card(let card):
            func line(_ kind: Kind, _ named: String, _ words: String) -> ProjectNoteLine {
                ProjectNoteLine(kind: kind, threads: [Thread(entry: entry.id, card: card, named: named, words: words)])
            }
            switch card.kind {
            case .threadStarted(_, let label, _, let title): return line(.started, label.isEmpty ? title : "\(label) · \(title)", title)
            case .asked(_, let named, let text): return line(.asked, named, text)
            case .forwarded(_, let named): return line(.forwarded, named, "")
            case .report(_, let named, let text): return line(.reported, named, text)
            case .ended(_, let named, let text, let how): return line(.ended(how: how), named, text)
            case .reportedBack(let date): return ProjectNoteLine(kind: .told(at: date), threads: [])
            default: return nil
            }
        default: return nil
        }
    }

    /// A thread only known by its label, with the card that names it further up, else as the project has it.
    private static func named(_ thread: Thread, before index: Int, in entries: [AgentPaneEntry],
                              or project: () -> [String: AgentPaneThreadRefs.Thread]) -> Thread {
        for entry in entries[..<index].reversed() {
            guard case .card = entry.kind, var found = note(of: entry)?.threads.first, found.label == thread.label else { continue }
            found.entry = thread.entry
            found.words = thread.words
            return found
        }
        guard let found = project()[thread.label] else { return thread }
        let name = "\(thread.label) · \(found.title)"
        return Thread(entry: thread.entry, card: AgentPaneCard(kind: .asked(thread: found.key, name: name, text: "")), named: name, words: thread.words)
    }

    // MARK: What it says

    /// `AgentPaneCard.Kind.ended`'s `how` for a thread whose plan the person declined.
    static let planDeclined = "Plan declined"
    /// And for one that reported that it can't go on.
    static let stuck = "Stuck"

    var pieces: [Piece] {
        let one = threads.count == 1
        switch kind {
        case .started:
            guard one else {
                return [.text("Started \(threads.count) threads")] + threads.flatMap { [.text(" "), .thread($0, full: false)] }
            }
            return [.text("Started "), .thread(threads[0], full: true)]
        case .asked:
            let words = one ? AgentAttentionCaption.singleLine(AgentMessageReply.stripMarkdown(threads[0].words), limit: 200) : ""
            return [.text(askedVerb)] + names() + (words.isEmpty ? [] : [.text(": \(words)")])
        case .forwarded:
            return [.text("Forwarded your message to ")] + names()
        case .reported:
            return names() + [.text(" reported back")]
        case .ended(how: Self.planDeclined):
            return names() + [.text(one ? " waits for you: you declined its plan" : " wait for you: you declined their plans")]
        case .ended(let how):
            guard how == "Failed" || how == Self.stuck else { return names() + [.text(" \(how.lowercased()) without a report")] }
            // Why, when there's one: nobody else says it here.
            let why = one ? AgentAttentionCaption.singleLine(AgentMessageReply.stripMarkdown(threads[0].words), limit: 200) : ""
            let what = how != Self.stuck ? " failed" : one ? " is stuck" : " are stuck"
            return names() + [.text(why.isEmpty ? what : "\(what): \(why)")]
        case .wrote:
            return names() + [.text(": " + AgentAttentionCaption.singleLine(AgentMessageReply.stripMarkdown(threads[0].words), limit: 200))]
        case .told(let date):
            return [.text("Reported back to the coordinator · \(date.formatted(date: .omitted, time: .shortened))")]
        case .caughtUp:
            return threads.isEmpty ? [.text("Caught up on its threads")] : [.text("Caught up on ")] + names()
        }
    }

    /// (2026-12-24, play-test) An answer goes to another project's coordinator the same way as a question, so that isn't
    /// "Asked". A thread always has its label ("t3").
    private var askedVerb: String { threads.allSatisfy(\.label.isEmpty) ? "Wrote to " : "Asked " }

    /// "t3 · Title" alone; "t3 and t4"; "t1, t2 and t3".
    private func names() -> [Piece] {
        if threads.count == 1 { return [.thread(threads[0], full: kind != .asked)] }
        return threads.enumerated().flatMap { index, thread -> [Piece] in
            let before: [Piece] = index == 0 ? [] : [.text(index == threads.count - 1 ? " and " : ", ")]
            return before + [.thread(thread, full: false)]
        }
    }

    /// The line as a chat draws it: threads by their names, without "t3", and no words for what the arrow before it says (a
    /// report came in, a message went out).
    var quietPieces: [Piece] {
        let named = threads.enumerated().flatMap { index, thread -> [Piece] in
            let before: [Piece] = index == 0 ? [] : [.text(index == threads.count - 1 ? " and " : ", ")]
            return before + [.thread(thread, full: true)]
        }
        switch kind {
        case .started: return [.text("Started ")] + named
        case .asked:
            let words = threads.count == 1 ? AgentAttentionCaption.singleLine(AgentMessageReply.stripMarkdown(threads[0].words), limit: 200) : ""
            return [.text(askedVerb)] + named + (words.isEmpty ? [] : [.text(": \(words)")])
        case .forwarded, .reported: return named
        case .ended, .wrote: return named + (pieces.last.map { [$0] } ?? [])
        case .caughtUp: return threads.isEmpty ? pieces : [.text("Caught up on ")] + named
        case .told: return pieces
        }
    }

    /// The whole line in words (VoiceOver, tests).
    var text: String {
        pieces.map { piece in
            switch piece {
            case .text(let words): words
            case .thread(let thread, let full): full ? thread.fullName : thread.name
            }
        }.joined()
    }

    // MARK: Reading

    /// "Reading what t2 found": the coordinator's turn is about notes it just got, and it hasn't written anything yet.
    static func reading(_ entries: [AgentPaneEntry]) -> String? {
        var wrote = false
        for entry in entries.reversed() {
            switch entry.kind {
            case .agent(let text) where !text.isEmpty: wrote = true
            case .card(let card): if wrote, case .answered = card.kind { return nil }
            case .user:
                if entry.joinedTurn { continue }  // (Codex's questions) an answer given meanwhile
                // (What is folded away doesn't show: it still reads.)
                if wrote, !entry.foldsAnswer { return nil }
                guard entry.from == AgentPaneChat.aereNoteSource, let threads = note(of: entry)?.threads, !threads.isEmpty else { return nil }
                switch threads.count {
                case 1: return "Reading what \(threads[0].name) found"
                case 2: return "Reading what \(threads[0].name) and \(threads[1].name) found"
                default: return "Reading what \(threads.count) threads found"
                }
            default: continue
            }
        }
        return nil
    }
}

extension AgentPaneCard {
    /// Drawn as a quiet line (`ProjectNoteLine`), not a card.
    var isNote: Bool {
        switch kind {
        case .threadStarted, .asked, .forwarded, .report, .ended, .reportedBack: true
        default: false
        }
    }

    /// The thread a note is about.
    var noteThread: UUID? {
        switch kind {
        case .threadStarted(let thread, _, _, _), .asked(let thread, _, _), .forwarded(let thread, _): thread
        case .report(let thread, _, _), .ended(let thread, _, _, _): thread
        default: nil
        }
    }
}

// MARK: - The row

/// The line: a pen curl (with an arrow head when it goes out), a small paper note, and the words.
final class ProjectNoteLineRow: AgentPaneRowView {
    static let lineHeight: CGFloat = 24
    /// Where a note lands on the line, or leaves it.
    static let landing: CGFloat = 30
    private static let textX: CGFloat = 46
    private var font: NSFont { AereTheme.nsBodyFont(size: style.stepSize) }
    private var lineRoom: CGFloat { style.room(Self.lineHeight) }
    /// The middle of the line: the curl and the paper note are drawn there.
    private var middle: CGFloat { style.sized(12.5) }

    /// What it says; nil: its entry is part of a line above, and the row takes no room.
    var line: ProjectNoteLine? { didSet { if line != oldValue { apply() } } }
    /// True when this note row is collapsed into an Ink Relay Capsule (`a19` Option A).
    var isFoldedIntoRelay = false {
        didSet {
            guard isFoldedIntoRelay != oldValue else { return }
            isHidden = line == nil || isFoldedIntoRelay
            needsLayout = true
        }
    }
    var onOpen: ((AgentPaneCard) -> Void)?
    private(set) var links: [ProjectNoteLink] = []
    private var parts: [NSView] = []
    /// "· 2 steps": what the agent did around the note, opened under the line (the transcript gives them, `showSteps`). Identifier `aere.agentPane.activity.<the first one's entry id>`.
    let stepsButton = NSButton(title: "", target: nil, action: nil)
    private(set) var steps: [AgentPaneActivityRow] = []
    /// What the coordinator wrote about the note while other threads still worked, opened with the steps.
    private(set) var answers: [AgentPaneAgentRow] = []
    /// What a thread wrote, when the line cuts it: a press on its words unfolds all of them under the line. (It lies over them.)
    let wordsButton = NSButton(title: "", target: nil, action: nil)
    private let words = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13))
    private(set) var isUnfolded = false

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        wordsButton.isBordered = false
        wordsButton.isTransparent = true
        wordsButton.target = self
        wordsButton.action = #selector(wordsPressed)
        wordsButton.refusesFirstResponder = true
        ScribbleLabels.identify(wordsButton, "aere.note.\(entry.id).words", label: "The whole message")
        words.isHidden = true
        [wordsButton, words].forEach(addSubview)
        stepsButton.isBordered = false
        stepsButton.alignment = .left
        stepsButton.target = self
        stepsButton.action = #selector(stepsPressed)
        stepsButton.refusesFirstResponder = true
        stepsButton.isHidden = true
        addSubview(stepsButton)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func restyle() {
        super.restyle()
        apply()
        showSteps(steps, answers)
    }

    /// The steps and answers the line opens (none: it has no "· 2 steps").
    func showSteps(_ steps: [AgentPaneActivityRow], _ answers: [AgentPaneAgentRow] = []) {
        self.steps = steps
        self.answers = answers
        stepsButton.isHidden = steps.isEmpty && answers.isEmpty
        guard let first = steps.first ?? answers.first else {
            // (Another note, or the steps' own line, has the identifier now.)
            stepsButton.identifier = nil
            stepsButton.setAccessibilityIdentifier(nil)
            return needsLayout = true
        }
        let count = steps.reduce(0) { $0 + $1.stepCount }
        let title = [count == 0 ? steps.first?.shortTitle : "\(count) step\(count == 1 ? "" : "s")",
                     answers.isEmpty ? nil : answers.count == 1 ? "reply" : "\(answers.count) replies"].compactMap { $0 }.joined(separator: ", ")
        let words = NSAttributedString(string: "· " + title, attributes: [.font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor])
        if stepsButton.attributedTitle != words { stepsButton.attributedTitle = words }
        ScribbleLabels.identify(stepsButton, AgentPaneActivityRow.toggleID(first.entry.id), label: title)
        stepsButton.setAccessibilityValue(showsSteps ? "expanded" : "collapsed")
        needsLayout = true
    }

    /// Any of them is open (steps under way open by themselves).
    private var showsSteps: Bool { steps.contains(where: \.isExpanded) || answers.contains(where: \.isOpen) }

    @objc private func stepsPressed() {
        let open = !showsSteps
        unfolding {
            steps.forEach { $0.setOpen(open) }
            answers.forEach { $0.setOpen(open) }
        }
        stepsButton.setAccessibilityValue(open ? "expanded" : "collapsed")
    }

    /// What a thread wrote; nil: another line.
    private var message: String? { line?.kind == .wrote ? line?.threads.first?.words : nil }

    @objc private func wordsPressed() {
        unfolding(words) {
            isUnfolded.toggle()
            apply()
            onHeightChange?()
        }
    }

    private func apply() {
        parts.forEach { $0.removeFromSuperview() }
        isHidden = line == nil || isFoldedIntoRelay
        if message == nil { isUnfolded = false }
        if isUnfolded, let message, !message.isEmpty {
            words.allowsEditingTextAttributes = true
            words.attributedStringValue = AgentPaneMarkdownStyle.attributed(message, fontSize: style.stepSize, color: .ink, style: style)
        } else {
            words.stringValue = ""
            words.font = font
        }
        words.isHidden = !isUnfolded
        wordsButton.setAccessibilityValue(isUnfolded ? "expanded" : "collapsed")
        links = []
        parts = (line?.quietPieces ?? []).map { piece in
            switch piece {
            case .text(let words):
                let field = NSTextField(labelWithString: isUnfolded ? ":" : words)
                field.font = font
                field.textColor = AereTheme.Swatch.inkSecondary.nsColor
                field.lineBreakMode = .byTruncatingTail
                field.setAccessibilityElement(false)
                return field
            case .thread(let thread, _):
                let link = ProjectNoteLink(thread: thread, title: thread.plainName, font: font)
                link.onPress = { [weak self] in if let card = thread.card { self?.onOpen?(card) } }
                links.append(link)
                return link
            }
        }
        parts.forEach { addSubview($0, positioned: .below, relativeTo: wordsButton) }
        let isMessage = if case .user = entry.kind { true } else { false }
        ScribbleLabels.identify(self, isMessage ? "aere.agentPane.message.\(entry.id)" : "aere.note.\(entry.id)",
                                label: line?.threads.isEmpty == false ? (line?.isOutgoing == true ? "To the threads" : "From the threads") : "Note")
        setAccessibilityValue(line?.text ?? "")
        needsLayout = true
        needsDisplay = true
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        guard line != nil, !isFoldedIntoRelay else { return 0 }
        return lineRoom + (isUnfolded ? Self.textHeight(words, width: max(0, width - Self.textX)) + 6 : 0)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !wordsButton.isHidden { addCursorRect(wordsButton.frame, cursor: .pointingHand) }
    }

    override func layout() {
        super.layout()
        let stepsWidth = stepsButton.isHidden ? 0 : ceil(stepsButton.attributedTitle.size().width) + 6
        var left = max(0, bounds.width - Self.textX - stepsWidth)
        let widths = parts.map { part -> CGFloat in
            if let link = part as? ProjectNoteLink { return link.naturalWidth }
            return ceil((part as? NSTextField)?.attributedStringValue.size().width ?? 0)
        }
        // One line: a single thread's name keeps up to half of it, several share what the words leave; then whatever comes
        // last is cut.
        let over = widths.reduce(0, +) - left
        let names = zip(parts, widths).reduce(0) { $0 + ($1.0 is ProjectNoteLink ? $1.1 : 0) }
        let share = max(40, (left - (widths.reduce(0, +) - names)) / CGFloat(max(1, links.count)))
        var x = Self.textX
        for (index, part) in parts.enumerated() {
            var width = widths[index]
            if over > 0, part is ProjectNoteLink {
                width = links.count == 1 ? max(min(width, left / 2), width - over) : min(width, share)
            }
            width = min(width, left)
            let height = style.room(18)
            // (A label draws its words 2 pt in from its sides.)
            part.frame = part is ProjectNoteLink ? NSRect(x: x, y: 3, width: width, height: height)
                : NSRect(x: x - 2, y: 3, width: width + 4, height: height)
            part.isHidden = width < 8 && widths[index] >= 8
            x += width
            left -= width
        }
        if !stepsButton.isHidden { stepsButton.frame = NSRect(x: x + 5, y: 3, width: stepsWidth, height: style.room(18)) }
        guard let message, let said = parts.last else { return wordsButton.isHidden = true }
        let isCut = over > 0 || AgentAttentionCaption.singleLine(message, limit: 200) != message
        wordsButton.isHidden = !isCut && !isUnfolded
        wordsButton.frame = isUnfolded ? NSRect(x: said.frame.minX, y: 0, width: max(18, left), height: lineRoom) : said.frame
        words.frame = NSRect(x: Self.textX, y: lineRoom, width: max(0, bounds.width - Self.textX), height: max(0, bounds.height - lineRoom - 6))
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        drawHook(ctx, out: line.isOutgoing, dark: dark)
        ProjectNoteGlyph.draw(ctx, center: CGPoint(x: Self.landing, y: middle), dark: dark)
    }

    /// Down and out to a thread, or up from one.
    private func drawHook(_ ctx: CGContext, out: Bool, dark: Bool) {
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.resolved(dark: dark).withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(1.4)
        let y = middle, turn: CGFloat = out ? -1 : 1
        ctx.move(to: CGPoint(x: 1.5, y: y + 8.5 * turn))
        ctx.addLine(to: CGPoint(x: 1.5, y: y + 4 * turn))
        ctx.addCurve(to: CGPoint(x: 5.5, y: y), control1: CGPoint(x: 1.5, y: y + 1.5 * turn), control2: CGPoint(x: 3, y: y))
        ctx.addLine(to: CGPoint(x: 12.5, y: y))
        if out {
            ctx.move(to: CGPoint(x: 9.5, y: y - 3))
            ctx.addLine(to: CGPoint(x: 12.5, y: y))
            ctx.addLine(to: CGPoint(x: 9.5, y: y + 3))
        }
        ctx.strokePath()
    }

    // MARK: Motion

    /// The line writes itself from left to right after `delay` (Reduce Motion: it fades in). It is already there for
    /// everything but the eye.
    func reveal(after delay: TimeInterval = 0) {
        guard line != nil, window != nil else { return }
        wantsLayer = true
        guard let layer else { return }
        if AereTheme.reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = 0.25
            layer.add(fade, forKey: "note.fade")
            return
        }
        let mask = CALayer()
        mask.backgroundColor = .black
        mask.anchorPoint = .zero
        mask.frame = CGRect(x: -4, y: -4, width: 4_000, height: lineRoom + 8)
        layer.mask = mask
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer, weak mask] in
            if let layer, layer.mask === mask { layer.mask = nil }
        }
        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = 0
        wipe.toValue = bounds.width + 8
        wipe.beginTime = CACurrentMediaTime() + delay
        wipe.duration = 0.6
        wipe.fillMode = .backwards
        wipe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        mask.add(wipe, forKey: "note.reveal")
        CATransaction.commit()
    }
}

/// A thread's name in a note line: grey, underlined under the pointer, opens the thread.
final class ProjectNoteLink: FlippedView {
    let thread: ProjectNoteLine.Thread
    let title: String
    var onPress: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var canOpen: Bool { thread.card?.noteThread != nil }

    init(thread: ProjectNoteLine.Thread, title: String, font: NSFont) {
        self.thread = thread
        self.title = title
        super.init(frame: .zero)
        label.stringValue = title
        label.font = font
        label.textColor = AereTheme.Swatch.inkSecondary.nsColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
        ScribbleLabels.identify(self, "aere.card.\(thread.entry).open", label: "Open \(thread.fullName)")
        identifier = NSUserInterfaceItemIdentifier("aere.card.\(thread.entry).open")
        setAccessibilityElement(canOpen)
        setAccessibilityRole(.button)
        // What it said is a pointer away.
        let words = AgentAttentionCaption.singleLine(AgentMessageReply.stripMarkdown(thread.words), limit: 300)
        toolTip = words.isEmpty || words == thread.title ? thread.fullName : "\(thread.fullName)\n\(words)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var naturalWidth: CGFloat { ceil(label.attributedStringValue.size().width) }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: -2, y: 0, width: bounds.width + 4, height: bounds.height)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }
    override func accessibilityPerformPress() -> Bool { press(); return canOpen }
    func press() { if canOpen { onPress?() } }

    override func resetCursorRects() { if canOpen { addCursorRect(bounds, cursor: .pointingHand) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = canOpen }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: 0, y: bounds.maxY - 1))
        ctx.addLine(to: CGPoint(x: bounds.width, y: bounds.maxY - 1))
        ctx.strokePath()
    }
}
