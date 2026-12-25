@testable import Aere_Browser
import AppKit
import XCTest

/// (Frozen ring, 2026-12-24) Bug class: a ring that says "working" and stands still. With less motion it fades instead; nothing
/// runs while nobody can see it.
@MainActor
final class AgentPaneSpinnerUnitTests: AereUnitTestCase {
    private func ring(reducesMotion: Bool = false) -> (NSWindow, NSView, AgentPaneSpinnerView) {
        let before = AereTheme.systemReducesMotion
        AereTheme.systemReducesMotion = { reducesMotion }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        let ring = AgentPaneSpinnerView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        page.addSubview(ring)
        addTeardownBlock { MainActor.assumeIsolated {
            AereTheme.systemReducesMotion = before
            window.contentView = nil
        } }
        return (window, page, ring)
    }

    func testItTurnsOnlyWhereItCanBeSeen() {
        let (window, page, ring) = ring()
        XCTAssertNil(ring.motion, "in no window")
        window.contentView?.addSubview(page)
        XCTAssertEqual(ring.motion, .spin)
        ring.isHidden = true
        XCTAssertNil(ring.motion)
        ring.isHidden = false
        XCTAssertEqual(ring.motion, .spin, "shown again, it turns again")
        page.isHidden = true
        XCTAssertNil(ring.motion, "what it is in is hidden")
        page.isHidden = false
        XCTAssertEqual(ring.motion, .spin)
        page.removeFromSuperview()
        XCTAssertNil(ring.motion)
        window.contentView?.addSubview(page)
        XCTAssertEqual(ring.motion, .spin, "another section of Settings, and back")
    }

    func testWithLessMotionItFadesInsteadOfStandingStill() {
        let (window, page, ring) = ring(reducesMotion: true)
        window.contentView?.addSubview(page)
        XCTAssertEqual(ring.motion, .fade)
        // Switched off, and on again, while the ring is there.
        AereTheme.systemReducesMotion = { false }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(ring.motion, .spin)
        AereTheme.systemReducesMotion = { true }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        XCTAssertEqual(ring.motion, .fade)
    }
}
