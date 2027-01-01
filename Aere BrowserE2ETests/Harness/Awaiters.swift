@testable import Aere_Browser
import AppKit
import Darwin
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

    // MARK: Cards that ignore early presses

    /// Waits until the card with the button `identifier` (or the card itself) takes presses: a card a page or an extension
    /// can bring up ignores them in its first moment (`answerDelay`).
    func waitUntilTakesAnswers(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async {
        let ready = await waitUntil {
            var view = self.driver.findView(identifier: identifier, in: window)
            while let shown = view {
                if let notice = shown as? TabNoticeView { return notice.takesAnswers }
                if let card = shown as? ExtensionSiteAccessCard { return card.takesAnswers }
                if let card = shown as? ExtensionPermissionCard { return card.acceptsPresses }
                if let card = shown as? AgentAskingCardView { return card.isGuardOver }
                view = shown.superview
            }
            return false
        }
        XCTAssertTrue(ready, "The card with \(identifier) takes answers", file: file, line: line)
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

    /// Sets `CookieBannerManager.setTestTimeScale` and fails the test at once when the scaled test script can't be
    /// built (`testSource`'s exact-text targets no longer match `CookieBannerScript.source`): the pages would get the
    /// production script, with no end messages to wait for. Tests reset it with `setTestTimeScale(nil)` in tearDown.
    func useCookieTestSchedule(_ scale: Double?, file: StaticString = #filePath, line: UInt = #line) {
        CookieBannerManager.setTestTimeScale(scale)
        assertCookieTestSchedule(file: file, line: line)
    }

    /// Fails loudly when a scale is set but the test script can't be built (see `useCookieTestSchedule`).
    func assertCookieTestSchedule(file: StaticString = #filePath, line: UInt = #line) {
        if let message = CookieBannerManager.testScheduleMismatch {
            XCTFail(message, file: file, line: line)
        }
    }

    /// A mark to pass to `waitForCookieSchedule(of:since:)`: take it before the action (a navigation in a tab that
    /// already ran the script). A new tab needs none.
    func cookieScheduleMark(file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        assertCookieTestSchedule(file: file, line: line)
        return try cookieBannerManager.testScheduleEvents.count
    }

    /// Waits until, since `mark`, `tab`'s main frame started and then ended its cookie-banner run loop (handled a
    /// banner, or its schedule ran out), then gives every other frame of the tab that started a run loop since `mark`
    /// up to `frameGrace` more to end it too. After that the script does nothing more on the page, so a "nothing
    /// happened" check is final. A frame that started but never ended within the grace (a frame removed or navigated
    /// away mid-run, or one whose timers never run, like a sandboxed frame without allow-scripts) does not fail the
    /// wait: it is printed, and the test's own assertions decide. Needs `setTestTimeScale` (the messages exist only
    /// then); the default timeout outlasts even the unscaled schedule.
    @discardableResult
    func waitForCookieSchedule(of tab: BrowserTabHandle, since mark: Int = 0, timeout: TimeInterval = 15,
                               file: StaticString = #filePath, line: UInt = #line) async throws -> Bool {
        let manager = try cookieBannerManager
        XCTAssertNotNil(CookieBannerManager.testTimeScale, "Set CookieBannerManager.setTestTimeScale first",
                        file: file, line: line)
        assertCookieTestSchedule(file: file, line: line)
        let id = tab.id
        let topEnded = await waitUntil(timeout: timeout) {
            Self.cookieScheduleProgress(manager, tabID: id, since: mark).topEnded
        }
        let page = tab.state.url?.absoluteString ?? "?"
        guard topEnded else {
            let why: String = CookieBannerManager.testScheduleMismatch.map { " (\($0))" } ?? ""
            XCTFail("The cookie-banner script's main-frame run loop never ended on \(page)\(why)", file: file, line: line)
            return false
        }
        // Other frames: their own schedule (sub-frame limit, scaled) can outlast the main frame's when the main frame
        // stopped early (a banner handled), plus a scan's unscaled waits (waitFor 1.8 s, 2 × 120 ms) and slack.
        let scale = CookieBannerManager.testTimeScale ?? 1
        let frameGrace = Double(CookieBannerScript.frameLimit) * scale / 1000 + 1.8 + 0.24 + 1
        let framesEnded = await waitUntil(timeout: frameGrace) {
            Self.cookieScheduleProgress(manager, tabID: id, since: mark).unendedFrames.isEmpty
        }
        if !framesEnded {
            let left = Self.cookieScheduleProgress(manager, tabID: id, since: mark).unendedFrames.sorted()
            print("waitForCookieSchedule: \(left.count) sub-frame(s) of \(page) started a "
                  + "run loop and never ended it within \(String(format: "%.1f", frameGrace)) s after the main frame "
                  + "(removed, navigated, or no timers): \(left)")
        }
        return true
    }
}

extension AereE2ETestCase {
    /// What `waitForCookieSchedule` reads (no waiting), over the events since `mark` for one tab: `topEnded` when a
    /// main frame that STARTED its run loop since `mark` also ended it (an end from the previous page, recorded after
    /// the mark, doesn't count); `unendedFrames`, the frames that started one since `mark` and haven't ended it.
    static func cookieScheduleProgress(_ manager: CookieBannerManager, tabID: UUID,
                                       since mark: Int) -> (topEnded: Bool, unendedFrames: Set<String>) {
        let events = manager.testScheduleEvents.dropFirst(mark).filter { $0.tabID == tabID }
        let started = Set(events.filter { !$0.ended }.map(\.frame))
        let stopped = Set(events.filter(\.ended).map(\.frame))
        let topEnded = events.contains { $0.isTop && $0.ended && started.contains($0.frame) }
        return (topEnded, started.subtracting(stopped))
    }

    /// The main frame's run loop (started since `mark`) ended and every frame that started one since then ended it
    /// too: the strict form, with no grace for frames that never end.
    static func cookieScheduleEnded(_ manager: CookieBannerManager, tabID: UUID, since mark: Int) -> Bool {
        let progress = cookieScheduleProgress(manager, tabID: tabID, since: mark)
        return progress.topEnded && progress.unendedFrames.isEmpty
    }
}

/// A beat on the main actor every 5 ms: how long it was held up at most, from the start until `stop()`.
/// Wall clock by default, so a main thread blocked on a lock, SQLite, I/O or XPC still counts as held up.
/// `cpuWork: true` opts into the main thread's own CPU time instead, for a budget that flakes only because
/// other programs loading the Mac stretch wall time (a parallel test worker); blocking waits are then not measured.
@MainActor
final class MainActorHeartbeat {
    private let cpuWork: Bool
    private var longest: TimeInterval = 0
    private var last: Double = 0
    private var task: Task<Void, Never>?

    init(cpuWork: Bool = false) {
        self.cpuWork = cpuWork
        last = Self.now(cpuWork: cpuWork)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                guard let self else { return }
                self.beat()
            }
        }
    }

    private static func now(cpuWork: Bool) -> TimeInterval {
        cpuWork ? Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
            : ProcessInfo.processInfo.systemUptime
    }

    private func beat() {
        let now = Self.now(cpuWork: cpuWork)
        longest = max(longest, now - last)
        last = now
    }

    /// Ends it. The longest hold-up between two beats in seconds, since the last beat included.
    func stop() -> TimeInterval {
        if task != nil { beat() }
        task?.cancel()
        task = nil
        return longest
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
