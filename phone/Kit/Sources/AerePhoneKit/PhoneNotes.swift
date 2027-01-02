//
//  PhoneNotes.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-25) What the agents on a Mac remember across chats, on the phone (docs/features/earlier-chat-and-memory.md). The notes
//  stay on that Mac. Only one that was written here and didn't get there waits here, while the app runs.
//

import AereAgentKit
import Foundation

/// A note as it is being written.
public struct PhoneNoteDraft: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    /// The profile it belongs to (`RemoteNotes.Group.id`).
    public var owner: UUID
    /// Nil: a new one.
    public var file: String?
    public var name: String
    public var text: String
    /// Its text as that Mac had it when it was opened.
    public var was: String?
    /// Why it isn't on that Mac. Nil in `PhoneLink.unsavedNotes`: it is on its way.
    public var problem: String?

    public init(owner: UUID, file: String? = nil, name: String = "", text: String = "") {
        id = UUID()
        self.owner = owner
        self.file = file
        self.name = name
        self.text = text
    }

    public var isEmpty: Bool { (name + text).allSatisfy(\.isWhitespace) }
    /// Changed on that Mac since it was opened here: the person says which one stays.
    public var isInConflict: Bool { problem == RemoteNoteChange.changedMeanwhile }
}

/// What came of asking for a note's text.
public enum PhoneNoteText: Equatable, Sendable {
    case text(String)
    /// It was deleted there.
    case gone
    case noAnswer
}

/// Save-lifecycle state for one open note screen so Done, backgrounding, and Back commit new and edited notes
/// without double-submitting or overwriting a conflict.
public struct PhoneNoteSession: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case none
        case save(PhoneNoteDraft)
        case keepLocally(PhoneNoteDraft)
        case holdConflict(PhoneNoteDraft)
    }

    private enum SaveState: Equatable, Sendable {
        case unsaved
        case submitted
    }

    public let start: PhoneNoteDraft
    /// What that Mac has (or the initial draft for a new/failed note). Nil until loaded.
    public var baseline: PhoneNoteDraft?
    private var saveState: SaveState
    /// Deleted or resolved conflict: no further saves from this screen.
    public private(set) var isClosed: Bool

    public init(start: PhoneNoteDraft) {
        self.start = start
        self.baseline = (start.file == nil || start.problem != nil) ? start : nil
        self.saveState = .unsaved
        self.isClosed = false
    }

    /// True when the note may switch into raw editing mode. Once a brand-new note has been submitted via Done,
    /// its remote filename is not known yet, so re-editing waits until it appears in the Mac's list.
    public var canEdit: Bool {
        baseline != nil && !(start.file == nil && saveState == .submitted)
    }

    public mutating func markLoaded(_ draft: PhoneNoteDraft) {
        guard baseline == nil else { return }
        baseline = draft
    }

    public mutating func markClosed() {
        isClosed = true
    }

    /// Called when the user finishes editing via the Done button.
    public mutating func finishEditing(draft: PhoneNoteDraft) -> Outcome {
        guard !isClosed, !start.isInConflict, let baseline else { return .none }
        if start.file == nil {
            guard saveState == .unsaved, !draft.isEmpty else { return .none }
            saveState = .submitted
            self.baseline = draft
            return .save(draft)
        }
        let needsRetry = start.problem != nil && saveState == .unsaved
        guard draft != baseline || needsRetry else { return .none }
        saveState = .submitted
        self.baseline = draft
        return .save(draft)
    }

    /// Called when the app moves to the background.
    public mutating func background(draft: PhoneNoteDraft, conflictMine: PhoneNoteDraft?) -> Outcome {
        if start.isInConflict {
            return disappear(draft: draft, conflictMine: conflictMine)
        }
        guard !isClosed, let baseline else { return .none }
        if start.file == nil {
            guard saveState == .unsaved, draft != baseline, !draft.isEmpty else { return .none }
            return .keepLocally(draft)
        }
        guard draft != baseline else { return .none }
        saveState = .submitted
        self.baseline = draft
        return .save(draft)
    }

    /// Called when the note screen disappears (Back or sheet dismissed).
    public mutating func disappear(draft: PhoneNoteDraft, conflictMine: PhoneNoteDraft?) -> Outcome {
        if start.isInConflict {
            return isClosed ? .none : .holdConflict(conflictMine ?? draft)
        }
        guard !isClosed, let baseline else { return .none }
        if start.file == nil {
            guard saveState == .unsaved, !draft.isEmpty else { return .none }
            saveState = .submitted
            self.baseline = draft
            return .save(draft)
        }
        let needsRetry = start.problem != nil && saveState == .unsaved
        guard draft != baseline || needsRetry else { return .none }
        saveState = .submitted
        self.baseline = draft
        return .save(draft)
    }
}

