//
//  PhoneSpaces.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) What the person does with Spaces and with the order of their tabs. The Macs see all of it but Today.
//

import Foundation

/// The colors the phone offers. A Space can have any other one from a Mac.
public nonisolated enum PhoneSpaceColor: String, CaseIterable, Identifiable, Sendable {
    case coral, sand, moss, sea, sky, plum, rose, stone
    public var id: Self { self }
    public var name: String { rawValue.capitalized }
    public var look: PhoneLook { PhoneLook(theme: "paper", color: encoded, icon: nil) }

    var encoded: String? {
        let rgb: UInt32 = switch self {
        case .coral: 0xE98A6B
        case .sand: 0xE6B94A
        case .moss: 0x7FBB8A
        case .sea: 0x62B9B6
        case .sky: 0x6E9FE3
        case .plum: 0xA58BDD
        case .rose: 0xE58AA5
        case .stone: 0xCFC7B8
        }
        return SpaceColor(stops: [SpaceColor.stop(rgb: rgb)]).encoded
    }
}

/// Isolated in-memory draft for the phone/Duo unified Space editor so editing never triggers premature
/// disk writes, sync uploads, or WebKit profile rebuilds, and Cancel never clobbers concurrent synced changes.
public nonisolated struct PhoneSpaceEditorDraft: Equatable, Sendable {
    public nonisolated struct PendingProfile: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let name: String
        public init(id: UUID = UUID(), name: String) {
            self.id = id
            self.name = name
        }
    }

    public let spaceID: UUID
    public let isNew: Bool
    public let initialIcon: String?
    public var name: String
    public var nameEdited: Bool
    public var colorSpec: PhoneSpaceColorSpec
    public var colorEdited: Bool
    public var icon: String?
    public var iconEdited: Bool
    public var profileID: UUID
    public var profileEdited: Bool
    public var pendingProfiles: [PendingProfile]

    public init(space: PhoneSpace, isNew: Bool) {
        self.spaceID = space.id
        self.isNew = isNew
        self.initialIcon = space.icon
        self.name = isNew ? "" : space.name
        self.nameEdited = isNew
        self.colorSpec = space.look.colorSpec ?? PhoneSpaceColorSpec(stops: [], intensity: 0.55, grain: 0.25, mode: .auto)
        self.colorEdited = false
        self.icon = space.icon
        self.iconEdited = false
        self.profileID = space.profile
        self.profileEdited = false
        self.pendingProfiles = []
    }

    /// Creates a preview `PhoneLook` reflecting the draft without mutating the persistent `PhoneSidebar`.
    public var previewLook: PhoneLook {
        PhoneLook(theme: "paper", color: colorSpec.rawColor?.encoded, icon: icon)
    }

    public mutating func setName(_ value: String) {
        name = value
        nameEdited = true
    }

    public mutating func setColorSpec(_ spec: PhoneSpaceColorSpec) {
        colorSpec = spec
        colorEdited = true
    }

    public mutating func setIcon(_ raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            icon = nil
            iconEdited = true
            return
        }
        let candidate = trimmed.hasPrefix(SpaceIcon.symbolPrefix) ? trimmed
            : (SpaceIcon.inkID(for: trimmed) != nil ? SpaceIcon.symbolValue(trimmed) : trimmed)
        if let cleaned = SpaceIcon.clean(candidate) {
            icon = cleaned
            iconEdited = true
        }
    }

    /// Reverts the icon draft to its opening value and clears `iconEdited` so a reverted edit neither
    /// persists an intermediate icon nor overwrites a concurrent synced change.
    public mutating func restoreInitialIcon() {
        icon = initialIcon
        iconEdited = false
    }

    public mutating func selectProfile(_ id: UUID) {
        profileID = id
        profileEdited = true
    }

    /// Stages a new profile inside the draft (validated against existing + pending names). Returns `nil` if blank or duplicate.
    @discardableResult
    public mutating func stageNewProfile(named raw: String, existingNames: [String]) -> UUID? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let taken = existingNames + pendingProfiles.map(\.name)
        guard !taken.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return nil }
        let created = PendingProfile(name: trimmed)
        pendingProfiles.append(created)
        profileID = created.id
        profileEdited = true
        return created.id
    }
}

