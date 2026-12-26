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
        let id = UUID().uuidString
        return await withCheckedContinuation { continuation in
            readings[id] = continuation
            ask(.note(id: id, owner: owner, file: file))
            let seconds = 10 * second
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.readings.removeValue(forKey: id)?.resume(returning: .noAnswer)
            }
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

    func endReadings() {
        let waiting = readings.values
        readings = [:]
        waiting.forEach { $0.resume(returning: .noAnswer) }
    }
}

struct PhoneNotePlace: Hashable {
    var owner: UUID
    var file: String
}
