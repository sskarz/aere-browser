@testable import Aere_Browser
import AppKit
import XCTest

/// (Unit tier, 2026-12-14) The Capture card's preview follows the capture's shape: the whole picture, aspect-fit,
/// scrolling only when fitting would make it too thin to read. And the thumbnail behind it is never cut.
@MainActor
final class CapturePreviewFitUnitTests: AereUnitTestCase {
    private func fit(_ w: CGFloat, _ h: CGFloat, maxW: CGFloat = 760, maxH: CGFloat = 600, minW: CGFloat = 430) -> CapturePreviewFit {
        CapturePreviewFit.fit(natural: NSSize(width: w, height: h), maxWidth: maxW, maxHeight: maxH, minWidth: minW)
    }

    private func assertSameShape(_ fit: CapturePreviewFit, _ w: CGFloat, _ h: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fit.picture.width / fit.picture.height, w / h, accuracy: 0.02 * (w / h), "Shape kept: \(fit)", file: file, line: line)
    }

    func testTheOwnersTallRegionShowsWholeAndTall() {
        // 560 × 2,144 px at 2x: 280 × 1,072 pt. Before: its top 420 px in a 210 pt box.
        let f = fit(280, 1_072)
        XCTAssertEqual(f.scroll, .none)
        XCTAssertEqual(f.picture.height, 600, "As tall as the room allows")
        assertSameShape(f, 280, 1_072)
        XCTAssertEqual(f.box.height, 600)
        XCTAssertEqual(f.box.width, 430, "The card keeps its button width; the picture sits centred")
    }

    func testAWideShotMakesTheCardWider() {
        let f = fit(1_280, 400)
        XCTAssertEqual(f.scroll, .none)
        XCTAssertEqual(f.picture.width, 760)
        assertSameShape(f, 1_280, 400)
        XCTAssertEqual(f.box.width, 760, "Wider than the usual card")
        XCTAssertEqual(f.box.height, f.picture.height)
    }

    func testANormalScreenshotFitsInsideBothLimits() {
        let f = fit(1_440, 900, maxH: 400)
        XCTAssertEqual(f.scroll, .none)
        XCTAssertLessThanOrEqual(f.picture.width, 760)
        XCTAssertEqual(f.picture.height, 400)
        assertSameShape(f, 1_440, 900)
    }

    func testATinyCaptureIsNeverBlownUp() {
        let f = fit(12, 8)
        XCTAssertEqual(f.picture, NSSize(width: 12, height: 8))
        XCTAssertEqual(f.box.height, CapturePreviewFit.minBoxHeight)
        XCTAssertEqual(f.box.width, 430)
        XCTAssertEqual(f.scroll, .none)
    }

    func testAWholeLongPageScrollsDownAtTheCardsWidth() {
        // A 1,280 × 16,384 pt page: fitted it would be 47 pt wide.
        let f = fit(1_280, 16_384)
        XCTAssertEqual(f.scroll, .vertical)
        XCTAssertEqual(f.picture.width, 430)
        assertSameShape(f, 1_280, 16_384)
        XCTAssertEqual(f.box, NSSize(width: 430, height: 600))
    }

    func testAThinStripScrollsAcross() {
        let f = fit(6_000, 90)
        XCTAssertEqual(f.scroll, .horizontal)
        XCTAssertEqual(f.picture.height, 90, "Its own height (under the strip limit)")
        assertSameShape(f, 6_000, 90)
        XCTAssertEqual(f.box.width, 760)
        XCTAssertEqual(f.box.height, CapturePreviewFit.minBoxHeight)
        let tall = fit(20_000, 400)
        XCTAssertEqual(tall.scroll, .horizontal)
        XCTAssertEqual(tall.picture.height, CapturePreviewFit.stripHeight)
    }

    func testTheBoxNeverLeavesTheRoomItWasGiven() {
        for (w, h) in [(280.0, 1_072.0), (1_280, 400), (12, 8), (1_280, 16_384), (6_000, 90), (40, 3_000), (3_000, 40), (1, 1)] {
            for (maxW, maxH) in [(760.0, 600.0), (430, 120), (430, 40), (200, 96)] {
                let f = fit(w, h, maxW: maxW, maxH: maxH, minW: min(430, maxW))
                XCTAssertLessThanOrEqual(f.box.width, maxW, "\(w)×\(h) in \(maxW)×\(maxH): \(f)")
                XCTAssertLessThanOrEqual(f.box.height, maxH, "\(w)×\(h) in \(maxW)×\(maxH): \(f)")
                XCTAssertGreaterThan(f.picture.width, 0)
                XCTAssertGreaterThan(f.picture.height, 0)
                if f.scroll == .none {
                    XCTAssertLessThanOrEqual(f.picture.width, f.box.width + 0.5, "\(f)")
                    XCTAssertLessThanOrEqual(f.picture.height, f.box.height + 0.5, "\(f)")
                }
            }
        }
    }

    func testTheThumbnailKeepsTheWholePictureReduced() {
        XCTAssertTrue(CaptureImage.thumbnailSize(width: 560, height: 2_144) == (560, 2_144), "Small enough: kept as is")
        let page = CaptureImage.thumbnailSize(width: 2_560, height: 16_384)
        XCTAssertEqual(page.width, Int(CaptureImage.thumbnailMinShortSide), "A long page stays sharp at the card's width")
        XCTAssertLessThanOrEqual(CGFloat(page.width * page.height), CaptureImage.thumbnailHardMaxPixels)
        let strip = CaptureImage.thumbnailSize(width: 16_384, height: 900)
        XCTAssertLessThanOrEqual(CGFloat(strip.width * strip.height), CaptureImage.thumbnailHardMaxPixels * 1.01)
        XCTAssertEqual(Double(page.height) / Double(page.width), 16_384 / 2_560, accuracy: 0.05, "Same shape, not cut")
        let wide = CaptureImage.thumbnailSize(width: 5_000, height: 3_000)
        XCTAssertLessThanOrEqual(min(wide.width, wide.height), Int(CaptureImage.thumbnailMaxShortSide))
        XCTAssertEqual(Double(wide.width) / Double(wide.height), 5_000 / 3_000, accuracy: 0.01)
    }

    func testTheThumbnailBitmapIsTheWholeCapture() throws {
        // A tall picture: red top half, blue bottom half. The thumbnail must still have blue at its bottom.
        let width = 1_200, height = 8_000
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))         // bottom (CG's origin is bottom-left)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        let image = try XCTUnwrap(ctx.makeImage())
        let data = try XCTUnwrap(CaptureImage.thumbnailData(of: image))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let expected = CaptureImage.thumbnailSize(width: width, height: height)
        XCTAssertEqual(rep.pixelsWide, expected.width)
        XCTAssertEqual(rep.pixelsHigh, expected.height)
        let top = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: 2)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh - 3)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.redComponent, 0.9, "Top is red: \(top)")
        XCTAssertGreaterThan(bottom.blueComponent, 0.9, "Bottom is blue (not cut): \(bottom)")
    }

    func testCaptureOverlaySurvivesTransientNilTargetDuringInitialLayout() async {
        let overlay = CaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var rect: NSRect?
        var cancelled: [CaptureCancelReason] = []
        overlay.target = { rect }
        overlay.onCancel = { cancelled.append($0) }

        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        XCTAssertTrue(cancelled.isEmpty, "initial synchronous layout must not self-cancel immediately")

        // Target becomes valid before the deferred recheck runs.
        rect = NSRect(x: 0, y: 0, width: 400, height: 300)
        let rechecked = await waitUntil(timeout: 2) { overlay.targetRecheckCount == 1 }
        XCTAssertTrue(rechecked, "deferred nil-target recheck must complete")
        XCTAssertTrue(cancelled.isEmpty, "transient nil target during initial mount must survive")
    }

    func testCaptureOverlayCancelsOnPersistentNilTargetBeforeFirstNonNil() async {
        let overlay = CaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var cancelled: [CaptureCancelReason] = []
        overlay.target = { nil }
        overlay.onCancel = { cancelled.append($0) }

        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        let didCancel = await waitUntil(timeout: 2) { !cancelled.isEmpty }
        XCTAssertTrue(didCancel, "persistent nil target before any non-nil observation must still cancel")
        XCTAssertEqual(cancelled, [.overlayNilTarget])
    }

    func testCaptureOverlayCancelsWhenTargetIsLostAfterNonNilObservation() async {
        let overlay = CaptureOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var rect: NSRect? = NSRect(x: 0, y: 0, width: 400, height: 300)
        var cancelled: [CaptureCancelReason] = []
        overlay.target = { rect }
        overlay.onCancel = { cancelled.append($0) }

        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        XCTAssertTrue(cancelled.isEmpty)

        rect = nil
        overlay.needsLayout = true
        overlay.layoutSubtreeIfNeeded()
        let didCancel = await waitUntil(timeout: 2) { !cancelled.isEmpty }
        XCTAssertTrue(didCancel)
        XCTAssertEqual(cancelled, [.overlayNilTarget])
    }
}
