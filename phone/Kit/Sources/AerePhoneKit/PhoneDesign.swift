//
//  PhoneDesign.swift
//  AerePhoneKit
//
//  A design's canvas on this phone (docs/features/designs.md). The canvas is the Mac's own page. This hears what the person does on it, has
//  that Mac save it, one change after the other, and shows in it what is stored there now: what was changed here is on it already, and
//  what an agent changed meanwhile is joined to it by that Mac.
//

import AereAgentKit
import Foundation
import Observation

/// An offline design change waiting for its Mac, persisted atomically across app termination.
public struct KeptDesignChange: Codable, Equatable, Sendable {
    public var mac: UUID
    public var artifact: UUID
    public var project: UUID
    public var change: RemoteDesignEdit.Change
    public var updatedAt: Date

    public init(mac: UUID, artifact: UUID, project: UUID, change: RemoteDesignEdit.Change, updatedAt: Date = Date()) {
        self.mac = mac
        self.artifact = artifact
        self.project = project
        self.change = change
        self.updatedAt = updatedAt
    }

    /// Clean bounds so offline design edits cannot grow without limit on disk.
    public static let maxArtifacts = 20
    public static let maxTotalBytes = 16 * 1024 * 1024

    public static func bounded(_ items: [KeptDesignChange]) -> [KeptDesignChange] {
        var kept = items
            .filter { $0.change.bytes <= RemoteDesignEdit.Change.maxBytes }
            .sorted { $0.updatedAt > $1.updatedAt }
        if kept.count > maxArtifacts { kept = Array(kept.prefix(maxArtifacts)) }
        var total = 0
        return kept.filter { item in
            let size = item.change.bytes
            guard total + size <= maxTotalBytes else { return false }
            total += size
            return true
        }
    }
}

@MainActor @Observable
public final class PhoneDesign {
    /// The version on the canvas. (A change of the person's can make a new one, and the canvas stays.)
    public private(set) var version: Int
    /// It is the newest one's, and stays it. An older one is only looked at.
    public let isLatest: Bool
    /// Active canvas mode (`"interact"` default, `"edit"`, or `"comment"`).
    public private(set) var mode: String = "interact"
    /// Live canvas zoom factor (`1.0` = 100%) and its authoritative rounded display percent.
    public private(set) var zoom: Double = 1.0
    public private(set) var zoomPercent: Int = 100
    /// True when the native host displays the floating Option C mode bar (so the canvas omits its duplicate dock Comment button).
    public var hostModeBar: Bool = false {
        didSet { if isReady, hostModeBar != oldValue { load(HostModeBar(hostModeBar: hostModeBar)) } }
    }
    /// Open comment count matching what `say()` sends to the canvas (0 on historical versions).
    public var commentCount: Int { isLatest ? (artifact.about?.comments?.count ?? 0) : 0 }
    /// Optional page tabs from `design.json` (`"pages"` / per-frame `"page"`). Shown when count >= 2.
    public private(set) var pages: [String] = []
    public private(set) var activePage: String?
    /// The dials of the design, with what each one is set to now (shown in the top-right Dials popover).
    public private(set) var dials: [ArtifactDesign.Dial] = []
    /// Runs `aereCanvas.<name>` with what the JSON says, and then `then`: false when the canvas said no.
    @ObservationIgnored public var call: (_ name: String, _ json: String, _ then: @escaping @MainActor (Bool) -> Void) -> Void = { $2(true) }
    /// Why something couldn't be done there.
    @ObservationIgnored public var onProblem: (String) -> Void = { _ in }
    /// The frame's id: the person wants to try it.
    @ObservationIgnored public var onPlay: (String) -> Void = { _ in }
    /// It is drawn, and what this phone knows is on it.
    @ObservationIgnored public var onReady: () -> Void = {}

