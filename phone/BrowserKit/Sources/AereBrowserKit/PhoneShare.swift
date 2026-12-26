//
//  PhoneShare.swift
//  AereBrowserKit
//
//  (2026-12-26) A Space or a pinned folder as a file for somebody else, and one from somebody else: the Mac's own file (`SharedSpace.swift`), read and
//  checked by the same code. Only names and web addresses are in it, never what a feed brought.
//

import Foundation

public nonisolated struct PhoneShare: Equatable, Sendable {
    let document: SharedSpaceDocument
    /// How many links didn't fit.
    public let left: Int

    init?(_ whole: SharedSpaceDocument) {
        (document, left) = whole.capped()
        if document.tabCount == 0 { return nil }
    }

    public var name: String { document.name }
    public var isFolder: Bool { document.kind == .folder }
    public var isSpace: Bool { document.kind == .space }
    /// Links in it, and those that aren't web addresses.
    public var count: Int { document.tabCount }
    public var skipped: Int { document.skipped }

    public var page: String { SharedSpaceExport.html(document) }
    public var markdown: String { SharedSpaceExport.markdown(document) }
    public var links: String { SharedSpaceExport.links(document) }
    /// As the Mac names it.
    public var fileName: String {
        let name = SharedSpaceText.cleaned(name).map { "/:\\".contains($0) ? "-" : $0 }, trimmed = String(name).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? "Shared Space" : trimmed
    }

    // MARK: Reading one

    public static func canBe(_ file: URL) -> Bool { file.isFileURL && ["html", "htm"].contains(file.pathExtension.lowercased()) }

    /// Reads the whole file: not on the main thread.
    public static func read(_ file: URL) -> Result<PhoneShare, Refusal> {
        do {
            guard let share = PhoneShare(try SharedSpaceCodec.read(file: file)) else { return .failure(Refusal(words: "There are no web pages in it")) }
            return .success(share)
        } catch { return .failure(Refusal(words: ((error as? SharedSpaceError) ?? .unreadable).message)) }
    }

    public struct Refusal: Error, Equatable, Sendable {
        public let words: String
    }
}

extension PhoneSidebar {
    /// Nil: a private one, or there is nothing in it.
    public nonisolated func share(space id: UUID) -> PhoneShare? {
        guard let space = space(id), !isPrivate(space: id) else { return nil }
        return PhoneShare(SharedSpaceDocument(kind: .space, name: space.name, icon: space.icon, theme: space.theme, color: space.color, pinned: nodes(.pinned, in: id), today: nodes(.today, in: id)))
    }

    public nonisolated func share(folder id: UUID) -> PhoneShare? {
        guard let folder = self[id], folder.kind == .folder, folder.feed == nil, let space = folder.space, !isPrivate(space: space) else { return nil }
        return PhoneShare(SharedSpaceDocument(kind: .folder, name: SharedSpaceText.line(folder.shownTitle), pinned: nodes(folder.section, in: space, folder: id, depth: 1)))
    }

    /// Of folders that are nested deeper than a file may have them, only what is in them.
    private nonisolated func nodes(_ section: PhoneItem.Section, in space: UUID, folder: UUID? = nil, depth: Int = 0) -> [SharedSpaceNode] {
        items.filter { $0.section == section && $0.space == space && $0.parent == folder && !isOfFeed($0) }.flatMap { item -> [SharedSpaceNode] in
            // (A pinned tab as it was pinned: where the person went from there, an open letter, is nobody else's business.)
            let title = SharedSpaceText.line(section == .pinned && item.kind == .tab ? item.pinnedTitle : item.shownTitle)
            if item.kind == .folder {
                let inner = nodes(section, in: space, folder: item.id, depth: depth + 1)
                return depth + 1 > SharedSpaceLimits.maxFolderDepth ? inner : [.folder(title.isEmpty ? "Folder" : title, inner)]
            }
            guard let url = (section == .pinned ? item.url : item.address).flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return [] }
            return [.tab(title.isEmpty ? url.host() ?? "Untitled" : title, url)]
        }
    }

    /// A Space becomes a new one, behind the others and with the sign-ins of the one the person is in. A folder is pinned in that one, and the pages of a Split
    /// View are tabs in its Today. Nothing is loaded. The Macs get what is pinned.
    public mutating func add(_ share: PhoneShare, now: Date = Date()) {
        let document = share.document
        if isPrivate { go(to: keptSpace.id, now: now) }
        switch document.kind {
        case .space:
            let id = makeSpace(now: now)
            renameSpace(id, to: document.name)
            if let index = spaces.firstIndex(where: { $0.id == id }) {
                let theme = document.theme.flatMap(SpaceTheme.init(rawValue:)), color = SpaceColor.decode(document.color)
                // (Neither: the color a new one gets here.)
                if theme != nil || color != nil { (spaces[index].theme, spaces[index].color) = (theme?.rawValue ?? "paper", color?.encoded) }
                spaces[index].icon = SpaceIcon.clean(document.icon)
            }
            put(document.pinned, .pinned, in: id, now: now)
            put(document.today, .today, in: id, now: now)
        case .folder:
            let taken = items.filter { $0.kind == .folder && $0.space == current }.map(\.shownTitle)
            guard let folder = makeFolder(Self.unique(document.name, or: "Folder", taken: taken), in: current) else { return }
            put(document.pinned + document.today, .pinned, in: current, folder: folder, now: now)
        case .split:
            for node in (document.today + document.pinned).reversed() { if let url = node.url { open(url, title: node.title, behind: true, now: now) } }
        }
    }

    private mutating func put(_ nodes: [SharedSpaceNode], _ section: PhoneItem.Section, in space: UUID, folder: UUID? = nil, now: Date) {
        for node in nodes {
            if let url = node.url {
                items.append(PhoneItem(id: UUID(), kind: .tab, section: section, space: space, parent: folder, url: url, title: node.title, used: now))
            } else if section == .today, folder != nil {
                // (Today has no folders in one another.)
                put(node.children, section, in: space, folder: folder, now: now)
            } else if section == .pinned || node.children.contains(where: { !$0.isFolder || !$0.children.isEmpty }) {
                var inner = Self.folder(node.title, section, in: space)
                inner.parent = folder
                items.append(inner)
                put(node.children, section, in: space, folder: inner.id, now: now)
            }
        }
    }
}
