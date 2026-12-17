@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import SQLite3
import WebKit
import XCTest

/// Browser-shell helpers for E2E tests (M3+): reach the window controller, open tabs through the real
/// shell, drive the Command Bar's text field through its real delegate, and wait for pages.
extension AereE2ETestCase {
    var app: AereAppController { AereAppController.shared }

    var browser: BrowserWindowController {
        get throws {
            try XCTUnwrap(AereAppController.shared.browserControllers.first, "Expected a browser window controller")
        }
    }

    func fixtureURL(_ path: String, secondary: Bool = false) -> URL {
        let base = secondary ? fixtureServer.secondaryBaseURL : fixtureServer.primaryBaseURL
        return URL(string: base.absoluteString + path)!
    }

    func webView(of tab: BrowserTabHandle) throws -> WKWebView {
        try XCTUnwrap((tab as? WebKitTab)?.webView, "Expected a WebKit-backed tab")
    }

    /// Opens `url` in a new tab through the shell and waits until it finished loading and has a title (every
    /// fixture page has one). A new tab already has its URL and isn't loading yet, so "idle at a URL" alone can
    /// hold before the navigation even starts (lesson #70).
    @discardableResult
    func openTabAndWait(_ url: URL, timeout: TimeInterval = 10) async throws -> BrowserTabHandle {
        let tab = try browser.openTab(url: url)
        let loaded = await waitUntil(timeout: timeout) {
            !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty
        }
        XCTAssertTrue(loaded, "Timed out loading \(url)")
        return tab
    }

    /// Waits until the tab is idle at a committed URL (optionally with `title`).
    func waitForLoad(of tab: BrowserTabHandle, title: String? = nil, timeout: TimeInterval = 10) async -> Bool {
        await waitUntil(timeout: timeout) {
            !tab.state.isLoading && tab.state.url != nil && (title == nil || tab.state.title == title)
        }
    }

    /// Polls an async condition (e.g. one that reads the DOM) until it holds or `timeout` passes.
    func waitUntilAsync(timeout: TimeInterval = 5, condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }

    func text(_ selector: String, in tab: BrowserTabHandle) async throws -> String? {
        try await evaluateJavaScript("document.querySelector('\(selector)')?.textContent", in: webView(of: tab)) as? String
    }

    /// The visible Command Bar panel, if any.
    func commandBarPanel() -> NSPanel? {
        NSApp.windows.first { $0.identifier?.rawValue == "aere.commandBarPanel" && $0.isVisible } as? NSPanel
    }

    /// Types into the Command Bar the way the field editor would (sets the text and posts the change).
    func typeInCommandBar(_ text: String) throws {
        let panel = try XCTUnwrap(commandBarPanel(), "Command Bar should be open")
        let field = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
        driver.typeText(text, into: field)
    }

    /// Sends a text-system command (insertNewline:, moveDown:, cancelOperation:…) to the Command Bar input.
    func commandBarCommand(_ selector: Selector) throws {
        let panel = try XCTUnwrap(commandBarPanel(), "Command Bar should be open")
        let field = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
        XCTAssertTrue(driver.performTextCommand(selector, in: field), "Command \(selector) was not handled")
    }
}

extension TestDriver {
    /// Replaces a text field's contents and notifies its delegate exactly like typing does.
    func typeText(_ text: String, into field: NSTextField) {
        field.stringValue = text
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = text
        }
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field,
                                        userInfo: ["NSFieldEditor": field.currentEditor() ?? NSTextView()])
    }

    /// Runs a text-system command (what Return/Esc/arrow keys become) through the field's delegate.
    @discardableResult
    func performTextCommand(_ selector: Selector, in field: NSTextField) -> Bool {
        let editor = (field.currentEditor() as? NSTextView) ?? NSTextView()
        return field.delegate?.control?(field, textView: editor, doCommandBy: selector) ?? false
    }

    func window(identifier: String) -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == identifier && $0.isVisible }
    }
}

/// M4 helpers: sidebar context menus, overlay cards, Spaces and snapshots.
extension AereE2ETestCase {
    /// `/tmp/aere-e2e-snapshots/` (or `-slotN/` in a parallel slot; `E2EPaths`).
    static var snapshotDirectory: URL { E2EPaths.snapshotDirectory }

    var workspace: Workspace {
        get throws { try XCTUnwrap(AereAppController.shared.workspace, "Expected the persistent workspace") }
    }

    /// (2026-12-09) Clip to Easel left the address pill: clips the selected page through its sidebar row's
    /// "Add to Easel ▸" menu (`easel`: "new" or an Easel's title). Returns true when the item ran.
    @discardableResult
    func clipSelectedPageToEasel(_ easel: String = "new", in browser: BrowserWindowController) throws -> Bool {
        let id = try XCTUnwrap(browser.selectedTabID, "No selected tab to clip")
        try chooseMenuItem("aere.menu.addToEasel.\(easel)", for: .item(id), in: browser)
        return true
    }