extension PhoneLink {
    /// Shown while the person looks at them, and for the page before it. Until the task is cancelled.
    public func followNotes() async {
        notePages += 1
        if notePages == 1 { askForNotes() }
        defer {
            notePages -= 1
            if notePages == 0, keepsNotes { ask(.notes(false)) }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    /// Those of that Mac, without what was deleted here a moment ago.
    public var shownNotes: RemoteNotes? {
        notes.map { notes in
            var notes = notes
            let going = goingNotes
            func left(of groups: [RemoteNotes.Group]) -> [RemoteNotes.Group] {
                groups.map { group in
                    var group = group
                    group.notes.removeAll { going.contains(PhoneNotePlace(owner: group.id, file: $0.file)) }
                    return group
                }
            }
            notes.groups = left(of: notes.groups)
            notes.projects = notes.projects.map(left)
            return notes
        }
    }

    /// What a project's chats remember. Nil: that Mac hasn't said, or doesn't say it to a phone yet.
    public func memory(of project: UUID) -> [RemoteNote]? { shownNotes?.projects?.first { $0.id == project }?.notes }

    /// Those that aren't on that Mac: of a project, or (nil) of the chats outside projects.
    public func unsavedNotes(of project: UUID?) -> [PhoneNoteDraft] {
        unsavedNotes.filter { draft in project.map { draft.owner == $0 } ?? !projects.contains { $0.id == draft.owner } }
    }

    public func text(of file: String, owner: UUID) async -> PhoneNoteText {
        guard isOn, keepsNotes else { return .noAnswer }
        return await readings.ask(timeoutSeconds: 10 * second, fallback: .noAnswer) {
            ask(.note(id: $0, owner: owner, file: file))
        }
    }

    /// Saved while the person goes on. It is in `unsavedNotes` until that Mac has it, and stays there with the reason if it didn't get there.
    public func save(_ draft: PhoneNoteDraft) {
        unsavedNotes.removeAll { $0.id == draft.id }
        guard !draft.isEmpty else { return }
        var draft = draft
        draft.problem = nil
        unsavedNotes.append(draft)
        // (Without text the Mac keeps the name as its text.)
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines), sent = sentNotes[draft.id]
        sentNotes[draft.id] = text.isEmpty ? draft.name.trimmingCharacters(in: .whitespacesAndNewlines) : text
        Task { [draft] in
            func save(over was: String?) async -> String? { await change(.save(owner: draft.owner, file: draft.file, name: draft.name, text: draft.text, was: was)) }
            var problem = await save(over: draft.was)
            // What changed it may be this draft, sent before and written on since.
            if problem == RemoteNoteChange.changedMeanwhile, let sent, sent != draft.was { problem = await save(over: sent) }
            // (Written again meanwhile: that one's to say.)
            guard let at = unsavedNotes.firstIndex(of: draft) else { return }
            if let problem { unsavedNotes[at].problem = problem } else { unsavedNotes.remove(at: at) }
        }
    }

    /// Written on, and not sent: the person hasn't said yet which one stays.
    public func hold(_ draft: PhoneNoteDraft) {
        if let at = unsavedNotes.firstIndex(where: { $0.id == draft.id }) { unsavedNotes[at] = draft }
    }

    public func dropUnsavedNote(_ id: UUID) { unsavedNotes.removeAll { $0.id == id } }

    /// It is gone here at once, and back if that Mac couldn't. Returns why.
    public func deleteNote(_ file: String, owner: UUID) async -> String? {
        let place = PhoneNotePlace(owner: owner, file: file)
        goingNotes.insert(place)
        defer { goingNotes.remove(place) }
        return await change(.delete(owner: owner, file: file))
    }

    public func putNoteBack(_ file: String, owner: UUID) async -> String? {
        await change(.putBack(owner: owner, file: file))
    }

    /// Whether chats there remember.
    public func setRemembering(_ on: Bool) async -> String? { await change(.remember(on)) }

    private func change(_ change: RemoteNoteChange) async -> String? {
        let problem = await press { .changeNote(id: $0, change) }
        return problem == unsure ? Self.unsureOfNote : problem
    }

    static var unsureOfNote: String { "The connection dropped, so it may not have been saved." }

    func askForNotes() { if notePages > 0, keepsNotes { ask(.notes(true)) } }

    func endReadings() { readings.cancelAll(with: .noAnswer) }
}

struct PhoneNotePlace: Hashable {
    var owner: UUID
    var file: String
}
