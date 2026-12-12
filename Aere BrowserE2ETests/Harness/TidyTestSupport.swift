@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

extension AereE2ETestCase {
    /// The persistent workspace (a failure to find it surfaces at the first use).
    var ws: Workspace { AereAppController.shared.workspace! }
}

/// (M16b) Helpers for Tidy Tabs tests: Today tabs with chosen titles and hosts (never loaded, so nothing touches the
/// network), the Today outline, and a run that waits for the result.
extension AereE2ETestCase {
    /// The tab specs most tests use: three topics of two tabs each and one stray tab.
    static let sampleTabs: [(title: String, url: String)] = [
        ("Flights to Rome", "https://www.airline.example/rome"),
        ("Kyoto hotel booking", "https://stays.example/kyoto"),
        ("Noodle recipe", "https://food.example/noodles"),
        ("Weeknight dinner ideas", "https://kitchen.example/dinner"),
        ("Swift docs: Observation", "https://developer.example/swift/observation"),
        ("Xcode release notes", "https://developer.example/xcode"),
        ("Cat pictures", "https://pets.example/cats"),
    ]

    /// Adds Today tabs (in order, the first at the top) that are never loaded.
    @discardableResult
    func addTodayTabs(_ specs: [(title: String, url: String)] = AereE2ETestCase.sampleTabs) throws -> [SidebarItem] {
        let space = try browser.currentSpace
        var added: [SidebarItem] = []
        for spec in specs.reversed() {
            let item = ws.openTab(url: URL(string: spec.url), in: space, load: false)
            item.title = spec.title
            added.append(item)
        }
        return added.reversed()
    }

    /// "▸ Travel" for a folder, "  Title" for a tab inside one, "Title" at the top level; Today only, tree order.
    func todayOutline() throws -> [String] {
        let space = try browser.currentSpace
        return ws.todayTree(in: space, visibleOnly: false).map { entry in
            switch entry.item.kind {
            case .folder: "▸ \(entry.item.title)"
            default: (entry.depth > 0 ? "  " : "") + entry.item.title
            }
        }
    }

    /// Every Today row's parent and order (exactness checks).
    func todaySnapshot() throws -> [UUID: String] {
        let space = try browser.currentSpace
        var result: [UUID: String] = [:]
        for item in ws.items.values where item.section == .today && item.spaceID == space.id {
            result[item.id] = "\(item.kind)|\(item.parentID?.uuidString ?? "-")|\(item.sortOrder)|\(item.title)"
        }
        return result
    }

    /// Runs Tidy Today Tabs and waits for it to finish.
    @discardableResult
    func runTidy(timeout: TimeInterval = 10) async throws -> TidyTabsWindowState.Result {
        let controller = try browser
        controller.tidyToday()
        if controller.tidy.isRunning {
            let done = await waitUntil(timeout: timeout) { !controller.tidy.isRunning }
            XCTAssertTrue(done, "Group Tabs never finished")
        }
        return controller.tidy.lastResult
    }

    /// Waits until a run has started and a request reached the fake model.
    func waitForTidyRequest(_ count: Int = 1, timeout: TimeInterval = 5) async -> Bool {
        await waitUntil(timeout: timeout) { self.fakeAI.requests.count >= count }
    }
}

extension TidyPlanValidator {
    /// Decodes a complete-partition answer (`{groups: [{name, tab_ids}], ungrouped_tab_ids}`) in the exact shape: no missing
    /// or extra property anywhere, right types. The app asks only for the groups-only shape (`decodeGroupsOnly`); this was
    /// moved here from the app on 2026-12-09 so the validation tests can still feed `validate` every broken partition.
    static func decode(json: String) throws -> TidyPlan {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["groups", "ungrouped_tab_ids"],
              let rawGroups = root["groups"] as? [Any],
              let rawUngrouped = root["ungrouped_tab_ids"] as? [Any] else { throw TidyPlanError.shape }
        var groups: [TidyGroup] = []
        for case let raw in rawGroups {
            guard let object = raw as? [String: Any], Set(object.keys) == ["name", "tab_ids"],
                  let name = object["name"] as? String, let list = object["tab_ids"] as? [Any] else { throw TidyPlanError.shape }
            var ids: [String] = []
            for case let id in list {
                guard let id = id as? String else { throw TidyPlanError.shape }
                ids.append(id)
            }
            groups.append(TidyGroup(name: name, ids: ids))
        }
        var ungrouped: [String] = []
        for case let id in rawUngrouped {
            guard let id = id as? String else { throw TidyPlanError.shape }
            ungrouped.append(id)
        }
        return TidyPlan(groups: groups, ungrouped: ungrouped)
    }
}
