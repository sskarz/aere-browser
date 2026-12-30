@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream monitor-view) Fixture page and helpers for the agent monitor's view tests
/// (`AgentMonitorE2ETests+View*.swift`). Every helper is prefixed `monitorView` so the attention stream's helpers on
/// the same class can't clash.
enum AgentMonitorFixtures {
    /// Left half red, right half blue (fixed, full height), a load token and page-side counters of every press,
    /// scroll and key that reaches the page.
    static let pageHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Monitor Page</title><style>
    html,body{margin:0;height:100%;overflow:hidden}
    #l{position:fixed;left:0;top:0;width:50%;height:100%;background:#E0301E}
    #r{position:fixed;right:0;top:0;width:50%;height:100%;background:#1E60E0}
    #load-token{position:fixed;left:-9999px}
    </style></head><body><div id="l"></div><div id="r"></div><span id="load-token"></span><script>
    document.getElementById('load-token').textContent = String(Math.random()).slice(2);
    window.__fx = {down: 0, up: 0, click: 0, wheel: 0, key: 0};
    addEventListener('mousedown', () => __fx.down++, true);
    addEventListener('mouseup', () => __fx.up++, true);
    addEventListener('click', () => __fx.click++, true);
    addEventListener('wheel', () => __fx.wheel++, {capture: true, passive: true});
    addEventListener('keydown', () => __fx.key++, true);
    </script></body></html>
    """

    static let red = NSColor(srgbRed: 0xE0 / 255, green: 0x30 / 255, blue: 0x1E / 255, alpha: 1)
    static let blue = NSColor(srgbRed: 0x1E / 255, green: 0x60 / 255, blue: 0xE0 / 255, alpha: 1)

    static func isClose(_ color: NSColor?, to target: NSColor, tolerance: CGFloat = 0.12) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB), let target = target.usingColorSpace(.sRGB) else { return false }
        return abs(color.redComponent - target.redComponent) <= tolerance
            && abs(color.greenComponent - target.greenComponent) <= tolerance
            && abs(color.blueComponent - target.blueComponent) <= tolerance
    }
}

extension AgentMonitorE2ETests {
    var monitor: AgentMonitorController { AgentMonitorController.shared }

    /// Registers the page, puts the fake driver / checker in place, switches Agents on and lets the monitor run under
    /// the test host (reset afterwards).
    func monitorViewRig() -> AgentRig {
        fixtureServer.registerRoute("/agent-monitor/page") { _ in .html(AgentMonitorFixtures.pageHTML) }
        AgentSessionManager.resetForTests()
        let rig = AgentRig()
        AgentMonitorController.enabledUnderTests = true
        addTeardownBlock {
            MainActor.assumeIsolated {
                rig.restore()
                AgentMonitorController.enabledUnderTests = false
                AgentMonitorController.pressGuardSeconds = 0.5
                AgentMonitorController.expandHandler = AgentMonitorController.bringAgentTabInFront
                AereSettings.shared.setAgentsShowMonitor(true)
            }
        }
        AereSettings.shared.setAgentsEnabled(true)
        return rig
    }

    /// A real session with one real agent tab on the fixture page (in the background agent window).
    func monitorViewSession(_ name: String = "Test Agent") async throws -> (AgentSession, WebKitTab) {
        let provider = try XCTUnwrap(AgentServices.shared.sessions, "sessions are installed")
        let handle = try await provider.openSession(for: .test(name))
        let session = try XCTUnwrap(handle as? AgentSession)
        // (#1633) Since attention and the monitor met, the session's own `navigate` makes the monitor's entry (and would
        // lend the page at once). These view tests feed the center themselves: the navigation runs with the monitor
        // off, the tab is hosted by the agent window's pane, then attention's entry and timers are dropped.
        let monitorOn = AgentMonitorController.enabledUnderTests
        let delays = (AgentAttentionModel.doneRemovalDelay, AgentAttentionModel.failedRemovalDelay, AgentAttentionModel.idleDoneDelay)
        AgentMonitorController.enabledUnderTests = false
        _ = try await session.navigate(fixtureURL("/agent-monitor/page").absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        let loaded = await waitUntil(timeout: 10) { tab.state.title == "Monitor Page" && tab.state.isLoading == false }
        XCTAssertTrue(loaded, "the agent tab loaded the fixture page")
        _ = await waitUntil(timeout: 3) { tab.webView?.superview is TabPaneView }
        AgentMonitorCenter.shared.remove(session.id)
        AgentAttentionModel.shared.resetForTests()
        (AgentAttentionModel.doneRemovalDelay, AgentAttentionModel.failedRemovalDelay, AgentAttentionModel.idleDoneDelay) = delays
        AgentMonitorController.enabledUnderTests = monitorOn
        return (session, tab)
    }

    /// What attention would write for `session` (the tests feed the center themselves).
    @discardableResult
    func monitorViewFeed(_ session: AgentSession, tab: WebKitTab?, caption: String = "Reading the page",
                         state: AgentAttentionState = .working, paused: Bool = false,
                         startedAt: Date = Date()) -> AgentMonitorEntry {
        let entry = AgentMonitorEntry(sessionID: session.id, agentName: session.agent.displayName,
                                      colorHex: session.colorHex, tabID: tab?.id, caption: caption, state: state,
                                      isPaused: paused, startedAt: startedAt)
        AgentMonitorCenter.shared.upsert(entry)
        return entry
    }

    func monitorViewPanel(timeout: TimeInterval = 5) async throws -> AgentMonitorPanel {
        _ = await waitUntil(timeout: timeout) { self.monitor.panel != nil }
        return try XCTUnwrap(monitor.panel, "the monitor panel exists")
    }

    /// Waits until the panel takes presses (past its 0.5 s guard).
    func monitorViewWaitForPresses(_ panel: AgentMonitorPanel) async {
        _ = await waitUntil(timeout: 3) { panel.acceptsPresses }
    }

    /// A real click (mouse down / up through `window.sendEvent`) at the centre of `view` in the monitor panel.
    func monitorViewClick(_ view: NSView, in panel: AgentMonitorPanel) {
        panel.layoutIfNeeded()
        // The buttons on the page come when the pointer is over it.
        if view.isDescendant(of: panel.card.dock) { panel.card.setPointing(true) }
        driver.clickInWindow(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: panel)
    }

    func monitorViewButton(_ id: String, in panel: AgentMonitorPanel) throws -> NSView {
        try XCTUnwrap(driver.findView(identifier: id, in: panel), "no \(id) in the monitor")
    }

    /// The page-side counters of the fixture page.
    func monitorViewCounters(_ tab: WebKitTab) async throws -> [String: Int] {
        let web = try XCTUnwrap(tab.webView)
        let value = try await evaluateJavaScript("JSON.stringify(window.__fx)", in: web) as? String ?? "{}"
        let object = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Int]
        return object ?? [:]
    }

    /// The monitor as a person sees it: the panel's content with the lens's web view replaced by its own snapshot
    /// (`cacheDisplay` can't capture WebKit's remote layers, #63). Returns the bitmap and the view it was taken of.
    func monitorViewComposedBitmap(_ panel: AgentMonitorPanel) async throws -> (NSBitmapImageRep, NSView) {
        let root = try XCTUnwrap(panel.contentView)
        root.layoutSubtreeIfNeeded()
        var stand: NSImageView?
        if let web = monitor.lentWebView, let lens = web.superview, let image = await snapshotImage(of: web) {
            let imageView = NSImageView(frame: web.frame)
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            lens.addSubview(imageView, positioned: .above, relativeTo: web)
            stand = imageView
        }
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: root))
        // Removing the stand-in must not look like the pane taking the web view back: it isn't the web view.
        stand?.removeFromSuperview()
        return (bitmap, root)
    }

    /// The pixel at `point` (in `view`'s coordinates; `view` is the captured root, flipped).
    func monitorViewPixel(_ bitmap: NSBitmapImageRep, _ root: NSView, at point: NSPoint, from view: NSView) -> NSColor? {
        let inRoot = root.convert(point, from: view)
        let scaleX = CGFloat(bitmap.pixelsWide) / root.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / root.bounds.height
        let y = root.isFlipped ? inRoot.y : root.bounds.height - inRoot.y
        return driver.srgbColor(in: bitmap, x: Int(inRoot.x * scaleX), y: Int(y * scaleY))
    }

    func monitorViewSnapshot(_ panel: AgentMonitorPanel, _ name: String) async {
        await saveComposedSnapshot(window: panel, "agent-monitor-\(name)")
    }
}

// MARK: - End to end (stream monitor-user-like)

/// (M18b, stream monitor-user-like) The page the end-to-end tests drive with the REAL driver while it sits in the
/// monitor's lens: fixed red / blue halves (pixels stay put when the page scrolls), a white box at the top with a
/// button, a text field and a password field, a tall body to scroll, and page-side counters of every press, key and
/// wheel event plus the button's own click count.
nonisolated enum AgentMonitorE2EPages {
    static let page = "/agent-monitor/e2e"
    static let other = "/agent-monitor/e2e-other"

    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>Monitor E2E</title><style>
    html,body{margin:0}
    body{height:3200px}
    #l{position:fixed;left:0;top:0;width:50%;height:100%;background:#E0301E}
    #r{position:fixed;right:0;top:0;width:50%;height:100%;background:#1E60E0}
    #ui{position:absolute;left:40px;top:40px;background:#fff;padding:12px;width:360px}
    #go{width:160px;height:48px;font-size:16px}
    input{display:block;margin-top:8px;width:300px;height:28px;font-size:15px}
    #load-token{position:fixed;left:-9999px}
    </style></head><body><div id="l"></div><div id="r"></div>
    <div id="ui"><button id="go" aria-label="Go">Go</button>
    <input id="name" aria-label="Name"><input id="secret" type="password" aria-label="Secret">
    <p id="status">Ready</p></div>
    <span id="load-token"></span><script>
    document.getElementById('load-token').textContent = String(Math.random()).slice(2);
    window.__fx = {down: 0, up: 0, click: 0, wheel: 0, key: 0, go: 0, pw: 0};
    addEventListener('mousedown', () => __fx.down++, true);
    addEventListener('mouseup', () => __fx.up++, true);
    addEventListener('click', () => __fx.click++, true);
    addEventListener('wheel', () => __fx.wheel++, {capture: true, passive: true});
    addEventListener('keydown', () => __fx.key++, true);
    document.getElementById('go').addEventListener('click', () => {
      __fx.go++; document.getElementById('status').textContent = 'Clicked ' + __fx.go;
    });
    const pw = document.getElementById('secret');
    pw.addEventListener('keydown', () => __fx.pw++); pw.addEventListener('input', () => __fx.pw++);
    </script></body></html>
    """

