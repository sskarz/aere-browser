@testable import Aere_Browser
import AereAgentKit
import AppKit
import SwiftUI
import XCTest

/// Regression tests for issue #523: degenerate/non-finite rects must never trap inside ScribblePen, ScribbleGlyph,
/// AgentBrandLogo, or RemoteMachinePicture.
@MainActor
final class ScribbleGeometryUnitTests: AereUnitTestCase {
    private static let degenerateRects: [(String, CGRect)] = [
        ("null", .null),
        ("zero", .zero),
        ("infinite", .infinite),
        ("nanOrigin", CGRect(x: CGFloat.nan, y: 0, width: 20, height: 20)),
        ("nanSize", CGRect(x: 0, y: 0, width: CGFloat.nan, height: 20)),
        ("infOrigin", CGRect(x: CGFloat.infinity, y: CGFloat.infinity, width: 20, height: 20)),
        ("infSize", CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 20)),
    ]

    private func assertFinite(_ path: CGPath, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        path.applyWithBlock { element in
            let e = element.pointee
            let count = switch e.type {
            case .moveToPoint, .addLineToPoint: 1
            case .addQuadCurveToPoint: 2
            case .addCurveToPoint: 3
            default: 0
            }
            for i in 0..<count {
                let p = e.points[i]
                XCTAssertTrue(p.x.isFinite && p.y.isFinite, "\(label) produced non-finite point \(p)", file: file, line: line)
            }
        }
    }

    func testScribbleNoiseValueHandlesNonFiniteAndHugeInputs() {
        for x: Double in [.nan, .infinity, -.infinity, 1e300, -1e300, Double(Int.max), Double(Int.min)] {
            let value = ScribbleNoise.value(x, seed: 42)
            XCTAssertTrue(value.isFinite, "Expected finite noise for \(x), got \(value)")
            XCTAssertEqual(value, 0)
        }
        XCTAssertTrue(ScribbleNoise.value(12.34, seed: 42).isFinite)
    }

    func testLinePointsAndStrokeHandleDegenerateAndZeroLengthInputs() {
        let infPt = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        let negInfPt = CGPoint(x: -CGFloat.infinity, y: 0)
        let nanPt = CGPoint(x: CGFloat.nan, y: 10)
        let origin = CGPoint.zero
        let hugeA = CGPoint(x: -CGFloat.greatestFiniteMagnitude, y: 0)
        let hugeB = CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0)

        for (a, b) in [(infPt, infPt), (negInfPt, infPt), (nanPt, origin), (origin, nanPt), (hugeA, hugeB)] {
            XCTAssertTrue(ScribblePen.linePoints(from: a, to: b, seed: 1).isEmpty)
            let path = CGMutablePath()
            ScribblePen.stroke(path, a, b, seed: 1)
            XCTAssertTrue(path.isEmpty)
        }

        // Large finite span that doesn't overflow subtraction is capped instead of exhausting memory or trapping.
        let largeFinite = ScribblePen.linePoints(
            from: CGPoint(x: -CGFloat.greatestFiniteMagnitude / 2, y: 0),
            to: CGPoint(x: CGFloat.greatestFiniteMagnitude / 2, y: 0),
            seed: 1
        )
        XCTAssertLessThanOrEqual(largeFinite.count, 10_001)
        XCTAssertTrue(largeFinite.allSatisfy { $0.x.isFinite && $0.y.isFinite })

        // Invalid step / wavelength / non-finite parameters.
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, step: 0).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, step: -3).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, step: .nan).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, step: .infinity).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, wavelength: 0).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, wobble: .nan).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, overshoot: .infinity).isEmpty)
        XCTAssertTrue(ScribblePen.linePoints(from: origin, to: CGPoint(x: 20, y: 20), seed: 1, bow: .nan).isEmpty)

        // Zero-length stroke works and returns finite points.
        let zeroLength = ScribblePen.linePoints(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5), seed: 1)
        XCTAssertGreaterThanOrEqual(zeroLength.count, 3)
        XCTAssertTrue(zeroLength.allSatisfy { $0.x.isFinite && $0.y.isFinite })

        // Huge span is capped instead of exhausting memory or trapping.
        let capped = ScribblePen.linePoints(from: .zero, to: CGPoint(x: 1e9, y: 0), seed: 1, step: 1)
        XCTAssertLessThanOrEqual(capped.count, 10_001)
        XCTAssertTrue(capped.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    func testOtherScribblePenHelpersHandleDegenerateInputs() {
        for (name, rect) in Self.degenerateRects {
            XCTAssertTrue(ScribblePen.roughRoundedRect(rect, radius: 4, seed: 1, outline: true).isEmpty, "roughRoundedRect \(name)")
            XCTAssertTrue(ScribblePen.loop(in: rect, seed: 1).isEmpty, "loop \(name)")
            XCTAssertTrue(ScribblePen.checkmark(in: rect, seed: 1).isEmpty, "checkmark \(name)")
            XCTAssertTrue(ScribblePen.cross(in: rect, seed: 1).isEmpty, "cross \(name)")
            XCTAssertTrue(ScribblePen.underline(in: rect, seed: 1, returnStroke: true).isEmpty, "underline \(name)")
            XCTAssertTrue(ScribblePen.zigzag(in: rect, spacing: 4, seed: 1).isEmpty, "zigzag \(name)")
            XCTAssertTrue(ScribbleBlob(seed: 1).path(in: rect).isEmpty, "blob \(name)")
            XCTAssertTrue(ScribbleChevronShape(seed: 1).path(in: rect).isEmpty, "chevron \(name)")
        }

        let box = CGRect(x: 0, y: 0, width: 20, height: 20)
        XCTAssertTrue(ScribblePen.roughRoundedRect(box, radius: .nan, seed: 1, outline: true).isEmpty)
        XCTAssertTrue(ScribblePen.roughRoundedRect(box, radius: 4, seed: 1, wobble: .infinity, outline: true).isEmpty)
        XCTAssertTrue(ScribblePen.roughRoundedRect(box, radius: 4, seed: 1, outline: true, overlap: .nan).isEmpty)
        XCTAssertTrue(ScribblePen.roughRoundedRect(CGRect(x: 0, y: 0, width: 2_000_000, height: 2_000_000), radius: 8, seed: 1, outline: true).cgPath.boundingBox.isFinite)
        XCTAssertTrue(ScribblePen.zigzag(in: box, spacing: 0, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.zigzag(in: box, spacing: -2, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.zigzag(in: box, spacing: .nan, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.arrow(from: CGPoint(x: CGFloat.infinity, y: 0), to: .zero, bend: 2, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.arrow(from: .zero, to: CGPoint(x: 10, y: 10), bend: .nan, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.cursive(from: .nan, to: 10, midY: 5, height: 10, seed: 1).isEmpty)
        XCTAssertTrue(ScribblePen.cursive(from: 0, to: 10, midY: 5, height: 0, seed: 1).isEmpty)
        XCTAssertFalse(ScribblePen.cursive(from: 0, to: 1e7, midY: 5, height: 10, seed: 1).isEmpty)
    }

    func testAllScribbleGlyphsHandleDegenerateAndSmallRects() {
        XCTAssertFalse(ScribbleGlyph.allCases.isEmpty)
        let smallAndNormal: [(String, CGRect)] = [
            ("1x1", CGRect(x: 0, y: 0, width: 1, height: 1)),
            ("4x4", CGRect(x: 0, y: 0, width: 4, height: 4)),
            ("20x20", CGRect(x: 0, y: 0, width: 20, height: 20)),
        ]

        for glyph in ScribbleGlyph.allCases {
            for (name, rect) in Self.degenerateRects {
                let path = glyph.path(in: rect, seed: 7)
                XCTAssertTrue(path.isEmpty, "\(glyph.rawValue) should be empty for \(name)")
            }
            for (name, rect) in smallAndNormal {
                let path = glyph.path(in: rect, seed: 7)
                assertFinite(path, "\(glyph.rawValue) @ \(name)")
                if name == "20x20" {
                    XCTAssertFalse(path.isEmpty, "\(glyph.rawValue) should draw something at 20x20")
                }
            }
        }

        for (name, rect) in Self.degenerateRects {
            XCTAssertTrue(ScribbleGlyph.agentTip(in: rect).isEmpty, "agentTip \(name)")
            XCTAssertTrue(AgentBrandLogo.path(of: "M0 0L24 24", in: rect, seed: 1).isEmpty, "AgentBrandLogo \(name)")
        }
        assertFinite(ScribbleGlyph.agentTip(in: CGRect(x: 0, y: 0, width: 20, height: 20)), "agentTip @ 20x20")
    }

    func testRemoteMachinePictureDrawIgnoresDegenerateRects() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        for (_, rect) in Self.degenerateRects {
            RemoteMachinePicture.draw(.macBook, in: rect, ctx.cgContext, dark: false)
        }
        RemoteMachinePicture.draw(.macBook, in: CGRect(x: 0, y: 0, width: 40, height: 35), ctx.cgContext, dark: false)
    }

    func testSettingsSingleLineLabelTruncatesTail() {
        let label = SettingsText.label("Sanskars-Very-Long-MacBook-Pro-16-Inch-Hostname.local")
        SettingsText.singleLine(label)
        XCTAssertEqual(label.lineBreakMode, .byTruncatingTail)
        XCTAssertEqual(label.maximumNumberOfLines, 1)
        XCTAssertEqual(label.cell?.wraps, false)
        XCTAssertEqual(label.cell?.truncatesLastVisibleLine, true)
    }

    func testScribbleIconButtonClearsHoverWhenHiddenOrRemoved() throws {
        let button = ScribbleIconButton(glyph: .close, identifier: "aere.test.hover", label: "Close")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(button)
        let entered = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil
        ))

        button.mouseEntered(with: entered)
        XCTAssertTrue(button.isHovering)

        button.isHidden = true
        XCTAssertFalse(button.isHovering)

        button.isHidden = false
        button.mouseEntered(with: entered)
        XCTAssertTrue(button.isHovering)

        button.removeFromSuperview()
        XCTAssertFalse(button.isHovering)
    }
}

private extension CGRect {
    var isFinite: Bool {
        origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
    }
}
