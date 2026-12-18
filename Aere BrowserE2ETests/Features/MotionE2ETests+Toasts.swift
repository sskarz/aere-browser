@testable import Aere_Browser
import AppKit
import QuartzCore
import XCTest

/// (Ink Pop, docs/features/toast-motion.md) Toasts and notices spring in, their marks draw themselves, and they leave
/// on a ghost while the real view goes at once. Bug class: a toast whose model waits for its motion (a test or a
/// VoiceOver user sees it after it should be gone), a ghost left behind in the page, motion under the test host, a
/// full flourish under Reduce Motion, a second entrance when a toast is shown again while it shows.
extension MotionE2ETests {
    /// Guards: Ink Pop's rules (model never waits, ghosts remove themselves, gates, pulse on a repeat).
    func testInkPopToastsEnterLeaveOnAGhostAndKeepTheirModelState() async throws {
        try await motion("InkPop.entranceAndMarksWithTheHook") { try await inkPopEntranceAndMarksWithTheHook() }
        try await motion("InkPop.undoLeavesAtOnceAndItsGhostGoesByItself") { try await inkPopUndoLeavesAtOnceAndItsGhostGoesByItself() }
        try await motion("InkPop.shownAgainPulsesAndZoomRolls") { try await inkPopShownAgainPulsesAndZoomRolls() }
        try await motion("InkPop.reduceMotionFadesOnly") { try await inkPopReduceMotionFadesOnly() }
        try await motion("InkPop.nothingMovesUnderTheTestHost") { try await inkPopNothingMovesUnderTheTestHost() }
        try await motion("InkPop.okLeavesWithoutTheUndoFlourish") { try await inkPopOKLeavesWithoutTheUndoFlourish() }
        try await motion("InkPop.bannersSwapQuietlyWithTheirTab") { try await inkPopBannersSwapQuietlyWithTheirTab() }
    }

    private var inkPopAnchor: NSRect {
        get throws {
            let root = try browser.rootView
            return root.container.convert(root.container.cardRect, to: root)
        }
    }

    private func ghosts(in view: NSView) -> [CALayer] {
        (view.layer?.sublayers ?? []).filter { $0.name == ToastMotion.ghostName }
    }

    func inkPopEntranceAndMarksWithTheHook() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let root = browser.rootView
        let entrances = ToastMotion.entranceCount

        // A saved page: rises, its tick draws itself, its ink burst is a temporary layer.
        let notice = root.pageNotice
        notice.show("Saved “Paper and ink.pdf”", kind: .saved)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(notice.isHidden, "the model is final at once")
        XCTAssertEqual(notice.accessibilityValue() as? String, "Saved “Paper and ink.pdf”")
        XCTAssertNotNil(notice.layer?.animation(forKey: ToastMotion.entranceKey), "the entrance spring runs")
        XCTAssertTrue(notice.layer?.animation(forKey: ToastMotion.entranceKey) is CASpringAnimation)
        XCTAssertNotNil(notice.layer?.animation(forKey: ToastMotion.fadeKey))
        XCTAssertNotNil(notice.tick.animation(forKey: "aere.toast.draw"), "the tick draws itself")
        XCTAssertFalse(notice.tick.isHidden)
        XCTAssertTrue(notice.problemBar.isHidden)
        XCTAssertGreaterThan(ToastMotion.liveFlourishCount, 0, "the burst")
        XCTAssertEqual(ToastMotion.entranceCount, entrances + 1)

        // A problem: the card shakes, the bar draws, the dot pops; the colours follow the appearance.
        notice.show("Nothing to group.", kind: .problem)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(notice.problemBar.isHidden)
        XCTAssertTrue(notice.tick.isHidden)
        XCTAssertNotNil(notice.problemDot.animation(forKey: "aere.toast.pop"))
        let lightBar = notice.problemBar.strokeColor
        browser.window?.appearance = NSAppearance(named: .darkAqua)
        root.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(notice.problemBar.strokeColor, lightBar, "the mark re-reads its swatch in the dark")
        XCTAssertEqual(notice.problemBar.strokeColor, AereTheme.Swatch.warningText.cgColor(dark: true))
        browser.window?.appearance = NSAppearance(named: .aqua)