    @ObservationIgnored private weak var link: PhoneLink?
    private let artifact: PhoneArtifact
    private let project: UUID
    /// The stamp of the version on the canvas, and its design.json.
    @ObservationIgnored private var known: String
    @ObservationIgnored private var base: String?
    @ObservationIgnored private var isReady = false
    /// How often it was given another state.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var loading: String?
    /// The person is in the middle of something: another state waits until the canvas says that they are done.
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var hasLeft = false
    @ObservationIgnored private var waiting: (change: RemoteDesignEdit.Change, load: Int)?
    @ObservationIgnored public private(set) var isSaving = false
    @ObservationIgnored private var mine = Set<UUID>()
    @ObservationIgnored private var told: Around?
    /// The comment just written: it opens once that Mac has it.
    @ObservationIgnored private var written: String?

    public init(_ link: PhoneLink, _ artifact: PhoneArtifact, of project: UUID, version: Int, isLatest: Bool = true) {
        (self.link, self.artifact, self.project, self.version, self.isLatest, known) = (link, artifact, project, version, isLatest, "")
    }

    /// Its page, from which the canvas begins (again).
    public func begins(from page: PhoneArtifactFile) {
        (known, isReady, loading, isHeld) = (page.stamp ?? "", false, nil, false)
        // (What is on its way isn't on this page.)
        mine.removeAll()
        // (What waits was made on what was shown before.)
        loads += 1
    }

    // MARK: From the canvas

