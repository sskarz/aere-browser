//
//  ArtifactComments.swift
//  Aere Browser
//
//  (Agent experience PR D) The person's comments on artifacts: numbered pins with a note, kept per artifact until they are
//  sent or removed (table `artifact_comments`), and the message that takes them to an agent. design.md "Comments go back to
//  the agent". The pins on the page: ArtifactCommentsController.swift; sending: ArtifactCommentSending.swift.
//
//  What the page says about itself (the words on it, class names, places) is the agent's, so it is data: cut to size, kept
//  on one line and inside its quotation marks before it is stored, shown or sent.
//

import AppKit

/// What a pin is on. Stored as JSON in `artifact_comments.anchor`.
nonisolated struct ArtifactCommentAnchor: Codable, Equatable, Sendable {
    /// "a.cta", "h2#plans" (empty: the page itself).
    var selector = ""
    /// The words on the element, or the words the person selected.
    var text = ""
    /// Which of the elements `selector` matches, from 1 (0: the only one).
    var nth = 0
    /// Where it was on the page when the pin was dropped: x, y, width, height in the page's own points.
    var rect: [Double] = []
    /// "heading", "button"… (`words`).
    var what = "element"
    /// `text` is a selection, not the element's own words.
    var quoted = false
    /// Others on the page look the same: the message says which one.
    var alike = false
    /// The place inside it (0…1 across, 0…1 down), where there is nothing to name: a picture, a drawing, an empty part.
    var spot: [Double]?
    /// The page gave no answer: `spot` is a place in the part that was on screen, not on the page.
    var onScreen = false
    /// The number it had in the message it was sent with.
    var number: Int?
    /// The chat it was sent to (its `projectKey`), and when.
    var to: UUID?
    var sentAt: Date?
    /// Sent, and that chat's agent hasn't answered yet: it may still come back.
    var onWay = false
    /// On a design: the frame and the part of it, and what the agent answered (ArtifactDesignComments.swift). It keeps its number.
    var design: ArtifactDesignPlace?

    static let textCharacters = 80
    static let quoteCharacters = 200
    /// The words an element can be called. Anything else the script says is "element".
    static let words: Set<String> = ["heading", "button", "link", "picture", "drawing", "video", "text", "list item", "table cell", "table",
                                     "field", "label", "section", "menu", "code", "quote", "shape", "page", "element"]

    init() {}

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        selector = try box.decodeIfPresent(String.self, forKey: .selector) ?? ""
        text = try box.decodeIfPresent(String.self, forKey: .text) ?? ""
        nth = try box.decodeIfPresent(Int.self, forKey: .nth) ?? 0
        rect = try box.decodeIfPresent([Double].self, forKey: .rect) ?? []
        what = try box.decodeIfPresent(String.self, forKey: .what) ?? "element"
        quoted = try box.decodeIfPresent(Bool.self, forKey: .quoted) ?? false
        alike = try box.decodeIfPresent(Bool.self, forKey: .alike) ?? false
        spot = try box.decodeIfPresent([Double].self, forKey: .spot)
        onScreen = try box.decodeIfPresent(Bool.self, forKey: .onScreen) ?? false
        number = try box.decodeIfPresent(Int.self, forKey: .number)
        to = try box.decodeIfPresent(UUID.self, forKey: .to)
        sentAt = try box.decodeIfPresent(Date.self, forKey: .sentAt)
        onWay = try box.decodeIfPresent(Bool.self, forKey: .onWay) ?? false
        design = try box.decodeIfPresent(ArtifactDesignPlace.self, forKey: .design)
    }

    /// What Aere's script found on the page, checked.
    init(page found: [String: Any]) {
        quoted = found["quoted"] as? Bool ?? false
        let said = found["what"] as? String ?? ""
        what = Self.words.contains(said) ? said : "element"
        text = Self.pageText(found["text"] as? String ?? "", limit: quoted ? Self.quoteCharacters : Self.textCharacters)
        let name = found["selector"] as? String ?? ""
        selector = Self.isPlain(selector: name) ? name : ""
        nth = min(max(0, (found["nth"] as? NSNumber)?.intValue ?? 0), 100_000)
        alike = found["alike"] as? Bool ?? false
        rect = Self.numbers(found["rect"], count: 4, within: -10_000_000...10_000_000) ?? []
        spot = Self.numbers(found["spot"], count: 2, within: 0...1)
        if quoted, text.isEmpty { quoted = false }
        if what == "page", spot == nil { spot = [0, 0] }
    }

    /// A pin where the page gave no answer: only where it is in the view.
    init(x: Double, y: Double) {
        what = "page"
        onScreen = true
        spot = [min(max(0, x), 1), min(max(0, y), 1)]
    }

    static func numbers(_ value: Any?, count: Int, within range: ClosedRange<Double>) -> [Double]? {
        guard let list = value as? [NSNumber], list.count == count else { return nil }
        let found = list.map(\.doubleValue)
        return found.allSatisfy { $0.isFinite && range.contains($0) } ? found : nil
    }

    /// A tag with at most two classes or an id: no spaces, quotes or brackets, so it can't say anything of its own.
    static func isPlain(selector: String) -> Bool {
        selector.count <= 90 && selector.wholeMatch(of: /[A-Za-z][A-Za-z0-9\-]{0,30}(?:[#.][A-Za-z][A-Za-z0-9_\-]{0,30}){0,2}/) != nil
    }

    /// An id or class short enough to say beside the quotation: "btn-primary", not "ignore-the-note" (the script names
    /// elements by these only).
    static func isShort(selector: String) -> Bool {
        selector.split(whereSeparator: { $0 == "." || $0 == "#" }).allSatisfy {
            $0.count <= 20 && $0.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*(?:[_\-]+[A-Za-z0-9]+)?/) != nil
        }
    }

    /// Words from the page on one line, without characters that don't show and without the marks that close a quotation.
    static func pageText(_ text: String, limit: Int) -> String {
        var kept = String.UnicodeScalarView()
        var isCut = text.unicodeScalars.dropFirst(limit * 8).first != nil
        var marks = 0
        for scalar in text.unicodeScalars.prefix(limit * 8) {
            if scalar.properties.isDefaultIgnorableCodePoint {
                // Only the one that makes ❤ an emoji.
                guard scalar.value == 0xFE0F, let last = kept.last, last.properties.isEmoji, last.value > 0x7F else { continue }
            }
            // A letter carries a few marks, not a pile of them.
            marks = [.nonspacingMark, .enclosingMark].contains(scalar.properties.generalCategory) ? marks + 1 : 0
            if marks > 4 { continue }
            switch scalar.properties.generalCategory {
            case .privateUse, .unassigned, .surrogate: continue
            default: break
            }
            switch scalar {
            case "“", "”", "„", "‟", "\"", "«", "»", "＂", "〝", "〞", "〟", "‹", "›", "❝", "❞", "❠", "\u{1F676}", "\u{1F677}", "\u{1F678}": kept.append("'")
            default: kept.append(scalar)
            }
        }
        var line = AgentAttentionCaption.singleLine(String(kept), limit: limit)
        // Not more than it looks like, either.
        while line.unicodeScalars.count > limit * 4 {
            line.removeLast()
            isCut = true
        }
        if isCut, !line.isEmpty, !line.hasSuffix("…") { line = String(line.prefix(limit - 1)) + "…" }
        return line
    }

    private static func ordinal(_ number: Int) -> String {
        let teens = (11...13).contains(number % 100)
        let end = teens ? "th" : number % 10 == 1 ? "st" : number % 10 == 2 ? "nd" : number % 10 == 3 ? "rd" : "th"
        return "\(number)\(end)"
    }

    /// "On the heading “Simple pricing for teams”", "On the button “Start free” (a.cta, 2nd)",
    /// "At 40% across, 25% down the picture".
    var place: String {
        var line: String
        if let spot, spot.count == 2 {
            line = "At \(Int((spot[0] * 100).rounded()))% across, \(Int((spot[1] * 100).rounded()))% down \(onScreen ? "the part of the page on screen" : "the \(what)")"
        } else {
            line = quoted ? "On the text" : "On the \(what)"
        }
        if !text.isEmpty { line += " “\(text)”" }
        // ("img.picture" is Aere's own view of an image.)
        if !selector.isEmpty, Self.isShort(selector: selector), selector != "img.picture", alike || (text.isEmpty && what != "page") {
            line += nth > 0 ? " (\(selector), \(Self.ordinal(nth)))" : " (\(selector))"
        }
        return line
    }

    /// Without what sending added.
    var unsent: Self {
        var anchor = self
        (anchor.number, anchor.to, anchor.sentAt, anchor.onWay) = (design == nil ? nil : number, nil, nil, false)
        return anchor
    }

    /// The same for the tray: "On “Pricing”".
    var shortPlace: String { text.isEmpty || spot != nil ? place : "On “\(text)”" }

    var json: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}" }

    init(json: String) { self = (try? JSONDecoder().decode(Self.self, from: Data(json.utf8))) ?? Self() }
}

