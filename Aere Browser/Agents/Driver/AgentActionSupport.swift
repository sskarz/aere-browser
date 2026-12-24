//
//  AgentActionSupport.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) Small pieces the actions share:
//    • `AgentActionsState`: what the actions remember per attached tab (developer data, the armed upload, a prompt's
//      typed answer, the speculative snapshot).
//    • `AgentGateObserver`: watches the navigation gate's questions and answers while an action runs, so the effect
//      line can say "download of x.zip was denied" or "navigation to … was blocked". It wraps the hooks only for the
//      duration of an action and puts them back afterwards; it never answers a question itself.
//    • `AgentUploadPolicy`: which files an upload may use without asking (inside a folder the user granted, symlinks resolved).
//    • Dialog helpers: which prompts block the page, how they read in an effect line.
//

import AppKit
import Foundation

/// Files on their way into a page's file field.
nonisolated struct AgentArmedUpload {
    var files: [AgentUploadPolicy.File]
    /// The site of the file field, the one the user was asked about (nil: Aere can't tell, only for a shared folder's files).
    var site: String?
    var armedAt = Date()
}

/// What the actions remember for one attached tab. Lives in `AgentDriverTabState.actions`, so it goes with the tab's
/// attachment (detach) and is purged when the tab closes.
@MainActor
final class AgentActionsState {
    let dev = AgentDevData()
    /// Files the next file chooser of the page gets (armed by `select` on a file input, consumed by the open-panel hook).
    var armedUpload: AgentArmedUpload?
    /// The last upload answer: the files given, or why the page's request was refused.
    var uploadAnswer: String?
    /// The text typed for the pending `prompt()` dialog (accepted with Enter).
    var promptText: String?
    /// The overview snapshot computed after the last action, valid while the page's fingerprint is the same.
    var speculative: (body: String, fingerprint: String, generation: Int, at: Date, filter: Set<String>?)?
}

// MARK: - Gate observer

@MainActor
final class AgentGateObserver {
    static let shared = AgentGateObserver()

    struct Event {
        enum Outcome { case allowed, denied, asked }
        var tab: UUID
        var kind: AgentNavigationKind
        var url: URL?
        var outcome: Outcome
        /// (Review round) A main-frame request (a batch stops when one leaves the site it started on).
        var isMainFrame = false
        /// (2026-12-18, card waits) An `.asked` event's answer once the person gave it (a timed-out card is a no).
        var answer: Bool?
        /// (2026-12-18) An `.allowed` / `.denied` event that is the answer to a card (already said by its `.asked` event).
        var viaCard = false
        /// (2026-12-18) The question was answered before any card was up (a full queue, no window, allowed less than
        /// needed): no person said it; and when it was asked.
        var answeredAtOnce = false
        var askedAt = Date()

        /// A question about this tab's own page (a link, a submit, a redirect), which an action waits for.
        var isPageQuestion: Bool {
            outcome == .asked && isMainFrame && [.navigation, .redirect, .formSubmission].contains(kind)
        }
    }

    /// Events from index `base` on (absolute indices: a mark is `base + events.count` when taken).
    private(set) var events: [Event] = []
    /// (Review round, perf #10) How many events were trimmed from the front: everything below the lowest mark still in
    /// use goes, so overlapping actions of several sessions don't grow the list for as long as they overlap.
    private(set) var base = 0
    private var liveMarks: [Int] = []
    private var depth = 0
    /// (2026-12-18) Bumped whenever `events` restarts, so an answer that comes after its event was dropped marks nothing.
    private var epoch = 0
    /// True while a card's answer is being delivered (its `didDecide` is the answer, not a decision of its own).
    private var deliveringAnswer = false
    private var savedDecide: (@MainActor (WebKitTab, AgentNavigationRequest, Bool) -> Void)?
    private var savedAsk: (@MainActor (WebKitTab, AgentNavigationRequest, String, @escaping @MainActor (Bool) -> Void) -> Void)?

    private init() {}

