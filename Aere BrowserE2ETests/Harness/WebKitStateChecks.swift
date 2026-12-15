@testable import Aere_Browser
import AppKit
import WebKit
import XCTest

/// Two checks for the end of any test that drives real pages.
extension AereE2ETestCase {
    private var openWebKitTabs: [WebKitTab] {
        var workspaces: [Workspace] = []
        for controller in app.browserControllers where !workspaces.contains(where: { $0 === controller.workspace }) {
            workspaces.append(controller.workspace)
        }
        return workspaces.flatMap { $0.items.values.compactMap { $0.tab as? WebKitTab } }
    }

    /// What the sidebar and address field show of each loaded tab against its web view; empty when they agree.
    private func differencesFromWebKit() -> [String] {
        openWebKitTabs.flatMap { tab -> [String] in
            guard let webView = tab.webView else { return [] }
            let state = tab.state
            var found: [String] = []
            func compare<Value: Equatable>(_ name: String, _ shown: Value, _ real: Value) {
                if shown != real { found.append("\(name) is \(shown), WebKit says \(real)") }
            }
            compare("loading", state.isLoading, webView.isLoading)
            if let url = webView.url { compare("address", state.url?.absoluteString, url.absoluteString) }
            if let title = webView.title.map({ PageText.singleLine($0) }), !title.isEmpty { compare("title", state.title, title) }
            compare("can go back", state.canGoBack, webView.canGoBack)
            compare("can go forward", state.canGoForward, webView.canGoForward)
            return found.map { "\(state.url?.absoluteString ?? "no address"): \($0)" }
        }
    }

    /// Bug class: the app's idea of a tab drifts from the page (a missed or late WebKit callback), so the sidebar, the
    /// Back button or the saved session is wrong.
    func assertTabsMatchWebKit(file: StaticString = #filePath, line: UInt = #line) async {
        XCTAssertTrue(openWebKitTabs.contains { $0.webView != nil }, "No page was open", file: file, line: line)
        let agree = await waitUntil(timeout: 5) { self.differencesFromWebKit().isEmpty }
        XCTAssertTrue(agree, "The tabs differ from their pages: \(differencesFromWebKit().joined(separator: "; "))", file: file, line: line)
    }

    /// Closes every tab as the sidebar's × does and waits for its web view to go away. The test must not hold a web view
    /// itself. Only the web view is checked, not `WebKitTab`: most tests still hold the tab they opened.
    ///
    /// Bug class: a closed tab kept alive by a forgotten reference, which goes on using memory, the network or sound.
    func assertClosedTabsAreFreed(file: StaticString = #filePath, line: UInt = #line) async {
        final class Weak { weak var webView: WKWebView?; let address: String
            init(_ webView: WKWebView, _ address: String) { self.webView = webView; self.address = address } }
        var views: [Weak] = []
        autoreleasepool {
            views = openWebKitTabs.compactMap { tab in tab.webView.map { Weak($0, tab.state.url?.path ?? "?") } }
            for controller in app.browserControllers {
                for id in controller.workspace.items.values.filter({ $0.kind == .tab }).map(\.id) { 
                    controller.closeTab(id: id)
                    if controller.workspace.items[id] != nil { controller.workspace.closeItem(id) }  // pinned: × only puts it to sleep
                }
            }
        }
        XCTAssertFalse(views.isEmpty, "No page was open", file: file, line: line)
        _ = await waitUntil(timeout: 8) { views.allSatisfy { $0.webView == nil } }
        let left = views.filter { $0.webView != nil }.map(\.address)
        XCTAssertEqual(left, [], "Closed pages still in memory", file: file, line: line)
    }
}
