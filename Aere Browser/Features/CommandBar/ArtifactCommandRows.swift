//
//  ArtifactCommandRows.swift
//  Aere Browser
//
//  (Agent experience PR C) "Open artifact" in the Command Bar (design.md "Library and Command Bar"): an artifact whose
//  title has every typed word, or whose id is the text ("a4"), with its project's stamp. Return opens its tab, ⌥Return
//  opens it beside the chat.
//
//  The rows are added to the finished list, so nothing else changes its order: at most two, after what is open (tabs,
//  Spaces, projects) and before the suggestions, notes and History. On a full card only those give way, search
//  suggestions first; the first row always stays the first.
//

import Foundation

enum ArtifactCommandRows {
    static let maxRows = 2

    /// The rows for `text`: an exact id first, then title matches, the newest change first. `project` gives a project's
    /// name and stamp.
    static func rows(for text: String, in artifacts: [AereArtifact], project: (UUID) -> (name: String, icon: ProjectIcon)?) -> [CommandBarSuggestion] {
        let words = ProjectThreadsSearch.words(text)
        guard !words.isEmpty else { return [] }
        let id = words.count == 1 ? words[0] : ""
        let newest: (AereArtifact, AereArtifact) -> Bool = { $0.updatedAt > $1.updatedAt }
        let exact = artifacts.filter { $0.handle == id }.sorted(by: newest)
        // One letter would match nearly every title.
        let named = text.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 ? [] : artifacts.filter { artifact in
            artifact.handle != id && ProjectThreadsSearch.matches(ProjectThreadsSearch.fold(artifact.title), words: words)
        }.sorted(by: newest)
        return (exact + named).prefix(maxRows).map { artifact in
            let home = artifact.projectID.flatMap(project)
            return CommandBarSuggestion(kind: .artifact, title: artifact.title,
                                        subtitle: "Open artifact · \(artifact.handle)" + (home.map { " · \($0.name)" } ?? ""),
                                        action: .openArtifact(artifact.id, beside: false), projectIcon: home?.icon)
        }
    }

    /// `rows` with the artifact rows in their place.
    static func adding(_ artifacts: [CommandBarSuggestion], to rows: [CommandBarSuggestion]) -> [CommandBarSuggestion] {
        guard !artifacts.isEmpty, !rows.isEmpty else { return rows }
        let givesWay: [CommandBarSuggestion.Kind] = [.searchSuggestion, .note, .history]
        var kept = rows
        var added = artifacts
        while kept.count + added.count > CommandBarSuggestion.maxRows {
            if let index = kept.lastIndex(where: { $0.kind == .searchSuggestion }) ?? kept.lastIndex(where: { givesWay.contains($0.kind) }), index > 0 {
                kept.remove(at: index)
            } else {
                added.removeLast()
                if added.isEmpty { return rows }
            }
        }
        let index = kept.indices.dropFirst().first { givesWay.contains(kept[$0].kind) } ?? kept.count
        kept.insert(contentsOf: added, at: index)
        return kept
    }
}
