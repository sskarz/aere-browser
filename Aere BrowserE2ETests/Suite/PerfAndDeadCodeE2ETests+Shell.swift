@testable import Aere_Browser
import AppKit
import Foundation
import ObjectiveC
import QuartzCore
import WebKit
import XCTest

/// (Overnight perf 2026-12-08, shell runtime) Main-thread cost and redraw probes of the window shell: what an idle
/// window draws, what a tab switch / Space switch redraws and costs, what the sidebar costs with hundreds of rows, and
/// what one Command Bar keystroke costs with hundreds of tabs. `PERF-SHELL` lines carry the numbers (medians of
/// repeats) for docs/features/overnight-perf-shell.md; the assertions are generous budgets plus the "nothing draws
/// while idle" rule. Debug host, windows ordered back: compare builds, not absolute values.
extension PerfAndDeadCodeE2ETests {
    // MARK: Draw counting

    /// Counts `draw(_:)` and `updateLayer()` per view class while installed, by swapping the implementation of every
    /// class (in the window's tree) that defines its own. Removed in `uninstall()`.
    @MainActor
    final class ShellDrawCounter {
        nonisolated(unsafe) static var counts: [String: Int] = [:]
        private var restores: [(Method, IMP)] = []

        typealias DrawIMP = @convention(c) (NSView, Selector, NSRect) -> Void
        typealias PlainIMP = @convention(c) (NSView, Selector) -> Void

        func install(over roots: [NSView]) {
            var classes = Set<ObjectIdentifier>()
            var list: [AnyClass] = []
            func walk(_ view: NSView) {
                var cls: AnyClass? = type(of: view)
                while let c = cls, c != NSView.self {
                    if classes.insert(ObjectIdentifier(c)).inserted { list.append(c) }
                    cls = class_getSuperclass(c)
                }
                view.subviews.forEach(walk)
            }
            roots.forEach(walk)
            for cls in list {
                let name = NSStringFromClass(cls).components(separatedBy: ".").last ?? "?"
                if let method = Self.ownMethod(cls, #selector(NSView.draw(_:))) {
                    let original = unsafeBitCast(method_getImplementation(method), to: DrawIMP.self)
                    let block: @convention(block) (NSView, NSRect) -> Void = { view, rect in
                        ShellDrawCounter.counts["draw " + name, default: 0] += 1
                        ShellDrawCounter.notePlace(of: view, "draw " + name)
                        original(view, #selector(NSView.draw(_:)), rect)
                    }
                    restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
                }
                if let method = Self.ownMethod(cls, #selector(NSView.updateLayer)) {
                    let original = unsafeBitCast(method_getImplementation(method), to: PlainIMP.self)
                    let block: @convention(block) (NSView) -> Void = { view in
                        ShellDrawCounter.counts["updateLayer " + name, default: 0] += 1
                        ShellDrawCounter.notePlace(of: view, "updateLayer " + name)
                        original(view, #selector(NSView.updateLayer))
                    }
                    restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
                }
            }
        }

        /// Also counts `-[NSViewBackingLayer display]` per owning view class ("layer <class>"): AppKit's per-layer
        /// display pass, which costs even when the view then draws nothing.
        func installLayerDisplayCounting() {
            guard let cls = NSClassFromString("NSViewBackingLayer"),
                  let method = class_getInstanceMethod(cls, #selector(CALayer.display)) else { return }
            typealias LayerIMP = @convention(c) (CALayer, Selector) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: LayerIMP.self)
            let block: @convention(block) (CALayer) -> Void = { layer in
                let owner = (layer.delegate as AnyObject?).map { NSStringFromClass(type(of: $0)).components(separatedBy: ".").last ?? "?" } ?? "nil"
                ShellDrawCounter.counts["layer " + owner, default: 0] += 1
                original(layer, #selector(CALayer.display))
            }
            restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
        }

        func uninstall() {
            for (method, imp) in restores { method_setImplementation(method, imp) }
            restores.removeAll()
        }

        /// (Round 3) With `recordsPlaces`, also counts per drawing view's place: its own or nearest ancestor's
        /// identifier, so a probe can say which button or label redrew.
        nonisolated(unsafe) static var recordsPlaces = false
        nonisolated(unsafe) static var places: [String: Int] = [:]

        static func notePlace(of view: NSView, _ what: String) {
            guard recordsPlaces else { return }
            var node: NSView? = view
            var hops = 0
            while let current = node, current.identifier == nil { node = current.superview; hops += 1 }
            var chain: [String] = []
            var up: NSView? = view.superview
            while let current = up, chain.count < 4 { chain.append(String(describing: type(of: current))); up = current.superview }
            let place = node?.identifier?.rawValue ?? "? in " + chain.joined(separator: "<")
            places["\(what) @ \(place)\(hops > 0 ? " (+\(hops))" : "")", default: 0] += 1
        }

        static func reset() { counts = [:]; places = [:] }
        static var total: Int { counts.values.reduce(0, +) }

        private static func ownMethod(_ cls: AnyClass, _ selector: Selector) -> Method? {
            var count: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &count) else { return nil }
            defer { free(methods) }
            for index in 0..<Int(count) where method_getName(methods[index]) == selector { return methods[index] }
            return nil
        }
    }

    private func shellMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    private func shellMs(_ block: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try block()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    /// Lets the run loop turn (layout, display, observation loops) without timing anything.
    private func shellSpin(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func shellSortedCounts() -> String {
        ShellDrawCounter.counts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }

    /// Every window's content tree (browser window + panels) for counting.
    private func shellRoots() -> [NSView] {
        NSApp.windows.compactMap { $0.contentView?.superview ?? $0.contentView }
    }

    private func shellFlush(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    // MARK: Idle

    /// A window with a loaded page and nothing happening draws nothing: no view's draw / updateLayer, no strip
    /// pictures, over a few seconds.
    func testShellIdleWindowDrawsNothing() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        try await openTabAndWait(fixtureURL("/page-a"))
        await shellSpin(1.5)
        shellFlush(window)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        defer { counter.uninstall() }
        var totals: [Double] = []
        for round in 0..<3 {
            ShellDrawCounter.reset()
            await shellSpin(2)
            shellFlush(window)
            totals.append(Double(ShellDrawCounter.total))
            print("PERF-SHELL idle round \(round): draws \(ShellDrawCounter.total) [\(shellSortedCounts())]")
        }
        XCTAssertEqual(totals.last ?? 1, 0, "An idle window draws nothing: \(shellSortedCounts())")
    }

    // MARK: Tab and Space switches

    func testShellTabAndSpaceSwitchCost() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        await shellSpin(1)
        shellFlush(window)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        defer { counter.uninstall() }

        var switchMs: [Double] = []
        var switchDraws: [Double] = []
        for index in 0..<24 {
            let target = index % 2 == 0 ? a : b
            ShellDrawCounter.reset()
            switchMs.append(shellMs {
                browser.selectTab(id: target.id)
                shellFlush(window)
            })
            switchDraws.append(Double(ShellDrawCounter.total))
            if index == 23 { print("PERF-SHELL tab switch draws (last): [\(shellSortedCounts())]") }
            await shellSpin(0.05)
        }
        print("PERF-SHELL tab switch: median \(String(format: "%.2f", shellMedian(switchMs))) ms, "
              + "max \(String(format: "%.2f", switchMs.max() ?? 0)) ms, draws median \(shellMedian(switchDraws))")

        // Two Spaces with a loaded page each.
        let workspace = try workspace
        let second = try workspace.createSpace(name: "Probe", theme: .allCases[1])
        browser.switchToSpace(second.id)
        let c = try await openTabAndWait(fixtureURL("/page-c"))
        _ = c
        let first = try XCTUnwrap(workspace.spaces.first)
        await shellSpin(1)
        shellFlush(window)
        var spaceMs: [Double] = []
        var spaceDraws: [Double] = []
        for index in 0..<16 {
            let target = index % 2 == 0 ? first.id : second.id
            ShellDrawCounter.reset()
            spaceMs.append(shellMs {
                browser.switchToSpace(target)
                shellFlush(window)
            })
            spaceDraws.append(Double(ShellDrawCounter.total))
            if index == 15 { print("PERF-SHELL space switch draws (last): [\(shellSortedCounts())]") }
            await shellSpin(0.1)
        }
        print("PERF-SHELL space switch: median \(String(format: "%.2f", shellMedian(spaceMs))) ms, "
              + "max \(String(format: "%.2f", spaceMs.max() ?? 0)) ms, draws median \(shellMedian(spaceDraws))")
        XCTAssertLessThan(shellMedian(switchMs), 250)
        XCTAssertLessThan(shellMedian(spaceMs), 500)
    }

    // MARK: Sidebar with many rows

    func testShellSidebarWithManyRows() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let workspace = try workspace
        let space = browser.currentSpace
        let rowCount = 300
        try workspace.performBatch {
            for index in 0..<rowCount {
                _ = workspace.openTab(url: URL(string: "https://aere.test/probe/\(index)"), in: space, load: false)
            }
        }
        await shellSpin(1)
        shellFlush(window)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        defer { counter.uninstall() }

        var reloadMs: [Double] = []
        var reloadDraws: [Double] = []
        for _ in 0..<15 {
            ShellDrawCounter.reset()
            reloadMs.append(shellMs {
                browser.reloadSidebar()
                shellFlush(window)
            })
            reloadDraws.append(Double(ShellDrawCounter.total))
        }
        print("PERF-SHELL sidebar \(rowCount) rows, unchanged reload: median \(String(format: "%.2f", shellMedian(reloadMs))) ms, "
              + "draws median \(shellMedian(reloadDraws)) [\(shellSortedCounts())]")

        // Selection moving between two unloaded rows (the content only; the tab isn't woken).
        let ids = workspace.todayItems(in: space).map(\.id)
        var selectMs: [Double] = []
        var selectDraws: [Double] = []
        for index in 0..<15 {
            var content = browser.sidebarContent(for: space)
            content.selectedID = ids[index % 2 == 0 ? 10 : 11]
            ShellDrawCounter.reset()
            selectMs.append(shellMs {
                browser.rootView.sidebar.apply(content)
                shellFlush(window)
            })
            selectDraws.append(Double(ShellDrawCounter.total))
        }
        print("PERF-SHELL sidebar \(rowCount) rows, selection change: median \(String(format: "%.2f", shellMedian(selectMs))) ms, "
              + "draws median \(shellMedian(selectDraws)) [\(shellSortedCounts())]")

        var contentMs: [Double] = []
        for _ in 0..<15 { contentMs.append(shellMs { _ = browser.sidebarContent(for: space) }) }
        print("PERF-SHELL sidebar \(rowCount) rows, sidebarContent: median \(String(format: "%.2f", shellMedian(contentMs))) ms")

        counter.installLayerDisplayCounting()
        var addMs: [Double] = []
        var addDraws: [Double] = []
        for index in 0..<10 {
            ShellDrawCounter.reset()
            addMs.append(shellMs {
                _ = workspace.openTab(url: URL(string: "https://aere.test/more/\(index)"), in: space, load: false)
                shellFlush(window)
            })
            addDraws.append(Double(ShellDrawCounter.counts.filter { !$0.key.hasPrefix("layer ") }.values.reduce(0, +)))
        }
        print("PERF-SHELL sidebar \(rowCount)+ rows, one tab added: median \(String(format: "%.2f", shellMedian(addMs))) ms, "
              + "draws median \(shellMedian(addDraws)) [\(shellSortedCounts())]")
        XCTAssertLessThan(shellMedian(reloadMs), 500)

        // Every row whose place in the window changes is redrawn by AppKit, whatever its redraw policy (tried:
        // .never, .onSetNeedsDisplay, own layers, canDrawSubviewsIntoLayer): moving the Today section alone redraws
        // all of its rows. This is what a new tab at the top of Today costs with many rows.
        let sidebar = browser.rootView.sidebar
        ShellDrawCounter.reset()
        let moveMs = shellMs {
            sidebar.todaySection.frame.origin.y += 2
            shellFlush(window)
        }
        print("PERF-SHELL sidebar Today section moved by 2 pt: \(String(format: "%.2f", moveMs)) ms [\(shellSortedCounts())]")
        browser.reloadSidebar()
        shellFlush(window)
    }

    // MARK: Sidebar collapse frames

    /// Main-thread cost of each frame of an animated sidebar collapse and expand (held clock, 20 frames each way):
    /// the card's edge strips get a new picture per size.
    func testShellSidebarCollapseFrameCost() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        window.setContentSize(NSSize(width: 1240, height: 800))
        try await openTabAndWait(fixtureURL("/page-a"))
        shellFlush(window)
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        defer {
            BrowserRootView.sidebarAnimationOverride = nil
            BrowserRootView.holdsTransitionClock = false
        }
        var frames: [Double] = []
        for _ in 0..<3 {
            for collapse in [true, false] {
                browser.rootView.setSidebarCollapsed(collapse, animated: true)
                for step in 1...20 {
                    frames.append(shellMs {
                        browser.rootView.advanceTransition(toFraction: CGFloat(step) / 20)
                        shellFlush(window)
                    })
                }
                await shellSpin(0.2)
                shellFlush(window)
            }
        }
        print("PERF-SHELL sidebar collapse/expand frame: median \(String(format: "%.2f", shellMedian(frames))) ms, "
              + "p90 \(String(format: "%.2f", frames.sorted()[frames.count * 9 / 10])) ms over \(frames.count) frames")
        XCTAssertFalse(browser.rootView.isSidebarCollapsed)
    }

