@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18b, stream attention) The Scribble marks drawn over the monitor, hosted in a plain test window (the panel is the
/// other stream's): pixels, accessibility values, blink / boil / draw-in with motion, still with Reduce Motion, nothing
/// running without an entry.
extension AgentMonitorE2ETests {
    // MARK: Helpers

    func marksEntry(_ state: AgentAttentionState, caption: String = "Reading the page") -> AgentMonitorEntry {
        AgentMonitorEntry(sessionID: AgentSessionID(rawValue: "marks-test"), agentName: "Claude Code", colorHex: "#2F6FDE",
                          tabID: nil, caption: caption, state: state, isPaused: false, startedAt: Date())
    }

    var cardRect: NSRect { NSRect(x: 40, y: 40, width: 280, height: 150) }

    /// A marks view in an ordered-back Light window, 360 × 230.
    func hostMarks() -> (AgentAttentionMarksView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 230), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = NSView(frame: window.contentLayoutRect)
        window.contentView = content
        let marks = AgentAttentionMarksView(frame: content.bounds)
        marks.autoresizingMask = [.width, .height]
        content.addSubview(marks)
        window.orderBack(nil)
        addTeardownBlock { @MainActor in
            marks.apply(nil, folded: false, cardRect: .zero, reduceMotion: false)
            window.close()
        }
        return (marks, window)
    }

    func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        return try XCTUnwrap(driver.captureBitmap(for: view))
    }

    /// Pixels close to the accent red within `rect` (view coordinates, top-left origin) of a capture of `view`.
    func accentPixels(_ rep: NSBitmapImageRep, in rect: NSRect, of view: NSView, excluding hole: NSRect? = nil) -> Int {
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let accent = AereTheme.Swatch.accent.resolved(dark: false).usingColorSpace(.sRGB)!
        var count = 0
        for y in Int(rect.minY * scale)..<min(rep.pixelsHigh, Int(rect.maxY * scale)) {
            for x in Int(rect.minX * scale)..<min(rep.pixelsWide, Int(rect.maxX * scale)) {
                if let hole, hole.contains(NSPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)) { continue }
                guard let c = driver.srgbColor(in: rep, x: x, y: y) else { continue }
                if abs(c.redComponent - accent.redComponent) < 0.12, abs(c.greenComponent - accent.greenComponent) < 0.12,
                   abs(c.blueComponent - accent.blueComponent) < 0.12 { count += 1 }
            }
        }
        return count
    }

    func inkPixels(_ rep: NSBitmapImageRep, in rect: NSRect, of view: NSView) -> Int {
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var count = 0
        for y in Int(rect.minY * scale)..<min(rep.pixelsHigh, Int(rect.maxY * scale)) {
            for x in Int(rect.minX * scale)..<min(rep.pixelsWide, Int(rect.maxX * scale)) {
                if let c = driver.srgbColor(in: rep, x: x, y: y), c.alphaComponent > 0.5,
                   c.redComponent < 0.35, c.greenComponent < 0.35, c.blueComponent < 0.35 { count += 1 }
            }
        }
        return count
    }

    func sub(_ id: String, in view: NSView) -> NSView? {
        var found: NSView?
        func walk(_ v: NSView) {
            if found == nil, v.identifier?.rawValue == id { found = v }
            v.subviews.forEach(walk)
        }
        walk(view)
        return found
    }

    func snapshotName(_ name: String) -> String { "agent-attention-\(name)" }

    // MARK: needs you

    /// The red circle scribbled around the card (red pixels in the ring band, none in the card's middle), the note card
    /// text as the accessibility value, the red caret under it; folded draws the circle without the note card.
    func testNeedsYouMarksCircleNoteAndCaret() throws {
        let (marks, window) = hostMarks()
        let need = AgentNeedsYou(kind: .grant, note: "Needs you: allow github.com?")
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertEqual(marks.drawProgress, 1, "under the test host the stroke is drawn at once")
        XCTAssertFalse(marks.isDrawingIn)
        XCTAssertFalse(marks.isBlinking, "no blink under the test host unless opted in")

        let circle = try XCTUnwrap(sub("aere.agentAttention.circle", in: marks))
        XCTAssertFalse(circle.isHidden)
        XCTAssertEqual(circle.accessibilityValue() as? String, need.note)
        let note = try XCTUnwrap(sub("aere.agentAttention.note", in: marks))
        XCTAssertFalse(note.isHidden)
        XCTAssertEqual(note.accessibilityValue() as? String, "Needs you: allow github.com?")
        let caret = try XCTUnwrap(sub("aere.agentAttention.caret", in: marks))
        XCTAssertFalse(caret.isHidden)
        XCTAssertGreaterThan(caret.frame.minY, note.frame.maxY - 2, "the caret is under the note card")

        saveSnapshot(of: marks, snapshotName("needs-you"))
        let rep = try bitmap(marks)
        let ring = accentPixels(rep, in: marks.bounds, of: marks, excluding: cardRect.insetBy(dx: 10, dy: 10))
        XCTAssertGreaterThan(ring, 200, "the red circle shows around the card")
        let ringOnly = accentPixels(rep, in: NSRect(x: 0, y: 0, width: marks.bounds.width, height: cardRect.minY + 4), of: marks)
        XCTAssertGreaterThan(ringOnly, 20, "and its top reaches above the card")
        let caretReds = accentPixels(rep, in: caret.frame.insetBy(dx: -1, dy: -1), of: marks)
        XCTAssertGreaterThan(caretReds, 10, "the caret is red")
        XCTAssertEqual(accentPixels(rep, in: NSRect(x: cardRect.minX + 20, y: cardRect.maxY - 60, width: 200, height: 40), of: marks), 0,
                       "nothing else in the card is red")

        marks.apply(marksEntry(.needsYou(need)), folded: true, cardRect: NSRect(x: 40, y: 80, width: 200, height: 40), reduceMotion: false)
        XCTAssertTrue(sub("aere.agentAttention.note", in: marks)?.isHidden ?? true, "folded: no note card")
        XCTAssertFalse(try XCTUnwrap(sub("aere.agentAttention.circle", in: marks)).isHidden)
        XCTAssertGreaterThan(accentPixels(try bitmap(marks), in: marks.bounds, of: marks), 50)
        saveSnapshot(of: marks, snapshotName("needs-you-folded"))
        _ = window
    }

    /// With motion on the circle is scribbled in (progress < 1 at first, 1 later, then nothing ticks) and the caret blinks
    /// (lit and unlit frames); with Reduce Motion the same marks are final at once and every frame is identical.
    func testCircleDrawsInAndCaretBlinksUnlessReduceMotion() async throws {
        AgentAttentionMarksView.animatesUnderTests = true
        let (marks, _) = hostMarks()
        let need = AgentNeedsYou(kind: .handoff, note: "Needs you: log in or solve the check")
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        XCTAssertLessThan(marks.drawProgress, 1, "the circle starts undrawn")
        XCTAssertTrue(marks.isDrawingIn)
        XCTAssertTrue(marks.isBlinking)
        let drawn = await waitUntil(timeout: 2) { marks.drawProgress == 1 && !marks.isDrawingIn }
        XCTAssertTrue(drawn, "drawn in, the timer stopped")
        var lit = Set<Bool>()
        var frames: [(lit: Bool, rep: NSBitmapImageRep)] = []
        for _ in 0..<9 {
            lit.insert(marks.caretIsLit)
            frames.append((marks.caretIsLit, try bitmap(marks)))
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(lit, [true, false], "the caret blinks")
        // The caret is 2 pt wide: look at its own rectangle in every frame. (`pixelDiffRatio` samples a 64 x 64 grid,
        // which steps 5 px at 1x and 11 px at 2x, so whether it hit the caret at all depended on where the note card
        // put it and on the screen's backing scale.)
        let caretView = try XCTUnwrap(sub("aere.agentAttention.caret", in: marks))
        let caretRect = marks.convert(caretView.bounds, from: caretView)
        let caretInk = frames.map { (lit: $0.lit, accent: accentPixels($0.rep, in: caretRect, of: marks)) }
        let litInk = caretInk.filter(\.lit).map(\.accent), unlitInk = caretInk.filter { !$0.lit }.map(\.accent)
        XCTAssertGreaterThan(litInk.min() ?? 0, unlitInk.max() ?? .max, "blink frames differ: the caret shows only when lit \(caretInk)")

        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: true)
        XCTAssertFalse(marks.isBlinking, "Reduce Motion: no blink timer")
        XCTAssertFalse(marks.isDrawingIn)
        XCTAssertEqual(marks.drawProgress, 1)
        XCTAssertTrue(marks.caretIsLit)
        let still = try bitmap(marks)
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(driver.pixelDiffRatio(between: still, and: try bitmap(marks)), 0, "Reduce Motion frames are identical")
        }
        XCTAssertGreaterThan(accentPixels(still, in: marks.bounds, of: marks, excluding: cardRect.insetBy(dx: 10, dy: 10)), 200,
                             "the same marks")
        saveSnapshot(of: marks, snapshotName("needs-you-reduce-motion"))

        // A new state under Reduce Motion with motion available draws in again; entry nil stops everything.
        marks.apply(marksEntry(.needsYou(need)), folded: false, cardRect: cardRect, reduceMotion: false)
        marks.apply(nil, folded: false, cardRect: .zero, reduceMotion: false)
        XCTAssertFalse(marks.isBlinking)
        XCTAssertFalse(marks.isDrawingIn)
        XCTAssertFalse(marks.isBoiling)
    }

    // MARK: working / done / failed

    /// Working: the window mark boils (frames change over time) only with motion and on screen; no entry, nothing runs.
    func testWorkingMarkBoilsAndStopsWithoutAnEntry() async throws {
        let (marks, _) = hostMarks()
        marks.apply(marksEntry(.working), folded: false, cardRect: cardRect, reduceMotion: false)
        let mark = try XCTUnwrap(sub("aere.agentAttention.mark", in: marks))
        XCTAssertFalse(mark.isHidden)
        XCTAssertTrue(marks.isBoiling)
        var frames: [NSBitmapImageRep] = []
        for _ in 0..<6 {
            frames.append(try XCTUnwrap(driver.captureBitmap(for: mark)))
            try await Task.sleep(for: .milliseconds(120))
        }
        XCTAssertTrue(frames.dropFirst().contains { driver.pixelDiffRatio(between: frames[0], and: $0) > 0 }, "the mark boils")
        saveSnapshot(of: marks, snapshotName("working"))

        marks.apply(marksEntry(.working), folded: true, cardRect: NSRect(x: 40, y: 80, width: 200, height: 40), reduceMotion: false)
        XCTAssertLessThan(try XCTUnwrap(sub("aere.agentAttention.mark", in: marks)).frame.width, 20, "folded: a smaller mark")
        saveSnapshot(of: marks, snapshotName("working-folded"))

        marks.apply(marksEntry(.working), folded: false, cardRect: cardRect, reduceMotion: true)
        XCTAssertFalse(marks.isBoiling, "Reduce Motion: no boil")
        let still = try XCTUnwrap(driver.captureBitmap(for: mark))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(driver.pixelDiffRatio(between: still, and: try XCTUnwrap(driver.captureBitmap(for: mark))), 0)

        marks.apply(nil, folded: false, cardRect: .zero, reduceMotion: false)
        XCTAssertFalse(marks.isBoiling)
        XCTAssertTrue(mark.isHidden)
        XCTAssertEqual(accentPixels(try bitmap(marks), in: marks.bounds, of: marks), 0, "nothing drawn without an entry")
    }

    /// Done: an ink tick (no red anywhere); failed: an ink × and the reason line.
    func testDoneTickAndFailedCrossWithReason() async throws {
        let (marks, _) = hostMarks()
        marks.apply(marksEntry(.done), folded: false, cardRect: cardRect, reduceMotion: false)
        let tick = try XCTUnwrap(sub("aere.agentAttention.tick", in: marks))
        XCTAssertFalse(tick.isHidden)
        XCTAssertTrue(sub("aere.agentAttention.cross", in: marks)?.isHidden ?? true)
        var rep = try bitmap(marks)
        XCTAssertGreaterThan(inkPixels(rep, in: tick.frame.isEmpty ? marks.bounds : marks.bounds, of: marks), 40, "an ink tick is drawn")
        XCTAssertEqual(accentPixels(rep, in: marks.bounds, of: marks), 0, "done is ink, not red")
        saveSnapshot(of: marks, snapshotName("done"))

        marks.apply(marksEntry(.failed(reason: "The driver couldn't attach.")), folded: false, cardRect: cardRect, reduceMotion: false)
        let cross = try XCTUnwrap(sub("aere.agentAttention.cross", in: marks))
        XCTAssertFalse(cross.isHidden)
        XCTAssertTrue(tick.isHidden)
        let reason = try XCTUnwrap(sub("aere.agentAttention.reason", in: marks))
        XCTAssertFalse(reason.isHidden)
        XCTAssertEqual(reason.accessibilityValue() as? String, "The driver couldn't attach.")
        rep = try bitmap(marks)
        XCTAssertGreaterThan(inkPixels(rep, in: marks.bounds, of: marks), 40)
        XCTAssertEqual(accentPixels(rep, in: marks.bounds, of: marks), 0, "failed is ink, not red")
        saveSnapshot(of: marks, snapshotName("failed"))

        marks.apply(marksEntry(.failed(reason: "The driver couldn't attach.")), folded: true,
                    cardRect: NSRect(x: 40, y: 80, width: 200, height: 40), reduceMotion: false)
        XCTAssertTrue(sub("aere.agentAttention.reason", in: marks)?.isHidden ?? true, "folded: no reason line")
        XCTAssertEqual(cross.accessibilityValue() as? String, "The driver couldn't attach.")
        saveSnapshot(of: marks, snapshotName("failed-folded"))
    }

    /// Dark appearance keeps the red (the dark accent) and a readable note card.
    func testNeedsYouInDarkAppearance() throws {
        let (marks, window) = hostMarks()
        window.appearance = NSAppearance(named: .darkAqua)
        marks.apply(marksEntry(.needsYou(AgentNeedsYou(kind: .blockedField, note: "Needs you: this field is yours to fill in"))),
                    folded: false, cardRect: cardRect, reduceMotion: false)
        let rep = try bitmap(marks)
        let accent = AereTheme.Swatch.accent.resolved(dark: true).usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(countPixels(in: rep, near: accent, tolerance: 0.12, step: 1), 150)
        saveSnapshot(of: marks, snapshotName("needs-you-dark"))
    }

    /// The monitor's factory hands out the marks view.
    func testFactoryMakesTheMarksView() {
        XCTAssertTrue(AgentMonitorFactory.makeAttentionOverlay() is AgentAttentionMarksView)
        XCTAssertEqual(AgentAttentionMarksView.outset, 18)
    }
}
