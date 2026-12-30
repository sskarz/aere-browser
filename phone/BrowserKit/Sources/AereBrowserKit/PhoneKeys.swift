//
//  PhoneKeys.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-29) What a hardware keyboard does. The keys are the Mac's own (`BrowserShortcut.defaultCombos`; a test compares the
//  two), as far as the phone has the thing. docs/features/iphone-browser.md, "A keyboard".
//

import Foundation

public nonisolated enum PhoneKey: Hashable, Sendable {
    case newTab, newPrivateTab, closeTab, reopenTab, nextTab, previousTab, lastUsedTab, pin, sortTabs, newNote, address, tabs
    /// From 1. 9 is the last one, however many there are.
    case tab(Int), space(Int)
    case back, forward, reload, stop, copyAddress, reader, ask, print, save
    case find, findNext, findPrevious, larger, smaller, usualSize
    case history, library, settings

    /// With what is held.
    public nonisolated struct Stroke: Hashable, Sendable {
        /// As the Mac's `KeyCombo` calls it: a character, or "tab", "up", "down", "left", "right".
        public let key: String
        public let command: Bool, shift: Bool, option: Bool, control: Bool

        init(_ key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
            (self.key, self.command, self.shift, self.option, self.control) = (key, command, shift, option, control)
        }

        /// "⇧⌘T", in Apple's order.
        public var display: String {
            let name = switch key {
            case "tab": "\u{21E5}"
            case "up": "\u{2191}"
            case "down": "\u{2193}"
            case "=": "+"
            case "-": "\u{2212}"
            default: key.uppercased()
            }
            return (control ? "\u{2303}" : "") + (option ? "\u{2325}" : "") + (shift ? "\u{21E7}" : "") + (command ? "\u{2318}" : "") + name
        }
    }

    /// The first one is the one that is shown.
    public var strokes: [Stroke] {
        switch self {
        case .newTab: [Stroke("t")]
        case .newPrivateTab: [Stroke("n", shift: true)]
        case .closeTab: [Stroke("w")]
        case .reopenTab: [Stroke("t", shift: true)]
        case .nextTab: [Stroke("down", option: true)]
        case .previousTab: [Stroke("up", option: true)]
        case .lastUsedTab: [Stroke("tab", command: false, control: true)]
        case .pin: [Stroke("d")]
        case .sortTabs: [Stroke("t", control: true)]
        case .newNote: [Stroke("n", control: true)]
        case .address: [Stroke("l")]
        case .tabs: [Stroke("s")]
        case .tab(let number): [Stroke("\(number)")]
        case .space(let number): [Stroke("\(number)", command: false, control: true)]
        case .back: [Stroke("[")]
        case .forward: [Stroke("]")]
        case .reload: [Stroke("r")]
        case .stop: [Stroke(".")]
        case .copyAddress: [Stroke("c", shift: true)]
        case .reader: [Stroke("r", shift: true)]
        case .ask: [Stroke("s", option: true)]
        case .print: [Stroke("p")]
        case .save: [Stroke("s", shift: true)]
        case .find: [Stroke("f")]
        case .findNext: [Stroke("g")]
        case .findPrevious: [Stroke("g", shift: true)]
        case .larger: [Stroke("="), Stroke("=", shift: true)]
        case .smaller: [Stroke("-"), Stroke("-", shift: true)]
        case .usualSize: [Stroke("0")]
        case .history: [Stroke("y")]
        case .library: [Stroke("l", shift: true)]
        case .settings: [Stroke(",")]
        }
    }

    /// What other browsers have for the same thing (Safari's ⇧⌘], Chrome's ⌥⌘→). They work and aren't in the list, as on the Mac (`BrowserShortcut.familiarKeys`).
    public var familiar: [Stroke] {
        switch self {
        case .nextTab: [Stroke("]", shift: true), Stroke("right", option: true)]
        case .previousTab: [Stroke("[", shift: true), Stroke("left", option: true)]
        default: []
        }
    }

    public var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newPrivateTab: "New Private Tab"
        case .closeTab: "Close Tab"
        case .reopenTab: "Reopen Closed Tab"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .lastUsedTab: "Last Used Tab"
        case .pin: "Pin or Unpin Tab"
        case .sortTabs: "Sort Tabs"
        case .newNote: "New Note"
        case .address: "Search or Address"
        case .tabs: "Spaces and Tabs"
        case .tab(let number): number == 9 ? "Last Tab" : "Tab \(number)"
        case .space(let number): number == 9 ? "Last Space" : "Space \(number)"
        case .back: "Back"
        case .forward: "Forward"
        case .reload: "Reload"
        case .stop: "Stop Loading"
        case .copyAddress: "Copy Address"
        case .reader: "Reader"
        case .ask: "Ask About Page"
        case .print: "Print"
        case .save: "Save as PDF"
        case .find: "Find in Page"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .larger: "Larger Text"
        case .smaller: "Smaller Text"
        case .usualSize: "Usual Text Size"
        case .history: "History"
        case .library: "Library"
        case .settings: "Settings"
        }
    }

    /// Every one there is, in the order of the list in Settings.
    public static let all: [PhoneKey] = groups.flatMap(\.keys)

    public nonisolated struct Group: Sendable, Identifiable {
        public let title: String
        public let keys: [PhoneKey]
        public var id: String { title }

        /// What the list says: of nine that differ by their number, one line.
        public var lines: [Line] {
            keys.compactMap { key in
                switch key {
                case .tab(1): Line(title: "Tab 1 to 8, Last Tab", keys: "\u{2318}1 \u{2013} \u{2318}9")
                case .space(1): Line(title: "Space 1 to 8, Last Space", keys: "\u{2303}1 \u{2013} \u{2303}9")
                case .tab, .space: nil
                default: Line(title: key.title, keys: key.strokes[0].display)
                }
            }
        }
        public nonisolated struct Line: Hashable, Sendable { public let title: String, keys: String }
    }

    public static let groups: [Group] = [
        Group(title: "Tabs", keys: [.newTab, .newPrivateTab, .closeTab, .reopenTab, .nextTab, .previousTab, .lastUsedTab, .pin] + (1...9).map(PhoneKey.tab) + (1...9).map(PhoneKey.space) + [.tabs, .sortTabs]),
        Group(title: "Page", keys: [.address, .back, .forward, .reload, .stop, .find, .findNext, .findPrevious, .larger, .smaller, .usualSize, .reader, .ask, .copyAddress, .save, .print]),
        Group(title: "More", keys: [.newNote, .library, .history, .settings]),
    ]

    /// What `number` (from 1, and 9 the last) means among `count` things. Nil: there is none.
    public static func index(_ number: Int, of count: Int) -> Int? {
        guard count > 0 else { return nil }
        return number == 9 ? count - 1 : number >= 1 && number <= count ? number - 1 : nil
    }
}