    private struct Told: Decodable {
        struct Changed: Decodable {
            var design: String
            var files: [String: String?]
            var steps: Int?
        }
        struct Ask: Decodable { var text: String? }
        struct Fix: Decodable { var frame, name, file, problem: String? }
        struct Comment: Decodable { var text: String?, send: UUID?, resolve: UUID? }
        struct Play: Decodable { var frame: String }
        var ready: Bool?
        var design: String?
        var mode: String?
        var zoom: Double?
        var zoomPercent: Int?
        var page: String?
        var changed: Changed?
        var ask: Ask?
        var fix: Fix?
        var comment: Comment?
        var play: Play?
        var free: Bool?
    }
    private struct Part: Decodable {
        var ask: RemoteDesignPart?
        var comment: RemoteDesignPart?
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            // (Without a name nothing is picked.)
            (ask, comment) = (try? values.decode(RemoteDesignPart.self, forKey: .ask), try? values.decode(RemoteDesignPart.self, forKey: .comment))
        }
        enum Keys: CodingKey { case ask, comment }
    }

    /// One message of the canvas, as JSON. No script of a design's runs in it, and what it says is read as if one did.
    public func hear(_ message: Data) {
        guard var told = try? JSONDecoder().decode(Told.self, from: message) else { return }
        if !ArtifactRules.usesCanvas(artifact.about?.kind) { (told.fix, told.comment, told.play) = (nil, nil, nil) }
        if told.ready != nil {
            (isReady, base) = (true, told.design)
            if let text = told.design { updatePages(from: text) }
            say(isNew: true)
            onReady()
            return follow()
        }
        if let rawMode = told.mode, ["interact", "edit", "comment"].contains(rawMode) {
            mode = rawMode
        }
        if let rawZoom = told.zoom, rawZoom.isFinite {
            zoom = min(4.0, max(0.03, rawZoom))
            if told.zoomPercent == nil { zoomPercent = Int((zoom * 100).rounded()) }
        }
        if let rawPct = told.zoomPercent {
            zoomPercent = min(400, max(3, rawPct))
        }
        if let nextPage = told.page, pages.contains(nextPage) {
            activePage = nextPage
        }
        if let changed = told.changed { return take(changed) }
        if told.free != nil {
            isHeld = false
            return follow()
        }
        if let play = told.play { return onPlay(play.frame) }
        let part = try? JSONDecoder().decode(Part.self, from: message)
        if let text = told.ask?.text { return send(.say(text, about: part?.ask)) }
        if let fix = told.fix, let problem = fix.problem {
            let name = fix.name ?? "Frame"
            return send(.say("Fix this frame: \(RemoteNames.oneLine(problem, limit: 300)).", about: RemoteDesignPart(name: name, frame: fix.frame, frameName: name, file: fix.file)))
        }
        guard let comment = told.comment else { return }
        if let id = comment.resolve { send(.resolveComment(id)) } else if let id = comment.send { send(.sendComment(id)) } else if let text = comment.text, let place = part?.comment {
            written = text
            send(.comment(text, place))
        }
    }

    private func send(_ edit: RemoteDesignEdit) {
        Task {
            guard let link else { return }
            if let problem = await link.edit(artifact: artifact.id, of: project, .design(edit)) { onProblem(problem) }
        }
    }

    // MARK: What was changed

    private func take(_ changed: Told.Changed) {
        let files = changed.files.filter { ArtifactDesign.isFile($0.key) }
        let next = RemoteDesignEdit.Change(design: changed.design, files: files.compactMapValues { $0 }, gone: files.filter { $0.value == nil }.map(\.key).sorted(), steps: changed.steps ?? 1, base: base)
        base = changed.design
        // (Made on what was shown before: it isn't what the canvas shows now.)
        waiting = waiting.map { ($0.change.then(next), min($0.load, loads)) } ?? (next, loads)
        save()
    }

    /// One at a time: each says what it was made on.
    private func save() {
        guard !isSaving, let link, let waiting else { return }
        var change = waiting.change
        let load = waiting.load
        self.waiting = nil
        guard link.changesDesigns else { return onProblem("Update Aere on \(link.name) to change designs from here.") }
        guard change.bytes <= RemoteDesignEdit.Change.maxBytes else {
            // What is stored there comes back onto the canvas.
            known = ""
            follow()
            return onProblem("That is too large to change from here.")
        }
        isSaving = true
        change.on = load == loads ? known : ""
        mine.insert(change.id)
        Task {
            var goesOn = true
            if let problem = await link.edit(artifact: artifact.id, of: project, .design(.change(change))) {
                goesOn = self.waiting != nil
                // It goes with the next one, and is another change then.
                self.waiting = self.waiting.map { (change.then($0.change), min(load, $0.load)) } ?? (change.again, load)
                if hasLeft, !goesOn { keepRest() } else { onProblem(problem) }
            } else {
                await artifact.look()
                follow()
            }
            isSaving = false
            if goesOn { save() }
        }
    }

    /// The screen goes, after `settled`. What that Mac doesn't have by then is sent when it can be reached.
    public func leaves() {
        hasLeft = true
        if !isSaving { keepRest() }
    }
    private func keepRest() {
        guard let waiting, let link else { return }
        self.waiting = nil
        link.keep(waiting.change, of: artifact.id, in: project)
    }

    /// All that the canvas told is stored there, or can't be. (After `aereCanvas.flush`.)
    public func settled() async {
        let end = Date().addingTimeInterval(8)
        while isSaving, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: To the canvas

    /// What isn't in the design itself.
    private struct Around: Encodable, Equatable {
        var canEdit: Bool
        var isWorking: Bool
        var comments: [RemoteDesignComment]
    }
    private struct First: Encodable {
        let isPhone = true, isStill = false
        let hostModeBar: Bool
        let mode: String
        let page: String?
        let below: Double
    }
    private struct Below: Encodable { let below: Double }
    private struct HostModeBar: Encodable { let hostModeBar: Bool }

    /// Switches canvas mode (`"interact"`, `"edit"`, `"comment"`).
    public func setMode(_ next: String) {
        guard ["interact", "edit", "comment"].contains(next) else { return }
        mode = next
        guard isReady, let encoded = try? JSONEncoder().encode(next) else { return }
        call("setMode", String(decoding: encoded, as: UTF8.self)) { _ in }
    }

    /// Fits all visible frames/notes back into the viewport.
    public func resetZoom() {
        guard isReady else { return }
        call("fit", "null") { _ in }
    }

    /// Switches the active page tab when `pages.count >= 2`.
    public func setPage(_ page: String) {
        guard pages.contains(page) else { return }
        activePage = page
        guard isReady, let encoded = try? JSONEncoder().encode(page) else { return }
        call("setPage", String(decoding: encoded, as: UTF8.self)) { _ in }
    }

    // MARK: Dials

    /// Turns one of the design's dials from the Dials popover. The change is saved like any other canvas step.
    public func setDial(_ id: String, color: String) {
        guard isReady, let index = dials.firstIndex(where: { $0.id == id }) else { return }
        guard case .color(_, let options) = dials[index].kind else { return }
        dials[index].kind = .color(color, options: options)
        sendDial(id, jsonValue: quoted(color))
    }

    public func setDial(_ id: String, number: Double) {
        guard isReady, number.isFinite, let index = dials.firstIndex(where: { $0.id == id }) else { return }
        guard case .range(_, let low, let high, let step, let unit) = dials[index].kind else { return }
        let value = min(high, max(low, number))
        dials[index].kind = .range(value, min: low, max: high, step: step, unit: unit)
        sendDial(id, jsonValue: String(value))
    }

    public func setDial(_ id: String, on: Bool) {
        guard isReady, let index = dials.firstIndex(where: { $0.id == id }) else { return }
        guard case .toggle(_) = dials[index].kind else { return }
        dials[index].kind = .toggle(on)
        sendDial(id, jsonValue: on ? "true" : "false")
    }

    public func setDial(_ id: String, choice: String) {
        guard isReady, let index = dials.firstIndex(where: { $0.id == id }) else { return }
        guard case .choice(_, let options) = dials[index].kind, options.contains(choice) else { return }
        dials[index].kind = .choice(choice, options: options)
        sendDial(id, jsonValue: quoted(choice))
    }

    private func quoted(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    private func sendDial(_ id: String, jsonValue: String) {
        call("setDial", "{\"id\":\(quoted(id)),\"value\":\(jsonValue)}") { _ in }
    }

    private func updatePages(from designJSON: String) {
        let parsed = ArtifactDesign(reading: Data(designJSON.utf8))
        pages = parsed.showsPageTabs ? parsed.pages : []
        dials = parsed.dials
        if let current = activePage, pages.contains(current) { return }
        activePage = pages.first
    }

    /// How much of its bottom the app has bars of its own over: the canvas's stand above them.
    public var below = 0.0 {
        didSet { if isReady, below != oldValue { load(Below(below: below)) } }
    }

    private func say(isNew: Bool = false) {
        guard isReady, let about = artifact.about else { return }
        if isNew {
            told = nil
            load(First(hostModeBar: hostModeBar, mode: mode, page: activePage, below: below))
        }
        let canEdit = isLatest && link?.changesDesigns == true && link?.mayEditArtifacts(of: project) == true
        let now = Around(canEdit: canEdit, isWorking: isLatest && about.isWorking == true, comments: isLatest ? about.comments ?? [] : [])
        guard now != told else { return }
        let had = Set(told?.comments.map(\.id) ?? [])
        told = now
        load(now)
        if let new = now.comments.last(where: { $0.text == written && !had.contains($0.id) }) {
            written = nil
            call("openComment", "\"\(new.id.uuidString)\"") { _ in }
        }
    }
    private func load(_ state: some Encodable, then: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard let json = try? JSONEncoder().encode(state) else { return then(false) }
        call("load", String(decoding: json, as: UTF8.self), then)
    }

    /// That Mac said something of the design, or can be reached again: the canvas shows it.
    public func follow() {
        guard isReady, !artifact.isGone, let about = artifact.about else { return }
        say()
        if !isSaving, waiting != nil, link?.isOn == true { save() }
        guard isLatest, !isHeld, let stamp = about.stamp, let newest = about.version, stamp != known, stamp != loading else { return }
        // Its own change, and it shows that already.
        if let change = about.change, mine.contains(change) { return (known, version) = (stamp, newest) }
        loading = stamp
        Task {
            let file = await artifact.file(ArtifactRules.designFile, version: newest)
            guard let file, isReady, let state = try? JSONDecoder().decode(RemoteDesignState.self, from: file.data) else { return loading = nil }
            // (A change that wasn't told yet is told first, and saved on top of this.)
            load(state) { [self] isShown in
                guard isShown else { return (loading, isHeld) = (nil, true) }
                loads += 1
                updatePages(from: state.design)
                (base, known, version, loading) = (state.design, file.stamp ?? stamp, newest, nil)
                follow()
            }
        }
    }
}
