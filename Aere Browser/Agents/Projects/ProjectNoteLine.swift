//
//  ProjectNoteLine.swift
//  Aere Browser
//
//  (2026-12-16, project page like Claude Projects) "Passing notes": in a coordinator chat, what goes between the
//  coordinator and its threads is one quiet line each, not a card of text: "Started 4 threads t1 t2 t3 t4", "Asked t3: …",
//  "t3 and t4 reported back", "t2 · Title finished without a report". The thread names open the thread.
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
        case .reported, .ended, .caughtUp: false
        }
    }

    // MARK: Which entries share a line

    /// The line each note entry draws, by its place in `entries`; a note entry that isn't there is part of an earlier
    /// line. Notes one after the other (the agent's steps may sit between) that say the same thing share one line, and
    /// Aere's message to the coordinator is part of the lines right above it when they name its threads.
    static func lines(_ entries: [AgentPaneEntry]) -> [Int: ProjectNoteLine] {
        var found: [Int: ProjectNoteLine] = [:]
        var run: [Int] = []
        for (index, entry) in entries.enumerated() {
            if case .activity = entry.kind { continue }
            guard let note = note(of: entry) else {
                run = []
                continue
            }
            if let first = run.first, found[first]?.isOutgoing != note.isOutgoing { run = [] }
            if note.kind == .caughtUp {
                let above = run.flatMap { found[$0]?.threads ?? [] }
                if above.isEmpty || !note.threads.allSatisfy({ thread in above.contains { $0.isSame(thread) } }) {
                    var line = note
                    line.threads = line.threads.map { named($0, before: index, in: entries) }
                    found[index] = line
                }
                run = []  // what comes next is a new turn's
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

    /// Whether `entry` is drawn as (part of) a note line.
    static func isNote(_ entry: AgentPaneEntry) -> Bool {
        switch entry.kind {
        case .user: entry.from == AgentPaneChat.aereNoteSource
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

    /// A thread only known by its label, with the card that names it further up.
    private static func named(_ thread: Thread, before index: Int, in entries: [AgentPaneEntry]) -> Thread {
        for entry in entries[..<index].reversed() {
            guard let known = note(of: entry)?.threads.first, known.card != nil, known.label == thread.label else { continue }
            return known
        }
        return thread
    }

    // MARK: What it says

    var pieces: [Piece] {
        let one = threads.count == 1
        switch kind {
        case .started:
            guard one else {
                return [.text("Started \(threads.count) threads")] + threads.flatMap { [.text(" "), .thread($0, full: false)] }
            }
            return [.text("Started "), .thread(threads[0], full: true)]
        case .asked:
            let words = one ? AgentAttentionCaption.singleLine(threads[0].words, limit: 200) : ""
            return [.text("Asked ")] + names() + (words.isEmpty ? [] : [.text(": \(words)")])
        case .forwarded:
            return [.text("Forwarded your message to ")] + names()
        case .reported:
            return names() + [.text(" reported back")]
        case .ended(let how):
            guard how == "Failed" else { return names() + [.text(" \(how.lowercased()) without a report")] }
            // Why, when there's one: nobody else says it here.
            let why = one ? AgentAttentionCaption.singleLine(threads[0].words, limit: 200) : ""
            return names() + [.text(why.isEmpty ? " failed" : " failed: \(why)")]
        case .told(let date):
            return [.text("Reported back to the coordinator · \(date.formatted(date: .omitted, time: .shortened))")]
        case .caughtUp:
            return threads.isEmpty ? [.text("Caught up on its threads")] : [.text("Caught up on ")] + names()
        }
    }

    /// "t3 · Title" alone; "t3 and t4"; "t1, t2 and t3".
    private func names() -> [Piece] {
        if threads.count == 1 { return [.thread(threads[0], full: kind != .asked)] }
        return threads.enumerated().flatMap { index, thread -> [Piece] in
            let before: [Piece] = index == 0 ? [] : [.text(index == threads.count - 1 ? " and " : ", ")]
            return before + [.thread(thread, full: false)]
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
        for entry in entries.reversed() {
            switch entry.kind {
            case .agent(let text) where !text.isEmpty: return nil
            case .user:
                if entry.joinedTurn { continue }  // (Codex's questions) an answer given meanwhile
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
    static let font = AereTheme.nsBodyFont(size: 13.5)
    static let nameFont = AereTheme.nsBodyFont(size: 13.5, weight: .semibold)

    /// What it says; nil: its entry is part of a line above, and the row takes no room.
    var line: ProjectNoteLine? { didSet { if line != oldValue { apply() } } }
    var onOpen: ((AgentPaneCard) -> Void)?
    private(set) var links: [ProjectNoteLink] = []
    private var parts: [NSView] = []

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func apply() {
        parts.forEach { $0.removeFromSuperview() }
        isHidden = line == nil
        let pieces = line?.pieces ?? []
        links = []
        parts = pieces.map { piece in
            switch piece {
            case .text(let words):
                let field = NSTextField(labelWithString: words)
                field.font = Self.font
                field.textColor = AereTheme.Swatch.inkSecondary.nsColor
                field.lineBreakMode = .byTruncatingTail
                field.setAccessibilityElement(false)
                return field
            case .thread(let thread, let full):
                let link = ProjectNoteLink(thread: thread, title: full ? thread.fullName : thread.name)
                link.onPress = { [weak self] in if let card = thread.card { self?.onOpen?(card) } }
                links.append(link)
                return link
            }
        }
        parts.forEach(addSubview)
        let isMessage = if case .user = entry.kind { true } else { false }
        ScribbleLabels.identify(self, isMessage ? "aere.agentPane.message.\(entry.id)" : "aere.note.\(entry.id)",
                                label: line?.threads.isEmpty == false ? (line?.isOutgoing == true ? "To the threads" : "From the threads") : "Note")
        setAccessibilityValue(line?.text ?? "")
        needsLayout = true
        needsDisplay = true
    }

    override func height(forWidth width: CGFloat) -> CGFloat { line == nil ? 0 : Self.lineHeight }

    override func layout() {
        super.layout()
        var left = max(0, bounds.width - Self.textX)
        let widths = parts.map { part -> CGFloat in
            if let link = part as? ProjectNoteLink { return link.naturalWidth }
            return ceil((part as? NSTextField)?.attributedStringValue.size().width ?? 0)
        }
        // One line: the name of a single thread gives way to the words after it, then whatever comes last is cut.
        let over = widths.reduce(0, +) - left
        var x = Self.textX
        for (index, part) in parts.enumerated() {
            var width = widths[index]
            if over > 0, links.count == 1, part is ProjectNoteLink { width = max(min(width, 60), width - over) }
            width = min(width, left)
            let height: CGFloat = 18
            // (A label draws its words 2 pt in from its sides.)
            part.frame = part is ProjectNoteLink ? NSRect(x: x, y: 3, width: width, height: height)
                : NSRect(x: x - 2, y: 3, width: width + 4, height: height)
            part.isHidden = width < 8 && widths[index] >= 8
            x += width
            left -= width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        // The curl, as if the note came down the margin.
        ctx.move(to: CGPoint(x: 2, y: 4))
        ctx.addCurve(to: CGPoint(x: 14, y: 14), control1: CGPoint(x: 2, y: 10), control2: CGPoint(x: 5, y: 14))
        if line.isOutgoing {
            ctx.move(to: CGPoint(x: 11, y: 10.5))
            ctx.addLine(to: CGPoint(x: 15, y: 14))
            ctx.addLine(to: CGPoint(x: 11, y: 17.5))
        }
        ctx.strokePath()
        ProjectNoteGlyph.draw(ctx, center: CGPoint(x: Self.landing, y: 12.5), dark: dark)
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
        mask.frame = CGRect(x: -4, y: -4, width: 4_000, height: Self.lineHeight + 8)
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

/// A thread's name in a note line: ink, underlined under the pointer, opens the thread.
final class ProjectNoteLink: FlippedView {
    let thread: ProjectNoteLine.Thread
    let title: String
    var onPress: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var canOpen: Bool { thread.card?.noteThread != nil }

    init(thread: ProjectNoteLine.Thread, title: String) {
        self.thread = thread
        self.title = title
        super.init(frame: .zero)
        label.stringValue = title
        label.font = ProjectNoteLineRow.nameFont
        label.textColor = AereTheme.Swatch.ink.nsColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
        ScribbleLabels.identify(self, "aere.card.\(thread.entry).open", label: "Open \(thread.fullName)")
        identifier = NSUserInterfaceItemIdentifier("aere.card.\(thread.entry).open")
        setAccessibilityElement(canOpen)
        setAccessibilityRole(.button)
        // What it said is a pointer away.
        let words = AgentAttentionCaption.singleLine(thread.words, limit: 300)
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