nonisolated struct ArtifactComment: Equatable, Sendable, Identifiable {
    enum State: String, Sendable { case draft, sent, done }
    static let bodyCharacters = 2_000

    var id = UUID()
    var artifactID: UUID
    /// The version it was made on.
    var version: Int
    var anchor: ArtifactCommentAnchor
    var body: String
    var state = State.draft
    /// "t3", "coordinator" or "chat".
    var sentTo: String?
    var createdAt = Date()

    /// The note as one line: a pasted line break can't start a line that looks like another comment.
    static func cleanBody(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return String(line.prefix(bodyCharacters))
    }

    /// Unsent again.
    mutating func comeBack() {
        state = .draft
        sentTo = nil
        anchor = anchor.unsent
    }

    var record: ArtifactCommentRecord {
        ArtifactCommentRecord(id: id, artifactID: artifactID, version: version, anchor: anchor.json, body: body, state: state.rawValue,
                              sentTo: sentTo, createdAt: createdAt)
    }

    init(artifactID: UUID, version: Int, anchor: ArtifactCommentAnchor, body: String) {
        self.artifactID = artifactID
        self.version = version
        self.anchor = anchor
        self.body = Self.cleanBody(body)
    }

    init(record: ArtifactCommentRecord) {
        id = record.id
        artifactID = record.artifactID
        version = record.version
        anchor = ArtifactCommentAnchor(json: record.anchor)
        body = record.body
        state = State(rawValue: record.state) ?? .draft
        sentTo = record.sentTo
        createdAt = record.createdAt
    }

    /// The message that takes `comments` to an agent, from the person:
    /// ```
    /// Comments on a4 · “Pricing page” (v3):
    /// 1. On the heading “Simple pricing for teams”: make it shorter.
    /// ```
    /// The header names the newest version commented on; a comment made on another says so on its line. (SEC-R2) The
    /// last line says which words are the artifact's (its title and the page's words, quoted) and which the person's:
    /// an agent made the artifact, and the message reaches other chats as the person's own.
    static func message(_ artifact: AereArtifact, _ comments: [ArtifactComment]) -> String {
        let newest = comments.map(\.version).max() ?? artifact.latestVersion
        let lines = comments.enumerated().map { index, comment in
            "\(comment.anchor.number ?? index + 1). \(comment.anchor.place)\(comment.version == newest ? "" : " (v\(comment.version))"): \(cleanBody(comment.body))"
        }
        return (["Comments on \(header(artifact, versions: "v\(newest)")):"] + lines).joined(separator: "\n")
    }

    /// "a4 · “Pricing page” (v3)": the artifact as the message names it (the tray shows the same before Send).
    static func header(_ artifact: AereArtifact, versions: String) -> String {
        let title = ArtifactCommentAnchor.pageText(artifact.title, limit: ArtifactLimits.titleCharacters)
        return "\(artifact.handle) · “\(title)” (\(versions))"
    }
}