extension PhoneSpace {
    /// All 47 hand-drawn ink icons shared with the Mac (`SpaceIcon.symbols`).
    public nonisolated static let icons = SpaceIcon.symbols
    /// The token representing the plain dot (no icon) in the paged picker grid.
    public nonisolated static let iconDotToken = SpaceIcon.dotToken
    /// 3 paged rows of 16 choices (`dot` + 47 hand-drawn ink icons = 48 total).
    public nonisolated static let iconPages = SpaceIcon.pages
    public nonisolated static let iconPageCount = SpaceIcon.pageCount
    /// What VoiceOver says for any icon ID (canonical or legacy SF Symbol alias).
    public nonisolated static func iconName(_ icon: String) -> String { SpaceIcon.displayName(for: icon) }
    /// Hand-drawn ink SVG path data (24 × 24 viewBox) for any canonical or legacy icon ID.
    public nonisolated static func iconPath(_ icon: String) -> String? { SpaceIcon.inkPath(for: icon) }
    /// Maps a stored/legacy symbol name to its canonical hand-drawn ink ID.
    public nonisolated static func canonicalIconID(_ icon: String) -> String? { SpaceIcon.inkID(for: icon) }
    /// Returns the 0-based page index (`0..<iconPageCount`) containing `icon`.
    public nonisolated static func iconPage(containing icon: String?) -> Int { SpaceIcon.page(containing: icon) }
    /// Validates an emoji or `sf:<symbol>` string.
    public nonisolated static func cleanIcon(_ raw: String?) -> String? { SpaceIcon.clean(raw) }
    public nonisolated var paint: PhoneSpaceColor? { color.flatMap { color in PhoneSpaceColor.allCases.first { $0.encoded == color } } }
}

extension PhoneSidebar {
    /// Those that stay.
    public nonisolated var keptSpaces: [PhoneSpace] { spaces.filter { !isPrivate(space: $0.id) } }

    /// A new one behind the others, in a color none of them has. `profile`: whose sign-ins it has. Nil: those of the one the person is in.
    @discardableResult
    public mutating func makeSpace(profile: UUID? = nil, now: Date = Date()) -> UUID {
        let paint = PhoneSpaceColor.allCases.first { paint in !spaces.contains { $0.paint == paint } } ?? .coral
        let new = PhoneSpace(id: UUID(), name: Self.unique(nil, or: "Space", taken: spaces.map(\.name)), profile: profile.flatMap(self.profile(_:))?.id ?? keptSpace.profile, color: paint.encoded)
        spaces.insert(new, at: keptSpaces.count)
        go(to: new.id, now: now)
        return new.id
    }

    private mutating func change(space id: UUID, _ body: (inout PhoneSpace) -> Void) {
        guard !isPrivate(space: id), let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        body(&spaces[index])
    }

    public mutating func renameSpace(_ id: UUID, to name: String) {
        let name = Self.unique(name, or: "Space", taken: spaces.filter { $0.id != id }.map(\.name))
        change(space: id) { $0.name = name }
    }

    public mutating func paintSpace(_ id: UUID, _ paint: PhoneSpaceColor) { change(space: id) { $0.color = paint.encoded } }

    /// Sets a custom Scribble colour spec (`nil` clears back to plain paper).
    public mutating func setColorSpec(_ spec: PhoneSpaceColorSpec?, ofSpace id: UUID) {
        change(space: id) { $0.color = spec?.rawColor?.encoded }
    }

    /// Nil: its first letter.
    public mutating func setIcon(_ icon: String?, ofSpace id: UUID) { change(space: id) { $0.icon = icon.map(SpaceIcon.symbolValue) } }

