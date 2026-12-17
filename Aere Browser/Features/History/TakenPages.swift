//
//  TakenPages.swift
//  Aere Browser
//
//  (Managing things) Pages deleted from History while their Undo is offered. They are out of the database already, so
//  whatever clears History has to clear them here too (`Workspace.forgetTakenPages`), or Undo would bring back what the
//  person just cleared: clearing beats Undo. The Undo's toast keeps this object; when the toast goes, so do the pages.
//

import Foundation

@MainActor
final class TakenPages {
    /// What clearing leaves of a page (nil: nothing).
    typealias Clearing = (AereStore.TakenHistory) -> AereStore.TakenHistory?

    let profileID: UUID
    /// Nil while the store is still taking them out.
    private var pages: [AereStore.TakenHistory]?
    /// What was cleared before they arrived.
    private var clearings: [Clearing] = []
    private var taking: Task<Void, Never>?

    init(profileID: UUID, take: @escaping () async -> [AereStore.TakenHistory]) {
        self.profileID = profileID
        taking = Task {
            let taken = await take()
            pages = clearings.reduce(taken) { $0.compactMap($1) }
            clearings = []
        }
    }

    func clear(_ clearing: @escaping Clearing) {
        if let pages { self.pages = pages.compactMap(clearing) } else { clearings.append(clearing) }
    }

    /// They are out of the database.
    func arrive() async { await taking?.value }

    /// What is left of them, once. After `arrive`.
    func giveBack() -> [AereStore.TakenHistory] {
        defer { pages = [] }
        return pages ?? []
    }
}
