//
//  StateDump.swift
//  Aere Browser
//
//  (Test plan step 6) What Aere believes is open, as JSON: windows, Spaces, sidebar items and Split Views. An agent that
//  play-tests compares it with what is on screen (`tools/playtest/pt state`), and a failed E2E test attaches it.
//  Compiled only into Dev builds (AERE_DEV, from AERE_FLAVOR); tools/make-aere-browser-dmg.sh refuses a Release that has it.
//  It leaves out private windows (only their number), notes' text and titles (a title is the first line), page text, and the
//  parts of an address that can hold a secret: user name, password, query values and fragment.
//

#if AERE_DEV
import AppKit

@MainActor
enum StateDump {
    /// In every Dev binary and no Release one (tools/make-aere-browser-dmg.sh looks for it).
    static let marker = "aere.state-dump.v1"

    struct Report: Codable, Equatable {
        struct Window: Codable, Equatable {
            var space: UUID
            var selected: UUID?
            /// Every pane on screen: the selected item, or all of its Split View.
            var shown: [UUID]
            /// What ⇧⌘T can bring back, oldest first (the kind only).
            var closed: [String]
            var isSidebarCollapsed: Bool
        }
        struct Profile: Codable, Equatable {
            var id: UUID
            var name: String
        }
        struct Space: Codable, Equatable {
            var id: UUID
            var name: String
            var profile: UUID
            var selected: UUID?
        }
        struct Item: Codable, Equatable {
            var id: UUID
            var kind: String
            var section: String
            var profile: UUID
            var space: UUID?
            var folder: UUID?
            var title: String
            /// Pinned and favorite tabs: where they are pinned. Today tabs: the last address.
            var url: String?
            /// What the loaded page shows now; nil while the tab sleeps.
            var page: String?
            var isLoaded: Bool
            var isLoading: Bool
            var isExpanded: Bool?
        }
        struct Split: Codable, Equatable {
            var space: UUID
            var panes: [UUID]
            var layout: String
        }
        var format: String
        /// Front to back, private windows left out.
        var windows: [Window]
        var privateWindows: Int
        var profiles: [Profile]
        var spaces: [Space]
        /// In the order of the sidebar, section by section.
        var items: [Item]
        var splits: [Split]
    }

    /// `windows` front to back.
    static func report(windows: [BrowserWindowController], workspace: Workspace?) -> Report {
        let open = windows.filter { !$0.isIncognito }
        // A window that isn't private always has a Workspace of its own kind; a private one is never asked for.
        let workspace = (workspace ?? open.first?.workspace).flatMap { $0.isIncognito ? nil : $0 }
        let items = (workspace.map { Array($0.items.values) } ?? []).sorted {
            ($0.section.rawValue, $0.spaceID?.uuidString ?? "", $0.sortOrder, $0.createdAt)
                < ($1.section.rawValue, $1.spaceID?.uuidString ?? "", $1.sortOrder, $1.createdAt)
        }
        return Report(
            format: marker,
            windows: open.map {
                Report.Window(space: $0.currentSpaceID, selected: $0.selectedItemID, shown: $0.displayedItemIDs,
                              closed: $0.closedItems.items.map(kind), isSidebarCollapsed: $0.windowRecord()?.isSidebarCollapsed ?? false)
            },
            privateWindows: windows.count - open.count,
            profiles: (workspace?.profiles ?? []).map { .init(id: $0.id, name: $0.name) },
            spaces: (workspace?.spaces ?? []).map { .init(id: $0.id, name: $0.name, profile: $0.profileID, selected: $0.selectedItemID) },
            items: items.map { item in
                Report.Item(id: item.id, kind: item.kind.rawValue, section: item.section.rawValue, profile: item.profileID, space: item.spaceID,
                            folder: item.parentID, title: item.kind == .note ? "" : item.title, url: address(item.url),
                            page: item.tab?.isLoaded == true ? address(item.tab?.state.url) : nil,
                            isLoaded: item.tab?.isLoaded ?? false, isLoading: item.tab?.state.isLoading ?? false,
                            isExpanded: item.kind == .folder ? item.isExpanded : nil)
            },
            splits: (workspace?.splitGroups ?? []).map { .init(space: $0.spaceID, panes: $0.itemIDs, layout: $0.layout.rawValue) }
        )
    }

    static func json(windows: [BrowserWindowController], workspace: Workspace? = nil) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(report(windows: windows, workspace: workspace))) ?? Data()
    }

    /// An address without its user name, password, query values and fragment (sign-in links carry tokens there). The path stays, so
    /// this is for test data, not for sharing. The whole of
    /// a `data:` page would be its text.
    static func address(_ url: URL?) -> String? {
        guard let url else { return nil }
        if url.scheme?.lowercased() == "data" { return "data:" }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "\(url.scheme ?? ""):" }
        (parts.user, parts.password, parts.fragment) = (nil, nil, nil)
        parts.queryItems = parts.queryItems?.map { URLQueryItem(name: $0.value == nil ? "…" : $0.name, value: "…") }
        return parts.string?.replacingOccurrences(of: "%E2%80%A6", with: "…")
    }

    private static func kind(_ item: ClosedItem) -> String {
        switch item {
        case .tab, .archivedTab: "tab"
        case .archivedEasel, .pinnedEasel: "easel"
        case .archivedNote, .pinnedNote: "note"
        case .deleted(let deleted): deleted.kind.rawValue
        }
    }

    // MARK: On request

    static let argument = "--state-dump="
    private static var request: DispatchSourceSignal?

    /// Started with `--state-dump=<file>`, Aere writes the file, readable only by this account, each time it gets SIGUSR1
    /// (`pt state`). Without the argument nothing listens.
    static func listen(arguments: [String] = ProcessInfo.processInfo.arguments, dump: @escaping @MainActor () -> Data) {
        guard let path = arguments.last(where: { $0.hasPrefix(argument) })?.dropFirst(argument.count), path.hasPrefix("/") else { return }
        let file = URL(fileURLWithPath: String(path))
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { write(dump(), to: file) } }
        source.resume()
        request = source
    }

    /// Whole or not at all: whoever waits for the file never reads half of one.
    static func write(_ data: Data, to file: URL) {
        let part = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: part.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(part.path, file.path) != 0 { try? FileManager.default.removeItem(at: part) }
    }
}
#endif