// MARK: - From tab to tab

extension PhoneSidebar {
    /// The tabs of a Space in the Mac's order: Favorites, what is pinned, Today. Those in a closed folder aren't in sight, and don't count.
    /// `without`: what lies over a pinned tab is no tab of its own yet.
    public nonisolated func tabsInSight(in id: UUID, without folds: Set<UUID> = []) -> [UUID] { tabs(in: id, without: folds).filter(\.isInSight).map(\.id) }

    /// The next one, or the one before, and from the end to the start again. `shown` may be in a closed folder: then it goes on from there.
    public nonisolated func tab(after shown: UUID?, step: Int, in id: UUID, without folds: Set<UUID> = []) -> UUID? {
        let all = tabs(in: id, without: folds), sight = all.filter(\.isInSight)
        guard let here = all.firstIndex(where: { $0.id == shown }) else { return step > 0 ? sight.first?.id : sight.last?.id }
        let next = step > 0 ? all[(here + 1)...].first(where: \.isInSight) ?? sight.first : all[..<here].last(where: \.isInSight) ?? sight.last
        return next?.id == shown ? nil : next?.id
    }

    /// The one the person was in before this one.
    public nonisolated func lastUsedTab(before shown: UUID?, in id: UUID, without folds: Set<UUID> = []) -> UUID? {
        let others = tabs(in: id, without: folds).lazy.map(\.id).filter { $0 != shown }.compactMap { self[$0] }
        return others.max { $0.used < $1.used }?.id
    }

    /// Up and down in the list with the arrows, as it is on screen: the Favorites stand below it. It ends at both ends.
    public nonisolated func pick(from old: UUID?, step: Int, in id: UUID, without folds: Set<UUID> = []) -> UUID? {
        guard let space = space(id) else { return nil }
        let favorites = Set(favorites(of: space.profile).map(\.id)), sight = tabsInSight(in: id, without: folds)
        let rows = sight.filter { !favorites.contains($0) } + sight.filter(favorites.contains)
        guard let here = rows.firstIndex(where: { $0 == old }) else { return step > 0 ? rows.first : rows.last }
        return rows[min(max(here + step, 0), rows.count - 1)]
    }

    private nonisolated func tabs(in id: UUID, without folds: Set<UUID>) -> [(id: UUID, isInSight: Bool)] {
        guard let space = space(id) else { return [] }
        func inside(_ section: PhoneItem.Section, _ folder: UUID?, _ isInSight: Bool) -> [(id: UUID, isInSight: Bool)] {
            items.filter { $0.section == section && $0.space == id && $0.parent == folder && !folds.contains($0.id) }.flatMap { item in
                item.kind == .folder ? inside(section, item.id, isInSight && item.isExpanded) : [(item.id, isInSight)]
            }
        }
        return favorites(of: space.profile).filter { $0.kind == .tab }.map { ($0.id, true) } + inside(.pinned, nil, true) + inside(.today, nil, true)
    }
}

// MARK: - The rows of the search

/// Which row Return opens. The best one is right above the field, and up leads away from it.
public nonisolated struct PhoneRowPick: Equatable, Sendable {
    /// Nil: what Return does is decided for what is written (`rows[0]`, if anything is).
    public private(set) var id: String?
    public init() {}

    /// `isFirstMarked`: something is written, so the first row is the one Return opens already.
    public mutating func move(_ step: Int, in rows: [String], isFirstMarked: Bool) {
        let start = isFirstMarked ? 0 : -1, here = rows.firstIndex { $0 == id } ?? start
        let next = min(here + step, rows.count - 1)
        id = next <= start ? nil : rows[next]
    }

    public mutating func forget() { id = nil }

    /// It may be gone meanwhile, when other rows came.
    public func index(in rows: [String]) -> Int? { id.flatMap { id in rows.firstIndex { $0 == id } } }
}
