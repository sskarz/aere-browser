@testable import Aere_Browser
import Foundation
import XCTest

/// (Perf, 2026-12-16) The sidebar trees (`todayTree`, `pinnedTree`, `todayItems`) of a workspace with folders: every
/// sidebar rebuild of every window reads them, and every Command Bar keystroke reads them for each Space of the profile
/// (with every pinned folder opened). Checks they list the rows the earlier code listed, then times many calls and prints
/// `PERF-WORKSPACE` lines. Uses only APIs main has too, so the same file times main and a branch (/tmp/n4/perf.md).
final class WorkspaceTreesPerfUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("trees-perf-\(UUID().uuidString)", isDirectory: true)
    private var store: AereStore!
    private var engine: FakeTabEngine!
    private var workspace: Workspace!

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opened = try await AereStore.open(at: folder.appendingPathComponent("aere.sqlite"))
        store = opened.0
        engine = FakeTabEngine()
        workspace = Workspace(store: opened.0, snapshot: opened.1, engine: engine, hibernationThreshold: 1800, archiveThreshold: 43200)
    }

    // Not the async `tearDown` (see `WorkspaceRandomTestCase`).
    override func tearDownWithError() throws {
        workspace?.shutdown()
        store?.close()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// An imported bookmarks bar: 8 folders of 3 folders of 5 links (and 5 links each), 10 loose links.
    private func bookmarks(_ tag: String) -> [ImportedBookmark] {
        func link(_ path: String) -> ImportedBookmark {
            ImportedBookmark(title: path, url: URL(string: "https://\(tag).example/\(path)"))
        }
        var bar: [ImportedBookmark] = []
        for top in 0..<8 {
            var inside: [ImportedBookmark] = []
            for inner in 0..<3 {
                var links: [ImportedBookmark] = []
                for number in 0..<5 { links.append(link("\(top)/\(inner)/\(number)")) }
                inside.append(.folder("Inner \(top).\(inner)", links))
            }
            for number in 0..<5 { inside.append(link("\(top)/\(number)")) }
            bar.append(.folder("Folder \(top)", inside))
        }
        for number in 0..<10 { bar.append(link("loose/\(number)")) }
        return bar
    }

    /// A Space like a heavy user's: 150 Today tabs, 15 Today folders of 4 of them (some closed), the bookmarks above.
    private func fill(_ space: Space, tag: String) {
        workspace.performBatch {
            workspace.importPinned(bookmarks(tag), into: space)
            var tabs: [UUID] = []
            for index in 0..<150 {
                tabs.append(workspace.openTab(url: URL(string: "https://\(tag).example/today/\(index)"), in: space, load: false).id)
            }
            for index in 0..<15 {
                let folder = workspace.newTodayFolder(in: space, name: "Today \(index)")
                for tab in tabs[(index * 4)..<(index * 4 + 4)] {
                    workspace.move(tab, to: .today, parentID: folder.id, index: nil, in: space)
                }
                if index % 3 == 0 { workspace.setFolderExpanded(folder.id, false) }
            }
            // Some pinned folders opened, as a person leaves them.
            for item in workspace.pinnedTree(in: space, visibleOnly: false).map(\.item).filter({ $0.kind == .folder }).prefix(6) {
                workspace.setFolderExpanded(item.id, true)
            }
        }
    }

    // The trees as main wrote them, from `children(...)`, which this change doesn't touch.

    private func referenceTodayTree(_ space: Space, visibleOnly: Bool) -> [(UUID, Int)] {
        var result: [(UUID, Int)] = []
        for item in workspace.children(section: .today, parentID: nil, spaceID: space.id, profileID: space.profileID) {
            result.append((item.id, 0))
            if item.kind == .folder, item.isExpanded || !visibleOnly {
                for child in workspace.children(section: .today, parentID: item.id, spaceID: space.id, profileID: space.profileID) {
                    result.append((child.id, 1))
                }
            }
        }
        return result
    }

    private func referencePinnedTree(_ space: Space, visibleOnly: Bool) -> [(UUID, Int)] {
        var result: [(UUID, Int)] = []
        func walk(_ parent: UUID?, _ depth: Int) {
            for item in workspace.children(section: .pinned, parentID: parent, spaceID: space.id, profileID: space.profileID) {
                result.append((item.id, depth))
                if item.kind == .folder, item.isExpanded || !visibleOnly { walk(item.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return result
    }

    private func same(_ lhs: [(item: SidebarItem, depth: Int)], _ rhs: [(UUID, Int)]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.item.id == $1.0 && $0.depth == $1.1 }
    }

    func testPerfSidebarTreesWithFolders() throws {
        let home = workspace.defaultSpace
        let second = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[1], profileID: home.profileID)
        let third = try workspace.createSpace(name: "Third", theme: SpaceTheme.allCases[2], profileID: home.profileID)
        let spaces = [home, second, third]
        for (index, space) in spaces.enumerated() { fill(space, tag: "s\(index)") }
        XCTAssertGreaterThan(workspace.items.count, 1_000)

        // The same rows, in the same order, at the same depth as before.
        for space in spaces {
            for visibleOnly in [true, false] {
                XCTAssertTrue(same(workspace.todayTree(in: space, visibleOnly: visibleOnly), referenceTodayTree(space, visibleOnly: visibleOnly)),
                              "todayTree of \(space.name), visibleOnly \(visibleOnly)")
                XCTAssertTrue(same(workspace.pinnedTree(in: space, visibleOnly: visibleOnly), referencePinnedTree(space, visibleOnly: visibleOnly)),
                              "pinnedTree of \(space.name), visibleOnly \(visibleOnly)")
            }
            XCTAssertEqual(workspace.todayItems(in: space).map(\.id),
                           referenceTodayTree(space, visibleOnly: false).map { $0.0 }.filter { workspace.items[$0]?.kind != .folder })
        }
        XCTAssertEqual(workspace.todayTree(in: home, visibleOnly: false).count, 150 + 15)
        XCTAssertEqual(workspace.pinnedTree(in: home, visibleOnly: false).count, 8 + 24 + 8 * 20 + 10)

        // What one sidebar rebuild reads: favorites, the visible pinned tree, the visible Today tree.
        var sidebarMs: [Double] = []
        for _ in 0..<15 {
            sidebarMs.append(perfMs {
                for _ in 0..<20 {
                    _ = workspace.favorites(for: home.profileID)
                    _ = workspace.pinnedTree(in: home)
                    _ = workspace.todayTree(in: home)
                }
            })
        }
        // What one Command Bar keystroke reads (`commandBarEntries`): every Space's Today items and whole pinned tree.
        var keystrokeMs: [Double] = []
        for _ in 0..<15 {
            keystrokeMs.append(perfMs {
                for _ in 0..<5 {
                    _ = workspace.favorites(for: home.profileID)
                    for space in spaces {
                        _ = workspace.todayItems(in: space)
                        _ = workspace.pinnedTree(in: space, visibleOnly: false)
                    }
                }
            })
        }
        // What closing a selected tab reads for its neighbour (`WindowTabs.fallbackSelection`).
        var todayItemsMs: [Double] = []
        for _ in 0..<15 {
            todayItemsMs.append(perfMs { for _ in 0..<20 { _ = workspace.todayItems(in: home) } })
        }
        let items = workspace.items.count
        print("PERF-WORKSPACE trees sidebar rebuild x20 (\(items) items): median \(String(format: "%.3f", perfMedian(sidebarMs))) ms")
        print("PERF-WORKSPACE trees command bar keystroke x5 (3 Spaces): median \(String(format: "%.3f", perfMedian(keystrokeMs))) ms")
        print("PERF-WORKSPACE trees todayItems x20: median \(String(format: "%.3f", perfMedian(todayItemsMs))) ms")
    }

    /// Without folders the trees cost what they did: one pass and one sort (the change must not slow the common case).
    func testPerfSidebarTreesWithoutFolders() {
        let home = workspace.defaultSpace
        workspace.performBatch {
            for index in 0..<300 {
                _ = workspace.openTab(url: URL(string: "https://plain.example/\(index)"), in: home, load: false)
            }
        }
        XCTAssertTrue(same(workspace.todayTree(in: home), referenceTodayTree(home, visibleOnly: true)))
        XCTAssertTrue(same(workspace.pinnedTree(in: home), referencePinnedTree(home, visibleOnly: true)))
        var times: [Double] = []
        for _ in 0..<15 {
            times.append(perfMs {
                for _ in 0..<20 {
                    _ = workspace.pinnedTree(in: home)
                    _ = workspace.todayTree(in: home)
                }
            })
        }
        print("PERF-WORKSPACE trees no folders x20 (300 tabs): median \(String(format: "%.3f", perfMedian(times))) ms")
    }
}