    /// Starts observing for one action; returns its mark (pass it to `events(for:from:)` and `end(_:)`).
    @discardableResult
    func begin() -> Int {
        depth += 1
        defer { liveMarks.append(mark) }
        guard depth == 1 else { return mark }
        savedDecide = AgentNavigationHooks.didDecide
        savedAsk = AgentNavigationHooks.askUser
        events.removeAll()
        base = 0
        epoch += 1
        liveMarks.removeAll()
        AgentNavigationHooks.didDecide = { [weak self] tab, request, allowed in
            self?.events.append(Event(tab: tab.id, kind: request.kind, url: request.url, outcome: allowed ? .allowed : .denied,
                                      isMainFrame: request.isMainFrame, viaCard: self?.deliveringAnswer ?? false))
            self?.savedDecide?(tab, request, allowed)
            // (2026-12-22) A page load that turns out to be a file ends the wait for the page.
            if request.kind == .download { AgentTabEvents.signal(tab.id) }
        }
        if savedAsk != nil {
            AgentNavigationHooks.askUser = { [weak self] tab, request, reason, answer in
                guard let self else { return answer(false) }
                let index = mark, epoch = epoch, tabID = tab.id
                events.append(Event(tab: tab.id, kind: request.kind, url: request.url, outcome: .asked,
                                    isMainFrame: request.isMainFrame))
                // (2026-12-18, card waits) The answer is noted on the question and wakes the action waiting for it.
                final class Asking { var returned = false }
                let asking = Asking()
                savedAsk?(tab, request, reason) { [weak self] allowed in
                    guard let self else { return answer(allowed) }
                    noteAnswer(index, epoch: epoch, allowed, atOnce: !asking.returned)
                    deliveringAnswer = true
                    answer(allowed)
                    deliveringAnswer = false
                    AgentTabEvents.signal(tabID)
                }
                asking.returned = true
                if request.kind == .download { AgentTabEvents.signal(tabID) }
            }
        }
        return mark
    }

    func end(_ mark: Int) {
        if let index = liveMarks.firstIndex(of: mark) { liveMarks.remove(at: index) }
        depth = max(0, depth - 1)
        guard depth == 0 else {
            if let lowest = liveMarks.min(), lowest > base {
                events.removeFirst(min(events.count, lowest - base))
                base = lowest
            }
            return
        }
        AgentNavigationHooks.didDecide = savedDecide
        AgentNavigationHooks.askUser = savedAsk
        savedDecide = nil
        savedAsk = nil
    }

    private func noteAnswer(_ index: Int, epoch: Int, _ allowed: Bool, atOnce: Bool) {
        guard epoch == self.epoch, index >= base, index - base < events.count else { return }
        events[index - base].answer = allowed
        events[index - base].answeredAtOnce = atOnce
    }

    /// (2026-12-18, card waits) The questions about `tab`'s own page since `index` that the person hasn't answered yet.
    func unansweredPageQuestions(for tab: UUID, from index: Int) -> [Event] {
        events(for: tab, from: index).filter { $0.isPageQuestion && $0.answer == nil }
    }

    func events(for tab: UUID, from index: Int) -> [Event] {
        let start = max(0, index - base)
        guard start <= events.count else { return [] }
        return events[start...].filter { $0.tab == tab }
    }

    var mark: Int { base + events.count }
}

// MARK: - Uploads

