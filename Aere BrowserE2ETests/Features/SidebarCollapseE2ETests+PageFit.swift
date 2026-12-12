@testable import Aere_Browser
import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import WebKit
import XCTest

/// PageFit: scenarios and helpers of SidebarCollapseE2ETests, moved from PageFitSmokeE2ETests.swift.
@MainActor
extension SidebarCollapseE2ETests {

    func scenarioPageFollowsTheCardWhenTheSidebarCollapsesAndReturnsWithTheRealAnimation() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openProbe()
        try await assertFits(tab, "initial")
        await saveComposedSnapshot(window: window, "pagefit-expanded-initial")

        // The real app animates the collapse (BrowserWindowController.toggleSidebar passes animated: true).
        browser.rootView.setSidebarCollapsed(true, animated: true)
        await restAfterAnimation(browser.rootView)
        await saveComposedSnapshot(window: window, "pagefit-collapsed")
        try await assertFits(tab, "collapsed")

        browser.rootView.setSidebarCollapsed(false, animated: true)
        await restAfterAnimation(browser.rootView)
        await saveComposedSnapshot(window: window, "pagefit-expanded")
        try await assertFits(tab, "expanded again")

        browser.rootView.setSidebarCollapsed(true, animated: false)
        try await assertFits(tab, "collapsed, not animated")
        browser.rootView.setSidebarCollapsed(false, animated: false)
        try await assertFits(tab, "expanded, not animated")
    }

    func scenarioPageFollowsTheCardWhenTheWindowIsResized() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        window.setContentSize(NSSize(width: 1100, height: 760))
        let tab = try await openProbe()
        try await assertFits(tab, "initial")
        window.setContentSize(NSSize(width: 1500, height: 900))
        try await assertFits(tab, "bigger")
        window.setContentSize(NSSize(width: 820, height: 620))
        try await assertFits(tab, "smaller")
        await saveComposedSnapshot(window: window, "pagefit-resized-small")
        browser.rootView.setSidebarCollapsed(true, animated: true)
        await restAfterAnimation(browser.rootView)
        window.setContentSize(NSSize(width: 1300, height: 800))
        try await assertFits(tab, "collapsed then bigger")
        browser.rootView.setSidebarCollapsed(false, animated: true)
        await restAfterAnimation(browser.rootView)
        try await assertFits(tab, "expanded after resize")
    }

    func scenarioPageFollowsTheCardWithoutAnimationAndInSplitView() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        window.setContentSize(NSSize(width: 1200, height: 800))
        let tab = try await openProbe()
        // (Collapsing, the old compact mode's layout, is covered by the animated case above; here: no animation.)
        browser.rootView.setSidebarCollapsed(true, animated: false)
        await restAfterAnimation(browser.rootView)
        try await assertFits(tab, "collapsed, no animation")
        browser.rootView.setSidebarCollapsed(false, animated: false)
        await restAfterAnimation(browser.rootView)
        try await assertFits(tab, "expanded, no animation")

        // Split View: add a second tab, check both panes, then dissolve it.
        let other = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: tab.id)
        XCTAssertTrue(browser.addToSplit(other.id))
        await restAfterAnimation(browser.rootView)
        let webA = try webView(of: tab), webB = try webView(of: other)
        func checkPanes(_ label: String) async throws {
            for (name, web) in [("A", webA), ("B", webB)] {
                let ok = await waitUntilAsync(timeout: 6) {
                    guard let pane = web.superview else { return false }
                    web.window?.contentView?.layoutSubtreeIfNeeded()
                    let inner = try? await self.driver.evaluateJavaScript("innerWidth", in: web) as? Double
                    return web.frame == pane.bounds && abs((inner ?? -1) - Double(web.bounds.width)) < 0.5
                }
                XCTAssertTrue(ok, "split pane \(name) \(label): frame \(web.frame) in \(web.superview?.bounds ?? .zero)")
            }
        }
        try await checkPanes("in split")
        browser.rootView.setSidebarCollapsed(true, animated: true)
        await restAfterAnimation(browser.rootView)
        try await checkPanes("after collapse")
        browser.rootView.setSidebarCollapsed(false, animated: true)
        await restAfterAnimation(browser.rootView)
        try await checkPanes("after expand")
        browser.unsplitCurrent()
        await restAfterAnimation(browser.rootView)
        browser.selectTab(id: tab.id)
        try await assertFits(tab, "after leaving the split")
    }

    func scenarioEaselFillsTheCardAfterResizeAndCollapse() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        window.setContentSize(NSSize(width: 1200, height: 800))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        func canvasFits(_ label: String) async {
            var report = ""
            let ok = await waitUntilAsync(timeout: 4) {
                guard let canvas = self.driver.findView(identifier: "aere.easelCanvas", in: window), let host = canvas.superview else { return false }
                window.contentView?.layoutSubtreeIfNeeded()
                report = "canvas \(canvas.frame) host \(host.bounds)"
                return canvas.frame == host.bounds && canvas.convert(canvas.bounds, to: nil) == self.expectedPageRect(in: window)
            }
            XCTAssertTrue(ok, "Sketchbook canvas fills its card: \(label) \(report)")
        }
        await canvasFits("initial")
        window.setContentSize(NSSize(width: 1500, height: 900))
        await canvasFits("bigger")
        browser.rootView.setSidebarCollapsed(true, animated: true)
        await restAfterAnimation(browser.rootView)
        await canvasFits("collapsed")
        window.setContentSize(NSSize(width: 900, height: 640))
        await canvasFits("smaller")
        browser.rootView.setSidebarCollapsed(false, animated: true)
        await restAfterAnimation(browser.rootView)
        await canvasFits("expanded")
        await saveComposedSnapshot(window: window, "pagefit-easel")
    }
    /// A page with a full-width bar and a right-aligned box.
    func openProbe() async throws -> BrowserTabHandle {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await js("""
            document.body.innerHTML = '<div id="bar" style="position:fixed;left:0;right:0;top:0;height:60px;background:#c33"></div>'
              + '<div id="right" style="position:fixed;right:0;top:80px;width:160px;height:60px;background:#36c"></div>'; 0
            """, in: tab)
        return tab
    }

    /// Waits for the web view's frame, the page's viewport and the right-aligned element to agree with the container.
    func assertFits(_ tab: BrowserTabHandle, _ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let web = try webView(of: tab)
        var report = ""
        let fits = await waitUntilAsync(timeout: 6) {
            guard let container = web.superview else { report = "no superview"; return false }
            web.window?.contentView?.layoutSubtreeIfNeeded()
            let frameOK = web.frame == container.bounds
                && web.convert(web.bounds, to: nil) == self.expectedPageRect(in: web.window!)
            let probe = try? await self.js("[innerWidth, innerHeight, document.querySelector('#right').getBoundingClientRect().right, document.querySelector('#bar').getBoundingClientRect().width]", in: tab) as? [Double]
            guard let probe, probe.count == 4 else { report = "no probe"; return false }
            let card = self.driver.findView(identifier: "aere.webContentContainer", in: web.window!)
            report = "web \(web.frame) container \(container.bounds) page \(probe) card \(String(describing: card?.frame)) expected \(self.expectedPageRect(in: web.window!)) actual \(web.convert(web.bounds, to: nil)) root \(web.window?.contentView?.bounds ?? .zero) pane \(String(describing: (card as? WebViewHostContainerView)?.primaryPane.frame)) isPane \(web.superview === (card as? WebViewHostContainerView)?.primaryPane) clip \(String(describing: web.superview?.superview?.frame)) clipSuper \(String(describing: web.superview?.superview?.superview === card))"
            return frameOK && abs(probe[0] - Double(web.bounds.width)) < 0.5 && abs(probe[1] - Double(web.bounds.height)) < 0.5
                && abs(probe[2] - Double(web.bounds.width)) < 0.5 && abs(probe[3] - Double(web.bounds.width)) < 0.5
        }
        XCTAssertTrue(fits, "\(label): \(report)", file: file, line: line)
    }

    /// The page area the card shows, in window coordinates (what a web view or canvas must cover exactly).
    func expectedPageRect(in window: NSWindow) -> NSRect {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let card = driver.findView(identifier: "aere.webContentContainer", in: window) as? WebViewHostContainerView else { return .zero }
        return card.convert(card.cardRect.insetBy(dx: 1, dy: 1), to: nil)
    }
}
