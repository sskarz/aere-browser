@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Test speed, step D 2026-12-14) Waits on signals instead of fixed sleeps. For generic conditions use `waitUntil
/// { … }` (TestDriver.waitForCondition); these cover the events a condition can't see on its own. An event wait is
/// started BEFORE the action that causes the event (`expectNavigation`, `cookieScheduleMark`), so an event that
/// already happened, or a state that already held before the action, can't satisfy it. See
/// docs/features/test-sleeps.md and tools/check-test-sleeps.sh.
extension AereE2ETestCase {
    // MARK: Navigation

    /// Starts watching `tab`'s web view for a main-frame load: call it before the action, then `await
    /// finished()`. A same-document navigation (fragment, pushState) never starts a load and doesn't count.
    func expectNavigation(in tab: BrowserTabHandle) throws -> NavigationAwaiter {
        NavigationAwaiter(tab: tab, webView: try webView(of: tab), driver: driver)
    }

    // MARK: Rendering

    /// Resolves after the page drew its next frame (two requestAnimationFrame callbacks: the first runs before the
    /// next paint, the second after it). False when no frame came within `timeout` (an occluded or hidden page
    /// gets no animation frames).
    @discardableResult
    func nextFrame(in web: WKWebView, timeout: TimeInterval = 1) async -> Bool {
        let script = """
            return await new Promise((resolve) => {
              const timer = setTimeout(() => resolve(false), ms);
              requestAnimationFrame(() => requestAnimationFrame(() => { clearTimeout(timer); resolve(true); }));
            });
            """
        let value = try? await web.callAsyncJavaScript(script, arguments: ["ms": Int(timeout * 1000)], in: nil,
                                                       contentWorld: .defaultClient)
        return (value as? Bool) ?? false
    }

    // MARK: Scrolling

    /// The page's (or the element's) scroll position, to pass to `scrollEnded(in:from:)` before the action.
    func scrollPosition(in web: WKWebView, selector: String? = nil) async -> CGPoint? {
        let script = """
            const el = sel ? document.querySelector(sel) : null;
            return el ? [el.scrollLeft, el.scrollTop] : [window.scrollX, window.scrollY];
            """
        let value = try? await web.callAsyncJavaScript(script, arguments: ["sel": selector ?? ""], in: nil,
                                                       contentWorld: .defaultClient)
        guard let pair = value as? [NSNumber], pair.count == 2 else { return nil }
        return CGPoint(x: pair[0].doubleValue, y: pair[1].doubleValue)
    }

    /// Waits until a scroll ended: the position moved away from `start` (when given; pass the position taken before
    /// the action) and then held still for 150 ms. False on timeout.
    @discardableResult
    func scrollEnded(in web: WKWebView, selector: String? = nil, from start: CGPoint? = nil,
                     timeout: TimeInterval = 3) async -> Bool {
        let script = """
            const el = sel ? document.querySelector(sel) : null;
            const pos = () => el ? [el.scrollLeft, el.scrollTop] : [window.scrollX, window.scrollY];
            const deadline = performance.now() + ms;
            let last = pos(), still = 0;
            let moved = !hasStart || last[0] !== sx || last[1] !== sy;
            while (performance.now() < deadline) {
              await new Promise((r) => setTimeout(r, 50));
              const now = pos();
              if (now[0] !== sx || now[1] !== sy) { moved = true; }
              if (now[0] === last[0] && now[1] === last[1]) {
                if (moved && ++still >= 3) { return true; }
              } else { still = 0; last = now; }
            }
            return false;
            """
        let arguments: [String: Any] = ["sel": selector ?? "", "ms": Int(timeout * 1000), "hasStart": start != nil,
                                        "sx": Double(start?.x ?? 0), "sy": Double(start?.y ?? 0)]
        let value = try? await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
        return (value as? Bool) ?? false
    }

    // MARK: Cookie-banner schedule (CookieBannerManager.setTestTimeScale)

    var cookieBannerManager: CookieBannerManager {
        get throws { try XCTUnwrap(AereAppController.shared.contentServices).cookieBanners }
    }

    /// How long the cookie-banner script's main-frame schedule runs at `scale` (its last slot), in seconds.
    static func cookieScheduleSeconds(scale: Double = 1) -> TimeInterval {
        Double(CookieBannerScript.topLimit) * scale / 1000
    }

    /// A mark to pass to `waitForCookieSchedule(of:since:)`: take it before the action (a navigation in a tab that
    /// already ran the script). A new tab needs none.
    func cookieScheduleMark() throws -> Int { try cookieBannerManager.testScheduleEvents.count }

    /// Waits until, since `mark`, `tab`'s main frame ended its cookie-banner run loop (handled a banner, or its
    /// schedule ran out) and every frame of the tab that started one ended it too. After that the script does
    /// nothing more on the page, so a "nothing happened" check is final. Needs `setTestTimeScale` (the messages
    /// exist only then); the default timeout outlasts even the unscaled schedule.
    @discardableResult
    func waitForCookieSchedule(of tab: BrowserTabHandle, since mark: Int = 0, timeout: TimeInterval = 15,
                               file: StaticString = #filePath, line: UInt = #line) async throws -> Bool {
        let manager = try cookieBannerManager
        XCTAssertNotNil(CookieBannerManager.testTimeScale, "Set CookieBannerManager.setTestTimeScale first",
                        file: file, line: line)
        let id = tab.id
        let ended = await waitUntil(timeout: timeout) { Self.cookieScheduleEnded(manager, tabID: id, since: mark) }
        XCTAssertTrue(ended, "The cookie-banner script's run loop never ended on \(tab.state.url?.absoluteString ?? "?")",
                      file: file, line: line)
        return ended
    }
}

extension AereE2ETestCase {
    /// The check behind `waitForCookieSchedule` (no waiting): the main frame's run loop ended since `mark` and
    /// every frame that started one since then ended it too.
    static func cookieScheduleEnded(_ manager: CookieBannerManager, tabID: UUID, since mark: Int) -> Bool {
        let events = manager.testScheduleEvents.dropFirst(mark).filter { $0.tabID == tabID }
        let started = Set(events.filter { !$0.ended }.map(\.frame))
        let stopped = Set(events.filter(\.ended).map(\.frame))
        return events.contains { $0.isTop && $0.ended } && started.isSubset(of: stopped)
    }
}

/// Watches one web view for a main-frame load that starts and finishes after it was created (`expectNavigation`).
@MainActor
final class NavigationAwaiter {
    private let tab: BrowserTabHandle
    private let driver: TestDriver
    private var observation: NSKeyValueObservation?
    private(set) var didStart = false
    private(set) var didFinish = false

    init(tab: BrowserTabHandle, webView: WKWebView, driver: TestDriver) {
        self.tab = tab
        self.driver = driver
        observation = webView.observe(\.isLoading, options: [.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.note(loading: web.isLoading) }
        }
    }

    private func note(loading: Bool) {
        if loading {
            didStart = true
        } else if didStart {
            didFinish = true
        }
    }

    /// True once the load finished and the tab's own state caught up (not loading, at a URL).
    func finished(timeout: TimeInterval = 10) async -> Bool {
        let tab = tab
        return await driver.waitForCondition(timeout: timeout, description: "navigation finished") {
            self.didFinish && !tab.state.isLoading && tab.state.url != nil
        }
    }
}