nonisolated enum AgentUploadPolicy {
    static let maxFiles = 20

    /// One file of an upload: its real path (symlinks resolved, `..` removed), and whether a folder the user shared holds it.
    /// Any other file needs the user's OK first (`AgentDriveGuard.askUpload`).
    struct File: Equatable {
        var url: URL
        var isShared: Bool
        /// Which file it was, its size and when it was last changed: another one put in its place while the user was asked isn't
        /// the one on the card.
        var stamp: String

        static func stamp(of url: URL) -> String {
            let about = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
            let changed = (about[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return [about[.systemNumber], about[.systemFileNumber], about[.size]].map { ($0 as? NSNumber)?.stringValue ?? "?" }
                .joined(separator: " ") + " \(changed)"
        }
    }

    /// The files for `paths` when every one is an existing regular file; else an error that says what to do.
    static func files(at paths: [String], folders: [URL]) -> Result<[File], AgentError> {
        guard !paths.isEmpty, paths.count <= maxFiles else {
            return .failure(AgentError(code: .invalidArguments, message: "Upload 1 to \(maxFiles) files at a time.",
                                       nextStep: "Pass absolute file paths in `values`."))
        }
        let roots = folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        var files: [File] = []
        for path in paths {
            guard path.hasPrefix("/"), !path.contains("\0") else {
                return .failure(AgentError(code: .invalidArguments, message: "\(AgentUntrustedText.line(path, limit: 200)) isn't an absolute path.",
                                           nextStep: "Use the file's full path."))
            }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                return .failure(AgentError(code: .invalidArguments, message: "\(url.lastPathComponent) isn't a file that exists.",
                                           nextStep: "Check the path; folders can't be uploaded."))
            }
            files.append(File(url: url, isShared: roots.contains { url.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") },
                              stamp: File.stamp(of: url)))
        }
        return .success(files)
    }

    static let notFromThere = AgentError(code: .notAllowed, message: "Files can't be uploaded in the browser of the user's other Mac.",
                                         nextStep: "Ask the user to add the file themselves, or leave out \"on\" to use your own browser session.")

    /// Nobody can be asked about `file`.
    static func notShared(_ file: URL) -> AgentError {
        AgentError(code: .notGranted, message: "\(file.lastPathComponent) isn't inside a folder shared with agents.",
                   nextStep: "Ask the user to share its folder (Settings ▸ Agents), or pick a file from a shared one.")
    }
}

// MARK: - Dialogs

extension TabPrompt {
    /// The JavaScript dialogs: they stop the page's script until answered, so no JS call returns meanwhile.
    var blocksPage: Bool {
        switch kind {
        case .alert, .confirm, .textInput: true
        default: false
        }
    }

    /// `alert "Saved!"`, `confirm "Delete it?"`, `prompt "Your name?"`, `permission "Allow camera?"`.
    var effectText: String {
        let name: String
        switch kind {
        case .alert: name = "alert"
        case .confirm: name = "confirm"
        case .textInput: name = "prompt"
        case .permission, .notificationPermission: name = "permission"
        case .formResubmission: name = "form resubmission"
        case .beforeUnload: name = "leave page"
        }
        let text = blocksPage ? message : title
        // (Review round) The page chose this text: one line, no control / bidi characters, so it can't forge Aere lines.
        let clipped = AgentUntrustedText.line(text, limit: 120)
        return "\(name) \"\(clipped.replacingOccurrences(of: "\"", with: "'"))\""
    }
}

@MainActor
extension AgentDriver {
    /// The page-blocking dialog waiting on `tab`, if any.
    func blockingPrompt(_ tab: WebKitTab) -> TabPrompt? {
        guard let prompt = tab.state.pendingPrompt, prompt.blocksPage else { return nil }
        return prompt
    }

    func dialogError(_ prompt: TabPrompt) -> AgentError {
        AgentError(code: .pageError, message: "A dialog is waiting: \(prompt.effectText).",
                   nextStep: "Answer it first: `key Enter` accepts, `key Escape` dismisses (for a prompt, `type` the answer, then Enter).")
    }

    /// `host:port/path` of a URL for an effect line.
    nonisolated static func shortURL(_ url: URL?) -> String {
        guard let url else { return "(none)" }
        guard let host = url.host(percentEncoded: false) else { return AgentUntrustedText.line(url.absoluteString, limit: 100) }
        var text = host + (url.port.map { ":\($0)" } ?? "") + url.path(percentEncoded: false)
        if let query = url.query(percentEncoded: false), !query.isEmpty {
            text += "?" + (query.count > 30 ? String(query.prefix(29)) + "…" : query)
        }
        // (Review round) Decoded paths can hold %0A / bidi characters: one line.
        return AgentUntrustedText.line(text, limit: 100)
    }
}
