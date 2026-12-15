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
    /// The number it had in the message it was sent with.
    var number: Int?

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
        number = try box.decodeIfPresent(Int.self, forKey: .number)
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

    /// Words from the page on one line, without characters that don't show and without the marks that close a quotation.
    static func pageText(_ text: String, limit: Int) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(limit * 8) {
            switch scalar.properties.generalCategory {
            case .privateUse, .unassigned, .surrogate: continue
            default: break
            }
            switch scalar {
            case "“", "”", "„", "‟", "\"", "«", "»", "＂", "〝", "〞", "‹", "›": kept.append("'")
            default: kept.append(scalar)
            }
        }
        return AgentAttentionCaption.singleLine(String(kept), limit: limit)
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
            line = "At \(Int((spot[0] * 100).rounded()))% across, \(Int((spot[1] * 100).rounded()))% down the \(what)"
        } else {
            line = quoted ? "On the text" : "On the \(what)"
        }
        if !text.isEmpty { line += " “\(text)”" }
        // ("img.picture" is Aere's own view of an image.)
        if !selector.isEmpty, selector != "img.picture", alike || (text.isEmpty && what != "page") {
            line += nth > 0 ? " (\(selector), \(Self.ordinal(nth)))" : " (\(selector))"
        }
        return line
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
    /// Comments on a4 · Pricing page (v3):
    /// 1. On the heading “Simple pricing for teams”: make it shorter.
    /// ```
    /// The header names the newest version commented on; a comment made on another says so on its line.
    static func message(_ artifact: AereArtifact, _ comments: [ArtifactComment]) -> String {
        let newest = comments.map(\.version).max() ?? artifact.latestVersion
        let title = ArtifactCommentAnchor.pageText(artifact.title, limit: ArtifactLimits.titleCharacters)
        let lines = comments.enumerated().map { index, comment in
            "\(index + 1). \(comment.anchor.place)\(comment.version == newest ? "" : " (v\(comment.version))"): \(cleanBody(comment.body))"
        }
        return (["Comments on \(artifact.handle) · \(title) (v\(newest)):"] + lines).joined(separator: "\n")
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
    /// Removed, or answered by an update, while the rows were being read.
    private static var removed = Set<UUID>()
    private static var answered = Set<UUID>()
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

    static func comment(_ id: UUID, of artifact: UUID) -> ArtifactComment? { all[artifact]?.first { $0.id == id } }

    // MARK: Changing

    /// Adds a comment (nil: the note is empty, the artifact is gone or it already has `most`).
    @discardableResult
    static func add(_ anchor: ArtifactCommentAnchor, body: String, to artifact: UUID, version: Int) -> ArtifactComment? {
        let comment = ArtifactComment(artifactID: artifact, version: version, anchor: anchor, body: body)
        guard !comment.body.isEmpty, AereArtifacts.all[artifact] != nil, drafts(artifact).count < most else { return nil }
        put(comment)
        post(artifact)
        return comment
    }

    /// The person rewrote a note that isn't sent yet.
    static func rewrite(_ id: UUID, of artifact: UUID, body: String) {
        let body = ArtifactComment.cleanBody(body)
        guard var comment = comment(id, of: artifact), comment.state == .draft, !body.isEmpty, body != comment.body else { return }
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
            removed.insert(comment.id)
            AereArtifacts.openStore?.deleteArtifactComment(id: comment.id)
        }
        post(artifact)
        return gone
    }

    /// Undo of `remove`.
    static func restore(_ comments: [ArtifactComment]) {
        for comment in comments where AereArtifacts.all[comment.artifactID] != nil {
            removed.remove(comment.id)
            put(comment)
        }
        Set(comments.map(\.artifactID)).forEach(post)
    }

    /// `ids` went to `target`, numbered as listed.
    static func markSent(_ ids: [UUID], of artifact: UUID, to target: String) {
        for (index, id) in ids.enumerated() {
            guard var comment = comment(id, of: artifact), comment.state == .draft else { continue }
            comment.state = .sent
            comment.sentTo = target
            comment.anchor.number = index + 1
            put(comment)
        }
        post(artifact)
    }

    /// An agent saved a new version: what was sent before is done.
    static func agentUpdated(_ artifact: UUID) {
        if !loaded.contains(artifact) {
            answered.insert(artifact)
            load(artifact)
        }
        let waiting = sent(artifact)
        guard !waiting.isEmpty else { return }
        for var comment in waiting {
            comment.state = .done
            put(comment)
        }
        post(artifact)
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
        answered = []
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
                MainActor.assumeIsolated { if let id, isUpdate { agentUpdated(id) } }
            },
            // Deleted for good (not while its Undo runs): the store took its rows with it.
            center.addObserver(forName: AereArtifacts.changed, object: nil, queue: nil) { note in
                let id = note.object as? UUID
                MainActor.assumeIsolated {
                    if let id, AereArtifacts.isLoaded || AereArtifacts.isGone(id), AereArtifacts.all[id] == nil { all[id] = nil }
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
            loaded.insert(id)
            guard !AereArtifacts.isGone(id) || AereArtifacts.hidden.contains(id) else { return }
            let known = Set((all[id] ?? []).map(\.id))
            let wasAnswered = answered.remove(id) != nil
            for row in rows where !known.contains(row.id) && !removed.contains(row.id) {
                var comment = ArtifactComment(record: row)
                if wasAnswered, comment.state == .sent {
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
        removed = []
        answered = []
        ArtifactCommentSending.resetForTests()
    }
}