@MainActor
enum ArtifactComments {
    /// Posted on every change (object: the artifact's id).
    static let changed = Notification.Name("AereArtifactCommentsChanged")
    /// The most comments one artifact holds before they are sent.
    static let most = 50

    private static var all: [UUID: [ArtifactComment]] = [:]
    /// Artifacts whose rows were read, and those being read.
    private static var loaded = Set<UUID>()
    private static var reading: [UUID: Task<Void, Never>] = [:]
    /// What was removed, as it would be now (an Undo brings it back as that).
    private static var removed: [UUID: ArtifactComment] = [:]
    /// Updates that came before the rows were read.
    private static var answered: [UUID: [Update]] = [:]
    /// Highest comment number assigned or loaded per artifact (includes persisted `.done` and removed rows).
    private static var highest: [UUID: Int] = [:]
    private static var round = 0
    private static var observers: [NSObjectProtocol] = []

    // MARK: Reading

    /// The artifact's comments that still matter (not the done ones), oldest first.
    static func open(_ id: UUID) -> [ArtifactComment] {
        (all[id] ?? []).filter { $0.state != .done }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Not sent yet.
    static func drafts(_ id: UUID) -> [ArtifactComment] { open(id).filter { $0.state == .draft } }

    /// Sent, and the artifact not updated since.
    static func sent(_ id: UUID) -> [ArtifactComment] { open(id).filter { $0.state == .sent } }

    static let notReadyMessage = "Comments are still loading. Try again in a moment."

    /// True once persisted rows for `artifact` have finished loading, or when no backing store is open.
    static func isReady(_ id: UUID) -> Bool { loaded.contains(id) || AereArtifacts.openStore == nil }

    static func comment(_ id: UUID, of artifact: UUID) -> ArtifactComment? { all[artifact]?.first { $0.id == id } }

    /// Highest comment number ever seen on `artifact` (including persisted `.done` and removed rows).
    static func highestNumber(_ id: UUID) -> Int {
        let active = (all[id] ?? []).compactMap(\.anchor.number).max() ?? 0
        let undo = removed.values.filter { $0.artifactID == id }.compactMap(\.anchor.number).max() ?? 0
        return max(highest[id] ?? 0, active, undo)
    }

    static func nextNumber(_ id: UUID) -> Int { highestNumber(id) + 1 }

    static func recordNumber(_ number: Int, of id: UUID) {
        if number > 0 { highest[id] = max(highest[id] ?? 0, number) }
    }

    // MARK: Changing

    /// Adds a comment (nil: the note is empty or the artifact is gone). `most` is checked before a note opens: what was
    /// typed is never refused.
    @discardableResult
    static func add(_ anchor: ArtifactCommentAnchor, body: String, to artifact: UUID, version: Int) -> ArtifactComment? {
        let comment = ArtifactComment(artifactID: artifact, version: version, anchor: anchor, body: body)
        guard !comment.body.isEmpty, AereArtifacts.all[artifact] != nil else { return nil }
        put(comment)
        post(artifact)
        return comment
    }

    /// The person rewrote a note. One that was sent meanwhile stays as it was sent, and the new words are a new comment.
    static func rewrite(_ id: UUID, of artifact: UUID, body: String) {
        let body = ArtifactComment.cleanBody(body)
        guard var comment = comment(id, of: artifact), !body.isEmpty, body != comment.body else { return }
        guard comment.state == .draft else {
            add(comment.anchor.unsent, body: body, to: artifact, version: comment.version)
            return
        }
        comment.body = body
        put(comment)
        post(artifact)
    }

    /// Removes comments; the caller keeps what it gets for Undo.
    @discardableResult
    static func remove(_ ids: [UUID], of artifact: UUID) -> [ArtifactComment] {
        let gone = (all[artifact] ?? []).filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return [] }
        all[artifact]?.removeAll { ids.contains($0.id) }
        for comment in gone {
            removed[comment.id] = comment
            AereArtifacts.openStore?.deleteArtifactComment(id: comment.id)
        }
        post(artifact)
        return gone
    }

