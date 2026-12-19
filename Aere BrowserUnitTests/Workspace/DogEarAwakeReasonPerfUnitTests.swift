@testable import Aere_Browser
import Foundation
import XCTest

/// (Perf, n8) The dog-ear idle rules ask `awakeReason` about every loaded background tab, and the tab budget asks it
/// for each of them on every check; its last test parsed the tab's origin for the notifications answer every time.
/// Checks the answers are what today's code gives (a tab of a site allowed to notify stays awake, any other idle tab may
/// sleep, an answer given or taken back counts at once), then times 50 passes over 300 tabs and prints `PERF-DOGEAR`
/// lines. Uses only APIs main has too, so the same file times main and a branch.
final class DogEarAwakeReasonPerfUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dogear-perf-\(UUID().uuidString)", isDirectory: true)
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

    /// Today's answer for an idle tab (no prompt, banner, agent, picture in picture, sound or young load): the
    /// notifications check, worked out afresh.
    private func reference(_ tab: BrowserTabHandle) -> TabSleepLog.Reason? {
        guard let origin = PasswordPolicy.origin(of: tab.state.url), !tab.profile.isIncognito,
              workspace.permissionDecision(.notifications, origin: origin, profileID: tab.profile.id) == true else { return nil }
        return .notifications
    }

    private func check(_ tabs: [(SidebarItem, BrowserTabHandle)], now: Date, _ note: String) {
        for (item, tab) in tabs {
            XCTAssertEqual(workspace.awakeReason(item, tab, now: now), reference(tab), "\(note) \(tab.state.url?.absoluteString ?? "")")
        }
    }

    func testAwakeReasonIsTodaysAnswerAndQuick() throws {
        let space = workspace.defaultSpace
        var tabs: [(SidebarItem, BrowserTabHandle)] = []
        workspace.performBatch {
            for index in 0..<300 {
                let item = workspace.openTab(url: URL(string: "https://site\(index % 30).example/page/\(index)"), in: space, load: false)
                if let tab = item.tab { tabs.append((item, tab)) }
            }
        }
        XCTAssertEqual(tabs.count, 300)
        let now = Date().addingTimeInterval(3600)
        let mailURL = try XCTUnwrap(URL(string: "https://site7.example/inbox"))
        let mail = try XCTUnwrap(PasswordPolicy.origin(of: mailURL))
        let otherURL = try XCTUnwrap(URL(string: "https://site8.example/"))
        let other = try XCTUnwrap(PasswordPolicy.origin(of: otherURL))

        // No site allowed: every idle tab may sleep.
        check(tabs, now: now, "none allowed")
        XCTAssertTrue(tabs.allSatisfy { workspace.awakeReason($0.0, $0.1, now: now) == nil })
        let passes = 50
        var noneMs: [Double] = []
        var sink = 0
        for _ in 0..<7 {
            noneMs.append(perfMs {
                for _ in 0..<passes {
                    for (item, tab) in tabs where workspace.awakeReason(item, tab, now: now) != nil { sink += 1 }
                }
            })
        }
        XCTAssertEqual(sink, 0)

        // A refused answer keeps nothing awake; an allowed one keeps that site's tabs awake at once.
        workspace.setPermissionDecision(false, for: .notifications, origin: other, profileID: space.profileID)
        check(tabs, now: now, "one refused")
        workspace.setPermissionDecision(true, for: .notifications, origin: mail, profileID: space.profileID)
        check(tabs, now: now, "one allowed")
        let mailTabs = tabs.filter { PasswordPolicy.origin(of: $0.1.state.url) == mail }
        XCTAssertEqual(mailTabs.count, 10)
        XCTAssertTrue(mailTabs.allSatisfy { workspace.awakeReason($0.0, $0.1, now: now) == .notifications })

        var oneMs: [Double] = []
        sink = 0
        for _ in 0..<7 {
            oneMs.append(perfMs {
                for _ in 0..<passes {
                    for (item, tab) in tabs where workspace.awakeReason(item, tab, now: now) == .notifications { sink += 1 }
                }
            })
        }
        XCTAssertEqual(sink, 7 * passes * 10)

        // Taking the answer back lets the tabs sleep again at once.
        workspace.setPermissionDecision(nil, for: .notifications, origin: mail, profileID: space.profileID)
        check(tabs, now: now, "taken back")
        XCTAssertTrue(mailTabs.allSatisfy { workspace.awakeReason($0.0, $0.1, now: now) == nil })

        print("PERF-DOGEAR awakeReason 50 passes x 300 tabs, no site allowed: median \(String(format: "%.3f", perfMedian(noneMs))) ms")
        print("PERF-DOGEAR awakeReason 50 passes x 300 tabs, one site allowed: median \(String(format: "%.3f", perfMedian(oneMs))) ms")
    }
}
