//
//  AgentFolderPicker.swift
//  Aere Browser
//
//  (docs/features/agent-chats-and-folders.md) The rows of + ▸ Folder and of a folder's own page. The chat's folders stand on top,
//  ticked; under them the folders used last, or with words typed every folder of this Mac with that name. Aere never picks a folder
//  by itself. `AgentPaneController` says which folders the chat has and does what is picked.
//
//  Rows: `aere.agentPane.workIn.recent.<n>`, `.chat.<n>`, `.found.<n>`, `.choose`; on a folder's page `.ownCopy`, `.sameFolder`,
//  `.installTools` and `aere.agentPane.folder.show`, `.another`, `.project`, `.remove`.
//

import Foundation

@MainActor
final class AgentFolderPicker {
    /// A folder of the chat.
    struct Folder: Equatable {
        var url: URL
        /// In a git project: its own copy (true) or the person's files. nil: a plain folder.
        var ownCopy: Bool?
        /// That can still be changed.
        var isOpen = false
        /// It joins once the agent's answer is done.
        var isWaiting = false
        /// The one the chat began in: its agent keeps the chat by it.
        var isFirst = false
        /// Git is there, but not on this Mac.
        var needsTools = false

        var name: String { FileManager.default.displayName(atPath: url.path) }
        var words: String? { ownCopy.map { $0 ? AgentFolderPicker.ownCopyWords : AgentFolderPicker.yourFilesWords } }
    }

    static let ownCopyWords = "Own copy"
    static let yourFilesWords = "Your files"
    static let chooseID = "aere.agentPane.workIn.choose"
    static let ownCopyID = "aere.agentPane.workIn.ownCopy"
    static let sameFolderID = "aere.agentPane.workIn.sameFolder"
    static let installToolsID = "aere.agentPane.workIn.installTools"
    static let showInFinderID = "aere.agentPane.folder.show"
    static let anotherFolderID = "aere.agentPane.folder.another"
    static let toProjectID = "aere.agentPane.folder.project"
    static let removeID = "aere.agentPane.folder.remove"

    private(set) var query = ""
    /// The folders used last, as they were when the menu opened: a pick doesn't stir them.
    private var recent: [URL] = []
    private var found: [URL] = []
    private var foundNothing = false
    /// The folders of this profile's projects and earlier chats, read once for a menu's search.
    private var seen: [URL]?
    /// The row a folder keeps while the menu is open, wherever it stands: the arrow keys' choice stays on it, and it glides.
    private var ids: [String: String] = [:]
    private var urls: [String: URL] = [:]
    private var counts: [String: Int] = [:]
    private let finder = AgentFolderFinder()

    /// The menu opens.
    func reset() {
        (query, found, foundNothing, seen, ids, urls, counts) = ("", [], false, nil, [:], [:], [:])
        recent = AgentWorkplaceMemory.recentFolders
        recent.forEach { _ = id(of: $0, "recent") }
    }

    func stop() { finder.stop() }

    /// Taken out of the chat: it stays in the list, a click from coming back.
    func offer(_ url: URL) {
        let path = url.standardizedFileURL.path
        recent = [url] + recent.filter { $0.standardizedFileURL.path != path }
    }

    func url(of id: String) -> URL? { urls[id] }

    private func id(of url: URL, _ kind: String) -> String {
        let path = url.standardizedFileURL.path
        if let known = ids[path] { return known }
        let number = counts[kind, default: 0], id = "aere.agentPane.workIn.\(kind).\(number)"
        counts[kind] = number + 1
        (ids[path], urls[id]) = (id, url)
        return id
    }

    /// Something was picked: all of them again.
    func clearSearch() {
        finder.stop()
        (query, found, foundNothing) = ("", [], false)
    }