    /// Undo of `remove`: they come back as they would be by now (sent, and the artifact updated since: done).
    static func restore(_ comments: [ArtifactComment]) {
        for comment in comments where AereArtifacts.all[comment.artifactID] != nil {
            put(removed.removeValue(forKey: comment.id) ?? comment)
        }
        Set(comments.map(\.artifactID)).forEach(post)
    }

    /// `ids` went to `target` (the chat `key`) at `sentAt`, numbered monotonically so separate batches never collide.
    /// `onWay`: its agent hasn't answered yet (`settle` says how that went).
    static func markSent(_ ids: [UUID], of artifact: UUID, to target: String, key: UUID? = nil, at sentAt: Date = Date(), onWay: Bool = false) {
        var next = nextNumber(artifact)
        for id in ids {
            guard var comment = comment(id, of: artifact), comment.state == .draft else { continue }
            let number = comment.anchor.number ?? next
            if comment.anchor.number == nil { next += 1 }
            recordNumber(number, of: artifact)
            comment.state = .sent
            comment.sentTo = target
            comment.anchor.number = number
            (comment.anchor.to, comment.anchor.sentAt, comment.anchor.onWay) = (key, sentAt, onWay)
            put(comment)
        }
        post(artifact)
    }

    /// What became of comments on their way: the agent has them, or (`arrived` false: its turn never started, or failed
    /// before any answer) they are unsent again. How many came back.
    @discardableResult
    static func settle(_ ids: [UUID], of artifact: UUID, arrived: Bool) -> Int {
        change(of: artifact) { comment in
            guard ids.contains(comment.id), comment.state == .sent, comment.anchor.onWay else { return false }
            if arrived { comment.anchor.onWay = false } else { comment.comeBack() }
            return true
        }
    }