    /// (2026-12-09) The items Aere adds to a page's own right-click menu (WebKit's), built as WebKit would ask.
    func pageMenu(for tab: BrowserTabHandle, in browser: BrowserWindowController) throws -> NSMenu {
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        let menu = NSMenu()
        webTab.decorateContextMenu(menu)
        return menu
    }

    /// Runs the page right-click item `identifier` (submenus searched) for `tab`.
    func choosePageMenuItem(_ identifier: String, for tab: BrowserTabHandle, in browser: BrowserWindowController) throws {
        let menu = try pageMenu(for: tab, in: browser)
        let item = try XCTUnwrap(menu.item(withIdentifier: identifier), "Page menu has no \(identifier)")
        let owner = try XCTUnwrap(item.menu)
        owner.performActionForItem(at: owner.index(of: item))
    }

    /// Runs the context-menu item `identifier` (e.g. `aere.menu.pin`) for a sidebar row/tile/dot, exactly as
    /// choosing it from the menu would (searches submenus).
    func chooseMenuItem(_ identifier: String, for target: SidebarMenuTarget,
                        in controller: BrowserWindowController) throws {
        let menu = try XCTUnwrap(controller.menu(for: target), "Expected a context menu for \(target)")
        try press(identifier, in: menu)
    }

    /// The menu a right-click at `view`'s middle opens, found as AppKit does: from what is under the pointer outwards.
    func rightClickMenu(on view: NSView) throws -> NSMenu {
        let window = try XCTUnwrap(view.window), content = try XCTUnwrap(window.contentView)
        window.layoutIfNeeded()
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        for view in sequence(first: try XCTUnwrap(hit, "nothing at \(point)"), next: \.superview) {
            if let menu = view.menu(for: event) { return menu }
        }
        return try XCTUnwrap(nil, "no right-click menu on \(view.accessibilityIdentifier())")
    }

    func press(_ identifier: String, in menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.item(withIdentifier: identifier), "no \(identifier) in \(menu.items.map(\.title))")
        let owner = try XCTUnwrap(item.menu)
        owner.performActionForItem(at: owner.index(of: item))
    }

    /// Identifiers of the context-menu items for `target` (top level and submenus).
    /// The first item titled `title` in `menu` or its submenus, depth first (`leavesOnly`: skip items with a submenu).
    func menuItem(titled title: String, in menu: NSMenu, leavesOnly: Bool = false) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title, !leavesOnly || item.submenu == nil { return item }
            if let sub = item.submenu, let found = menuItem(titled: title, in: sub, leavesOnly: leavesOnly) { return found }
        }
        return nil
    }

    func menuIdentifiers(for target: SidebarMenuTarget, in controller: BrowserWindowController) -> [String] {
        guard let menu = controller.menu(for: target) else { return [] }
        func walk(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item in
                (item.identifier.map { [$0.rawValue] } ?? []) + (item.submenu.map(walk) ?? [])
            }
        }
        return walk(menu)
    }

    /// The text field with `identifier` inside the window (overlay cards).
    func textField(_ identifier: String, in window: NSWindow) throws -> NSTextField {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? NSTextField, "Missing field \(identifier)")
    }

    /// The banner / notice button with `identifier` inside the window.
    func button(_ identifier: String, in window: NSWindow) throws -> ScribbleNSButton {
        try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? ScribbleNSButton, "No \(identifier)")
    }

    /// Writes a PNG of `view` to /tmp/aere-e2e-snapshots/<name>.png (per slot, `E2EPaths`) for visual review.
    func saveSnapshot(of view: NSView, _ name: String) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = driver.captureBitmap(for: view),
              let data = bitmap.representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.snapshotDirectory.appendingPathComponent("\(name).png"))
    }

    func saveSnapshot(window: NSWindow, _ name: String) {
        if let view = window.contentView { saveSnapshot(of: view, name) }
    }

    /// The Today/pinned/favorite item for a tab id.
    func item(_ id: UUID) throws -> SidebarItem {
        try XCTUnwrap(try workspace.items[id], "No sidebar item \(id)")
    }
}

/// M5 helpers: mouse drags, pane geometry, DOM values.
extension AereE2ETestCase {
    /// A real left-button drag (mouseDown → mouseDragged × steps → mouseUp) through `window.sendEvent`.
    func drag(from start: NSPoint, by delta: CGFloat, steps: Int = 6, in window: NSWindow) {
        let uptime = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: NSPoint, _ offset: Double) {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: uptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                              clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                window.sendEvent(event)
            }
        }
        send(.leftMouseDown, start, 0)
        for step in 1...steps {
            send(.leftMouseDragged, NSPoint(x: start.x + delta * CGFloat(step) / CGFloat(steps), y: start.y), 0.01 * Double(step))
        }
        send(.leftMouseUp, NSPoint(x: start.x + delta, y: start.y), 0.01 * Double(steps + 1))
    }

    /// The centre of a view in window coordinates.
    func windowCenter(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// `#load-token` of the tab's current page (changes on every load, so equal tokens prove no reload).
    func loadToken(of tab: BrowserTabHandle) async throws -> String? {
        try await text("#load-token", in: tab)
    }

    func inputValue(_ selector: String, in tab: BrowserTabHandle) async throws -> String? {
        try await evaluateJavaScript("document.querySelector('\(selector)')?.value", in: webView(of: tab)) as? String
    }

    func setInputValue(_ selector: String, _ value: String, in tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("document.querySelector('\(selector)').value = '\(value)'; 0", in: webView(of: tab))
    }
}