    /// Accepts `nil`/empty (clears to dot), one emoji, or a canonical/legacy symbol ID (`house` or `sf:house`).
    /// Returns `false` and changes nothing for invalid values.
    @discardableResult
    public mutating func setRawIcon(_ raw: String?, ofSpace id: UUID) -> Bool {
        guard !isPrivate(space: id), spaces.contains(where: { $0.id == id }) else { return false }
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            change(space: id) { $0.icon = nil }
            return true
        }
        let candidate = trimmed.hasPrefix(SpaceIcon.symbolPrefix) ? trimmed
            : (SpaceIcon.inkID(for: trimmed) != nil ? SpaceIcon.symbolValue(trimmed) : trimmed)
        guard let cleaned = SpaceIcon.clean(candidate) else { return false }
        change(space: id) { $0.icon = cleaned }
        return true
    }

    /// Assigns an existing non-private profile to `id`.
    public mutating func setProfile(_ profileID: UUID, ofSpace id: UUID) {
        guard !isPrivate(space: id), profile(profileID) != nil, profileID != hidden?.profile else { return }
        change(space: id) { $0.profile = profileID }
    }

    /// Creates a new profile inline and optionally assigns it to `spaceID`.
    /// Returns `nil` for empty or duplicate names among visible profiles.
    @discardableResult
    public mutating func makeProfile(named raw: String, assigningToSpace spaceID: UUID? = nil) -> UUID? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              !keptProfiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let id = UUID()
        profiles.append(PhoneProfile(id: id, name: name, website: UUID()))
        if let spaceID { setProfile(id, ofSpace: spaceID) }
        return id
    }

    /// Result of committing a `PhoneSpaceEditorDraft` against the latest `PhoneSidebar`.
    public nonisolated enum SpaceDraftCommitResult: Equatable, Sendable {
        case applied
        case missingSpace
        case duplicateProfileName(String)
    }

    /// Commits only the fields the person actually changed in `draft`, leaving any concurrent synced changes
    /// on untouched fields completely intact. Refuses the commit (with zero mutations) if a staged inline profile
    /// now collides with a profile created on another device.
    @discardableResult
    public mutating func applySpaceDraftCheckingConflicts(_ draft: PhoneSpaceEditorDraft) -> SpaceDraftCommitResult {
        guard !isPrivate(space: draft.spaceID), spaces.contains(where: { $0.id == draft.spaceID }) else { return .missingSpace }
        if draft.profileEdited, let pending = draft.pendingProfiles.first(where: { $0.id == draft.profileID }) {
            let trimmed = pending.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !keptProfiles.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
                return .duplicateProfileName(trimmed)
            }
        }
        if draft.nameEdited {
            let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { renameSpace(draft.spaceID, to: trimmed) }
        }
        if draft.colorEdited {
            setColorSpec(draft.colorSpec.stops.isEmpty ? nil : draft.colorSpec, ofSpace: draft.spaceID)
        }
        if draft.iconEdited {
            _ = setRawIcon(draft.icon, ofSpace: draft.spaceID)
        }
        if draft.profileEdited {
            if let pending = draft.pendingProfiles.first(where: { $0.id == draft.profileID }) {
                _ = makeProfile(named: pending.name, assigningToSpace: draft.spaceID)
            } else {
                setProfile(draft.profileID, ofSpace: draft.spaceID)
            }
        }
        return .applied
    }

    @discardableResult
    public mutating func applySpaceDraft(_ draft: PhoneSpaceEditorDraft) -> Bool {
        applySpaceDraftCheckingConflicts(draft) == .applied
    }

    /// With what is pinned in it. What is open there goes on in another one, and the last one stays.
    public mutating func deleteSpace(_ id: UUID) {
        guard keptSpaces.count > 1, !isPrivate(space: id) else { return }
        removeSpace(id)
    }

    /// Its profile, if no other Space has it.
    public nonisolated func onlyProfile(of id: UUID) -> PhoneProfile? {
        guard let space = space(id), !keptSpaces.contains(where: { $0.id != id && $0.profile == space.profile }) else { return nil }
        return profile(space.profile)
    }

    // MARK: Dragging

    public nonisolated enum Drop: Equatable, Sendable {
        case before(UUID), after(UUID)
        /// A folder, at its end.
        case into(UUID)
        /// The two ends that meet at Today's heading.
        case lastPinned, firstOfToday
    }

    /// Puts a tab or a folder there. Over Today's heading a tab is pinned, or isn't any more. False: it can't be there.
    @discardableResult
    public mutating func drop(_ id: UUID, _ drop: Drop, now: Date = Date()) -> Bool {
        guard let item = self[id], item.section != .favorite, let space = item.space else { return false }
        let section: PhoneItem.Section, parent: UUID?
        switch drop {
        case .before(let target), .after(let target):
            guard target != id, let target = self[target], target.space == space, target.section != .favorite else { return false }
            (section, parent) = (target.section, target.parent)
        case .into(let folder):
            guard let folder = self[folder], folder.kind == .folder, folder.space == space, folder.id != id else { return false }
            (section, parent) = (folder.section, folder.id)
        case .lastPinned: (section, parent) = (.pinned, nil)
        case .firstOfToday: (section, parent) = (.today, nil)
        }
        // What a feed brought stands where the feed says.
        if let parent, self[parent]?.feed != nil { return false }
        if item.kind == .folder {
            // A folder stays in its part of the Space, and never goes into itself. In Today there are none in one another.
            guard item.section == section, section == .pinned || parent == nil, item.feed == nil || parent == nil else { return false }
            var above = parent
            while let next = above {
                if next == id { return false }
                above = self[next]?.parent
            }
        }
        var new = self
        if item.section != section || item.entry != nil {
            if section == .pinned { new.pin(id, folder: parent) } else { new.unpin(id, now: now) }
        }
        guard var moved = new[id], moved.section == section else { return false }
        moved.parent = parent
        new.items.removeAll { $0.id == id }
        let list = new.items.indices.filter { new.items[$0].section == section && new.items[$0].space == space && new.items[$0].parent == parent }
        let end = list.last.map { $0 + 1 } ?? new.items.count
        let place = switch drop {
        case .before(let target): new.items.firstIndex { $0.id == target } ?? end
        case .after(let target): new.items.firstIndex { $0.id == target }.map { $0 + 1 } ?? end
        case .into, .lastPinned: end
        case .firstOfToday: list.first ?? new.items.count
        }
        new.items.insert(moved, at: place)
        new.removeEmptyFolders()
        self = new
        return true
    }

    /// One place up (-1) or down (1) in its own list: for who doesn't drag.
    public mutating func nudge(_ id: UUID, by step: Int) {
        guard let next = neighbor(of: id, step) else { return }
        drop(id, step < 0 ? .before(next) : .after(next))
    }
    public nonisolated func canNudge(_ id: UUID, by step: Int) -> Bool { neighbor(of: id, step) != nil }

    private nonisolated func siblings(of item: PhoneItem) -> [PhoneItem] { items.filter { $0.section == item.section && $0.space == item.space && $0.parent == item.parent } }

    private nonisolated func neighbor(of id: UUID, _ step: Int) -> UUID? {
        guard let item = self[id], item.section != .favorite, item.parent.flatMap({ self[$0]?.feed }) == nil else { return nil }
        let list = siblings(of: item)
        return list.firstIndex { $0.id == id }.flatMap { list.indices.contains($0 + step) ? list[$0 + step].id : nil }
    }

    /// A place under the finger, and where that is shown: a line between two rows, or a folder it goes into.
    public nonisolated struct DropPlace: Equatable, Sendable {
        public let drop: Drop
        /// Where the line is, and how far in.
        public let line: Double, depth: Int
        public let folder: UUID?
    }

    /// The rows of a Space as they are on screen, one below the other.
    private func rows(in space: UUID, _ section: PhoneItem.Section, folder: UUID? = nil, depth: Int = 0) -> [(item: PhoneItem, depth: Int)] {
        items.filter { $0.section == section && $0.space == space && $0.parent == folder }.flatMap { item in
            [(item, depth)] + (item.kind == .folder && item.isExpanded ? rows(in: space, section, folder: item.id, depth: depth + 1) : [])
        }
    }

    /// `frames`: from where to where each row reaches. `heading`: Today's, if it is there. Nil: it can't be there, or is there already.
    public func dropPlace(of id: UUID, at y: Double, in space: UUID, frames: [UUID: ClosedRange<Double>], heading: ClosedRange<Double>?) -> DropPlace? {
        let pinned = rows(in: space, .pinned).filter { frames[$0.item.id] != nil }, today = rows(in: space, .today).filter { frames[$0.item.id] != nil }
        let pinnedEnd = pinned.last.flatMap { frames[$0.item.id]?.upperBound }
        // (Another finger may have gone to the next Space meanwhile.)
        guard let item = self[id], item.space == space else { return nil }
        // (With nothing in Today there may be no heading: right below what is pinned begins the rest.)
        let border = heading.map { ($0.lowerBound + $0.upperBound) / 2 } ?? pinnedEnd.map { $0 + 12 } ?? 0
        let isPinned = y < border, list = isPinned ? pinned : today
        var places: [DropPlace] = []
        if let row = list.first(where: { y <= frames[$0.item.id]!.upperBound }) {
            let frame = frames[row.item.id]!, target = row.item.id, part = (y - frame.lowerBound) / max(1, frame.upperBound - frame.lowerBound)
            let before = DropPlace(drop: .before(target), line: frame.lowerBound, depth: row.depth, folder: nil)
            var after = DropPlace(drop: .after(target), line: frame.upperBound, depth: row.depth, folder: nil)
            if row.item.kind == .folder {
                // Below an open folder's name is what is in it.
                if row.item.isExpanded, let first = items.first(where: { $0.parent == target }) { after = DropPlace(drop: .before(first.id), line: frame.upperBound, depth: row.depth + 1, folder: nil) }
                if part > 0.25, part < 0.75 { places.append(DropPlace(drop: .into(target), line: frame.upperBound, depth: row.depth + 1, folder: target)) }
            }
            places.append(part < 0.5 ? before : after)
        } else if isPinned {
            places = [DropPlace(drop: .lastPinned, line: pinnedEnd ?? heading?.lowerBound ?? y, depth: 0, folder: nil)]
        } else if let last = today.last, let top = today.last(where: { $0.depth == 0 }) {
            places = [DropPlace(drop: .after(top.item.id), line: frames[last.item.id]!.upperBound, depth: 0, folder: nil)]
        } else {
            places = [DropPlace(drop: .firstOfToday, line: heading?.upperBound ?? border, depth: 0, folder: nil)]
        }
        return places.first { place in
            var new = self
            return new.drop(id, place.drop) && (new[id]?.parent != item.parent || new[id]?.section != item.section || new.siblings(of: item).map(\.id) != siblings(of: item).map(\.id))
        }
    }
}
