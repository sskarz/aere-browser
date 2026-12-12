@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselCanvasPerformanceE2ETests` (see the test list in `EaselCanvasE2ETests.swift`).
@MainActor
extension EaselCanvasE2ETests {
    func partAHugeEaselOpensSmallAndScrollsAtTheCostOfTheViewportAtEveryZoom() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let easel = workspace.newEasel(in: browser.currentSpace)
        var rng = SeededGenerator(state: 7)
        let span = 20_000.0
        var document = EaselDocument()
        func place() -> (Double, Double) { (Double.random(in: 0..<span, using: &rng), Double.random(in: 0..<span, using: &rng)) }
        for n in 0..<150 {
            let (x, y) = place()
            document.texts.append(.init(x: x, y: y, text: "Note \(n): the quick brown fox jumps over the lazy dog"))
        }
        // Pictures: 24 clips share a few PNG files (written once each, as the Easel's own files).
        func picture(_ seed: Int) -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            for x in 0..<320 { for y in 0..<200 {
                rep.setColor(NSColor(calibratedRed: CGFloat((x * 3 + seed) % 255) / 255, green: CGFloat((y * 5) % 255) / 255,
                                     blue: CGFloat(seed * 40 % 255) / 255, alpha: 1), atX: x, y: y)
            } }
            return rep.representation(using: .png, properties: [:])!
        }
        for n in 0..<120 {
            let (x, y) = place()
            var clip = EaselDocument.Clip(x: x, y: y, url: "http://127.0.0.1/clip\(n)", title: "Clip \(n)")
            if n < 24 {
                let id = UUID()
                clip.id = id
                clip.imageFile = workspace.storeEaselImage(picture(n % 6), easelID: easel.id, clipID: id)
            }
            document.clips.append(clip)
        }
        for _ in 0..<250 {
            var (x, y) = place()
            var points: [Double] = []
            for _ in 0..<80 {
                points += [x, y]
                x += Double.random(in: -14...14, using: &rng)
                y += Double.random(in: -14...14, using: &rng)
            }
            document.strokes.append(.init(points: points))
        }
        workspace.updateEasel(easel.id, document: document)
        XCTAssertEqual(document.texts.count + document.clips.count + document.strokes.count, 520)

        let before = footprintMB_Performance()
        browser.selectTab(id: easel.id)
        window.layoutIfNeeded()
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        canvas.board.displayIfNeeded()
        let opened = footprintMB_Performance()
        let extent = canvas.extentRect
        XCTAssertGreaterThan(extent.width, 19_000, "The extent is canvas-sized")
        XCTAssertGreaterThan(extent.height, 19_000)
        let openDelta = opened - before
        print(String(format: "EASEL-METRIC open items=520 extent=%.0fx%.0f footprint before=%.1fMB after=%.1fMB delta=%.1fMB board=%.0fx%.0f",
                     extent.width, extent.height, before, opened, openDelta, canvas.board.bounds.width, canvas.board.bounds.height))

        // Scrolling: alternating horizontal and vertical steps through the middle of the canvas, drawn each time.
        var budgets: [(zoom: CGFloat, median: Double, p95: Double)] = []
        for zoom in [0.1, 1, 4] as [CGFloat] {
            canvas.setZoom(zoom, anchor: .zero)
            let visible = canvas.visibleSize
            canvas.setScroll(CGPoint(x: 10_000 - visible.width / 2, y: 10_000 - visible.height / 2))
            let rep = try XCTUnwrap(canvas.board.bitmapImageRepForCachingDisplay(in: canvas.board.bounds))
            canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
            let attached = canvas.board.subviews.count
            var steps: [Double] = []
            let draws0 = canvas.board.drawCount
            for n in 0..<80 {
                let delta = CGSize(width: n % 2 == 0 ? 60 / zoom : 0, height: n % 2 == 1 ? 45 / zoom : 0)
                let started = DispatchTime.now().uptimeNanoseconds
                canvas.scrollBy(delta)
                // A frame: the board and the cards in it drawn into a bitmap of the viewport.
                canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
                steps.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            }
            XCTAssertGreaterThanOrEqual(canvas.board.drawCount - draws0, 40, "The board really drew while scrolling")
            steps.sort()
            let median = steps[steps.count / 2], p95 = steps[Int(Double(steps.count) * 0.95)]
            let footprint = footprintMB_Performance()
            print(String(format: "EASEL-METRIC scroll zoom=%.0f%% cardsInBoard=%d median=%.2fms p95=%.2fms max=%.2fms footprint=%.1fMB",
                         zoom * 100, attached, median, p95, steps.last ?? 0, footprint))
            budgets.append((zoom, median, p95))
            XCTAssertLessThan(footprint - before, 120, "Memory at \(Int(zoom * 100)) % stays small")
        }
        // Budgets: opening adds well under what a canvas-sized bitmap would (20,000² × 4 B = 1.6 GB), and a scroll
        // step costs less than a 60 Hz frame (16.7 ms) at the median and about two frames at the 95th percentile.
        XCTAssertLessThan(openDelta, 80, "Opening a 20,000 × 20,000 Sketchbook adds under 80 MB")
        for entry in budgets {
            XCTAssertLessThan(entry.median, 16.7, "Median scroll step at \(Int(entry.zoom * 100)) %")
            XCTAssertLessThan(entry.p95, 40, "p95 scroll step at \(Int(entry.zoom * 100)) %")
        }
    }

    /// (Performance round) 5,000 items (2,500 notes + 2,500 strokes) in a 13,000 x 7,000 area: every commit touches
    /// only the cards it changed, only cards near the viewport have views, and below 30 % the notes are boxes the
    /// board draws. Prints `EASEL-METRIC items=5000 ...` lines; the numbers and the budgets' reasons are in
    /// docs/features/easel-canvas.md.
    func partFiveThousandItemsLoadScrollAndCommitAtTheCostOfWhatChanges() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let easel = workspace.newEasel(in: browser.currentSpace)
        var document = EaselDocument()
        for n in 0..<2_500 {
            document.texts.append(.init(x: Double(n % 50) * 260, y: Double(n / 50) * 140, text: "n\(n)"))
        }
        for n in 0..<2_500 {
            let x = Double(n % 50) * 260, y = Double(n / 50) * 140 + 100
            var points: [Double] = []
            for k in 0..<12 { points.append(x + Double(k) * 8); points.append(y + Double(k % 3) * 4) }
            document.strokes.append(.init(points: points))
        }
        workspace.updateEasel(easel.id, document: document)
        func millis(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }

        let before = footprintMB_Performance()
        let loadStart = DispatchTime.now().uptimeNanoseconds
        browser.selectTab(id: easel.id)
        window.layoutIfNeeded()
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        canvas.board.displayIfNeeded()
        let loadMs = millis(since: loadStart)
        let opened = footprintMB_Performance()
        print(String(format: "EASEL-METRIC items=5000 load=%.0fms views=%d footprint=%.1fMB delta=%.1fMB", loadMs,
                     canvas.cardViews.count, opened, opened - before))

        var scrollMedians: [(zoom: CGFloat, median: Double, p95: Double)] = []
        var frameMedians: [(zoom: CGFloat, median: Double, p95: Double)] = []
        var moveMedians: [(zoom: CGFloat, median: Double, max: Double)] = []
        for zoom in [0.1, 1, 4] as [CGFloat] {
            canvas.setZoom(zoom, anchor: .zero)
            let visible = canvas.visibleSize
            canvas.setScroll(CGPoint(x: 6_500 - visible.width / 2, y: 3_500 - visible.height / 2))
            let rep = try XCTUnwrap(canvas.board.bitmapImageRepForCachingDisplay(in: canvas.board.bounds))
            canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
            let views = canvas.cardViews.count
            var steps: [Double] = []
            for n in 0..<80 {
                let delta = CGSize(width: n % 2 == 0 ? 60 / zoom : 0, height: n % 2 == 1 ? 45 / zoom : 0)
                let started = DispatchTime.now().uptimeNanoseconds
                canvas.scrollBy(delta)
                canvas.board.cacheDisplay(in: canvas.board.bounds, to: rep)
                steps.append(millis(since: started))
            }
            steps.sort()
            let median = steps[steps.count / 2], p95 = percentile(steps, 0.95)
            print(String(format: "EASEL-METRIC items=5000 scroll zoom=%.0f%% views=%d median=%.2fms p95=%.2fms max=%.2fms footprint=%.1fMB",
                         zoom * 100, views, median, p95, steps.last ?? 0, footprintMB_Performance()))
            scrollMedians.append((zoom, median, p95))

            // What the layer-backed window pays per scroll step: the cards are layers (their pictures are kept and
            // only move), so a step redraws the board's own content (paper, ink, plain boxes) and repositions the
            // cards. Measured as the board's `draw` alone into a bitmap.
            var frames: [Double] = []
            for n in 0..<80 {
                let delta = CGSize(width: n % 2 == 0 ? -60 / zoom : 0, height: n % 2 == 1 ? -45 / zoom : 0)
                let started = DispatchTime.now().uptimeNanoseconds
                canvas.scrollBy(delta)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                canvas.board.draw(canvas.board.bounds)
                NSGraphicsContext.restoreGraphicsState()
                frames.append(millis(since: started))
            }
            frames.sort()
            print(String(format: "EASEL-METRIC items=5000 frame zoom=%.0f%% median=%.2fms p95=%.2fms max=%.2fms", zoom * 100,
                         frames[frames.count / 2], percentile(frames, 0.95), frames.last ?? 0))
            frameMedians.append((zoom, frames[frames.count / 2], percentile(frames, 0.95)))

            // One card moved: the commit (diff, one card view, undo snapshot, save hand-off, window sync) alone.
            var commits: [Double] = []
            for n in 0..<20 {
                let id = canvas.document.texts[1_000 + n * 7].id
                let started = DispatchTime.now().uptimeNanoseconds
                canvas.moveElement(id, to: CGPoint(x: 10 + Double(n), y: 20 + Double(n)))
                commits.append(millis(since: started))
            }
            commits.sort()
            print(String(format: "EASEL-METRIC items=5000 move zoom=%.0f%% commit median=%.2fms max=%.2fms", zoom * 100,
                         commits[commits.count / 2], commits.last ?? 0))
            moveMedians.append((zoom, commits[commits.count / 2], commits.last ?? 0))
        }

        // Other commits at 100 %: add and delete; each only touches its own card. (A document this size is over the
        // 512 KB undo bound: it keeps no history, so undo is timed in the next test.)
        canvas.setZoom(1, anchor: .zero)
        canvas.setScroll(CGPoint(x: 6_500, y: 3_500))
        func time(_ block: () -> Void) -> Double {
            let started = DispatchTime.now().uptimeNanoseconds
            block()
            return millis(since: started)
        }
        let addMs = time { canvas.addText("fresh") }
        let deleteMs = time { canvas.deleteSelected() }
        let footprint = footprintMB_Performance()
        print(String(format: "EASEL-METRIC items=5000 add=%.2fms delete=%.2fms footprintAfter=%.1fMB growth=%.1fMB",
                     addMs, deleteMs, footprint, footprint - before))

        // The document and the views agree after all of that: nothing was lost or doubled.
        XCTAssertEqual(canvas.document.texts.count, 2_500)
        XCTAssertEqual(canvas.document.strokes.count, 2_500)
        let attached = canvas.board.subviews.compactMap { $0 as? EaselCardView }
        XCTAssertEqual(Set(attached.map(\.elementID)).count, attached.count, "No element has two views")
        XCTAssertLessThan(attached.count, 100, "Only the cards near the 100 % viewport have views")

        XCTAssertLessThan(loadMs, 300, "Opening a 5,000-item Sketchbook (a frame's worth of cards, no per-item views)")
        XCTAssertLessThan(opened - before, 80)
        for entry in frameMedians {
            XCTAssertLessThan(entry.median, 16.7, "Median frame at \(Int(entry.zoom * 100)) % (one 60 Hz frame)")
            XCTAssertLessThan(entry.p95, 40, "p95 frame at \(Int(entry.zoom * 100)) %")
        }
        // The upper bound (every card view redrawn into the bitmap, which a layer-backed window doesn't do): two frames.
        for entry in scrollMedians {
            XCTAssertLessThan(entry.median, 33.4, "Median full redraw at \(Int(entry.zoom * 100)) % (two 60 Hz frames)")
            XCTAssertLessThan(entry.p95, 60, "p95 full redraw at \(Int(entry.zoom * 100)) %")
        }
        for entry in moveMedians {
            XCTAssertLessThan(entry.median, 16, "A single card move at \(Int(entry.zoom * 100)) % commits inside a frame")
        }
        XCTAssertLessThan(addMs, 33.4, "Adding a note (its view, the field editor) stays inside two frames")
        XCTAssertLessThan(deleteMs, 16.7, "Deleting one element")
        XCTAssertLessThan(footprint - before, 80, "Footprint growth over the whole run")
    }

    /// A 600-item Easel (three history steps fit the 512 KB undo bound): a move, a delete and an add are each undone by touching only the
    /// cards they changed, and what is on screen matches the document afterwards.
    func partUndoOfOneChangeInALargeEaselTouchesOnlyThatCard() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let easel = workspace.newEasel(in: browser.currentSpace)
        var document = EaselDocument()
        for n in 0..<300 { document.texts.append(.init(x: Double(n % 30) * 260, y: Double(n / 30) * 140, text: "n\(n)")) }
        for n in 0..<300 {
            let x = Double(n % 30) * 260, y = Double(n / 30) * 140 + 100
            var points: [Double] = []
            for k in 0..<8 { points.append(x + Double(k) * 8); points.append(y + Double(k % 3) * 4) }
            document.strokes.append(.init(points: points))
        }
        workspace.updateEasel(easel.id, document: document)
        browser.selectTab(id: easel.id)
        window.layoutIfNeeded()
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        func millis(since start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
        let id = canvas.document.texts[1].id
        let victim = canvas.document.texts[2].id
        XCTAssertNotNil(canvas.cardViews[id], "The first screen's notes have views")
        canvas.moveElement(id, to: CGPoint(x: 40, y: 400))
        canvas.select(victim)
        canvas.deleteSelected()
        // QA: ids must follow the document position right after the structural change too (the final check below
        // can't see a card that was never re-configured, because undo puts every note back where it was).
        for card in canvas.board.subviews.compactMap({ $0 as? EaselCardView }) {
            let index = try XCTUnwrap(canvas.textIndex[card.elementID])
            XCTAssertEqual(card.accessibilityIdentifier(), "aere.easelTextCard.\(index)", "Ids follow the document position after a delete")
        }
        canvas.addText("added")
        XCTAssertEqual(canvas.document.texts.count, 300)
        var undoTimes: [Double] = []
        for _ in 0..<3 {
            let started = DispatchTime.now().uptimeNanoseconds
            canvas.undo()
            undoTimes.append(millis(since: started))
        }
        print(String(format: "EASEL-METRIC items=600 undo x3 = %.2f / %.2f / %.2f ms", undoTimes[0], undoTimes[1], undoTimes[2]))
        XCTAssertEqual(canvas.document.texts.count, 300)
        XCTAssertEqual(canvas.document.texts[1].x, 260, "The move was undone")
        XCTAssertNotNil(canvas.document.texts.first { $0.id == victim }, "The deleted note is back")
        XCTAssertEqual(canvas.cardViews[id]?.modelFrame.origin.x, 260, "Its view followed")
        XCTAssertNotNil(canvas.cardViews[victim])
        let attached = canvas.board.subviews.compactMap { $0 as? EaselCardView }
        XCTAssertEqual(Set(attached.map(\.elementID)).count, attached.count)
        XCTAssertEqual(attached.count, canvas.cardViews.count)
        for card in attached {
            let index = try XCTUnwrap(canvas.textIndex[card.elementID])
            XCTAssertEqual(card.accessibilityIdentifier(), "aere.easelTextCard.\(index)", "Ids follow the document position")
        }
        for time in undoTimes { XCTAssertLessThan(time, 16.7, "An undo inside a frame") }
    }

}