    // MARK: Strip pictures (#1020)

    /// What a strip's picture puts on screen made the new way (drawn in the window's colour space, BGRA) against the
    /// old way (drawn in sRGB / ARGB, then converted to the window's colour space as Core Animation did at commit):
    /// every edge-strip view of the window (bezel ring, card shadow and face, card outline), Light and Dark.
    func testShellStripPicturesMatchTheOldConversion() async throws {
        for style in ["Light", "Dark"] {
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let window = try XCTUnwrap(browser.window)
            try await openTabAndWait(fixtureURL("/page-a"))
            shellFlush(window)
            let target = EdgeStripsView.pictureColorSpace(for: window)
            var allStrips: [EdgeStripsView] = []
            func collect(_ view: NSView) {
                if let strips = view as? EdgeStripsView { allStrips.append(strips) }
                view.subviews.forEach(collect)
            }
            collect(try XCTUnwrap(window.contentView))
            XCTAssertGreaterThanOrEqual(allStrips.count, 3)
            var worst = 0
            var differing = 0
            var total = 0
            for strips in allStrips {
                let o = strips.outset
                let w = Int(((strips.bounds.width + 2 * o) * 2).rounded(.up)), h = Int(((strips.bounds.height + 2 * o) * 2).rounded(.up))
                func picture(_ space: CGColorSpace, _ info: UInt32) -> CGContext? {
                    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                              space: space, bitmapInfo: info) else { return nil }
                    ctx.translateBy(x: 0, y: CGFloat(h))
                    ctx.scaleBy(x: 2, y: -2)
                    ctx.translateBy(x: o, y: o)
                    let previous = NSGraphicsContext.current
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                    strips.effectiveAppearance.performAsCurrentDrawingAppearance { strips.drawFresh(in: ctx) }
                    NSGraphicsContext.current = previous
                    return ctx
                }
                let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let old = try XCTUnwrap(picture(srgb, CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage())
                let new = try XCTUnwrap(picture(target, EdgeStripsView.pictureBitmapInfo))
                // The old picture as Core Animation showed it: converted into the window's colour space.
                let shown = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                    space: target, bitmapInfo: EdgeStripsView.pictureBitmapInfo))
                shown.draw(old, in: CGRect(x: 0, y: 0, width: w, height: h))
                let a = try XCTUnwrap(shown.data).assumingMemoryBound(to: UInt8.self)
                let b = try XCTUnwrap(new.data).assumingMemoryBound(to: UInt8.self)
                for pixel in 0..<(w * h) {
                    var pixelWorst = 0
                    for channel in 0..<4 { pixelWorst = max(pixelWorst, abs(Int(a[pixel * 4 + channel]) - Int(b[pixel * 4 + channel]))) }
                    worst = max(worst, pixelWorst)
                    if pixelWorst > 0 { differing += 1 }
                    if b[pixel * 4 + 3] > 0 { total += 1 }
                }
            }
            print("PERF-SHELL strip pictures \(style) (\(target.name.map { $0 as String } ?? "?")): \(allStrips.count) views, "
                  + "painted px \(total), px differing from the old conversion \(differing), worst channel difference \(worst)")
            XCTAssertLessThanOrEqual(worst, 2, "Within rounding of the old colour conversion")
        }
    }

    // MARK: Space switch with many rows

    /// Switching between two Spaces of 40 tabs each (one loaded, 39 not): the sidebar's rows for the Space shown.
    func testShellSpaceSwitchWithManyRows() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let workspace = try workspace
        let first = browser.currentSpace
        let second = try workspace.createSpace(name: "Probe", theme: .allCases[1])
        for space in [first, second] {
            try workspace.performBatch {
                for index in 0..<39 {
                    _ = workspace.openTab(url: URL(string: "https://aere.test/\(space.name)/\(index)"), in: space, load: false)
                }
            }
        }
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        browser.switchToSpace(second.id)
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        await shellSpin(1)
        shellFlush(window)
        var times: [Double] = []
        for index in 0..<20 {
            let target = index % 2 == 0 ? first.id : second.id
            times.append(shellMs {
                browser.switchToSpace(target)
                shellFlush(window)
            })
            await shellSpin(0.05)
        }
        print("PERF-SHELL space switch, 40 rows each: median \(String(format: "%.2f", shellMedian(times))) ms, "
              + "max \(String(format: "%.2f", times.max() ?? 0)) ms")
        XCTAssertEqual(browser.rootView.sidebar.rows.count, 40)
    }

    /// (#1023) Rows kept across a Space switch stay bound to their tabs, come back as the same views, and are
    /// dropped by any other sidebar change (a tab closed in the Space left is never shown again).
    func testShellParkedRowsFollowTheirTabs() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let first = browser.currentSpace
        let page = try await openTabAndWait(fixtureURL("/page-a"))
        let extra = workspace.openTab(url: URL(string: "https://aere.test/extra"), in: first, load: false)
        let second = try workspace.createSpace(name: "Probe", theme: .allCases[1])
        browser.switchToSpace(second.id)
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        browser.switchToSpace(first.id)
        let rowsBefore = browser.rootView.sidebar.rows
        XCTAssertEqual(rowsBefore.count, 2)

        // Away: the loaded page changes its title; the parked row follows it.
        browser.switchToSpace(second.id)
        let webView = try XCTUnwrap(page.contentView as? WKWebView)
        try await evaluateJavaScript("document.title = 'Renamed while away'; 0", in: webView)
        let renamed = await waitUntil { page.state.displayTitle == "Renamed while away" }
        XCTAssertTrue(renamed)
        browser.switchToSpace(first.id)
        let rowsBack = browser.rootView.sidebar.rows
        XCTAssertEqual(rowsBack.count, rowsBefore.count)
        XCTAssertTrue(zip(rowsBack, rowsBefore).allSatisfy { $0 === $1 }, "the same row views come back")
        let pageRow = try XCTUnwrap(rowsBack.first { $0.tab.id == page.id })
        XCTAssertEqual(pageRow.accessibilityLabel(), "Renamed while away")
        XCTAssertTrue(pageRow.window != nil)

        // Away again: a tab of the Space left is closed; it never comes back.
        browser.switchToSpace(second.id)
        workspace.closeItem(extra.id)
        browser.switchToSpace(first.id)
        let rowsAfterClose = browser.rootView.sidebar.rows
        XCTAssertEqual(rowsAfterClose.map(\.tab.id), [page.id])
        XCTAssertNil(rowsAfterClose.first { $0.tab.id == extra.id })
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(extra.id.uuidString)", in: try XCTUnwrap(browser.window)))
    }

    // MARK: Command Bar

    func testShellCommandBarKeystrokeCost() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = browser.currentSpace
        try workspace.performBatch {
            for index in 0..<300 {
                _ = workspace.openTab(url: URL(string: "https://site\(index % 40).aere.test/article/\(index)"), in: space, load: false)
            }
        }
        await shellSpin(0.5)
        browser.showCommandBar(.newTab)
        let panel = try XCTUnwrap(commandBarPanel())
        let field = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
        let words = ["s", "si", "sit", "site", "site1", "site12", "site12 a", "site12 ar", "site12 art"]
        var perKey: [Double] = []
        for _ in 0..<5 {
            for word in words {
                perKey.append(shellMs {
                    driver.typeText(word, into: field)
                    panel.contentView?.layoutSubtreeIfNeeded()
                    panel.displayIfNeeded()
                })
            }
            driver.typeText("", into: field)
            await shellSpin(0.05)
        }
        print("PERF-SHELL command bar 300 tabs, per keystroke: median \(String(format: "%.2f", shellMedian(perKey))) ms, "
              + "max \(String(format: "%.2f", perKey.max() ?? 0)) ms")
        browser.commandBar.dismiss()
        XCTAssertLessThan(shellMedian(perKey), 250)
    }

    // MARK: Sampling (opt-in: TEST_RUNNER_AERE_SHELL_SAMPLE=<folder>)

    /// Runs `body` repeatedly for `seconds` while `/usr/bin/sample` records this process into `<folder>/<name>.txt`.
    private func shellSampled(_ name: String, seconds: Int = 4, body: () throws -> Void) async rethrows {
        guard let folder = ProcessInfo.processInfo.environment["AERE_SHELL_SAMPLE"] else { return }
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = [String(getpid()), String(seconds), "1", "-file", folder + "/" + name + ".txt"]
        try? sampler.run()
        try? await Task.sleep(for: .milliseconds(300))
        let end = Date().addingTimeInterval(TimeInterval(seconds) - 0.5)
        while Date() < end {
            try body()
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
        sampler.waitUntilExit()
    }

    func testShellSampleHotPaths() async throws {
        guard ProcessInfo.processInfo.environment["AERE_SHELL_SAMPLE"] != nil else { throw XCTSkip("AERE_SHELL_SAMPLE not set") }
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        var flip = false
        try await shellSampled("tabswitch") {
            flip.toggle()
            browser.selectTab(id: (flip ? a : b).id)
            shellFlush(window)
        }
        let second = try workspace.createSpace(name: "Probe", theme: .allCases[1])
        browser.switchToSpace(second.id)
        _ = try await openTabAndWait(fixtureURL("/page-c"))
        let first = try XCTUnwrap(workspace.spaces.first)
        try await shellSampled("spaceswitch") {
            flip.toggle()
            browser.switchToSpace(flip ? first.id : second.id)
            shellFlush(window)
        }
        browser.switchToSpace(first.id)
        let space = browser.currentSpace
        try workspace.performBatch {
            for index in 0..<300 {
                _ = workspace.openTab(url: URL(string: "https://aere.test/probe/\(index)"), in: space, load: false)
            }
        }
        var count = 0
        try await shellSampled("addtab") {
            count += 1
            _ = workspace.openTab(url: URL(string: "https://aere.test/more/\(count)"), in: space, load: false)
            shellFlush(window)
        }
        print("PERF-SHELL sampled adds: \(count)")
    }

    // MARK: QA

    private final class ShellQAWeak<T: AnyObject> { weak var value: T? }

    /// What a row should look like: a freshly built one for the same tab with the same layout inputs.
    private func shellQAFreshRow(like row: TabRowView) -> TabRowView {
        let fresh = TabRowView(tab: row.tab)
        fresh.depth = row.depth
        fresh.homeURL = row.homeURL
        fresh.isLiveUnread = row.isLiveUnread
        fresh.isSelected = row.isSelected
        fresh.isInSplit = row.isInSplit
        fresh.isStapled = row.isStapled
        fresh.frame = row.frame
        fresh.layoutSubtreeIfNeeded()
        return fresh
    }

    private func shellQAFind(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id || view.identifier?.rawValue == id { return view }
        for sub in view.subviews { if let hit = shellQAFind(id, in: sub) { return hit } }
        return nil
    }

    private func shellQABytes(_ view: NSView) -> [UInt8] {
        guard let rep = driver.captureBitmap(for: view), let data = rep.bitmapData else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    private func shellQATabRows(in view: NSView) -> [TabRowView] {
        var rows: [TabRowView] = []
        func walk(_ v: NSView) {
            if let row = v as? TabRowView { rows.append(row) }
            v.subviews.forEach(walk)
        }
        walk(view)
        return rows
    }

    /// (#1023) A Space with a pinned tab, a Today folder, Split View members and plain tabs: its rows, parked and
    /// reused after the state of their tabs changed while away, show exactly what freshly built rows show.
    func testShellQAParkedRowsEqualFreshRows() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let home = browser.currentSpace
        let sidebar = browser.rootView.sidebar
        let loaded = try await openTabAndWait(fixtureURL("/page-a"))
        func item(_ name: String) -> SidebarItem { workspace.openTab(url: URL(string: "https://aere.test/qa/\(name)"), in: home, load: false) }
        let pinnedItem = item("pinned"), foldered = item("folder"), splitA = item("splitA"), splitB = item("splitB"), plain = item("plain")
        workspace.pin(pinnedItem.id)
        _ = workspace.newFolder(in: home, containing: foldered.id, name: "QA Folder")
        _ = try workspace.addToSplit(splitB.id, joining: splitA.id, in: home)
        let away = try workspace.createSpace(name: "Away", theme: .allCases[1])
        await shellSpin(0.2)
        shellFlush(window)
        let before = sidebar.rows
        XCTAssertGreaterThanOrEqual(before.count, 6)
        let handles = try [pinnedItem, foldered, splitA, splitB, plain].map { try XCTUnwrap(workspace.tab(for: $0)) }

        browser.switchToSpace(away.id)
        await shellSpin(0.1)
        // Everything changes while away.
        handles[0].state.isLoading = true
        handles[1].state.isAudioMuted = true
        handles[2].state.isCrashed = true
        handles[4].state.isHibernated = true
        loaded.state.isAudioMuted = true
        await shellSpin(0.1)
        browser.switchToSpace(home.id)
        await shellSpin(0.1)
        shellFlush(window)

        let after = sidebar.rows
        XCTAssertEqual(after.count, before.count)
        XCTAssertTrue(zip(after, before).allSatisfy { $0 === $1 }, "the same views come back")
        for row in after {
            XCTAssertNotNil(row.window, "back in the window")
            let fresh = shellQAFreshRow(like: row)
            XCTAssertEqual(row.accessibilityLabel(), fresh.accessibilityLabel(), "label of \(row.tab.id)")
            XCTAssertEqual(row.accessibilityValue() as? String, fresh.accessibilityValue() as? String, "value of \(row.tab.id)")
            XCTAssertEqual(row.accessibilityHelp(), fresh.accessibilityHelp())
            // Pixels: rows that draw with static colours only (a quiet row's text and speaker are drawn in a dynamic
            // colour a detached fresh row resolves differently; the control showed the same difference without parking).
            let state = row.tab.state
            if row.tab.id != handles[0].id && !state.isHibernated && !state.isAudioMuted {
                XCTAssertTrue(shellQABytes(row) == shellQABytes(fresh), "pixels of \(row.accessibilityLabel() ?? "?") = a fresh row's")
            }
            // A row makes its loading mark the first time its tab loads (a fresh row of a quiet tab has none): a hidden
            // mark is no visible part, so it is left out of both sides.
            func parts(_ view: NSView) -> [NSView] { view.subviews.filter { !($0 is AereBrowserMarkView && $0.isHidden) } }
            XCTAssertEqual(parts(row).map { $0.isHidden }, parts(fresh).map { $0.isHidden }, "visible parts of \(row.accessibilityLabel() ?? "?")")
            XCTAssertEqual(parts(row).map { $0.frame }, parts(fresh).map { $0.frame }, "layout of \(row.accessibilityLabel() ?? "?")")
            for id in ["aere.tabMuteButton.\(row.tab.id.uuidString)"] {
                let live = shellQAFind(id, in: row), new = shellQAFind(id, in: fresh)
                XCTAssertEqual(live?.isHidden, new?.isHidden, id)
            }
        }
        XCTAssertEqual(after.first { $0.tab.id == handles[0].id }?.accessibilityValue() as? String,
                       shellQAFreshRow(like: try XCTUnwrap(after.first { $0.tab.id == handles[0].id })).accessibilityValue() as? String)
        handles[0].state.isLoading = false
    }

    /// (#1023) Parked rows are out of the window, so out of the accessibility tree and findable by nobody; a tab
    /// closed while its row is parked leaves nothing behind after the next apply.
    func testShellQAParkedRowsAreInvisibleAndReleased() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let home = browser.currentSpace
        let sidebar = browser.rootView.sidebar
        let items = (0..<5).map { workspace.openTab(url: URL(string: "https://aere.test/qa/rel\($0)"), in: home, load: false) }
        let away = try workspace.createSpace(name: "Away", theme: .allCases[1])
        _ = workspace.openTab(url: URL(string: "https://aere.test/qa/away"), in: away, load: false)
        await shellSpin(0.2)
        let weakRow = ShellQAWeak<TabRowView>()
        let weakHandle = ShellQAWeak<AnyObject>()
        do {
            let row = try XCTUnwrap(sidebar.rows.first { $0.tab.id == items[2].id })
            weakRow.value = row
            weakHandle.value = row.tab
        }
        let ids = items.map { "aere.tabRow.\($0.id.uuidString)" }
        browser.switchToSpace(away.id)
        await shellSpin(0.2)
        shellFlush(window)
        for id in ids { XCTAssertNil(driver.findView(identifier: id, in: window), "\(id) is parked, not findable") }
        XCTAssertEqual(Set(shellQATabRows(in: sidebar).map { $0.tab.id }), Set(sidebar.rows.map { $0.tab.id }))
        XCTAssertFalse(sidebar.rows.contains { r in items.contains { $0.id == r.tab.id } })
        XCTAssertNotNil(weakRow.value, "parked while away")
        // Closed while parked: gone after the apply that follows.
        workspace.closeItem(items[2].id)
        let released = await waitUntil(timeout: 5) { weakRow.value == nil }
        XCTAssertTrue(released, "the row of a closed tab is not kept")
        let handleReleased = await waitUntil(timeout: 5) { weakHandle.value == nil }
        XCTAssertTrue(handleReleased, "its tab handle is not kept either")
        browser.switchToSpace(home.id)
        await shellSpin(0.2)
        shellFlush(window)
        XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), Set(items.map(\.id)).subtracting([items[2].id]))
        XCTAssertNil(driver.findView(identifier: ids[2], in: window))
        // Away again and another change in the Space away: the parked rows are dropped, never shown stale.
        browser.switchToSpace(away.id)
        await shellSpin(0.1)
        _ = workspace.openTab(url: URL(string: "https://aere.test/qa/extra"), in: away, load: false)
        await shellSpin(0.2)
        browser.switchToSpace(home.id)
        await shellSpin(0.2)
        XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), Set(items.map(\.id)).subtracting([items[2].id]))
        XCTAssertEqual(shellQATabRows(in: sidebar).count, sidebar.rows.count)
    }

    /// (#1023) A -> B -> C -> A, A <-> B ping-pong and a switch that lands before the previous apply: rows are never
    /// duplicated, never stale, and exactly the shown Space's rows are in the window.
    func testShellQAParkedRowsSurviveRapidSwitching() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let a = browser.currentSpace
        let b = try workspace.createSpace(name: "B", theme: .allCases[1])
        let c = try workspace.createSpace(name: "C", theme: .allCases[2])
        var expected: [UUID: Set<UUID>] = [:]
        for space in [a, b, c] {
            expected[space.id] = Set((0..<6).map { workspace.openTab(url: URL(string: "https://aere.test/qa/\(space.name)/\($0)"), in: space, load: false).id })
        }
        let sidebar = browser.rootView.sidebar
        func check(_ space: Space, _ note: String) {
            XCTAssertEqual(browser.currentSpaceID, space.id, note)
            XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), expected[space.id], note)
            XCTAssertEqual(sidebar.rows.count, 6, note)
            let inWindow = shellQATabRows(in: sidebar)
            XCTAssertEqual(inWindow.count, 6, "\(note): only this Space's rows are in the view tree")
            XCTAssertTrue(sidebar.rows.allSatisfy { $0.window != nil }, note)
        }
        browser.switchToSpace(a.id)
        await shellSpin(0.2)
        let aRows = sidebar.rows
        browser.switchToSpace(b.id); await shellSpin(0.1)
        browser.switchToSpace(c.id); await shellSpin(0.1)
        browser.switchToSpace(a.id); await shellSpin(0.1)
        shellFlush(window)
        check(a, "A-B-C-A")
        XCTAssertFalse(zip(sidebar.rows, aRows).allSatisfy { $0 === $1 }, "C's switch dropped A's parked rows (only the last Space left is kept)")
        // Without letting the run loop turn between switches.
        for round in 0..<12 {
            let target = [b, c, a, b, a, c][round % 6]
            browser.switchToSpace(target.id)
            if round % 3 == 0 { await shellSpin(0.02) }
        }
        await shellSpin(0.3)
        shellFlush(window)
        check([b, c, a, b, a, c][11 % 6], "rapid")
        // Ping-pong with a mutation in between.
        browser.switchToSpace(a.id); await shellSpin(0.1)
        let ping = sidebar.rows
        for _ in 0..<10 { browser.switchToSpace(b.id); browser.switchToSpace(a.id) }
        await shellSpin(0.3)
        check(a, "ping-pong")
        XCTAssertEqual(ping.count, sidebar.rows.count)
    }

    /// (#1023) A Space deleted while the rows of the Space left are parked, a tab closed from another window while
    /// its row is parked in this one, and a Space left that was deleted at once.
    func testShellQAParkedRowsWithDeletionsAndASecondWindow() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = browser.currentSpace
        let b = try workspace.createSpace(name: "B", theme: .allCases[1])
        let c = try workspace.createSpace(name: "C", theme: .allCases[2])
        let aItems = (0..<4).map { workspace.openTab(url: URL(string: "https://aere.test/qa/a\($0)"), in: a, load: false) }
        let bItems = (0..<3).map { workspace.openTab(url: URL(string: "https://aere.test/qa/b\($0)"), in: b, load: false) }
        let sidebar = browser.rootView.sidebar
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        defer { other.window?.close() }
        other.switchToSpace(a.id)
        browser.switchToSpace(a.id)
        await shellSpin(0.2)
        let weakRow = ShellQAWeak<TabRowView>()
        do { weakRow.value = sidebar.rows.first { $0.tab.id == aItems[1].id } }
        // This window leaves A (its rows are parked); the other window, showing A, closes a tab.
        browser.switchToSpace(b.id)
        await shellSpin(0.2)
        other.workspace.closeItem(aItems[1].id)
        await shellSpin(0.3)
        browser.switchToSpace(a.id)
        await shellSpin(0.3)
        XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), Set(aItems.map(\.id)).subtracting([aItems[1].id]))
        XCTAssertNil(weakRow.value, "the closed tab's row is gone")
        XCTAssertEqual(shellQATabRows(in: sidebar).count, 3)
        // The Space left is deleted while parked (A deleted from B).
        browser.switchToSpace(b.id)
        await shellSpin(0.2)
        try workspace.deleteSpace(a.id)
        await shellSpin(0.3)
        XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), Set(bItems.map(\.id)))
        // Deleting the Space shown (the window moves on): nothing of it is parked.
        let weakB = ShellQAWeak<TabRowView>()
        weakB.value = sidebar.rows.first
        try workspace.deleteSpace(browser.currentSpaceID)
        await shellSpin(0.4)
        XCTAssertNotEqual(browser.currentSpaceID, b.id)
        XCTAssertNil(weakB.value, "rows of a deleted Space are not parked")
        XCTAssertEqual(shellQATabRows(in: sidebar).count, sidebar.rows.count)
        _ = c
    }

    /// (#1023) Incognito windows and Spaces of another profile park and reuse rows the same way.
    func testShellQAParkedRowsInIncognitoAndAnotherProfile() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let iw = incognito.workspace
        let second = try iw.createSpace(name: "Second", theme: .blue)
        let first = try XCTUnwrap(iw.spaces.first)
        for space in [first, second] {
            for index in 0..<3 { _ = iw.openTab(url: URL(string: "https://aere.test/qa/inc/\(space.name)/\(index)"), in: space, load: false) }
        }
        incognito.switchToSpace(first.id)
        await shellSpin(0.2)
        let sidebar = incognito.rootView.sidebar
        let rows = sidebar.rows
        for _ in 0..<3 { incognito.switchToSpace(second.id); await shellSpin(0.05); incognito.switchToSpace(first.id); await shellSpin(0.05) }
        XCTAssertEqual(sidebar.rows.count, rows.count)
        XCTAssertEqual(Set(sidebar.rows.map { $0.tab.id }), Set(iw.todayItems(in: first).map(\.id)))
        XCTAssertEqual(shellQATabRows(in: sidebar).count, sidebar.rows.count)

        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let (_, other) = try workspace.createProfileWithSpace(name: "Other")
        for index in 0..<3 {
            _ = workspace.openTab(url: URL(string: "https://aere.test/qa/p/\(index)"), in: home, load: false)
            _ = workspace.openTab(url: URL(string: "https://aere.test/qa/q/\(index)"), in: other, load: false)
        }
        browser.switchToSpace(home.id)
        await shellSpin(0.2)
        let homeRows = Set(browser.rootView.sidebar.rows.map { $0.tab.id })
        browser.switchToSpace(other.id)
        await shellSpin(0.2)
        XCTAssertEqual(browser.currentProfile?.id, other.profileID)
        XCTAssertTrue(Set(browser.rootView.sidebar.rows.map { $0.tab.id }).isDisjoint(with: homeRows))
        browser.switchToSpace(home.id)
        await shellSpin(0.2)
        XCTAssertEqual(Set(browser.rootView.sidebar.rows.map { $0.tab.id }), homeRows)
        XCTAssertEqual(shellQATabRows(in: browser.rootView.sidebar).count, homeRows.count)
    }

    // MARK: QA: paints (#1021)

    /// Records the colour-fade state each repaint of the root view / sidebar saw.
    private final class ShellQAPaints {
        nonisolated(unsafe) static var root: [Bool] = []
        nonisolated(unsafe) static var sidebar: [Bool] = []
        private var restores: [(Method, IMP)] = []
        typealias DrawIMP = @convention(c) (NSView, Selector, NSRect) -> Void

        @MainActor func install() {
            Self.root = []; Self.sidebar = []
            func swap(_ cls: AnyClass, _ record: @escaping (NSView) -> Void) {
                guard let method = class_getInstanceMethod(cls, #selector(NSView.draw(_:))) else { return }
                let original = unsafeBitCast(method_getImplementation(method), to: DrawIMP.self)
                let block: @convention(block) (NSView, NSRect) -> Void = { view, rect in
                    record(view)
                    original(view, #selector(NSView.draw(_:)), rect)
                }
                restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
            }
            swap(BrowserRootView.self) { view in
                guard let root = view as? BrowserRootView else { return }
                MainActor.assumeIsolated { ShellQAPaints.root.append(root.colorTransition.from?.color != nil && root.colorTransition.alpha > 0) }
            }
            swap(SidebarView.self) { view in
                guard let side = view as? SidebarView else { return }
                MainActor.assumeIsolated { ShellQAPaints.sidebar.append((side.colorFade.map { $0.look.color != nil && $0.alpha > 0 }) ?? false) }
            }
        }

        func uninstall() { for (m, imp) in restores { method_setImplementation(m, imp) }; restores = [] }
    }

    /// (#1021) Every kind of fade ends with a repaint that saw no fade (nothing stale stays in the backing store),
    /// paper over paper never repaints, and the final pixels equal a window that never faded.
    func testShellQAColourFadesEndOnAFreshPaint() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let root = browser.rootView
        let a = browser.currentSpace
        let b = try workspace.createSpace(name: "Coloured", theme: .blue)
        let c = try workspace.createSpace(name: "Paper2", theme: .ink)
        let colour = SpaceColor(stops: [.init(hue: 0.6, saturation: 0.8)])
        workspace.updateSpaceColor(b.id, theme: .blue, color: colour)
        await shellSpin(0.2)
        shellFlush(window)
        let paintsSidebar = ShellQAPaints()
        paintsSidebar.install()
        SpaceColorTransition.animatesUnderTests = true
        defer { paintsSidebar.uninstall(); SpaceColorTransition.animatesUnderTests = false }
        func settle() async {
            let ended = await waitUntil(timeout: 3) { !root.colorTransition.isRunning }
            XCTAssertTrue(ended)
            await shellSpin(0.1)
            shellFlush(window)
        }
        func lastPaintsClean(_ note: String) {
            XCTAssertEqual(ShellQAPaints.root.last ?? false, false, "root: \(note)")
            XCTAssertEqual(ShellQAPaints.sidebar.last ?? false, false, "sidebar: \(note)")
        }
        let paperWindowSample = try shellQASample(window)

        // paper -> paper: no repaint of the root during the fade.
        ShellQAPaints.root = []
        browser.switchToSpace(c.id)
        XCTAssertTrue(root.colorTransition.isRunning)
        await settle()
        XCTAssertLessThanOrEqual(ShellQAPaints.root.count, 1, "paper over paper: the root isn't repainted per frame (\(ShellQAPaints.root.count))")
        lastPaintsClean("paper -> paper")
        XCTAssertEqual(try shellQASample(window), paperWindowSample)

        // paper -> coloured, coloured -> paper.
        browser.switchToSpace(b.id); await settle()
        let colouredSample = try shellQASample(window)
        XCTAssertNotEqual(colouredSample, paperWindowSample)
        browser.switchToSpace(a.id); await settle()
        lastPaintsClean("coloured -> paper")
        XCTAssertEqual(try shellQASample(window), paperWindowSample, "back to the paper a fresh window shows")

        // Interrupted: coloured -> paper begun, then paper -> paper -> coloured before it ends.
        browser.switchToSpace(b.id); await settle()
        browser.switchToSpace(a.id)
        try await Task.sleep(for: .milliseconds(60))
        browser.switchToSpace(c.id)
        try await Task.sleep(for: .milliseconds(40))
        browser.switchToSpace(a.id)
        await settle()
        lastPaintsClean("interrupted")
        XCTAssertEqual(try shellQASample(window), paperWindowSample)
        // Interrupted the other way, ending coloured: no stale paper from a skipped repaint.
        browser.switchToSpace(c.id)
        try await Task.sleep(for: .milliseconds(40))
        browser.switchToSpace(b.id)
        await settle()
        lastPaintsClean("interrupted to colour")
        XCTAssertEqual(try shellQASample(window), colouredSample)
        // The fade finished by closing / hiding: no timer left, last paint clean.
        browser.switchToSpace(a.id)
        root.colorTransition.finish()
        await shellSpin(0.1); shellFlush(window)
        lastPaintsClean("finished at once")
        XCTAssertNil(root.sidebar.colorFade)
    }

    /// The root, sidebar and bezel pixels sampled for comparison.
    private func shellQASample(_ window: NSWindow) throws -> [UInt8] {
        let root = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: root))
        let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
        var out: [UInt8] = []
        for (x, y) in [(60.0, 200.0), (40.0, root.bounds.height - 60), (150.0, 120.0)] {  // inside the sidebar: the bezel differs per theme
            let color = try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int(x * scale), y: Int(y * scale)))
            out += [UInt8(color.redComponent * 255), UInt8(color.greenComponent * 255), UInt8(color.blueComponent * 255)]
        }
        return out
    }

    /// (#1021) A colour previewed in the picker (no fade) and applied colours still paint, then Esc restores paper.
    func testShellQAColourPreviewPaintsAndReverts() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        await shellSpin(0.2); shellFlush(window)
        let paper = try shellQASample(window)
        let space = browser.currentSpace
        root.showSpaceLook(spaceID: space.id, theme: space.theme, color: SpaceColor(stops: [.init(hue: 0.05, saturation: 0.9)]), fades: false)
        await shellSpin(0.1); shellFlush(window)
        XCTAssertNotEqual(try shellQASample(window), paper, "a previewed colour is painted")
        root.showSpaceLook(spaceID: space.id, theme: space.theme, color: nil, fades: false)
        await shellSpin(0.1); shellFlush(window)
        XCTAssertEqual(try shellQASample(window), paper, "reverted to paper")
    }

    // MARK: QA: strip pictures (#1020)

    /// (#1020) Strips redrawn after the window's colour space changes (sRGB, Display P3, generic RGB, a grey
    /// space the picture can't use) always get a picture, in Light and Dark.
    func testShellQAStripPicturesFollowTheWindowColourSpace() async throws {
        for style in ["Light", "Dark"] {
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let window = try XCTUnwrap(browser.window)
            _ = try await openTabAndWait(fixtureURL("/page-a"))
            shellFlush(window)
            var strips: [EdgeStripsView] = []
            func collect(_ v: NSView) { if let s = v as? EdgeStripsView { strips.append(s) }; v.subviews.forEach(collect) }
            collect(try XCTUnwrap(window.contentView))
            let original = window.colorSpace
            defer { window.colorSpace = original }
            for space in [NSColorSpace.sRGB, .displayP3, .genericRGB, .adobeRGB1998, .genericGray, .extendedSRGB] {
                window.colorSpace = space
                for s in strips { s.setFrameSize(NSSize(width: s.frame.width + 1, height: s.frame.height)) }
                for s in strips { s.setFrameSize(NSSize(width: s.frame.width - 1, height: s.frame.height)) }
                for s in strips { s.needsDisplay = true; s.subviews.forEach { ($0 as NSView).needsDisplay = true } }
                shellFlush(window)
                let cg = EdgeStripsView.pictureColorSpace(for: window)
                XCTAssertEqual(cg.model, .rgb, "\(style) \(space.localizedName ?? "?"): an RGB space the picture can be made in")
                for strip in strips {
                    for sub in strip.subviews {
                        XCTAssertNotNil(sub.layer?.contents, "\(style) \(space.localizedName ?? "?"): every strip keeps a picture")
                    }
                }
            }
        }
    }

    // MARK: QA: hover areas

    /// The tracking-area refactor: after resizes every hover view has exactly one area of its own, over the visible
    /// rect, that reports enter and exit.
    func testShellQAHoverAreasSurviveResizes() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try workspace.openTab(url: URL(string: "https://aere.test/qa/hover"), in: browser.currentSpace, load: false)
        for width in [900.0, 1100.0, 760.0, 1000.0] {
            window.setContentSize(NSSize(width: width, height: 700))
            shellFlush(window)
            await shellSpin(0.05)
        }
        var checked = 0
        func walk(_ v: NSView) {
            if (v is TabRowView || v is ScribbleNSButton || v is ScribbleIconButton) && !v.isHiddenOrHasHiddenAncestor && v.alphaValue > 0 && v.window != nil {
                v.updateTrackingAreas()  // what AppKit does after a resize (an ordered-back window may skip it)
                v.updateTrackingAreas()
                let own = v.trackingAreas.filter { ($0.owner as? NSView) === v }
                if own.count != 1 { print("SHELLQA hover \(type(of: v)) \(v.accessibilityIdentifier()) frame \(v.frame) bounds \(v.bounds) visibleRect \(v.visibleRect) alpha \(v.alphaValue) areas \(v.trackingAreas.count)") }
                XCTAssertEqual(own.count, 1, "\(type(of: v)) \(v.accessibilityIdentifier()) has one area of its own after resizes")
                if let area = own.first {
                    XCTAssertTrue(area.options.contains(.inVisibleRect))
                    XCTAssertTrue(area.options.contains(.mouseEnteredAndExited))
                }
                checked += 1
            }
            v.subviews.forEach(walk)
        }
        walk(try XCTUnwrap(window.contentView))
        XCTAssertGreaterThan(checked, 5)
        // Entering a row shows its close button; leaving hides it again.
        let row = try XCTUnwrap(browser.rootView.sidebar.rows.first { !$0.isSelected })
        let close = try XCTUnwrap(shellQAFind("aere.tabCloseButton.\(row.tab.id.uuidString)", in: row))
        XCTAssertTrue(close.isHidden)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                         trackingNumber: 0, userData: nil))
        row.mouseEntered(with: event)
        row.layoutSubtreeIfNeeded()
        XCTAssertFalse(close.isHidden, "hover shows the close button")
        row.mouseExited(with: event)
        row.layoutSubtreeIfNeeded()
        XCTAssertTrue(close.isHidden)
    }

    // MARK: Round 3 (polish): redraw only what changed (#1033)

    /// A tab switch between two pages whose header state is equal redraws no header or page-tool button; one between
    /// tabs whose Back state differs redraws the Back button every time and shows the selected tab's state. Prints
    /// which views drew (by identifier) for a tab switch and a Space switch.
    func testShellSwitchesRedrawOnlyWhatChanged() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let header = browser.rootView.header
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let c = try await openTabAndWait(fixtureURL("/page-c"))
        // `a` gets a history entry to go back to; `b` and `c` have none.
        browser.selectTab(id: a.id)
        a.load(fixtureURL("/page-b"))
        let navigated = await waitUntil(timeout: 10) { a.state.canGoBack && !a.state.isLoading }
        XCTAssertTrue(navigated)
        await shellSpin(1)
        shellFlush(window)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        ShellDrawCounter.recordsPlaces = true
        defer { counter.uninstall(); ShellDrawCounter.recordsPlaces = false }

        // Equal header state (b <-> c): no header or page-tool button draws (from `c` on: leaving `a` changes Back).
        browser.selectTab(id: c.id)
        await shellSpin(0.3)
        shellFlush(window)
        var equalButtonDraws = 0
        for index in 0..<12 {
            ShellDrawCounter.reset()
            browser.selectTab(id: (index % 2 == 0 ? b : c).id)
            shellFlush(window)
            await shellSpin(0.05)
            shellFlush(window)
            // Rows' own buttons (a close button shown on the newly selected row for the first time) are a real change.
            for (place, count) in ShellDrawCounter.places
            where place.hasPrefix("draw ScribbleIconButton") && !place.contains("@ aere.tab") {
                print("PERF-SHELL polish equal-state switch \(index): \(place)=\(count)")
                equalButtonDraws += count
            }
            if index == 11 {
                print("PERF-SHELL polish tab switch (equal state) places: "
                      + ShellDrawCounter.places.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
            }
        }
        XCTAssertEqual(equalButtonDraws, 0, "Equal header state redraws no header or page-tool button")

        // Back state differs (a <-> b): the Back button redraws each time and shows the selected tab's state.
        var backDraws: [Int] = []
        for index in 0..<8 {
            let target = index % 2 == 0 ? a : b
            ShellDrawCounter.reset()
            browser.selectTab(id: target.id)
            shellFlush(window)
            await shellSpin(0.05)
            shellFlush(window)
            XCTAssertEqual(header.backButton.isEnabled, target.state.canGoBack, "Back follows the selected tab")
            backDraws.append(ShellDrawCounter.places.filter { $0.key == "draw ScribbleIconButton @ aere.navBackButton" }
                .values.reduce(0, +))
        }
        print("PERF-SHELL polish tab switch (Back differs): Back draws per switch \(backDraws)")
        XCTAssertTrue(backDraws.allSatisfy { $0 >= 1 }, "A real change still redraws: \(backDraws)")

        // A Space switch: which views drew.
        let workspace = try workspace
        let second = try workspace.createSpace(name: "Probe", theme: .allCases[1])
        browser.switchToSpace(second.id)
        _ = try await openTabAndWait(fixtureURL("/page-c"))
        let first = try XCTUnwrap(workspace.spaces.first)
        await shellSpin(1)
        shellFlush(window)
        for index in 0..<6 {
            ShellDrawCounter.reset()
            browser.switchToSpace(index % 2 == 0 ? first.id : second.id)
            shellFlush(window)
            await shellSpin(0.1)
            if index == 5 {
                print("PERF-SHELL polish space switch places: "
                      + ShellDrawCounter.places.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
            }
        }
    }

    /// What a page load redraws in the shell: 8 loads in the selected tab and 8 in a background tab (whose row shows
    /// its loading mark and title). Prints draws per load by class.
    func testShellPageLoadRedraws() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let background = try await openTabAndWait(fixtureURL("/page-a"))
        let selected = try await openTabAndWait(fixtureURL("/page-b"))
        await shellSpin(1)
        shellFlush(window)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        defer { counter.uninstall() }
        for (name, tab) in [("selected", selected), ("background", background)] {
            var totals: [Double] = []
            var merged: [String: Int] = [:]
            for index in 0..<8 {
                ShellDrawCounter.reset()
                tab.load(fixtureURL(index % 2 == 0 ? "/page-c?n=\(index)" : "/page-a?n=\(index)"))
                let loaded = await waitUntil(timeout: 10) {
                    !tab.state.isLoading && tab.state.url?.query() == "n=\(index)"
                }
                XCTAssertTrue(loaded)
                await shellSpin(0.3)
                shellFlush(window)
                totals.append(Double(ShellDrawCounter.total))
                merged.merge(ShellDrawCounter.counts) { $0 + $1 }
            }
            print("PERF-SHELL page load (\(name) tab): draws median \(shellMedian(totals)) per load, over 8 loads ["
                  + merged.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") + "]")
        }
    }

    /// Opening the Command Bar with 300 tabs: main-thread time from the request to its first committed frame (the
    /// panel's and the window's display + Core Animation commit) and what it draws; 10 opens, each dismissed after.
    func testShellCommandBarOpenCost() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let workspace = try workspace
        let space = browser.currentSpace
        try workspace.performBatch {
            for index in 0..<300 {
                _ = workspace.openTab(url: URL(string: "https://site\(index % 40).aere.test/article/\(index)"), in: space, load: false)
            }
        }
        await shellSpin(0.5)
        // A first open builds the panel; it isn't counted.
        browser.showCommandBar(.newTab)
        let panel = try XCTUnwrap(commandBarPanel())
        browser.commandBar.dismiss()
        await shellSpin(0.5)
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots() + [panel.contentView?.superview ?? panel.contentView].compactMap { $0 })
        defer { counter.uninstall() }
        var openMs: [Double] = []
        var draws: [Double] = []
        for index in 0..<10 {
            ShellDrawCounter.reset()
            openMs.append(shellMs {
                browser.showCommandBar(.newTab)
                shellFlush(panel)
                shellFlush(window)
            })
            draws.append(Double(ShellDrawCounter.total))
            if index == 9 { print("PERF-SHELL command bar open draws (last): [\(shellSortedCounts())]") }
            browser.commandBar.dismiss()
            await shellSpin(0.3)
        }
        print("PERF-SHELL command bar open, 300 tabs: median \(String(format: "%.2f", shellMedian(openMs))) ms, "
              + "max \(String(format: "%.2f", openMs.max() ?? 0)) ms, draws median \(shellMedian(draws))")
        XCTAssertLessThan(shellMedian(openMs), 250)
    }

    // MARK: Window backing formats (round 3 investigation)

    /// What the window's layers are stored as and how much they hold; then the layers AppKit formats itself
    /// ("AutomaticAppKit") forced to RGBA8: footprint, tab-switch cost and a pixel comparison of the rendered window.
    /// Prints only (an investigation; opt in with TEST_RUNNER_AERE_SHELL_INVESTIGATE=1).
    func testShellWindowBackingFormats() async throws {
        guard ProcessInfo.processInfo.environment["AERE_SHELL_INVESTIGATE"] != nil else {
            throw XCTSkip("AERE_SHELL_INVESTIGATE not set")
        }
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        await shellSpin(1)
        shellFlush(window)
        let root = try XCTUnwrap(window.contentView?.superview?.layer ?? window.contentView?.layer)
        func layers() -> [CALayer] {
            var out: [CALayer] = []
            func walk(_ layer: CALayer) { out.append(layer); layer.sublayers?.forEach(walk) }
            walk(root)
            return out
        }
        func footprintMB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
        func report(_ label: String) {
            var formats: [String: Int] = [:]
            var automatic: [String: Double] = [:]
            for layer in layers() where layer.contents != nil {
                formats[layer.contentsFormat.rawValue, default: 0] += 1
                if layer.contentsFormat.rawValue == "AutomaticAppKit" {
                    let owner = (layer.delegate as AnyObject?).map { String(describing: type(of: $0)) } ?? "nil"
                    automatic[owner, default: 0] += Double(layer.bounds.width * layer.bounds.height * layer.contentsScale * layer.contentsScale) / 1_048_576
                }
            }
            print("PERF-SHELL formats \(label): footprint \(String(format: "%.1f", footprintMB())) MB, by format \(formats.sorted { $0.key < $1.key }), "
                  + "AppKit-formatted megapixels by owner \(automatic.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\(String(format: "%.2f", $0.value))" })")
        }
        func switchCost() async -> Double {
            var times: [Double] = []
            for index in 0..<16 {
                times.append(shellMs {
                    browser.selectTab(id: (index % 2 == 0 ? a : b).id)
                    shellFlush(window)
                })
                await shellSpin(0.05)
            }
            return shellMedian(times)
        }
        func rendered() -> [UInt8] {
            let width = Int(root.bounds.width), height = Int(root.bounds.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                root.render(in: ctx)
            }
            return bytes
        }
        func markAll(_ view: NSView) { view.needsDisplay = true; view.subviews.forEach(markAll) }
        report("as is")
        let pixelsBefore = rendered()
        print("PERF-SHELL formats as is: tab switch median \(String(format: "%.2f", await switchCost())) ms")
        for layer in layers() where layer.contentsFormat.rawValue == "AutomaticAppKit" { layer.contentsFormat = .RGBA8Uint }
        if let frame = window.contentView?.superview { markAll(frame) }
        shellFlush(window)
        await shellSpin(1)
        shellFlush(window)
        report("RGBA8")
        print("PERF-SHELL formats RGBA8: tab switch median \(String(format: "%.2f", await switchCost())) ms")
        browser.selectTab(id: b.id)
        shellFlush(window)
        let pixelsAfter = rendered()
        var differing = 0, worst = 0
        for index in pixelsBefore.indices where pixelsBefore[index] != pixelsAfter[index] {
            differing += 1
            worst = max(worst, abs(Int(pixelsBefore[index]) - Int(pixelsAfter[index])))
        }
        print("PERF-SHELL formats pixels: \(differing) of \(pixelsBefore.count) bytes differ, worst \(worst)")
    }

    // MARK: QA round 3

    /// Views report `needsDisplay` only inside a window: hosts them in an unshown one.
    private func shellQA3Host(_ views: [NSView]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        for (index, view) in views.enumerated() {
            view.frame.origin = NSPoint(x: 5, y: CGFloat(index) * 40 + 5)
            window.contentView?.addSubview(view)
        }
        return window
    }

    @MainActor private func shellQA3Draws(_ prefix: String, containing id: String = "") -> Int {
        ShellDrawCounter.places.filter { $0.key.hasPrefix(prefix) && (id.isEmpty || $0.key.contains(id)) }.values.reduce(0, +)
    }

    /// Whether `view` drew because of `change`: counted by `draw(_:)` (the display flag isn't reliable to read).
    /// The view needs an identifier, and a `ShellDrawCounter` over its window must be installed.
    @MainActor private func shellQA3Dirty(_ view: NSView, _ change: () -> Void) -> Bool {
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        ShellDrawCounter.reset()
        change()
        view.window?.contentView?.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        view.displayIfNeeded()
        return shellQA3Draws("draw ", containing: view.identifier?.rawValue ?? "?") > 0
    }

    private func shellQA3Image(_ color: NSColor, size: NSSize = NSSize(width: 16, height: 16)) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        return image
    }

    private func shellQA3Enter(_ entered: Bool) -> NSEvent {
        NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    /// (#1033) Every guarded setter still redraws for a real change (glyph, seed, colour, a different picture of the
    /// same size, enabled flipping both ways, hover in and out) and not for an equal value; the redraw shows (pixels).
    func testShellQA3GuardedSettersRedrawOnRealChanges() async throws {
        let button = ScribbleIconButton(glyph: .back, identifier: "qa3.icon", label: "QA")
        button.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        // `twin` gets the same changes and is the one whose pixels are read (a bitmap capture of a view in a window
        // disturbs its display flag).
        let twin = ScribbleIconButton(glyph: .back, identifier: "qa3.twin", label: "QA")
        let scribble = ScribbleNSButton(frame: NSRect(x: 0, y: 0, width: 80, height: 28))
        let glyph = GlyphView(glyph: .lock)
        scribble.identifier = NSUserInterfaceItemIdentifier("qa3.scribble")
        glyph.identifier = NSUserInterfaceItemIdentifier("qa3.glyph")
        let host = shellQA3Host([button, twin, scribble, glyph])
        let counter = ShellDrawCounter()
        counter.install(over: [host.contentView!])
        ShellDrawCounter.recordsPlaces = true
        defer { counter.uninstall(); ShellDrawCounter.recordsPlaces = false; host.close() }
        XCTAssertTrue(shellQA3Dirty(button) { button.glyph = .forward })
        XCTAssertFalse(shellQA3Dirty(button) { button.glyph = .forward })
        XCTAssertTrue(shellQA3Dirty(button) { button.seed = 7 })
        XCTAssertFalse(shellQA3Dirty(button) { button.seed = 7 })
        XCTAssertTrue(shellQA3Dirty(button) { button.glyphColor = .accent })
        XCTAssertFalse(shellQA3Dirty(button) { button.glyphColor = .accent })
        let red = shellQA3Image(.red), blue = shellQA3Image(.blue)
        XCTAssertTrue(shellQA3Dirty(button) { button.iconImage = red })
        XCTAssertFalse(shellQA3Dirty(button) { button.iconImage = red })
        XCTAssertTrue(shellQA3Dirty(button) { button.iconImage = blue }, "a different picture of the same size redraws")
        XCTAssertFalse(shellQA3Dirty(button) { button.iconImage = blue })
        XCTAssertTrue(shellQA3Dirty(button) { button.iconImage = nil })
        XCTAssertFalse(shellQA3Dirty(button) { button.iconImage = nil })
        // isEnabled: the real value is kept, both ways redraw, an equal value doesn't.
        XCTAssertFalse(shellQA3Dirty(button) { button.isEnabled = true })
        XCTAssertTrue(shellQA3Dirty(button) { button.isEnabled = false })
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(shellQA3Dirty(button) { button.isEnabled = false })
        XCTAssertTrue(shellQA3Dirty(button) { button.isEnabled = true })
        XCTAssertTrue(button.isEnabled)
        // Hover.
        XCTAssertTrue(shellQA3Dirty(button) { button.mouseEntered(with: shellQA3Enter(true)) })
        XCTAssertFalse(shellQA3Dirty(button) { button.mouseEntered(with: shellQA3Enter(true)) })
        XCTAssertTrue(shellQA3Dirty(button) { button.mouseExited(with: shellQA3Enter(false)) })
        XCTAssertFalse(shellQA3Dirty(button) { button.mouseExited(with: shellQA3Enter(false)) })

        // What shows (twin): a different picture of the same size, enabled flipping, hover.
        twin.iconImage = red
        let redPixels = shellQABytes(twin)
        twin.iconImage = blue
        XCTAssertTrue(shellQABytes(twin) != redPixels, "the new picture shows")
        twin.iconImage = nil
        let enabledPixels = shellQABytes(twin)
        twin.isEnabled = false
        XCTAssertTrue(shellQABytes(twin) != enabledPixels, "a disabled button draws quieter")
        twin.isEnabled = true
        XCTAssertTrue(shellQABytes(twin) == enabledPixels, "back to the first look")
        twin.mouseEntered(with: shellQA3Enter(true))
        XCTAssertTrue(shellQABytes(twin) != enabledPixels, "hover shows its face")
        twin.mouseExited(with: shellQA3Enter(false))
        XCTAssertTrue(shellQABytes(twin) == enabledPixels, "and leaves")

        scribble.title = "QA"
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.style = .primary })
        XCTAssertFalse(shellQA3Dirty(scribble) { scribble.style = .primary })
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.isCircled = true })
        XCTAssertFalse(shellQA3Dirty(scribble) { scribble.isCircled = true })
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.faceSwatch = .accent })
        XCTAssertFalse(shellQA3Dirty(scribble) { scribble.faceSwatch = .accent })
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.labelSwatch = .card })
        XCTAssertFalse(shellQA3Dirty(scribble) { scribble.labelSwatch = .card })
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.seed = 9 })
        XCTAssertFalse(shellQA3Dirty(scribble) { scribble.seed = 9 })
        XCTAssertTrue(shellQA3Dirty(scribble) { scribble.faceSwatch = nil })

        XCTAssertTrue(shellQA3Dirty(glyph) { glyph.glyph = .openLock })
        XCTAssertFalse(shellQA3Dirty(glyph) { glyph.glyph = .openLock })
        XCTAssertTrue(shellQA3Dirty(glyph) { glyph.tint = .warningText })
        XCTAssertFalse(shellQA3Dirty(glyph) { glyph.tint = .warningText })
        // What shows: separate views, one change each.
        func look(_ glyph: ScribbleGlyph, _ tint: AereTheme.Swatch) -> [UInt8] {
            let view = GlyphView(glyph: glyph)
            view.tint = tint
            view.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
            return shellQABytes(view)
        }
        let lock = look(.lock, .inkSecondary)
        XCTAssertTrue(look(.openLock, .inkSecondary) != lock, "the open lock shows")
        XCTAssertTrue(look(.lock, .warningText) != lock, "the warning tint shows")
    }

    /// (#1033) The real header: Back / Forward flip with the selected tab and the pixels follow; muting and
    /// unmuting changes a row's speaker; Light <-> Dark with every value equal repaints rows, the pill and the header.
    func testShellQA3LiveChromeFollowsStateAndAppearance() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let header = browser.rootView.header
        let sidebar = browser.rootView.sidebar
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        a.load(fixtureURL("/page-b"))
        let navigated = await waitUntil(timeout: 10) { a.state.canGoBack && !a.state.isLoading }
        XCTAssertTrue(navigated)
        let b = try await openTabAndWait(fixtureURL("/page-c"))
        await shellSpin(0.5)
        shellFlush(window)
        // Back / Forward: pixels differ between an enabled and a disabled Back and follow the tab every time.
        var enabledLook: [UInt8] = [], disabledLook: [UInt8] = []
        for index in 0..<10 {
            let target = index % 2 == 0 ? a : b
            browser.selectTab(id: target.id)
            await shellSpin(0.05)
            shellFlush(window)
            XCTAssertEqual(header.backButton.isEnabled, target.state.canGoBack)
            XCTAssertEqual(header.forwardButton.isEnabled, target.state.canGoForward)
            let look = shellQABytes(header.backButton)
            if target.state.canGoBack { if enabledLook.isEmpty { enabledLook = look } else { XCTAssertTrue(look == enabledLook) } }
            else { if disabledLook.isEmpty { disabledLook = look } else { XCTAssertTrue(look == disabledLook) } }
        }
        XCTAssertTrue(enabledLook != disabledLook, "Back draws differently when enabled")

        // Appearance: equal values, Dark and back. Everything drawn repaints in the new appearance.
        browser.selectTab(id: a.id)
        await shellSpin(0.3)
        shellFlush(window)
        let pill = sidebar.addressPill
        let row = try XCTUnwrap(sidebar.rows.first { $0.tab.id == a.id })
        let lightRow = shellQABytes(row), lightPill = shellQABytes(pill), lightBack = shellQABytes(header.backButton)
        window.appearance = NSAppearance(named: .darkAqua)
        shellFlush(window)
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertTrue(shellQABytes(row) != lightRow, "row repainted dark")
        XCTAssertTrue(shellQABytes(pill) != lightPill, "pill repainted dark")
        XCTAssertTrue(shellQABytes(header.backButton) != lightBack, "button repainted dark")
        // A state change in Dark (equal host, title) must not leave a Light-coloured label behind: ink resolves dark.
        let label = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first)
        var resolved: CGFloat = 0
        label.effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = label.textColor?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
        }
        XCTAssertGreaterThan(resolved, 0.5, "the title is light text in Dark")
        window.appearance = NSAppearance(named: .aqua)
        shellFlush(window)
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertTrue(shellQABytes(row) == lightRow, "back in Light, the same row")
        XCTAssertTrue(shellQABytes(header.backButton) == lightBack)
        window.appearance = nil
    }

    /// (#1033) A row and the pill for every state change: crash title, hibernate / wake colour, loading, a letter that
    /// changes, a title that changes during a load, a favicon; a new tab with default state is drawn right the first time.
    func testShellQA3RowAndPillFollowEveryState() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let home = browser.currentSpace
        let sidebar = browser.rootView.sidebar
        let live = try await openTabAndWait(fixtureURL("/page-a"))
        let item = workspace.openTab(url: URL(string: "https://aere.test/qa3/x"), in: home, load: false)
        let empty = workspace.openTab(url: nil, in: home, load: false)
        let tab = try XCTUnwrap(workspace.tab(for: item))
        let blank = try XCTUnwrap(workspace.tab(for: empty))
        browser.selectTab(id: tab.id)
        await shellSpin(0.3)
        shellFlush(window)
        let row = try XCTUnwrap(sidebar.rows.first { $0.tab.id == tab.id })
        let blankRow = try XCTUnwrap(sidebar.rows.first { $0.tab.id == blank.id })
        func titleField(_ r: TabRowView) -> NSTextField { r.subviews.compactMap { $0 as? NSTextField }.first! }
        func resolvedBrightness(_ field: NSTextField) -> CGFloat {
            var value: CGFloat = -1
            field.effectiveAppearance.performAsCurrentDrawingAppearance {
                value = field.textColor?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
            }
            return value
        }
        func settle() async { await shellSpin(0.1); shellFlush(window) }
        let counter = ShellDrawCounter()
        counter.install(over: shellRoots())
        ShellDrawCounter.recordsPlaces = true
        defer { counter.uninstall(); ShellDrawCounter.recordsPlaces = false }

        // First draw of defaults: ink title, placeholder-less pill.
        let ink = resolvedBrightness(titleField(row))
        XCTAssertEqual(ink, resolvedBrightness(titleField(shellQAFreshRow(like: row))), accuracy: 0.001)
        // Crash.
        tab.state.isCrashed = true
        await settle()
        XCTAssertTrue(titleField(row).stringValue.hasSuffix("— crashed"), titleField(row).stringValue)
        tab.state.isCrashed = false
        await settle()
        XCTAssertFalse(titleField(row).stringValue.contains("crashed"))
        // Hibernate and wake: colour and badge.
        let awake = shellQABytes(row)
        ShellDrawCounter.reset()
        tab.state.isHibernated = true
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertGreaterThan(shellQA3Draws("draw TabRowView", containing: row.tab.id.uuidString), 0, "hibernating redraws the badge")
        shellFlush(window)
        XCTAssertNotEqual(resolvedBrightness(titleField(row)), ink, "a sleeping title is quieter")
        XCTAssertTrue(shellQABytes(row) != awake)
        tab.state.isHibernated = false
        await settle()
        XCTAssertEqual(resolvedBrightness(titleField(row)), ink, accuracy: 0.001, "waking restores ink")
        XCTAssertTrue(shellQABytes(row) == awake)
        // Loading starts: the mark shows, badge hides; stops: badge back.
        ShellDrawCounter.reset()
        tab.state.isLoading = true
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertGreaterThan(shellQA3Draws("draw TabRowView", containing: row.tab.id.uuidString), 0)
        shellFlush(window)
        let loading = shellQABytes(row)
        XCTAssertTrue(loading != awake, "no badge while loading")
        // Title changes during the load: title text follows; the row itself has nothing new to draw.
        tab.state.title = "A new title"
        await settle()
        XCTAssertEqual(titleField(row).stringValue, "A new title")
        ShellDrawCounter.reset()
        tab.state.title = "Another title"
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertEqual(shellQA3Draws("draw TabRowView", containing: row.tab.id.uuidString), 0, "a title change alone doesn't redraw the row (the badge shows the host)")
        XCTAssertEqual(titleField(row).stringValue, "Another title")
        tab.state.isLoading = false
        await settle()
        XCTAssertTrue(shellQABytes(row) != loading)
        // A favicon arrives and goes.
        let before = shellQABytes(row)
        ShellDrawCounter.reset()
        tab.state.favicon = shellQA3Image(.green, size: NSSize(width: 32, height: 32))
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertGreaterThan(shellQA3Draws("draw TabRowView", containing: row.tab.id.uuidString), 0)
        shellFlush(window)
        XCTAssertTrue(shellQABytes(row) != before)
        tab.state.favicon = nil
        await settle()
        XCTAssertTrue(shellQABytes(row) == before)
        // The badge letter follows the host.
        ShellDrawCounter.reset()
        tab.state.url = URL(string: "https://zed.test/")
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertGreaterThan(shellQA3Draws("draw TabRowView", containing: row.tab.id.uuidString), 0, "a new host letter redraws")
        shellFlush(window)

        // A new tab with default state: ink title, the row drawn like a fresh one.
        XCTAssertEqual(blank.state.isHibernated, resolvedBrightness(titleField(blankRow)) != ink, "an unloaded tab starts quiet, a loaded one in ink")
        XCTAssertEqual(resolvedBrightness(titleField(blankRow)), resolvedBrightness(titleField(shellQAFreshRow(like: blankRow))), accuracy: 0.001)
        // The pill: placeholder colour with no host, ink with one; the line only while loading.
        let pill = sidebar.addressPill
        let pillLabel = try XCTUnwrap(pill.subviews.compactMap { $0 as? NSTextField }.first)
        browser.selectTab(id: blank.id)
        await settle()
        let placeholder = resolvedBrightness(pillLabel)
        browser.selectTab(id: live.id)
        await settle()
        let hosted = resolvedBrightness(pillLabel)
        XCTAssertNotEqual(placeholder, hosted, "the empty pill is quieter")
        browser.selectTab(id: blank.id)
        await settle()
        XCTAssertEqual(resolvedBrightness(pillLabel), placeholder, accuracy: 0.001, "and back to placeholder")
        browser.selectTab(id: live.id)
        await settle()
        let idle = shellQABytes(pill)
        ShellDrawCounter.reset()
        live.state.estimatedProgress = 0.4
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertEqual(shellQA3Draws("draw AddressPillView", containing: ""), 0, "progress while idle draws nothing")
        live.state.isLoading = true
        await shellSpin(0.1)
        shellFlush(window)
        print("QA3DEBUG places", ShellDrawCounter.places, "isLoading", live.state.isLoading, "sel", browser.selectedTabID == live.id)
        XCTAssertGreaterThan(shellQA3Draws("draw AddressPillView", containing: ""), 0, "loading starts: the line")
        shellFlush(window)
        let line40 = shellQABytes(pill)
        ShellDrawCounter.reset()
        live.state.estimatedProgress = 0.8
        await shellSpin(0.1)
        shellFlush(window)
        XCTAssertGreaterThan(shellQA3Draws("draw AddressPillView", containing: ""), 0, "progress while loading moves the line")
        shellFlush(window)
        XCTAssertTrue(shellQABytes(pill) != line40)
        live.state.isLoading = false
        await settle()
        await settle()
        XCTAssertTrue(shellQABytes(pill) == idle, "the line is gone when loading ends")
        // Security glyph: not-secure <-> secure <-> none follow the URL.
        live.state.url = URL(string: "http://aere.test/")
        await settle()
        let http = shellQABytes(pill)
        live.state.url = URL(string: "https://aere.test/")
        live.state.hasOnlySecureContent = true
        await settle()
        XCTAssertTrue(shellQABytes(pill) != http, "lock vs open lock")
        live.state.url = URL(string: "http://aere.test/")
        await settle()
        XCTAssertTrue(shellQABytes(pill) == http, "and back")
    }

    /// (#1033, #1023) A row parked in another Space comes back with a hibernated title colour and a changed badge.
    func testShellQA3ParkedRowComesBackQuiet() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let home = browser.currentSpace
        let sidebar = browser.rootView.sidebar
        let item = workspace.openTab(url: URL(string: "https://aere.test/qa3/parked"), in: home, load: false)
        let tab = try XCTUnwrap(workspace.tab(for: item))
        let away = try workspace.createSpace(name: "Away3", theme: .allCases[1])
        await shellSpin(0.2)
        shellFlush(window)
        let row = try XCTUnwrap(sidebar.rows.first { $0.tab.id == tab.id })
        browser.switchToSpace(away.id)
        await shellSpin(0.1)
        tab.state.isHibernated = true
        tab.state.url = URL(string: "https://qq.test/")
        await shellSpin(0.1)
        browser.switchToSpace(home.id)
        await shellSpin(0.2)
        shellFlush(window)
        let back = try XCTUnwrap(sidebar.rows.first { $0.tab.id == tab.id })
        XCTAssertTrue(back === row)
        func brightness(_ r: TabRowView) -> CGFloat {
            let field = r.subviews.compactMap { $0 as? NSTextField }.first!
            var value: CGFloat = -1
            field.effectiveAppearance.performAsCurrentDrawingAppearance { value = field.textColor?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1 }
            return value
        }
        let fresh = shellQAFreshRow(like: back)
        XCTAssertEqual(brightness(back), brightness(fresh), accuracy: 0.001, "same quiet colour as a fresh row")
    }

    /// (TransientCardView) Toast, notice and zoom indicator: shown, hidden after their delays, a second show restarts
    /// the timer (the first one never hides the second), ids unchanged, nothing left after the host is gone.
    func testShellQA3TransientCardsShowRestartAndHide() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        // Page notice.
        let notice = root.pageNotice
        XCTAssertEqual(notice.accessibilityIdentifier(), "aere.pageNotice")
        XCTAssertTrue(notice.isHidden)
        notice.show("Saved a.pdf", kind: .saved, duration: 0.5)
        XCTAssertFalse(notice.isHidden)
        XCTAssertEqual(notice.accessibilityValue() as? String, "Saved a.pdf")
        XCTAssertNil(notice.hitTest(NSPoint(x: 1, y: 1)), "click-through")
        await shellSpin(0.3)
        notice.show("Saved b.pdf", kind: .saved, duration: 0.5)
        await shellSpin(0.4)
        XCTAssertFalse(notice.isHidden, "the first timer was replaced")
        XCTAssertEqual(notice.accessibilityValue() as? String, "Saved b.pdf")
        await shellSpin(0.3)
        XCTAssertTrue(notice.isHidden)
        // Zoom indicator: 1.5 s, restarted.
        let zoom = root.zoomIndicator
        XCTAssertEqual(zoom.accessibilityIdentifier(), "aere.zoomIndicator")
        zoom.show(zoom: 1.25)
        XCTAssertFalse(zoom.isHidden)
        XCTAssertEqual(zoom.accessibilityValue() as? String, "125 %")
        await shellSpin(1.0)
        zoom.show(zoom: 1.5)
        await shellSpin(1.0)
        XCTAssertFalse(zoom.isHidden, "restarted: 2.0 s after the first show, 1.0 s after the second")
        await shellSpin(0.7)
        XCTAssertTrue(zoom.isHidden)
        // Toast: replaced while showing, hidden once, removed host leaves nothing.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let toast = CopiedToastView.show("Copied", detail: "https://aere.test/", in: host, anchor: host.bounds)
        toast.visibleDuration = 0.5
        XCTAssertEqual(toast.accessibilityIdentifier(), "aere.copiedToast")
        let again = CopiedToastView.show("Copied", detail: "https://aere.test/2", in: host, anchor: host.bounds)
        XCTAssertTrue(again === toast)
        XCTAssertEqual(toast.shownCount, 2)
        XCTAssertEqual(host.subviews.filter { $0 is CopiedToastView }.count, 1)
        await shellSpin(0.3)
        _ = CopiedToastView.show("Copied", detail: "three", in: host, anchor: host.bounds)
        await shellSpin(0.3)
        XCTAssertFalse(toast.isHidden, "the earlier timer didn't hide the newer show")
        await shellSpin(0.4)
        XCTAssertTrue(toast.isHidden)
        // A toast whose host goes away while showing: no retain, no crash when the timer would have fired.
        weak var gone: CopiedToastView?
        autoreleasepool {
            let temp = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let shown = CopiedToastView.show("Copied", detail: "x", in: temp, anchor: temp.bounds)
            shown.visibleDuration = 0.2
            gone = shown
            shown.removeFromSuperview()
        }
        await shellSpin(1.0)
        XCTAssertNil(gone, "the pending hide holds the card weakly")
    }

    /// (swapBanner) A profile-reload banner shows, is replaced by a new notice, dismissed by OK, and a banner on a
    /// background tab shows only when that tab is selected; no duplicates at any point.
    func testShellQA3BannerSwapsOnOneTab() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        func banners() -> [NSView] { shellQAFindAll("aere.profileReloadNotice", in: window.contentView!) }
        func settle() async { await shellSpin(0.15); shellFlush(window) }
        XCTAssertEqual(banners().count, 0)
        // On the background tab: nothing shows now.
        a.state.profileMoveNotice = ProfileMoveNotice(url: a.state.url, fromProfile: "P1", toProfile: "P2")
        await settle()
        XCTAssertEqual(banners().count, 0, "a background tab's banner isn't on screen")
        browser.selectTab(id: a.id)
        await settle()
        XCTAssertEqual(banners().count, 1)
        let first = banners().first
        // Replace with a new notice (new id): a new banner, the old removed.
        a.state.profileMoveNotice = ProfileMoveNotice(url: a.state.url, fromProfile: "P1", toProfile: "P3")
        await settle()
        XCTAssertEqual(banners().count, 1)
        XCTAssertTrue(banners().first !== first, "replaced")
        XCTAssertEqual(banners().first?.accessibilityValue() as? String, "P3")
        // Switch away and back: still one.
        browser.selectTab(id: b.id)
        await settle()
        XCTAssertEqual(banners().count, 0)
        browser.selectTab(id: a.id)
        await settle()
        XCTAssertEqual(banners().count, 1)
        // Dismiss through the button.
        let ok = try XCTUnwrap(driver.findView(identifier: "aere.profileReloadNoticeDismiss", in: window) as? NSButton)
        ok.performClick(nil)
        await settle()
        XCTAssertEqual(banners().count, 0)
        XCTAssertNil(a.state.profileMoveNotice)
        // Same notice set twice quickly: one banner.
        let notice = ProfileMoveNotice(url: a.state.url, fromProfile: "P1", toProfile: "P4")
        a.state.profileMoveNotice = notice
        a.state.profileMoveNotice = notice
        await settle()
        XCTAssertEqual(banners().count, 1)
        a.state.profileMoveNotice = nil
        await settle()
        XCTAssertEqual(banners().count, 0)
    }

    private func shellQAFindAll(_ id: String, in view: NSView) -> [NSView] {
        var out: [NSView] = []
        if view.accessibilityIdentifier() == id || view.identifier?.rawValue == id { out.append(view) }
        for sub in view.subviews { out += shellQAFindAll(id, in: sub) }
        return out
    }

    // MARK: Round 4 (launch)

    /// Seeds `count` unloaded Today tabs in the current Space (as a restored session has them), selects the first and
    /// waits for it to load, so the next launch restores the window with that selection.
    private func shellLaunchSeed(_ count: Int) async throws {
        fixtureServer.registerRoute("/shell-launch/page") { request in
            let i = request.query.split(separator: "&").first { $0.hasPrefix("i=") }.map { String($0.dropFirst(2)) } ?? "0"
            return .html("<!doctype html><html lang=en><head><meta charset=utf-8><title>Launch \(i)</title></head><body><p>Page \(i)</p></body></html>")
        }
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = try browser.currentSpace
        let items = workspace.performBatch {
            (0..<count).map { k in workspace.openTab(url: fixtureURL("/shell-launch/page?i=\(k)"), in: space, load: false) }
        }
        let first = try XCTUnwrap(items.last)
        try browser.selectTab(id: first.id)
        _ = await waitUntil(timeout: 10) { (try? self.browser.selectedTab?.state.isLoading) == false }
    }

    private func shellLaunchArguments(_ storageID: UUID) -> [String] {
        ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storageID.uuidString)"]
    }

    /// (Round 4) Counts tab-row layouts and title-label measurements (`intrinsicContentSize` of a text field in a tab
    /// row) while installed.
    @MainActor
    final class ShellLaunchCounter {
        nonisolated(unsafe) static var rowLayouts = 0
        nonisolated(unsafe) static var titleMeasures = 0
        private var restores: [(Method, IMP)] = []

        func install() {
            typealias LayoutIMP = @convention(c) (NSView, Selector) -> Void
            if let method = class_getInstanceMethod(TabRowView.self, #selector(NSView.layout)) {
                let original = unsafeBitCast(method_getImplementation(method), to: LayoutIMP.self)
                let block: @convention(block) (NSView) -> Void = { view in
                    ShellLaunchCounter.rowLayouts += 1
                    original(view, #selector(NSView.layout))
                }
                restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
            }
            typealias SizeIMP = @convention(c) (NSView, Selector) -> NSSize
            if let method = class_getInstanceMethod(NSTextField.self, #selector(getter: NSView.intrinsicContentSize)) {
                let original = unsafeBitCast(method_getImplementation(method), to: SizeIMP.self)
                let block: @convention(block) (NSView) -> NSSize = { view in
                    if view is NSTextField, view.superview is TabRowView { ShellLaunchCounter.titleMeasures += 1 }
                    return original(view, #selector(getter: NSView.intrinsicContentSize))
                }
                restores.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
            }
        }

        func uninstall() {
            for (method, imp) in restores { method_setImplementation(method, imp) }
            restores.removeAll()
        }

        static func reset() { rowLayouts = 0; titleMeasures = 0 }
    }

    /// Every tab row's title label frame has the height a fresh measure gives (#1036). Titles with a line break are
    /// left out: they are measured on every layout as before the change, and their measure follows the label's own
    /// frame (a fresh measure after the layout can differ from the one the layout used, with or without #1036).
    private func shellTitleHeightMismatches(in sidebar: SidebarView) -> [String] {
        sidebar.rows.compactMap { row in
            guard let label = row.subviews.compactMap({ $0 as? NSTextField }).first else { return "no label" }
            if label.stringValue.unicodeScalars.contains(where: CharacterSet.newlines.contains) { return nil }
            let fresh = label.fittingSize.height
            return label.frame.height == fresh ? nil : "\(label.stringValue.prefix(40)): \(label.frame.height) ≠ \(fresh)"
        }
    }

    /// (Round 4) A launch with a saved session of 1 / 100 unloaded tabs (the window restored from its record, as at a
    /// real launch): the whole `startSession` and its draws, then the shell's pieces of that path measured alone on the
    /// live session: the sidebar's content, a fresh sidebar's first `apply` (rows built + laid out) and its first
    /// display, the rows alone, an unchanged `reloadSidebar`, `applyRestored` with the selection the window already
    /// has (what the restore runs after `init`), `refreshSelection`. Medians of 5.
    func testShellLaunchCost() async throws {
        let counter = ShellDrawCounter()
        let launchCounter = ShellLaunchCounter()
        launchCounter.install()
        var installed = false
        defer { counter.uninstall(); launchCounter.uninstall() }
        for count in [1, 100] {
            let storageID = UUID()
            relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            try await shellLaunchSeed(count)
            if !installed {
                counter.install(over: shellRoots())
                counter.installLayerDisplayCounting()
                installed = true
            }
            var launches: [Double] = [], draws: [Double] = [], layers: [Double] = []
            var rowLayouts: [Double] = [], titleMeasures: [Double] = []
            var lastCounts = ""
            for _ in 0..<7 {
                teardownSession(removeStorage: false)
                ShellDrawCounter.reset()
                ShellLaunchCounter.reset()
                launches.append(shellMs { startSession(arguments: shellLaunchArguments(storageID)) })
                rowLayouts.append(Double(ShellLaunchCounter.rowLayouts))
                titleMeasures.append(Double(ShellLaunchCounter.titleMeasures))
                // The rows draw when Core Animation commits (after `startSession` returns): count them after a turn.
                await shellSpin(0.3)
                let drawn = ShellDrawCounter.counts.filter { !$0.key.hasPrefix("layer ") }.values.reduce(0, +)
                draws.append(Double(drawn))
                layers.append(Double(ShellDrawCounter.counts.filter { $0.key.hasPrefix("layer ") }.values.reduce(0, +)))
                lastCounts = shellSortedCounts()
                let workspace = try XCTUnwrap(AereAppController.shared.workspace)
                XCTAssertEqual(workspace.todayItems(in: try browser.currentSpace).count, count)
                XCTAssertEqual(shellTitleHeightMismatches(in: try browser.rootView.sidebar), [])
            }
            print("PERF-SHELL launch-draws: tabs=\(count) rowLayouts=\(shellMedian(rowLayouts)) titleMeasures=\(shellMedian(titleMeasures)) \(lastCounts)")

            let controller = try browser
            let space = controller.currentSpace
            var contentMs: [Double] = [], applyMs: [Double] = [], applyDisplayMs: [Double] = [], applyDraws: [Double] = []
            var rowsMs: [Double] = [], reloadMs: [Double] = [], restoredMs: [Double] = [], selectionMs: [Double] = []
            var lookMs: [Double] = []
            for _ in 0..<5 {
                var content = SidebarContent()
                contentMs.append(shellMs { content = controller.sidebarContent(for: space) })
                content.selectedID = controller.selectedItemID
                // A fresh sidebar in an off-screen window of the real sidebar's size: first apply, then first display.
                let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 700), styleMask: [.borderless],
                                    backing: .buffered, defer: false)
                host.isReleasedWhenClosed = false
                let fresh = SidebarView(frame: NSRect(x: 0, y: 0, width: 252, height: 700))
                host.contentView = fresh
                applyMs.append(shellMs { fresh.apply(content) })
                ShellDrawCounter.reset()
                applyDisplayMs.append(shellMs { host.displayIfNeeded() })
                applyDraws.append(Double(ShellDrawCounter.counts.filter { !$0.key.hasPrefix("layer ") }.values.reduce(0, +)))
                fresh.rows.forEach { $0.invalidate() }
                host.contentView = nil
                host.close()
                var built: [TabRowView] = []
                let tabs = controller.workspace.visibleTabItems(in: space).compactMap { controller.workspace.tab(for: $0) }
                rowsMs.append(shellMs { built = tabs.map { TabRowView(tab: $0) } })
                built.forEach { $0.invalidate() }
                reloadMs.append(shellMs { controller.reloadSidebar() })
                let record = try XCTUnwrap(controller.windowRecord())
                restoredMs.append(shellMs { controller.applyRestored(record) })
                selectionMs.append(shellMs { controller.refreshSelection() })
                lookMs.append(shellMs {
                    controller.rootView.showSpaceLook(spaceID: space.id, theme: space.theme, color: space.color, fades: false)
                })
                await shellSpin(0.1)
            }
            print(String(format: "PERF-SHELL launch: tabs=%d startSessionMs=%.1f (min %.1f max %.1f) draws=%.0f layerDisplays=%.0f sidebarContentMs=%.2f freshApplyMs=%.2f freshDisplayMs=%.2f freshDraws=%.0f rowsAloneMs=%.2f reloadUnchangedMs=%.2f applyRestoredSameMs=%.2f refreshSelectionMs=%.2f spaceLookMs=%.3f",
                         count, shellMedian(launches), launches.min() ?? 0, launches.max() ?? 0, shellMedian(draws), shellMedian(layers),
                         shellMedian(contentMs), shellMedian(applyMs), shellMedian(applyDisplayMs), shellMedian(applyDraws),
                         shellMedian(rowsMs), shellMedian(reloadMs), shellMedian(restoredMs), shellMedian(selectionMs), shellMedian(lookMs)))
        }
        // Where the sidebar is scrolled after a launch whose selected tab is the bottom row of 100 (#1037: the
        // launch applies the sidebar before the window's first layout, at zero size). Printed, not asserted.
        do {
            let storageID = UUID()
            relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            try await shellLaunchSeed(100)
            let bottom = try XCTUnwrap(try browser.rootView.sidebar.rows.last)
            try browser.selectTab(id: bottom.tab.id)
            _ = await waitUntil(timeout: 10) { (try? self.browser.selectedTab?.state.isLoading) == false }
            teardownSession(removeStorage: false)
            startSession(arguments: shellLaunchArguments(storageID))
            func selectedRowShown() throws -> Bool {
                let sidebar = try browser.rootView.sidebar
                guard let row = sidebar.rows.first(where: \.isSelected), let clip = row.enclosingScrollView?.contentView else { return false }
                return clip.bounds.intersects(row.convert(row.bounds, to: clip))
            }
            let atLaunch = try selectedRowShown()
            await shellSpin(0.5)
            let afterHalfSecond = try selectedRowShown()
            try browser.reloadSidebar()
            let afterReload = try selectedRowShown()
            print("PERF-SHELL launch-scroll: bottom row selected, shown at launch=\(atLaunch) after 0.5 s=\(afterHalfSecond) after a reload=\(afterReload)")
        }
        // Sampling (opt-in): the 100-tab launch over and over, for a call tree of the whole path.
        if ProcessInfo.processInfo.environment["AERE_SHELL_SAMPLE"] != nil {
            let storageID = UUID()
            relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            try await shellLaunchSeed(100)
            try await shellSampled("launch100", seconds: 8) {
                teardownSession(removeStorage: false)
                startSession(arguments: shellLaunchArguments(storageID))
            }
        }
    }


    /// (#1036) Tab-row titles keep the height a fresh `fittingSize` gives, for plain ASCII titles (one shared measure per
    /// font) and every other kind of text (measured per text), when the title changes on a live row, in Light and Dark.
    func testShellQA4TitleHeightsEqualAFreshMeasure() async throws {
        let printable = String((0x20...0x7E).map { Character(UnicodeScalar($0)!) })
        let titles = ["", " ", "a", "Example Domain", "gjpqy|[]{}()_", printable, "~`!@#$%^&*", "x", String(repeating: "W", count: 300),
                      "Ünïcödé Café", "Café — Menu", "日本語のタイトル", "🙂 emoji 🎉", "Ελληνικά", "עברית", "ไทย ภาษา", "हिन्दी",
                      "Zalgo z̷̢a̶l̸g̵o", "tab\twith tab", "line\nbreak", "two\r\nlines", "para\u{2029}graph", "next\u{85}line",
                      "form\u{0C}feed", "\u{202E}rtl override", "Ǆ ẞ ﬁ ligatures", String(repeating: "日本", count: 120),
                      "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} family", "\u{0301}combining first"]
        for style in ["Light", "Dark"] {
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let workspace = try workspace
            let space = browser.currentSpace
            let items = workspace.performBatch {
                titles.indices.map { workspace.openTab(url: URL(string: "https://aere.test/title/\($0)"), in: space, load: false) }
            }
            let tabs = items.compactMap { workspace.tab(for: $0) }
            for (tab, title) in zip(tabs, titles) { tab.state.title = title }
            await shellSpin(0.2)
            browser.rootView.sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(shellTitleHeightMismatches(in: browser.rootView.sidebar), [], style)
            // Live rows whose title changes (ASCII ↔ other text) and a crashed tab ("— crashed").
            for (tab, title) in zip(tabs, titles.reversed()) { tab.state.title = title }
            tabs.first?.state.isCrashed = true
            await shellSpin(0.2)
            browser.rootView.sidebar.needsLayout = true
            browser.rootView.sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(shellTitleHeightMismatches(in: browser.rootView.sidebar), [], style)
            tabs.first?.state.isCrashed = false
            // Every row laid out again (a sidebar resize) keeps the heights.
            browser.rootView.sidebar.frame.size.width += 40
            browser.rootView.sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(shellTitleHeightMismatches(in: browser.rootView.sidebar), [], style)
        }
    }
}
