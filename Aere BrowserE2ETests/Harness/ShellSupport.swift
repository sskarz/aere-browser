@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

extension AereE2ETestCase {
    /// Runs one part of a consolidated test in the state the old stand-alone test started in: the first part of a
    /// test uses the session `setUpWithError` made; every later part ends the session and starts a new one on a new
    /// fixture server (fresh routes, request log and ports), so parts of one merged test never see each other's
    /// pages, counts, windows or stored data. The failure of a part is prefixed with its name (`scenario`, #782).
    func freshScenario(_ name: String, first: Bool = false, _ body: () async throws -> Void) async throws {
        if !first {
            teardownSession(removeStorage: true)
            fixtureServer?.stop()
            fixtureServer = LocalHTTPFixtureServer()
            try fixtureServer.start()
            _ = startSession()
        }
        try await scenario(name, body)
    }
}

extension TestDriver {
    /// The first half of a real drag: mouseDown at `start`, then mouseDragged through `points` (window
    /// coordinates). Finish with `moveDrag` / `release`.
    func pressAndDrag(from start: NSPoint, through points: [NSPoint], in window: NSWindow) {
        window.layoutIfNeeded()
        sendMouse(.leftMouseDown, at: start, in: window)
        // A few small steps first so the press passes the drag threshold where it started.
        for step in 1...3 { sendMouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y + CGFloat(step) * 2), in: window) }
        for point in points { moveDrag(to: point, in: window) }
    }

    /// One more mouseDragged, in a few steps from wherever the drag is.
    func moveDrag(to point: NSPoint, in window: NSWindow) {
        sendMouse(.leftMouseDragged, at: point, in: window)
    }

    func release(at point: NSPoint, in window: NSWindow) {
        sendMouse(.leftMouseUp, at: point, in: window)
    }

    private func sendMouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                             clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        window.sendEvent(event)
    }
}
