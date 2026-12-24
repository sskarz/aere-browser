//
//  PhoneSort.swift
//  AereBrowserKit
//
//  (iPhone browser) Today sorted into folders by topic. Which tabs belong together is the on-device model's answer (`PhoneSorter`); here is
//  what it does to the list, the rules of the Mac's `Workspace.applyTidy`: only where a tab is changes, and Undo puts everything back.
//

import Foundation

public nonisolated struct PhoneSort: Sendable {
    /// Where something in Today is: nothing moved while these are the same.
    public struct Place: Equatable, Sendable {
        let id: UUID
        let parent: UUID?
    }
    public struct Group: Equatable, Sendable {
        public var name: String
        public var tabs: [UUID]
        public init(name: String, tabs: [UUID]) {
            self.name = name
            self.tabs = tabs
        }
        /// The model likes "food and dining". A name such as "iPhone cases" stays as it is.
        static func title(_ name: String) -> String {
            let first = name.prefix { !$0.isWhitespace }
            return first == first.lowercased() ? name.prefix(1).uppercased() + name.dropFirst() : name
        }
    }

    let space: UUID
    let before: [PhoneItem]
    let after: [Place]
    public let folders: Int
    public let tabs: Int
}

extension PhoneSidebar {
    /// What can be sorted: the tabs in Today that are somewhere.
    public func sortable(in space: UUID) -> [PhoneItem] { today(in: space).filter { ["http", "https"].contains($0.url?.scheme?.lowercased() ?? "") } }

    public func places(in space: UUID) -> [PhoneSort.Place] { allOfToday(in: space).map { PhoneSort.Place(id: $0.id, parent: $0.parent) } }

    /// The groups' folders first, in their order, then the rest as it was. A folder with the name of a group is used again, one that is left
    /// without tabs goes. They stay closed, except the one with the tab on screen: a short list is what sorting is for. Nil: nothing to do.
    /// `asked`: the tabs the model was asked about, any other stays where it is.
    public mutating func sort(_ groups: [PhoneSort.Group], of asked: [UUID], in space: UUID) -> PhoneSort? {
        let before = allOfToday(in: space), shown = self.space(space)?.selected
        var free = Set(sortable(in: space).map(\.id)).intersection(asked)
        let sorted = free
        let groups = groups.compactMap { group in
            let tabs = group.tabs.filter { free.contains($0) }
            guard !group.name.isEmpty, Set(tabs).count >= 2 else { return nil as PhoneSort.Group? }
            return PhoneSort.Group(name: group.name, tabs: tabs.filter { free.remove($0) != nil })
        }
        guard !groups.isEmpty else { return nil }

        var known = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        var old = today(in: space, folder: nil).filter { $0.kind == .folder }
        var new: [PhoneItem] = []
        func put(_ id: UUID, in folder: UUID?) {
            guard var item = known.removeValue(forKey: id) else { return }
            item.parent = folder
            new.append(item)
        }
        for group in groups {
            var folder = Self.folder(group.name, .today, in: space)
            if let index = old.firstIndex(where: { $0.title.caseInsensitiveCompare(group.name) == .orderedSame }) {
                folder = old.remove(at: index)
                known[folder.id] = nil
            }
            let stays = today(in: space, folder: folder.id).filter { !sorted.contains($0.id) }.map(\.id)
            folder.isExpanded = shown.map { (group.tabs + stays).contains($0) } ?? false
            new.append(folder)
            for id in group.tabs + stays { put(id, in: folder.id) }
        }
        // Left out by the model, from a folder that is used again.
        for item in before where item.parent.map({ known[$0] == nil }) == true { put(item.id, in: nil) }
        for item in today(in: space, folder: nil) where known[item.id] != nil {
            guard item.kind == .folder else { put(item.id, in: nil); continue }
            // The model left these out: they stand where their folder was.
            let inside = today(in: space, folder: item.id), stays = inside.filter { !sorted.contains($0.id) }
            if !stays.isEmpty { put(item.id, in: nil) }
            for tab in stays { put(tab.id, in: item.id) }
            for tab in inside { put(tab.id, in: nil) }
        }
        replaceToday(of: space, with: new)
        return PhoneSort(space: space, before: before, after: places(in: space), folders: groups.count, tabs: groups.reduce(0) { $0 + $1.tabs.count })
    }

    /// Undo. False when something was opened, closed or moved since: then nothing changes.
    @discardableResult
    public mutating func unsort(_ sort: PhoneSort) -> Bool {
        guard places(in: sort.space) == sort.after else { return false }
        // Where they are goes back, not what they show or are called.
        replaceToday(of: sort.space, with: sort.before.map { old in
            guard var item = self[old.id] else { return old }
            item.parent = old.parent
            item.isExpanded = old.isExpanded
            return item
        })
        return true
    }

    private mutating func replaceToday(of space: UUID, with new: [PhoneItem]) {
        let index = items.firstIndex { $0.section == .today && $0.space == space } ?? items.count
        items.removeAll { $0.section == .today && $0.space == space }
        items.insert(contentsOf: new, at: min(index, items.count))
    }
}
