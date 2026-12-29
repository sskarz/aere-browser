@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (State-blending QA, lessons #480-#489) Adversarial checks on the blends between states: the tab-switch ghost
/// (sizes, closing / unloading / crashing / moving the outgoing page mid-blend), overlay cards and the Command Bar
/// (focus, Esc, replacement, exactly-once dismissal), sidebar rows (continuity, hit testing, rapid changes) and
/// Reduce Motion. Animations run under `AereMotion.durationOverride` with a held clock; every hook is reset in
/// tearDown.
@MainActor
extension MotionE2ETests {
    func at(_ fraction: CGFloat) { AereMotion.advanceAll(toFraction: fraction) }

    func opacity(_ layer: CALayer?) -> Float {
        CATransaction.flush()
        return layer?.presentation()?.opacity ?? layer?.opacity ?? -1
    }

    func twoPages() async throws -> (BrowserTabHandle, BrowserTabHandle, BrowserTabHandle) {
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await js("document.documentElement.style.background='#2a9d3f'; document.body.style.background='#2a9d3f'; 0", in: a)
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        _ = try await js("document.documentElement.style.background='#2a5fd0'; document.body.style.background='#2a5fd0'; 0", in: b)
        // Seen, like the pages a person switches between: a tab left while the old page still covers it never painted.
        let container = try browser.rootView.container
        let uncovered = await waitUntil(timeout: 3) { !container.hasTabBlend }
        XCTAssertTrue(uncovered)
        let c = try await openTabAndWait(fixtureURL("/page-a?title=C"))
        try await Task.sleep(for: .milliseconds(300))
        AereMotion.finishAll()
        return (a, b, c)
    }

    private func assertFills(_ web: WKWebView, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        web.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNotNil(web.superview, "\(label): in a pane", file: file, line: line)
        XCTAssertEqual(web.frame, web.superview?.bounds, "\(label): fills its pane", file: file, line: line)
        XCTAssertEqual(web.autoresizingMask, [.width, .height], "\(label): mask", file: file, line: line)
    }

    // MARK: 1. The ghost's size and mask

    func aPageThatWasInTheGhostFillsEveryHostAfterwards() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setContentSize(NSSize(width: 1100, height: 760))
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        let webA = try webView(of: a), webB = try webView(of: b)
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        // A -> B: A is the ghost; the window grows while it is.
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.blendGhostWebView === webA)
        window.setContentSize(NSSize(width: 1400, height: 880))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(webA.frame, webA.superview?.bounds, "the ghost page follows the card while it fades")
        XCTAssertEqual(webA.frame.size, webB.frame.size)
        at(0.5)
        window.setContentSize(NSSize(width: 1000, height: 700))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(webA.frame, webA.superview?.bounds)
        XCTAssertEqual(webA.frame.size, webB.frame.size)
        AereMotion.finishAll()
        // Back to A, then every kind of host: the full card after a resize / collapse, a split pane, a second window.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        assertFills(webA, "A back in the card")
        assertFills(webB.shownWindow == nil ? webA : webB, "any attached page")
        window.setContentSize(NSSize(width: 1250, height: 800))
        assertFills(webA, "after a resize")
        browser.rootView.setSidebarCollapsed(true, animated: false)
        assertFills(webA, "sidebar collapsed")
        browser.rootView.setSidebarCollapsed(false, animated: false)
        assertFills(webA, "sidebar back")
        XCTAssertTrue(browser.addToSplit(b.id))
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        assertFills(webA, "split pane A")
        assertFills(webB, "split pane B")
        window.setContentSize(NSSize(width: 1100, height: 760))
        assertFills(webA, "split pane A after a resize")
        assertFills(webB, "split pane B after a resize")
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: 2. The outgoing tab changes under the ghost

    func closingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        weak var weakWeb: WKWebView?
        autoreleasepool { weakWeb = (a as? WebKitTab)?.webView }
        XCTAssertNotNil(weakWeb)
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertTrue(container.blendGhostWebView === weakWeb)
        browser.closeTab(id: a.id)
        XCTAssertFalse(container.hasTabBlend, "nothing is left to fade over: the new page lands at once")
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        // (Smooth transitions) The closed tab's row fades in the sidebar meanwhile; the page's blend is over.
        XCTAssertEqual(AereMotion.active.count, 0)
        XCTAssertEqual(browser.selectedTab?.id, b.id)
        let released = await waitUntil(timeout: 5) { weakWeb == nil }
        XCTAssertTrue(released, "the closed tab's web view is not kept alive by the ghost")
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
    }

    func unloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        // Hibernation by hand.
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        (a as? WebKitTab)?.hibernate()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(AereMotion.activeCount, 0)
        // Back to it: it wakes, the blend works again.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        XCTAssertEqual(browser.selectedTab?.id, a.id)
        _ = await waitForLoad(of: a)
        // Painted too: else a cover comes back with it below, and its fade stands still under the held clock.
        let painted = await waitUntil(timeout: 8) { container.primaryPane.wakeCover == nil }
        XCTAssertTrue(painted)
        AereMotion.finishAll()

        // Memory pressure: C (older) is the ghost, B and C are candidates; the unloader may unload C mid-blend.
        browser.selectTab(id: c.id)
        AereMotion.finishAll()
        browser.selectTab(id: a.id)
        XCTAssertTrue(container.hasTabBlend)
        try XCTUnwrap(workspace.items[c.id]).lastActiveAt = Date(timeIntervalSinceNow: -5000)
        let pressure = try XCTUnwrap(AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)
        pressure.simulate(.critical)
        let gone = await waitUntil(timeout: 8) { !c.isLoaded }
        XCTAssertTrue(gone, "the ghost's tab is unloaded under pressure")
        XCTAssertFalse(container.hasTabBlend, "the blend landed instead of fading over an empty ghost")
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(browser.selectedTab?.id, a.id)
        pressure.simulate(.normal)
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
        XCTAssertEqual(AereMotion.activeCount, 0, "\(AereMotion.active.map(\.kind.rawValue)) \(AereMotion.choreographies.map { type(of: $0) })")
    }

    func theOutgoingPageCrashingMidBlendDoesNotWedgeAnything() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        let webA = try webView(of: a)
        let pid = try XCTUnwrap((webA.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        kill(pid, SIGKILL)
        try await Task.sleep(for: .milliseconds(600))
        at(0.5)
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(browser.selectedTab?.id, b.id)
        // The crashed tab is still a normal tab: it can be selected again.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        XCTAssertEqual(browser.selectedTab?.id, a.id)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func theOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        let webA = try webView(of: a)
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        // Another host (a second window, Peek, Little Arc) attaches the page while it is in the ghost.
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.blendGhostWebView === webA)
        let elsewhere = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        elsewhere.addSubview(webA)
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertTrue(webA.superview === elsewhere, "the blend never takes a page back from its new host")
        // Hand the page back to its tab, then a Split View mid-blend.
        browser.selectTab(id: c.id)
        AereMotion.finishAll()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertTrue(browser.addToSplit(a.id))
        XCTAssertFalse(container.hasTabBlend)
        // Only the sidebar's split card (split staples) may still be growing; the blend itself has landed.
        let splitKinds: Set<AereMotion.Kind> = [.splitStapleIn, .splitStapleOut, .splitCursor]
        XCTAssertEqual(AereMotion.active.filter { !splitKinds.contains($0.kind) }.count, 0)
        AereMotion.finishAll()
        XCTAssertEqual(AereMotion.activeCount, 0)
        window.contentView?.layoutSubtreeIfNeeded()
        assertFills(try webView(of: a), "pane A")
        assertFills(try webView(of: b), "pane B")
    }

    func spaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        let webA = try webView(of: a)
        let home = browser.currentSpace
        let work = try workspace.createSpace(name: "Work", theme: .green)
        // Space switch mid-blend.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        browser.switchToSpace(work.id)
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertNil(webA.window)
        XCTAssertEqual(browser.currentSpaceID, work.id)
        browser.switchToSpace(home.id)
        AereMotion.finishAll()
        XCTAssertEqual(AereMotion.activeCount, 0)
        // An Easel mid-blend.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertNotNil(browser.newEasel())
        XCTAssertFalse(container.hasTabBlend, "a Sketchbook takes the card at once")
        XCTAssertNil(webA.window)
        AereMotion.finishAll()
        // The window closing mid-blend.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        browser.rootView.removeFromSuperview()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertNil(webA.window)
    }

    // MARK: 3. Media, hidden tabs

    func nothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        let webs = [try webView(of: a), try webView(of: b), try webView(of: c)]
        func inWindow() -> Int { webs.filter { $0.shownWindow === window }.count }
        for tab in [a, b, c, a, c, b] {
            browser.selectTab(id: tab.id)
            XCTAssertLessThanOrEqual(inWindow(), 2, "the selected page and at most one ghost")
            at(0.6)
            AereMotion.finishAll()
            XCTAssertEqual(inWindow(), 1, "after the blend only the selected page is in the window")
            XCTAssertFalse(container.hasTabBlend)
        }
    }

    // MARK: 4. Overlay cards

    private final class CountingCard: OverlayCardView {
        var dismissCount = 0
        let field = NSTextField(string: "")
        override func overlayDidDismiss() { dismissCount += 1 }
        override func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: 300, height: 180) }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if field.superview == nil { addSubview(field); field.frame = NSRect(x: 30, y: 60, width: 200, height: 24) }
            if window != nil { focus(field) }
        }
    }

    private func present(_ id: String, in browser: BrowserWindowController) -> CountingCard {
        let card = CountingCard(identifier: id, title: id)
        browser.rootView.presentOverlay(card, placement: .centered, identifier: "\(id).overlay") { [weak browser] in
            browser?.dismissOverlay()
        }
        return card
    }

    private func spin(_ milliseconds: Int = 40) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    func everyRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        let space = browser.currentSpace
        let cards: [(String, () -> Void)] = [
            ("history", { browser.showHistory() }),
            ("clearData", { browser.showClearBrowsingData() }),
            ("spaceEditor", { browser.showSpaceEditor(editing: nil) }),
            ("spaceEditorEdit", { browser.showSpaceEditor(editing: space.id) }),
            ("spaceColor", { browser.showSpaceColorPicker(for: space.id) }),
            ("profiles", { browser.showProfileSwitcher() }),
            ("profilesManager", { browser.showProfilesManager() }),
            ("archive", { browser.showArchiveDrawer() }),
            ("downloads", { browser.showDownloads() }),
            ("siteSettings", { browser.showSiteSettings() }),
            ("passwords", { browser.showPasswords() }),
            ("addresses", { browser.showAddresses() }),
            ("extensions", { browser.showExtensions() }),
            ("contentBlocking", { browser.showContentBlocking() }),
            ("airTraffic", { browser.showAirTrafficControl() }),
            ("boosts", { browser.showBoosts() }),
        ]
        for (name, show) in cards {
            let startedBefore = root.overlayBlendsStarted
            show()
            _ = await waitUntil(timeout: 3) { root.overlay != nil }
            guard let overlay = root.overlay else { XCTFail("\(name): no card"); continue }
            XCTAssertGreaterThan(root.overlayBlendsStarted, startedBefore, "\(name): animates in")
            if let drawer = overlay.card as? LibraryCard {
                // (2026-12-14) The Library drawer plays its own entrance (it slides and fades its face, not the overlay).
                XCTAssertEqual(drawer.lastMotion, .in, "\(name): the drawer's entrance plays")
            } else {
                XCTAssertEqual(opacity(overlay.layer), 0, accuracy: 0.01, "\(name): starts invisible")
            }
            await spin()
            // Esc while it is still coming in: from wherever focus is (the card or a field of it).
            at(0.3)
            // (The Library comes in on a spring with a clock of its own.)
            if overlay.isDrawer { root.libraryPush.advance(by: 0.05) }
            let responder = window.firstResponder as? NSView
            let focused = responder === overlay.card || responder?.isDescendant(of: overlay.card) == true
            // Cards without a field (Clear Browsing Data) never took the keyboard; the others must have it by now.
            if !focused { XCTAssertTrue(["clearData", "archive", "addresses", "profiles", "downloads", "siteSettings", "extensions", "contentBlocking",
                                         "airTraffic", "boosts"].contains(name), "\(name): the keyboard is in the new card at once (\(String(describing: window.firstResponder)))") }
            if focused { driver.pressKey("\u{1b}", keyCode: 53, in: window) } else { browser.dismissOverlay() }
            XCTAssertNil(root.overlay, "\(name): Esc mid-fade-in dismisses")
            XCTAssertEqual(root.outgoingOverlays.count, 1, "\(name): one ghost")
            XCTAssertTrue(overlay.isAccessibilityHidden())
            let ghostResponder = window.firstResponder as? NSView
            XCTAssertFalse(ghostResponder?.isDescendant(of: overlay) == true, "\(name): the ghost does not hold the keyboard")
            // Esc again, and a click where the card was: neither reaches the ghost.
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(overlay.hitTest(NSPoint(x: overlay.bounds.midX, y: overlay.bounds.midY)))
            AereMotion.finishAll()
            XCTAssertTrue(root.outgoingOverlays.isEmpty, "\(name): ghost gone")
            XCTAssertEqual(root.subviews.filter { $0 is OverlayView }.count, 0, "\(name): nothing left in the window")
            XCTAssertEqual(root.overlayBlendsStarted, root.overlayBlendsFinished, "\(name): every run landed")
        }
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func typingRightAfterOpeningHistoryReachesItsSearchField() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        browser.showHistory()
        await spin(30)
        driver.typeKeys("wq", in: window)
        let field = try textField("aere.historySearchField", in: window)
        XCTAssertEqual(field.stringValue, "wq", "keys typed during the fade-in arrive")
        browser.dismissOverlay()
        // The card is gone: keys typed now go to the page, not to the ghost's field.
        driver.typeKeys("z", in: window)
        XCTAssertEqual(field.stringValue, "wq")
        AereMotion.finishAll()
    }

    func aCardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let card = present("aere.test.quick", in: browser)
        let overlay = try XCTUnwrap(browser.rootView.overlay)
        browser.dismissOverlay()
        await spin(60)
        let responder = window.firstResponder as? NSView
        XCTAssertFalse(responder === card.field || responder?.isDescendant(of: overlay) == true,
                       "the delayed focus of a dismissed card is dropped (\(String(describing: window.firstResponder)))")
        XCTAssertEqual(card.dismissCount, 1)
        AereMotion.finishAll()
    }

    func replacingAFadingCardAndClickingOutsideNeverHitsTheGhost() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        let first = present("aere.test.one", in: browser)
        at(1)
        browser.dismissOverlay()
        let second = present("aere.test.two", in: browser)
        XCTAssertEqual(root.outgoingOverlays.count, 1)
        at(0.5)
        // A click on the scrim (outside the card) dismisses the new card, once; the ghost never hears it.
        let content = try XCTUnwrap(window.contentView)
        driver.clickInWindow(at: content.convert(NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), to: nil), in: window)
        XCTAssertEqual(second.dismissCount, 1)
        XCTAssertEqual(first.dismissCount, 1)
        XCTAssertNil(root.overlay)
        XCTAssertEqual(root.outgoingOverlays.count, 2)
        AereMotion.finishAll()
        XCTAssertTrue(root.outgoingOverlays.isEmpty)
        XCTAssertEqual(first.dismissCount, 1)
        XCTAssertEqual(second.dismissCount, 1)
    }

    func theSpaceColourPreviewStillRevertsOnEscWhileTheCardFades() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        browser.showSpaceColorPicker(for: home.id)
        await spin(60)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorPicker", in: window) as? SpaceColorPickerCard)
        XCTAssertTrue(window.firstResponder === card, "the card takes Esc at once")
        let pad = try XCTUnwrap(card.pad)
        pad.layoutSubtreeIfNeeded()
        let target = pad.convert(NSPoint(x: pad.bounds.midX + 30, y: pad.bounds.midY - 20), to: nil)
        driver.clickInWindow(at: target, in: window)
        XCTAssertNotNil(browser.spaceColorPreview, "a click previews the colour live")
        at(0.4)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.spaceColorPreview, "Esc reverts the preview at once, not when the fade ends")
        XCTAssertNil(workspace.space(home.id)?.color)
        AereMotion.finishAll()
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPicker", in: window))
    }

    // MARK: 5. Command Bar

    func commandBarTakesTypingAndReturnWhileFadingInAndGivesTheKeyboardBackAtOnce() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let bar = browser.commandBar
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        let before = browser.workspace.todayItems(in: browser.currentSpace).count
        // Open, type and Return while it is still coming in.
        browser.showCommandBar(.newTab)
        XCTAssertTrue(bar.isVisible)
        at(0.2)
        try typeInCommandBar(fixtureURL("/page-b").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertFalse(bar.isVisible)
        let opened = await waitUntil(timeout: 5) { browser.workspace.todayItems(in: browser.currentSpace).count == before + 1 }
        XCTAssertTrue(opened, "Return while fading in opens the page")
        // The keyboard belongs to the window behind from the moment the bar is dismissed.
        XCTAssertTrue(bar.isDismissing)
        XCTAssertFalse(bar.panel.isKeyWindow, "the fading bar is not key")
        XCTAssertFalse(bar.panel.firstResponder is NSTextView, "no field editor in the invisible bar")
        AereMotion.finishAll()
        XCTAssertFalse(bar.panel.isVisible)
        _ = window
    }

    func commandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let bar = browser.commandBar
        // ⌘T twice fast: one bar, one run in flight at a time.
        browser.showCommandBar(.newTab)
        browser.showCommandBar(.newTab)
        XCTAssertTrue(bar.isVisible)
        XCTAssertLessThanOrEqual(AereMotion.activeCount, 1)
        at(0.3)
        // Esc mid-fade-in: from the field, as a real Esc arrives.
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(bar.isVisible)
        XCTAssertTrue(bar.panel.ignoresMouseEvents)
        XCTAssertEqual(AereMotion.activeCount, 1, "the fade-in landed, the fade-out runs")
        // Open again while the previous fade-out still runs.
        browser.showCommandBar(.currentTab)
        XCTAssertTrue(bar.isVisible)
        XCTAssertFalse(bar.panel.ignoresMouseEvents)
        XCTAssertFalse(bar.isDismissing)
        XCTAssertLessThanOrEqual(AereMotion.activeCount, 1)
        // Clicking a suggestion row while the bar is still coming in commits it once.
        var commits = 0
        bar.onCommit = { _, _ in commits += 1 }
        try typeInCommandBar("zzqq")
        at(0.2)
        bar.card.onRowClicked?(0)
        XCTAssertEqual(commits, 1)
        AereMotion.finishAll()
        XCTAssertFalse(bar.panel.isVisible)
        XCTAssertEqual(bar.blendsStarted, bar.blendsFinished)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: 6. Sidebar rows

    private func todayRows(_ browser: BrowserWindowController) -> [TabRowView] {
        browser.rootView.sidebar.todayRows.compactMap { $0 as? TabRowView }
    }

    /// Every Today row's frame as laid out (the model), by tab id.
    private func frames(_ browser: BrowserWindowController) -> [ObjectIdentifier: NSRect] {
        browser.rootView.sidebar.layoutSubtreeIfNeeded()
        var result: [ObjectIdentifier: NSRect] = [:]
        for row in todayRows(browser) { result[ObjectIdentifier(row.tab)] = row.frame }
        return result
    }

    func twentyRapidOpensAndClosesKeepTheModelFramesHittableAndLeaveNothingRunning() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let sidebar = browser.rootView.sidebar
        var open: [BrowserTabHandle] = []
        for n in 0..<20 {
            open.append(browser.openTab(url: fixtureURL("/page-a?title=R\(n)"), inBackground: n % 2 == 0))
            if n % 3 == 2, let last = open.popLast() { browser.closeTab(id: last.id) }
            if n % 4 == 3 { at(0.3) }
            sidebar.layoutSubtreeIfNeeded()
            let content = try XCTUnwrap(browser.window?.contentView)
            for row in todayRows(browser).prefix(8) where row.visibleRect.height > row.bounds.height * 0.9 {
                let center = content.convert(row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil), from: nil)
                let hit = content.hitTest(content.superview.map { content.convert(center, to: $0) } ?? center)
                XCTAssertTrue(hit === row || hit?.isDescendant(of: row) == true, "row \(n): hit testing follows the model frame (\(String(describing: hit)))")
            }
            XCTAssertLessThanOrEqual(AereMotion.active.count, 1, "one row run at a time (\(n))")
            // (Smooth transitions) A closed tab's row fading, a Favorite or a card making room, and the page card: one of each.
            XCTAssertLessThanOrEqual(AereMotion.choreographies.count, 3, "and nothing piles up (\(n))")
        }
        let before = frames(browser)
        AereMotion.finishAll()
        XCTAssertEqual(frames(browser), before, "the animation never changed a model frame")
        for row in todayRows(browser) {
            XCTAssertNil(row.layer?.animationKeys(), "no animation left on a row")
            XCTAssertEqual(opacity(row.layer), 1, accuracy: 0.001)
        }
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertEqual(sidebar.rowBlendsStarted, sidebar.rowBlendsFinished)
    }

    func aSecondChangeSlidesFromWhereTheRowIsDrawnNotWhereItWasGoing() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let sidebar = browser.rootView.sidebar
        let a = try await openTabAndWait(fixtureURL("/page-a?title=A"))
        AereMotion.finishAll()
        sidebar.layoutSubtreeIfNeeded()
        let rowA = try XCTUnwrap(todayRows(browser).first { $0.tab === a })
        func drawnY() -> CGFloat {
            CATransaction.flush()
            return rowA.frame.minY + (rowA.layer?.presentation()?.transform.m42 ?? 0)
        }
        _ = browser.openTab(url: fixtureURL("/page-a?title=B"), inBackground: true)
        sidebar.layoutSubtreeIfNeeded()
        at(0.5)
        let drawn = drawnY()
        XCTAssertNotEqual(drawn, rowA.frame.minY, accuracy: 1, "mid-slide")
        _ = browser.openTab(url: fixtureURL("/page-a?title=C"), inBackground: true)
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertEqual(drawnY(), drawn, accuracy: 1.5, "the next slide continues from the picture on screen")
        AereMotion.finishAll()
        XCTAssertEqual(rowA.layer?.animationKeys()?.isEmpty ?? true, true)
    }

    func aChangeDuringASwipeOffsetStartsNoRowRunAndFoldersAndDragsStayExact() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let sidebar = browser.rootView.sidebar
        let space = browser.currentSpace
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha"))
        let b = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=Charlie"))
        AereMotion.finishAll()
        // A Space swipe in progress: rows change without a slide.
        sidebar.swipeOffset = 40
        let started = sidebar.rowBlendsStarted
        _ = browser.openTab(url: fixtureURL("/page-a?title=D"), inBackground: true)
        XCTAssertEqual(sidebar.rowBlendsStarted, started, "no row slide under a swipe offset")
        sidebar.swipeOffset = 0
        AereMotion.finishAll()
        // Folder expand / collapse while rows slide.
        let folder = workspace.newFolder(in: space, containing: a.id, name: "Box")
        _ = browser.openTab(url: fixtureURL("/page-a?title=E"), inBackground: true)
        for _ in 0..<4 {
            workspace.setFolderExpanded(folder.id, false)
            at(0.4)
            workspace.setFolderExpanded(folder.id, true)
        }
        sidebar.layoutSubtreeIfNeeded()
        let expected = frames(browser)
        AereMotion.finishAll()
        XCTAssertEqual(frames(browser), expected)
        XCTAssertEqual(AereMotion.activeCount, 0)
        // A real drag reorder while a slide runs: it is decided by the model frames.
        _ = browser.openTab(url: fixtureURL("/page-a?title=F"), inBackground: true)
        sidebar.layoutSubtreeIfNeeded()
        at(0.3)
        let rowC = try XCTUnwrap(todayRows(browser).first { $0.tab === c })
        let rowB = try XCTUnwrap(todayRows(browser).first { $0.tab === b })
        let order = workspace.todayItems(in: space).map(\.id)
        let from = rowB.convert(NSPoint(x: rowB.bounds.midX, y: rowB.bounds.midY), to: nil)
        let to = rowC.convert(NSPoint(x: rowC.bounds.midX, y: rowC.bounds.height * 0.15), to: nil)
        driver.dragPath(from: from, to: to, steps: 8, in: window)
        let after = workspace.todayItems(in: space).map(\.id)
        XCTAssertNotEqual(after, order, "the drag landed")
        let ib = try XCTUnwrap(after.firstIndex(of: b.id)), ic = try XCTUnwrap(after.firstIndex(of: c.id))
        XCTAssertLessThan(ib, ic, "B went above C, decided by the model frames (not the drawn ones)")
        AereMotion.finishAll()
        for row in todayRows(browser) { XCTAssertNil(row.layer?.animationKeys()) }
    }

    func anAutoArchiveSweepRemovingManyRowsLeavesTheSurvivorsExactAndStill() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--archive-threshold-seconds=60"])
        let browser = try browser
        let workspace = try workspace
        let space = browser.currentSpace
        var tabs: [BrowserTabHandle] = []
        for n in 0..<9 { tabs.append(browser.openTab(url: fixtureURL("/page-a?title=S\(n)"), inBackground: n != 8)) }
        AereMotion.finishAll()
        for tab in tabs.dropLast() {
            try XCTUnwrap(workspace.items[tab.id]).lastActiveAt = Date(timeIntervalSinceNow: -3600)
        }
        workspace.archiveSweep()
        let swept = await waitUntil(timeout: 8) { workspace.todayItems(in: space).count == 1 }
        XCTAssertTrue(swept, "eight rows archived at once")
        let before = frames(browser)
        AereMotion.finishAll()
        XCTAssertEqual(frames(browser), before)
        XCTAssertEqual(todayRows(browser).count, 1)
        XCTAssertNil(todayRows(browser).first?.layer?.animationKeys())
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: 7. Reduce Motion, Light and Dark

    func reduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide() async throws {
        for appearance in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", appearance, "--reduce-motion"])
            let browser = try browser
            let root = browser.rootView
            let (a, b, _) = try await twoPages()
            func duration(_ layer: CALayer?, _ key: String) -> TimeInterval? {
                (layer?.animation(forKey: key) as? CABasicAnimation)?.duration
            }
            // Overlay card.
            let card = present("aere.test.rm\(appearance)", in: browser)
            let overlay = try XCTUnwrap(root.overlay)
            XCTAssertLessThanOrEqual(duration(overlay.layer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9, "\(appearance): overlay fade")
            XCTAssertNil(card.layer?.animation(forKey: "aere.motion.transform"), "\(appearance): no scale")
            browser.dismissOverlay()
            XCTAssertLessThanOrEqual(duration(overlay.layer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9)
            XCTAssertNil(card.layer?.animation(forKey: "aere.motion.transform"))
            AereMotion.finishAll()
            // Command Bar.
            browser.showCommandBar(.newTab)
            let barCard = browser.commandBar.card
            XCTAssertLessThanOrEqual(duration(barCard.layer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9)
            XCTAssertNil(barCard.layer?.animation(forKey: "aere.motion.transform"))
            browser.commandBar.dismiss()
            XCTAssertNil(barCard.layer?.animation(forKey: "aere.motion.transform"))
            AereMotion.finishAll()
            // Find bar.
            browser.showFind()
            let bar = try XCTUnwrap(root.findBar)
            XCTAssertLessThanOrEqual(duration(bar.layer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9)
            XCTAssertNil(bar.layer?.animation(forKey: "aere.motion.transform"))
            AereMotion.finishAll()
            browser.closeFind()
            AereMotion.finishAll()
            // Tab switch.
            browser.selectTab(id: a.id)
            AereMotion.finishAll()
            browser.selectTab(id: b.id)
            XCTAssertLessThanOrEqual(duration(root.container.incomingPageLayer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9)
            AereMotion.finishAll()
            // Rows: the new row fades, nothing slides.
            let sidebar = root.sidebar
            let d = browser.openTab(url: fixtureURL("/page-a?title=D"))
            sidebar.layoutSubtreeIfNeeded()
            for row in todayRows(browser) {
                XCTAssertNil(row.layer?.animation(forKey: "aere.motion.transform"), "\(appearance): rows do not slide")
                if row.tab === d { XCTAssertLessThanOrEqual(duration(row.layer, "aere.motion.opacity") ?? 99, 0.1 + 1e-9) }
            }
            AereMotion.finishAll()
            XCTAssertEqual(AereMotion.activeCount, 0)
            _ = window
        }
    }
}