    static func register(on server: LocalHTTPFixtureServer) {
        server.registerRoute(page) { _ in .html(html) }
        server.registerRoute(other) { _ in
            .html("<!doctype html><html><head><title>Monitor Other</title></head><body><h1>Other</h1></body></html>")
        }
    }
}

/// Records, per session, the sequence of `AgentMonitorCenter` states as the monitor saw them (consecutive repeats
/// folded), the needs-you notes, and whether the monitor's lens held that session's agent tab while it was working.
/// Observes `AgentMonitorCenter.didChangeNotification` (after the monitor's own observer, so the lens is already
/// decided when it looks).
@MainActor
final class AgentMonitorStateRecorder {
    private(set) var sequences: [AgentSessionID: [String]] = [:]
    private(set) var notes: [AgentSessionID: [String]] = [:]
    private(set) var removed: Set<AgentSessionID> = []
    private(set) var lensShownWhileWorking: Set<AgentSessionID> = []
    /// Sessions in the order they first appeared.
    private(set) var order: [AgentSessionID] = []
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: AgentMonitorCenter.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        sample()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    static func token(_ state: AgentAttentionState) -> String {
        switch state {
        case .working: "working"
        case .needsYou(let need): "needsYou(\(need.kind.rawValue))"
        case .done: "done"
        case .failed: "failed"
        }
    }

    /// Reads the center now (also called by tests that poll).
    func sample() {
        let entries = AgentMonitorCenter.shared.entries
        let live = Set(entries.map(\.sessionID))
        for id in order where !live.contains(id) && sequences[id] != nil { removed.insert(id) }
        for entry in entries {
            let id = entry.sessionID
            if sequences[id] == nil { order.append(id) }
            let token = Self.token(entry.state)
            if sequences[id]?.last != token { sequences[id, default: []].append(token) }
            if case .needsYou(let need) = entry.state, notes[id]?.last != need.note { notes[id, default: []].append(need.note) }
            if entry.state == .working, let tabID = entry.tabID,
               let web = AgentTabLookup.tab(AgentTabID(tabID))?.webView,
               AgentMonitorController.shared.lentWebView === web, web.superview === AgentMonitorController.shared.lensView {
                lensShownWhileWorking.insert(id)
            }
        }
    }

    func sequence(_ id: AgentSessionID) -> [String] { sequences[id] ?? [] }

    /// `working>needsYou(grant)>working>done`.
    func line(_ id: AgentSessionID) -> String { sequence(id).joined(separator: ">") }
}