        // Its timer hides it at once; the exit plays on a ghost that removes itself.
        notice.show("Saved “b.pdf”", kind: .saved, duration: 0.05)
        root.layoutSubtreeIfNeeded()
        let hidden = await waitUntil(timeout: 2) { notice.isHidden }
        XCTAssertTrue(hidden)
        XCTAssertEqual(ghosts(in: root).count, 1, "its exit plays on one ghost")
        let ghostGone = await waitUntil(timeout: 2) { self.ghosts(in: root).isEmpty }
        XCTAssertTrue(ghostGone, "the ghost removes itself")
        ToastMotion.finishAll()
        XCTAssertEqual(ToastMotion.liveGhostCount, 0)
        XCTAssertEqual(ToastMotion.liveFlourishCount, 0)
    }

    func inkPopUndoLeavesAtOnceAndItsGhostGoesByItself() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let root = browser.rootView
        var undone = 0
        let toast = browser.showUndoToast("Deleted “Recipes”") { undone += 1; return true }
        root.layoutSubtreeIfNeeded()
        XCTAssertNotNil(toast.layer?.animation(forKey: ToastMotion.entranceKey))
        XCTAssertFalse(toast.strike.isHidden, "a deletion's quoted name is struck through")
        XCTAssertNotNil(toast.strike.animation(forKey: "aere.toast.draw"))
        XCTAssertNotNil(toast.strike.path)

        // The countdown rolls: a temporary clip of two text layers on the toast's ink, the title final at once.
        ToastMotion.finishAll()
        toast.undoTitle = "Undo · 7"
        XCTAssertEqual(toast.undoTitle, "Undo · 7")
        let roll = try XCTUnwrap(toast.countRoll, "the count rolls")
        XCTAssertTrue(roll.superlayer === toast.motor.ink.root)
        XCTAssertEqual(roll.sublayers?.count, 2)
        XCTAssertTrue(roll.sublayers?.allSatisfy { $0 is CATextLayer && $0.animation(forKey: "aere.toast.roll") != nil } ?? false)
        let rolled = (roll.sublayers?.last as? CATextLayer)?.string as? NSAttributedString
        XCTAssertEqual(rolled?.string, "7")
        XCTAssertTrue(rolled?.attribute(.foregroundColor, at: 0, effectiveRange: nil) is NSColor, "an NSColor, not a CGColor")
        toast.undoTitle = "Undo · 6"
        XCTAssertNil(roll.superlayer, "a newer roll replaces the last one")
        ToastMotion.finishAll()

        let exits = ToastMotion.exitCount
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.undoToast.undo", in: try XCTUnwrap(browser.window)) as? NSButton)
        undo.performClick(nil)
        XCTAssertEqual(undone, 1)
        XCTAssertNil(toast.superview, "the toast goes at once, as before")
        XCTAssertTrue(browser.undoToasts.isEmpty)
        XCTAssertEqual(ToastMotion.exitCount, exits + 1)
        let ghost = try XCTUnwrap(ghosts(in: root).first, "Undo's flourish and exit play on a ghost")
        XCTAssertNotNil(ghost.animation(forKey: "aere.toast.hop"))
        XCTAssertNotNil(ghost.animation(forKey: "aere.toast.exit"))
        let gone = await waitUntil(timeout: 2) { self.ghosts(in: root).isEmpty }
        XCTAssertTrue(gone, "the ghost is gone after its run")

        // Not a deletion: no strike.
        let moved = browser.showUndoToast("Moved the backup of today") { true }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(moved.strike.isHidden)
        moved.removeFromSuperview()
        XCTAssertTrue(ghosts(in: root).isEmpty, "removed by its owner (not timed out, not undone): no ghost")
    }

    func inkPopShownAgainPulsesAndZoomRolls() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let root = browser.rootView
        let anchor = try inkPopAnchor

        // Shown twice before its first layout: one entrance (the second show doesn't turn it into a pulse).
        let notice = root.pageNotice
        XCTAssertTrue(notice.isHidden)
        let firstEntrances = ToastMotion.entranceCount, firstPulses = ToastMotion.pulseCount
        notice.show("One", kind: .info)
        notice.show("Two", kind: .info)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(ToastMotion.entranceCount, firstEntrances + 1)
        XCTAssertEqual(ToastMotion.pulseCount, firstPulses)
        XCTAssertNotNil(notice.layer?.animation(forKey: ToastMotion.entranceKey))
        ToastMotion.finishAll()

        // Taken away before its first layout (never seen): no ghost.
        let exitsBefore = ToastMotion.exitCount
        let unseen = browser.showUndoToast("Deleted “Unseen”") { true }
        let unseenUndo = try XCTUnwrap(unseen.subviews.compactMap { $0 as? NSButton }.first)
        unseenUndo.performClick(nil)
        XCTAssertNil(unseen.superview)
        XCTAssertEqual(ToastMotion.exitCount, exitsBefore)
        XCTAssertTrue(ghosts(in: root).isEmpty)

        let toast = CopiedToastView.show("Copied", detail: "https://example.com/", in: root, anchor: anchor)
        root.layoutSubtreeIfNeeded()
        let entrances = ToastMotion.entranceCount, pulses = ToastMotion.pulseCount
        CopiedToastView.show("Copied", detail: "https://example.com/two", in: root, anchor: anchor)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(ToastMotion.entranceCount, entrances, "shown again while it shows: no second entrance")
        XCTAssertEqual(ToastMotion.pulseCount, pulses + 1, "a pulse instead")
        XCTAssertNotNil(toast.layer?.animation(forKey: ToastMotion.pulseKey))
        XCTAssertNotNil(toast.tick.animation(forKey: "aere.toast.draw"), "its mark draws again")
        XCTAssertEqual(toast.shownCount, 2)

        // "Nothing to copy": the amber "!" and the head-shake.
        CopiedToastView.show("Nothing to copy", detail: "This page has no address.", success: false, in: root, anchor: anchor)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(toast.problemBar.isHidden)
        XCTAssertTrue(toast.tick.isHidden)

        // Zoom: pops in place; stepped again, the number rolls and a "+" flicks (temporary layers), the value is final.
        let zoom = root.zoomIndicator
        zoom.show(zoom: 1.1)
        root.layoutSubtreeIfNeeded()
        XCTAssertNotNil(zoom.layer?.animation(forKey: ToastMotion.entranceKey))
        ToastMotion.finishAll()
        zoom.show(zoom: 1.25)
        XCTAssertEqual(zoom.accessibilityValue() as? String, "125 %", "the value changes at once")
        let roll = try XCTUnwrap(zoom.numberRoll, "the number rolls")
        XCTAssertTrue(roll.superlayer === zoom.ink.root)
        let incoming = try XCTUnwrap(roll.sublayers?.last as? CATextLayer)
        XCTAssertEqual((incoming.string as? NSAttributedString)?.string, "125 %")
        let slide = try XCTUnwrap(incoming.animation(forKey: "aere.toast.roll") as? CABasicAnimation)
        XCTAssertGreaterThan(try XCTUnwrap(slide.fromValue as? CGFloat), try XCTUnwrap(slide.toValue as? CGFloat),
                             "zooming in: the new number comes in from below (y grows downward here)")
        XCTAssertGreaterThanOrEqual(ToastMotion.liveFlourishCount, 1, "the flick (and the roll)")
        let settled = await waitUntil(timeout: 2) { ToastMotion.liveFlourishCount == 0 }
        XCTAssertTrue(settled, "flourish layers remove themselves")
    }

    func inkPopReduceMotionFadesOnly() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let root = browser.rootView
        let notice = root.pageNotice
        notice.show("Saved “c.pdf”", kind: .saved)
        root.layoutSubtreeIfNeeded()
        let fade = try XCTUnwrap(notice.layer?.animation(forKey: ToastMotion.fadeKey))
        XCTAssertLessThanOrEqual(fade.duration, AereMotion.reducedMaximum + 0.0001)
        XCTAssertNil(notice.layer?.animation(forKey: ToastMotion.entranceKey), "no spring under Reduce Motion")
        XCTAssertNil(notice.tick.animation(forKey: "aere.toast.draw"), "the mark is already drawn")
        XCTAssertEqual(notice.tick.strokeEnd, 1)
        XCTAssertEqual(ToastMotion.liveFlourishCount, 0, "no flourish")

        let toast = browser.showUndoToast("Deleted “Recipes”") { true }
        root.layoutSubtreeIfNeeded()
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.undoToast.undo", in: try XCTUnwrap(browser.window)) as? NSButton)
        undo.performClick(nil)
        XCTAssertNil(toast.superview)
        let ghost = try XCTUnwrap(ghosts(in: root).first)
        XCTAssertNil(ghost.animation(forKey: "aere.toast.exit"), "no sink, no shrink")
        XCTAssertNil(ghost.animation(forKey: "aere.toast.hop"), "no flourish")
        XCTAssertEqual(try XCTUnwrap(ghost.animation(forKey: "aere.toast.exitFade")).duration, AereMotion.Timing.toastFade, accuracy: 1e-9)
        ToastMotion.finishAll()
        XCTAssertTrue(ghosts(in: root).isEmpty)
    }

    func inkPopNothingMovesUnderTheTestHost() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = nil
        let browser = try browser
        let root = browser.rootView
        let entrances = ToastMotion.entranceCount, exits = ToastMotion.exitCount
        root.pageNotice.show("Saved “d.pdf”", kind: .saved)
        root.layoutSubtreeIfNeeded()
        XCTAssertNil(root.pageNotice.layer?.animationKeys(), "no motion under the test host without the hook")
        XCTAssertNil(root.pageNotice.tick.animationKeys())
        XCTAssertEqual(root.pageNotice.tick.strokeEnd, 1)
        let toast = browser.showUndoToast("Deleted “Recipes”") { true }
        root.layoutSubtreeIfNeeded()
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.undoToast.undo", in: try XCTUnwrap(browser.window)) as? NSButton)
        undo.performClick(nil)
        XCTAssertNil(toast.superview)
        XCTAssertTrue(ghosts(in: root).isEmpty, "no ghost")
        XCTAssertEqual(ToastMotion.entranceCount, entrances)
        XCTAssertEqual(ToastMotion.exitCount, exits)
    }

    func inkPopOKLeavesWithoutTheUndoFlourish() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let root = browser.rootView

        // `say` (a window without a page card): "OK" has nothing to undo.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        ItemUndoToast.say("It's already there.", in: window)
        let said = try XCTUnwrap(ItemUndoToast.toasts(in: window).first)
        XCTAssertEqual(said.undoTitle, "OK")
        XCTAssertFalse(said.playsUndoFlourish)
        window.close()

        // The same notice on screen: OK takes it away at once and the ghost only leaves (no arrow, no hop).
        let notice = ItemUndoToast()
        notice.undoTitle = "OK"
        notice.playsUndoFlourish = false
        notice.onUndo = { [weak notice] in notice?.removeFromSuperview() }
        notice.present("It's already there.", seconds: ItemUndo.seconds, in: root, anchor: try inkPopAnchor)
        root.layoutSubtreeIfNeeded()
        let exits = ToastMotion.exitCount
        let ok = try XCTUnwrap(notice.subviews.compactMap { $0 as? NSButton }.first)
        ok.performClick(nil)
        XCTAssertNil(notice.superview)
        XCTAssertEqual(ToastMotion.exitCount, exits + 1)
        let ghost = try XCTUnwrap(ghosts(in: root).first)
        XCTAssertNil(ghost.animation(forKey: "aere.toast.hop"), "OK is no undo")
        XCTAssertNotNil(ghost.animation(forKey: "aere.toast.exit"))
        let arrows = (ghost.sublayers ?? []).flatMap { $0.sublayers ?? [] }.filter { $0.animation(forKey: "aere.toast.arrow") != nil }
        XCTAssertTrue(arrows.isEmpty, "no curly arrow")
        ToastMotion.finishAll()
    }

    func inkPopBannersSwapQuietlyWithTheirTab() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = 0.3
        let browser = try browser
        let pane = browser.rootView.container.primaryPane
        let banner = { pane.subviews.first { $0.identifier?.rawValue == "aere.profileReloadNotice" } as? TabNoticeView }
        // Both pages loaded first: a commit clears a notice that isn't about the page's address.
        let b = try await openTabAndWait(fixtureURL("/page-a?title=B"))
        let a = try await openTabAndWait(fixtureURL("/page-a?title=A"))
        let hosted = await waitUntil(timeout: 5) { browser.rootView.container.hostedTab === a }
        XCTAssertTrue(hosted)

        // A new notice on the tab shown drops in.
        let entrances = ToastMotion.entranceCount
        a.state.profileMoveNotice = ProfileMoveNotice(url: a.state.url, fromProfile: "Home", toProfile: "Work")
        let shown = await waitUntil(timeout: 2) { banner() != nil }
        XCTAssertTrue(shown)
        pane.layoutSubtreeIfNeeded()
        XCTAssertEqual(ToastMotion.entranceCount, entrances + 1)
        ToastMotion.finishAll()

        // Another tab: the banner goes with its tab, no exit, no ghost over the new page.
        let exits = ToastMotion.exitCount
        browser.selectTab(id: b.id)
        let away = await waitUntil(timeout: 2) { banner() == nil }
        XCTAssertTrue(away)
        XCTAssertEqual(ToastMotion.exitCount, exits, "a rebind is no exit")
        XCTAssertTrue(ghosts(in: pane).isEmpty)

        // Back: it is simply there again, no second entrance.
        browser.selectTab(id: a.id)
        let back = await waitUntil(timeout: 2) { banner() != nil }
        XCTAssertTrue(back)
        pane.layoutSubtreeIfNeeded()
        XCTAssertEqual(ToastMotion.entranceCount, entrances + 1, "coming back with its tab is no entrance")
        XCTAssertNil(banner()?.layer?.animation(forKey: ToastMotion.entranceKey))

        // The notice itself ends on the tab shown: its exit plays.
        a.state.profileMoveNotice = nil
        let ended = await waitUntil(timeout: 2) { banner() == nil }
        XCTAssertTrue(ended)
        XCTAssertEqual(ToastMotion.exitCount, exits + 1)
        ToastMotion.finishAll()
        XCTAssertTrue(ghosts(in: pane).isEmpty)
    }
}
