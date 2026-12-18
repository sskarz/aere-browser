@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n7) The "/" menu while the person types a command: every keystroke gave the menu new rows
/// (`AgentPaneMenuView.setItems` made every row again when the list changed) and measured every row's words again for
/// its width. Types "/review" and back again over an agent with 300 commands, checks that every step's menu is the one a
/// menu made fresh with those rows shows (widths, frames, tooltips, labels), and prints `PERF-CMDMENU` lines. Uses only
/// APIs main has too, so the same file times main and a branch.
@MainActor
final class AgentPaneCommandMenuPerfUnitTests: AereUnitTestCase {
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

    /// 300 command names, many starting with r, re, rev… as a big agent's list does.
    private static let names: [String] = {
        let stems = ["review", "revert", "rename", "release", "resume", "run", "refactor", "reset", "model", "memory",
                     "status", "skill", "test", "explain", "init", "compact", "context", "deploy", "lint", "format"]
        return (0..<300).map { n in n < 20 ? stems[n] : "\(stems[n % stems.count])-\(n / stems.count)-\(n)" }
    }()

    /// The menu's rows for what's typed after "/", as `AgentPaneController.commandMenuItems` makes them.
    private static func items(for query: String) -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = [.heading("Claude Code commands")]
        for name in names where query.isEmpty || name.lowercased().hasPrefix(query) {
            let detail = String("Runs the \(name) command of the agent, as its own terminal does it ......".prefix(60))
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.command.\(name)", title: "/" + name, detail: detail))
        }
        return items
    }

    /// What is typed after "/" at each step: "/" (the menu opens), then "review" a letter at a time and back again.
    private static let queries = ["", "r", "re", "rev", "revi", "revie", "review", "revie", "revi", "rev", "re", "r", ""]

    /// One step as the pane does it: new rows, the menu sized and placed for them, laid out, nothing keyed.
    private func step(_ menu: AgentPaneMenuView, _ items: [AgentPaneMenuItem]) {
        menu.setItems(items)
        let width = min(menu.preferredWidth, 420)
        menu.frame = NSRect(x: 10, y: 10, width: width, height: min(menu.height(forWidth: width), 360))
        menu.layoutSubtreeIfNeeded()
        menu.setKeyed(nil)
    }

    private func open(_ items: [AgentPaneMenuItem]) -> AgentPaneMenuView {
        let menu = AgentPaneMenuView(name: "commands", items: items)
        let width = min(menu.preferredWidth, 420)
        menu.frame = NSRect(x: 10, y: 10, width: width, height: min(menu.height(forWidth: width), 360))
        menu.layoutSubtreeIfNeeded()
        menu.setKeyed(nil)
        return menu
    }

    private struct Shown: Equatable {
        var id: String?
        var label: String?
        var toolTip: String?
        var frame: NSRect
        var isEnabled: Bool
        var isKeyed: Bool
        var value: String?
        var target: Bool
    }

    private func shown(_ menu: AgentPaneMenuView) -> [Shown] {
        menu.rows.map { row in
            Shown(id: row.accessibilityIdentifier(), label: row.accessibilityLabel(), toolTip: row.toolTip, frame: row.frame,
                  isEnabled: row.isEnabled, isKeyed: row.isKeyed, value: row.accessibilityValue() as? String, target: row.target === menu)
        }
    }

    private func checkSame(_ menu: AgentPaneMenuView, _ items: [AgentPaneMenuItem], _ what: String) {
        let fresh = open(items)
        XCTAssertEqual(menu.preferredWidth, fresh.preferredWidth, what)
        XCTAssertEqual(menu.preferredWidth, ReferenceCommandMenu.preferredWidth(name: "commands", items: items), what)
        XCTAssertEqual(menu.frame, fresh.frame, what)
        XCTAssertEqual(shown(menu), shown(fresh), what)
        XCTAssertEqual(menu.rows.map(\.item.id), items.map(\.id), what)
        // The rows are the list's rows, in order.
        let listed = menu.rows.compactMap(\.superview).count
        XCTAssertEqual(listed, items.count, what)
        if let list = menu.rows.first?.superview {
            XCTAssertEqual(list.subviews.compactMap { $0 as? AgentPaneMenuRow }.map { ObjectIdentifier($0) },
                           menu.rows.map { ObjectIdentifier($0) }, what)
        }
    }

    func testPerfTypingACommand() {
        let all = Self.queries.map(Self.items(for:))
        XCTAssertEqual(all[0].count, 301)
        XCTAssertGreaterThan(all[6].count, 10)

        // Every step shows what a menu made fresh with its rows shows.
        let menu = open(all[0])
        checkSame(menu, all[0], "opened")
        for (query, items) in zip(Self.queries, all).dropFirst() {
            step(menu, items)
            checkSame(menu, items, "/" + query)
        }
        // A row keyed (the arrow keys) that stays in the new list isn't keyed any more, as a new row wouldn't be.
        menu.setKeyed("aere.agentPane.command.review")
        XCTAssertEqual(menu.row("aere.agentPane.command.review")?.isKeyed, true)
        menu.setItems(Self.items(for: "rev"))
        XCTAssertEqual(menu.row("aere.agentPane.command.review")?.isKeyed, false)
        XCTAssertEqual(menu.row("aere.agentPane.command.review")?.isAccessibilitySelected(), false)
        step(menu, Self.items(for: "rev"))
        checkSame(menu, Self.items(for: "rev"), "after a keyed row")
        // Rows whose words or kind changed are rows of their own; the same rows with another detail too.
        var changed = Self.items(for: "re")
        changed[1].title += " (changed)"
        changed[2].detail = nil
        changed[3].kind = .choice
        changed[4].isEnabled = false
        step(menu, changed)
        checkSame(menu, changed, "changed rows")
        step(menu, Self.items(for: "re") + [.heading("In Aere"), .note("A note"), .meter("aere.m", "Meter", value: "31% used", fraction: 0.3, tone: .accent)])
        checkSame(menu, Self.items(for: "re") + [.heading("In Aere"), .note("A note"), .meter("aere.m", "Meter", value: "31% used", fraction: 0.3, tone: .accent)],
                  "other kinds")

        var typingMs: [Double] = []
        for _ in 0..<7 {
            typingMs.append(perfMs {
                let menu = open(all[0])
                for items in all.dropFirst() { step(menu, items) }
            })
        }
        var widthMs: [Double] = []
        let opened = open(all[0])
        for _ in 0..<7 {
            widthMs.append(perfMs { for _ in 0..<14 { _ = opened.preferredWidth } })
        }
        print("PERF-CMDMENU typing /review and back (\(Self.names.count) commands, 14 steps): median \(String(format: "%.3f", perfMedian(typingMs))) ms")
        print("PERF-CMDMENU preferredWidth x14 (\(Self.names.count) rows): median \(String(format: "%.3f", perfMedian(widthMs))) ms")
    }
}