    /// `folders`: those Aere has seen itself. `keyed`: the row the arrow keys are on. `changed`: there is more to show.
    func search(_ words: String, among folders: () -> [URL], keyed: @escaping () -> String?, changed: @escaping () -> Void) {
        query = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let seen = seen ?? folders(), home = NSHomeDirectory(), words = query
        self.seen = seen
        let known = AgentFolderFinder.known(seen, for: words, home: home)
        func best(with others: [URL]) -> [URL] {
            guard !known.isEmpty else { return others }
            return AgentFolderFinder.joined(known, others.map(\.standardizedFileURL.path), for: words, home: home)
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        // Until the answer comes, only what still fits: Return picks the first row.
        found = best(with: found.filter { $0.lastPathComponent.localizedStandardContains(words) })
        foundNothing = false
        finder.find(words) { [weak self] answer in
            guard let self, self.query == words else { return }
            let chosen = keyed().flatMap { self.urls[$0] }
            self.found = best(with: answer)
            if let chosen, !self.found.contains(chosen) { self.found.append(chosen) }
            self.foundNothing = self.found.isEmpty && words.count > 1
            changed()
        }
        changed()
    }

    // MARK: Rows

    /// `folders`: the chat's. `hidden`: its project's, which it works in anyway. `keyed`: the row the arrow keys are on.
    func rows(_ folders: [Folder], hidden: [URL] = [], keyed: String?) -> [AgentPaneMenuItem] {
        let home = NSHomeDirectory(), isSearching = !query.isEmpty
        func fits(_ url: URL) -> Bool { !isSearching || url.lastPathComponent.localizedStandardContains(query) }
        func paths(_ urls: [URL]) -> [String] { urls.map(\.standardizedFileURL.path).flatMap { [$0, AgentFolderFinder.real($0, home: home)] } }
        let own = folders.filter { fits($0.url) }.map { folder in
            var item = AgentPaneMenuItem(kind: .folder, id: id(of: folder.url, "chat"), title: folder.name, isOn: true)
            item.tag = folder.words
            item.isWaiting = folder.isWaiting
            item.help = Self.path(folder.url)
            return item
        }
        var known = Set(paths(folders.map(\.url)) + paths(hidden))
        var others: [(id: String, url: URL)] = []
        for (list, kind) in [(recent, "recent"), (isSearching ? found : [], "found")] {
            for url in list where fits(url) && !known.contains(url.standardizedFileURL.path) {
                known.formUnion(paths([url]))
                others.append((id(of: url, kind), url))
            }
        }
        if isSearching {
            // ("Open a Folder…" stays in sight under them.)
            let more = others.dropFirst(AgentFolderFinder.maxFound)
            others = Array(others.prefix(AgentFolderFinder.maxFound))
            // (The one the arrow keys are on stays when nearer ones are found.)
            if let keyed, let chosen = more.first(where: { $0.id == keyed }) { others[others.count - 1] = chosen }
        }
        var items = own
        if !own.isEmpty, !others.isEmpty { items.append(.separator) }
        if own.isEmpty, others.isEmpty, foundNothing { items.append(.note("No folders found")) }
        for (id, url) in others {
            var item = AgentPaneMenuItem(kind: .folder, id: id, title: FileManager.default.displayName(atPath: url.path))
            item.tag = Self.holder(of: url)
            item.help = Self.path(url)
            items.append(item)
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(AgentPaneMenuItem(kind: .action, id: Self.chooseID, title: "Open a Folder…"))
        return items
    }

    /// `project`: the name of the chat's project, when the folder isn't in it.
    func page(of folder: Folder, isNewChat: Bool, project: String?) -> [AgentPaneMenuItem] {
        func action(_ id: String, _ title: String) -> AgentPaneMenuItem { AgentPaneMenuItem(kind: .action, id: id, title: title) }
        var items: [AgentPaneMenuItem] = []
        if folder.isOpen, let ownCopy = folder.ownCopy {
            items.append(AgentPaneMenuItem(kind: .choice, id: Self.ownCopyID, title: Self.ownCopyWords,
                                           detail: folder.needsTools ? "Needs Apple's developer tools" : "You merge it",
                                           isOn: ownCopy, isEnabled: !folder.needsTools))
            items.append(AgentPaneMenuItem(kind: .choice, id: Self.sameFolderID, title: Self.yourFilesWords, detail: "Changes them", isOn: !ownCopy))
            items.append(.separator)
            if folder.needsTools { items.append(action(Self.installToolsID, "Get Apple's Developer Tools…")) }
        }
        items.append(action(Self.showInFinderID, "Show in Finder"))
        if let project { items.append(action(Self.toProjectID, "Add to \(project)")) }
        if folder.isFirst, !isNewChat {
            items.append(action(Self.anotherFolderID, "New Chat in Another Folder"))
        } else {
            items.append(action(Self.removeID, "Remove"))
        }
        return items
    }

    private static func path(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    /// The folder it is in, by its name: where it is, in a word.
    private static func holder(of url: URL) -> String {
        let holder = url.standardizedFileURL.deletingLastPathComponent().path
        return holder == NSHomeDirectory() ? "Home" : FileManager.default.displayName(atPath: holder)
    }
}