extension TestDriver {
    /// Every view with `identifier` in the window (to check something is shown exactly once).
    func findViews(identifier: String, in window: NSWindow) -> [NSView] {
        guard let root = window.contentView else { return [] }
        var found: [NSView] = []
        func walk(_ view: NSView) {
            if view.identifier?.rawValue == identifier { found.append(view) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }
}

extension TestDriver {
    /// Sends a real mouse-down/up pair straight to `view` (no NSWindow first-click gating). Under the test host
    /// the app is never active, so `window.sendEvent` treats every click as a first click, and WKWebView's
    /// `acceptsFirstMouse` is false: the click would never reach the page (lesson #37).
    func clickDirectly(_ view: NSView, at pointInWindow: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = view.window else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
            guard let event = NSEvent.mouseEvent(with: type, location: pointInWindow, modifierFlags: modifiers,
                                                 timestamp: uptime + offset, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }
}


extension AereE2ETestCase {
    /// Collapses (or expands) the sidebar of every open browser window (the removed compact mode used to do this for
    /// all windows through a setting).
    func setCollapsedEverywhere(_ collapsed: Bool) {
        for controller in AereAppController.shared.browserControllers {
            controller.rootView.setSidebarCollapsed(collapsed, animated: false)
        }
    }
}

extension AereE2ETestCase {
    /// phys_footprint of this process in MB (what Activity Monitor calls Memory).
    func footprintMB() -> Double {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) }
        }
        return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : 0
    }

    /// Runs `script` on the SQLite file; nil when it ran, else the error (or "open failed").
    func exec(_ file: URL, _ script: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return "open failed" }
        defer { sqlite3_close(db) }
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, script, nil, nil, &message) == SQLITE_OK else { return message.map { String(cString: $0) } ?? "error" }
        return nil
    }

    /// A real mouse-moved event at `point` (root-view coordinates) through the window.
    /// `@nonobjc`: SidebarCollapseE2ETests has its own `movePointer(to:in:)` (of a root view) with the same selector.
    @nonobjc func movePointer(to point: NSPoint, in browser: BrowserWindowController) {
        let root = browser.rootView
        guard let window = root.window else { return }
        let location = root.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 0, pressure: 0) else { return }
        window.sendEvent(event)
    }

    /// Mouse entered (or exited) `tile`, delivered straight to the tile.
    func hoverTile(_ tile: NSView, entering: Bool = true, in window: NSWindow) {
        guard let event = NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited,
                                                 location: tile.convert(NSPoint(x: 10, y: 10), to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil) else { return }
        if entering { tile.mouseEntered(with: event) } else { tile.mouseExited(with: event) }
    }

    /// Kills the tab's web process and waits until the tab shows it crashed.
    func crash(_ tab: BrowserTabHandle) async throws {
        let pid = try XCTUnwrap(try webView(of: tab).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed, "The tab's web process crashed")
    }

    /// Starts an alert in `tab` without waiting on it (#21) and waits for the tab's prompt.
    func openAlert(in tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("setTimeout(function () { document.getElementById('btn-alert').click(); }, 0); 0",
                                         in: webView(of: tab))
        let shown = await waitUntil(timeout: 5) { tab.state.pendingPrompt != nil }
        XCTAssertTrue(shown, "The alert is pending")
    }

    /// The M15a pages (WindowsE2ETests, PeekLittleArcE2ETests): a POST form and its result, and a 4,000-character
    /// right-to-left title.
    func registerM15aRoutes() {
        fixtureServer.registerRoute("/m15a/post-form") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Order Form</title></head><body>
            <form id="order" method="post" action="/m15a/posted"><input name="item" value="one-order"></form>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/m15a/posted") { request in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Posted</title></head><body>
            <h1 id="method">\(request.method)</h1><div id="body">\(String(decoding: request.body, as: UTF8.self))</div>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/m15a/long-title") { _ in
            let title = String(repeating: "\u{202E}שלום abc ", count: 400)
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>\(title)</title></head><body>long</body></html>")
        }
    }

    func navigation(of tab: BrowserTabHandle) -> PrivacyNavigation {
        (tab as! WebKitTab).privacyNavigation  // swiftlint:disable:this force_cast
    }

    /// Opens the Command Bar (a new tab, or this tab), types `text` and presses Return; returns the tab it loads in.
    func typeAddress(_ text: String, newTab: Bool, in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        browser.showCommandBar(newTab ? .newTab : .currentTab)
        try typeInCommandBar(text)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        return try XCTUnwrap(browser.selectedTab)
    }
}