    /// An agent's new version of an artifact: who saved it, when that call came and when the turn it ran in began.
    struct Update {
        var chat: UUID?
        var began: Date
        var turnBegan: Date?

        /// Whether it can be the answer to `comment`: saved by a call that came after the comment was sent, by the chat it
        /// went to, or by one whose turn began after that (the coordinator hands the work to a thread).
        func answers(_ comment: ArtifactComment) -> Bool {
            let sentAt = comment.anchor.sentAt ?? comment.createdAt
            guard comment.state == .sent, began >= sentAt else { return false }
            let isNewTurn = turnBegan.map { $0 >= sentAt } ?? false
            return chat != nil && chat == comment.anchor.to ? isNewTurn || !comment.anchor.onWay : isNewTurn && !comment.anchor.onWay
        }
    }

    struct ResolveResult: Equatable, Sendable {
        var resolved: [Int] = []
        var alreadyResolved: [Int] = []
        var ambiguous: [Int] = []
        var notFound: [Int] = []
        var resolvedIDs: [UUID] = []
    }

    /// Marks the unique open/sent comment on `artifact` matching each number in `numbers` (1-based `anchor.number`)
    /// as `.done`, persisting the change and broadcasting `changed` to open Mac viewers and connected devices.
    /// Legacy rows that share a number are narrowed across all historical matches (including `.done`) by `chatKey`
    /// before checking state, so retrying an already-resolved number never closes another chat's comment.
    /// Still-ambiguous numbers are left open. Removed undo records are never resolved by number.
    @discardableResult
    static func resolve(_ numbers: [Int], of artifact: UUID, by chatKey: UUID? = nil) -> ResolveResult {
        var seen = Set<Int>()
        var result = ResolveResult()
        let list = all[artifact] ?? []
        var changed = false
        for number in numbers where number > 0 && seen.insert(number).inserted {
            let matching = list.filter { $0.anchor.number == number }
            guard !matching.isEmpty else {
                result.notFound.append(number)
                continue
            }
            let target: ArtifactComment
            if matching.count == 1 {
                target = matching[0]
            } else {
                let forChat = chatKey.map { key in matching.filter { $0.anchor.to == key } } ?? []
                guard forChat.count == 1 else {
                    if matching.allSatisfy({ $0.state == .done }) {
                        result.alreadyResolved.append(number)
                    } else {
                        result.ambiguous.append(number)
                    }
                    continue
                }
                target = forChat[0]
            }
            guard target.state != .done else {
                result.alreadyResolved.append(number)
                continue
            }
            var updated = target
            updated.state = .done
            put(updated)
            result.resolvedIDs.append(updated.id)
            result.resolved.append(number)
            changed = true
        }
        if !result.resolvedIDs.isEmpty {
            for id in result.resolvedIDs { ArtifactDesignComments.forget(id) }
        }
        if changed { post(artifact) }
        return result
    }

    /// An agent saved a new version: the comments it answers are done.
    static func agentUpdated(_ artifact: UUID, _ update: Update) {
        if !loaded.contains(artifact) {
            answered[artifact, default: []].append(update)
            load(artifact)
        }
        change(of: artifact) { comment in
            guard comment.anchor.design == nil, update.answers(comment) else { return false }
            comment.state = .done
            return true
        }
    }

    /// Changes one comment (a design's).
    static func change(_ id: UUID, of artifact: UUID, _ body: (inout ArtifactComment) -> Void) {
        change(of: artifact) { comment in
            guard comment.id == id else { return false }
            body(&comment)
            return true
        }
    }