// MARK: - Reference

/// `AgentPaneMenuView.preferredWidth` as main (b8da52b) has it: every row measured.
private enum ReferenceCommandMenu {
    static func preferredWidth(name: String, items: [AgentPaneMenuItem]) -> CGFloat {
        let tiles = CGFloat(items.filter { $0.kind == .tile }.count)
        let widest = items.filter { $0.kind != .tile }.map { item -> CGFloat in
            if item.kind == .meter {
                let value = ((item.value ?? "") as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 11.5)]).width
                return (item.title as NSString).size(withAttributes: [.font: AgentPaneMenuRow.titleFont]).width + value + 40
            }
            let title = (item.title as NSString).size(withAttributes: [.font: AgentPaneMenuRow.titleFont]).width
            let detail = item.kind == .toggle ? 0
                : item.detail.map { ($0 as NSString).size(withAttributes: [.font: AgentPaneMenuRow.detailFont]).width } ?? 0
            let shortcut: CGFloat = item.shortcut == nil ? 0 : 44
            return max(title + shortcut, detail) + 44 + (item.logo == nil ? 0 : 26)
        }.max() ?? 160
        return min(name == "usage" ? 340 : 320, max(tiles > 0 ? 70 * tiles + 14 : 0, max(name == "usage" ? 280 : 200, ceil(widest))))
    }
}
