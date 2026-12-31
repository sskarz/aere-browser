//
//  RemoteHostNotes.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) The notes that agents here keep across chats outside projects (`ChatMemory`), and those of each project, for a
//  phone: it reads them, writes, deletes and puts back. The same as in Settings ▸ AI Agents and a project's Context tab here, with the
//  store's own rules, and signed as the person's.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostNotes {
    static let gone = "That note isn\u{2019}t there any more."

    /// Profiles whose chats remember, the one a phone's chats start in first.
    private static var owners: [(id: UUID, name: String)] {
        let all = (AereAppController.shared.workspace?.visibleProfiles ?? []).map { (id: $0.id, name: $0.name) }
        let first = RemoteHostProjects.profile
        return all.filter { $0.id == first } + all.filter { $0.id != first }
    }

    static func all() -> RemoteNotes {
        let owners = owners
        return RemoteNotes(isOn: AereSettings.shared.agentsRemember, groups: owners.map { owner in
            RemoteNotes.Group(id: owner.id, name: owners.count > 1 ? owner.name : nil, notes: notes(of: owner.id))
        }, projects: AereProjects.allOpen().map { RemoteNotes.Group(id: $0.id, notes: notes(of: $0.id)) })
    }

    private static func notes(of owner: UUID) -> [RemoteNote] {
        ProjectMemoryTool.items(for: owner).filter { !$0.isIndex }.map { RemoteNote(file: $0.file, name: $0.name, line: $0.detail, by: $0.who, changed: $0.changed, isRule: $0.isRule ? true : nil) }
    }

    /// The note `file` of `owner`, a profile or a project here. Never the index, or a file elsewhere.
    private static func find(_ file: String, of owner: UUID) -> (root: URL, note: ProjectMemoryStore.Note, text: String)? {
        guard let root = root(of: owner), isNote(file), let found = ProjectMemoryStore.note(file, in: root) else { return nil }
        return (root, found.note, found.text)
    }
    private static func root(of owner: UUID) -> URL? { owners.contains { $0.id == owner } || RemoteHostChats.isOpen(owner) ? ProjectMemoryTool.folder(for: owner) : nil }
    private static func isNote(_ file: String) -> Bool {
        ProjectMemoryStore.isValidFileName(file) && file.lowercased() != ProjectMemoryStore.indexName.lowercased()
    }

    static func text(of file: String, owner: UUID) -> String? {
        find(file, of: owner).map { ProjectMemoryStore.body(of: $0.text).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Nil: done. Otherwise why not. Desktop Macs may edit project notes, while the global host memory switch
    /// and profile-level notes stay phone-only.
    static func change(_ change: RemoteNoteChange, isPhone: Bool = true) -> String? {
        switch change {
        case .remember(let on):
            guard isPhone else { return RemotePhoneLimits.onlyOnTheMac }
            AereSettings.shared.setAgentsRemember(on)
            return nil
        case .save(let owner, let file, let name, let text, let was):
            guard isPhone || !owners.contains(where: { $0.id == owner }) else { return RemotePhoneLimits.onlyOnTheMac }
            return save(name, text, as: file, of: owner, was: was)
        case .delete(let owner, let file):
            guard isPhone || !owners.contains(where: { $0.id == owner }) else { return RemotePhoneLimits.onlyOnTheMac }
            // Deleted here already: that is what was asked.
            guard let found = find(file, of: owner) else { return nil }
            return end(ProjectMemoryStore.delete(found.note.file, by: .person, in: found.root), owner)
        case .putBack(let owner, let file):
            guard isPhone || !owners.contains(where: { $0.id == owner }) else { return RemotePhoneLimits.onlyOnTheMac }
            guard let root = root(of: owner), isNote(file) else { return gone }
            guard ProjectMemoryStore.note(file, in: root) == nil else { return nil }
            guard let kept = ProjectMemoryStore.versions(of: file, in: root).first else { return gone }
            return end(ProjectMemoryStore.restore(file, from: kept.url, in: root), owner)
        }
    }

    private static func save(_ name: String, _ text: String, as file: String?, of owner: UUID, was: String?) -> String? {
        guard let root = root(of: owner) else { return "What it belongs to isn\u{2019}t open on that Mac any more." }
        // Only a name is a note too ("Kelvin, never Celsius"): it is what the note says.
        let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = written.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : written
        guard !text.isEmpty else { return "Write something in the note first." }
        // The store counts it too, but after reading all of it.
        guard text.utf8.count <= ProjectMemoryStore.maxNoteBytes else { return "That note is too long. Split it into two." }
        let typed = AgentAttentionCaption.singleLine(name, limit: ProjectMemoryStore.maxNameCharacters)
        let title = typed.isEmpty ? ProjectMemoryStore.startLine(of: text, limit: 40) : typed
        let old = file.flatMap { find($0, of: owner) }
        // The phone shows no field for it. An agent's own line stays, one that came from the text follows it.
        let front = old.flatMap { ProjectMemoryStore.frontMatter($0.text) }, before = old.map { ProjectMemoryStore.body(of: $0.text) }
        // An agent changed it since the phone read it. What the phone sends once more (no `was`) takes its place.
        if let was, let before, before.trimmingCharacters(in: .whitespacesAndNewlines) != was, before.trimmingCharacters(in: .whitespacesAndNewlines) != text {
            return RemoteNoteChange.changedMeanwhile
        }
        let wasFromText = before.map { ProjectMemoryStore.isStartLine(front?.description ?? "", of: $0) } ?? true
        let line = wasFromText ? nil : front?.description
        let whole = ProjectMemoryStore.compose(name: title, description: line ?? ProjectMemoryStore.startLine(of: text),
                                               isRule: old?.note.isRule ?? false, body: text, keeping: old?.text)
        // Saved already, and the phone didn't hear of it.
        if old == nil, ProjectMemoryTool.items(for: owner).contains(where: { $0.name == title && self.text(of: $0.file, owner: owner) == text }) { return nil }
        if let old { return end(ProjectMemoryStore.write(old.note.file, text: whole, asRule: old.note.isRule, over: old.text, in: root), owner) }
        return end(ProjectMemoryStore.create(ProjectMemoryStore.fileName(for: title, in: root), text: whole, by: .person, in: root), owner)
    }

    private static func end(_ result: Result<ProjectMemoryStore.Saved, ProjectMemoryRefusal>, _ owner: UUID) -> String? {
        if case .failure(let why) = result { return why == ProjectMemoryStore.changedMeanwhile ? RemoteNoteChange.changedMeanwhile : why.forPerson }
        ProjectMemoryTool.changed(owner)
        // Before the answer: until then the phone shows it as it wants it to be.
        for connection in RemoteHost.shared.connections { connection.sayNotes() }
        return nil
    }
}