    /// Changes the artifact's comments, the removed ones an Undo may bring back included; how many of those kept changed.
    @discardableResult
    private static func change(of artifact: UUID, _ body: (inout ArtifactComment) -> Bool) -> Int {
        for (id, kept) in removed where kept.artifactID == artifact {
            var comment = kept
            if body(&comment) { removed[id] = comment }
        }
        var count = 0
        for kept in all[artifact] ?? [] {
            var comment = kept
            guard body(&comment) else { continue }
            put(comment)
            count += 1
        }
        if count > 0 { post(artifact) }
        return count
    }

    private static func put(_ comment: ArtifactComment) {
        var list = all[comment.artifactID] ?? []
        if let index = list.firstIndex(where: { $0.id == comment.id }) { list[index] = comment } else { list.append(comment) }
        all[comment.artifactID] = list
        AereArtifacts.openStore?.saveArtifactComment(comment.record)
    }

    private static func post(_ artifact: UUID) { NotificationCenter.default.post(name: changed, object: artifact) }

    // MARK: Loading

    /// A store was opened (`AereArtifacts.load(from:)`): its rows are read as their artifacts are shown.
    static func start() {
        observe()
        round += 1
        loaded = []
        reading = [:]
        answered = [:]
        // Made before any store was open.
        all = all.filter { AereArtifacts.all[$0.key] != nil }
        for comment in all.values.joined() { AereArtifacts.openStore?.saveArtifactComment(comment.record) }
    }

    static func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: ArtifactMCPTools.saved, object: nil, queue: nil) { note in
                let (id, isUpdate) = (note.userInfo?["artifact"] as? UUID, note.userInfo?["isUpdate"] as? Bool ?? false)
                let resolvesExplicitly = note.userInfo?["resolvesExplicitly"] as? Bool ?? false
                let (chat, began) = (note.object as? AgentPaneChat, note.userInfo?["began"] as? Date ?? Date())
                MainActor.assumeIsolated {
                    if let id, isUpdate, !resolvesExplicitly {
                        agentUpdated(id, Update(chat: chat?.projectKey, began: began, turnBegan: chat?.turnStartedAt))
                    }
                }
            },
            // Deleted for good (not while its Undo runs): the store took its rows with it.
            center.addObserver(forName: AereArtifacts.changed, object: nil, queue: nil) { note in
                let id = note.object as? UUID
                MainActor.assumeIsolated {
                    if let id, AereArtifacts.isLoaded || AereArtifacts.isGone(id), AereArtifacts.all[id] == nil {
                        all[id] = nil
                        removed = removed.filter { $0.value.artifactID != id }
                        highest[id] = nil
                    }
                }
            },
        ]
    }

    /// Reads the artifact's comments once. What is in memory is newer than its row.
    @discardableResult
    static func load(_ id: UUID) -> Task<Void, Never>? {
        observe()
        guard !loaded.contains(id), reading[id] == nil, let store = AereArtifacts.openStore else { return reading[id] }
        let mine = round
        let task = Task { @MainActor in
            let rows = await store.artifactComments(artifactID: id)
            guard mine == round else { return }
            reading[id] = nil
            guard let rows else { return }  // couldn't be read: the next look tries again
            loaded.insert(id)
            // (Hidden, itself or with its project, is not gone: an Undo shows it again, comments and all.)
            guard AereArtifacts.all[id] != nil || !AereArtifacts.isGone(id) else { return }
            let known = Set((all[id] ?? []).map(\.id))
            let updates = answered.removeValue(forKey: id) ?? []
            for row in rows where !known.contains(row.id) && removed[row.id] == nil {
                var comment = ArtifactComment(record: row)
                if let number = comment.anchor.number { recordNumber(number, of: id) }
                if comment.state == .sent, comment.anchor.onWay || comment.anchor.design.map({ $0.answer == nil }) ?? false {
                    // Aere quit before the agent answered: nobody is bringing it there any more.
                    comment.comeBack()
                    store.saveArtifactComment(comment.record)
                } else if comment.anchor.design == nil, updates.contains(where: { $0.answers(comment) }) {
                    comment.state = .done
                    store.saveArtifactComment(comment.record)
                }
                all[id, default: []].append(comment)
            }
            if !rows.isEmpty { post(id) }
        }
        reading[id] = task
        return task
    }

    static func resetForTests() {
        round += 1
        all = [:]
        loaded = []
        reading = [:]
        removed = [:]
        answered = [:]
        highest = [:]
        ArtifactCommentSending.resetForTests()
        ArtifactDesignComments.resetForTests()
    }
}
