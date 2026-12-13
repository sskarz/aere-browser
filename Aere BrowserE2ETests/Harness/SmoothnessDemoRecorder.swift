@testable import Aere_Browser
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import SwiftUI
import WebKit

/// Records the smoothness demo (`SmoothnessDemoVideoE2ETests`) to an H.264 `.mp4`.
///
/// The app is never shown or screen-recorded. Every transition runs on its injectable clock (held), the test
/// steps the clock frame by frame, and `capture(window:)` composes the window from its Core Animation layer tree
/// (presentation values, so layer opacity / scale / position mid-animation are honoured; `cacheDisplay` ignores
/// them, lesson #63 / #476), with each visible web view replaced by a `takeSnapshot` picture (remote web layers
/// don't render in process). A Scribble caption strip is drawn above the window's picture.
///
/// Composition rules learnt the hard way (see docs/features/smoothness-demo-video.md): AppKit's root layer is
/// geometry flipped and `CALayer.render(in:)` ignores the receiver's own flag, so the context is flipped for it;
/// a presentation layer renders mirrored, so the MODEL tree is rendered with the animated properties set to their
/// presentation values for the render and restored straight after (no commit in between).
/// A web view's picture, drawn by `draw(_:)` like any other view.
final class PictureView: NSView {
    private let image: NSImage
    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

@MainActor
final class SmoothnessDemoRecorder {
    enum RecorderError: LocalizedError {
        case writer(String)
        var errorDescription: String? {
            switch self {
            case .writer(let message): "Video writer: \(message)"
            }
        }
    }

    struct Summary {
        var url: URL
        var frames: Int
        var duration: TimeInterval
        var pixelSize: CGSize
        var marks: [(name: String, time: TimeInterval)]
    }

    static let fps: Int32 = 60
    /// Window points to video pixels: a 1536 x 864 point window becomes 1920 x 1080.
    static let scale: CGFloat = 1.25
    static let windowPoints = NSSize(width: 1536, height: 864)
    static let contentPixels = CGSize(width: 1920, height: 1080)
    static let stripPixels: CGFloat = 100
    static var canvasSize: CGSize { CGSize(width: contentPixels.width, height: contentPixels.height + stripPixels) }

    private let output: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private(set) var frames = 0
    private(set) var marks: [(name: String, time: TimeInterval)] = []
    private var stripImage: CGImage?
    private var captionKey = ""
    /// The last composed picture of the window (what a still repeats).
    private(set) var lastContent: CGImage?
    private var snapshots: [String: NSImage] = [:]
    /// Frames whose capture had to fall back (no layer, no context): must stay 0.
    private(set) var failedCaptures = 0
    /// Window points to captured pixels for `capture(window:)` (the README clips capture at 2.5 for sharp zoom-ins).
    var captureScale: CGFloat = SmoothnessDemoRecorder.scale
    /// Paper colour behind the captured window (Dark-appearance stills).
    var darkPaper = false
    var videoTime: TimeInterval { TimeInterval(frames) / TimeInterval(Self.fps) }

    init(output: URL, bitrate: Int = 9_000_000) throws {
        self.output = output
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let width = Int(Self.canvasSize.width), height = Int(Self.canvasSize.height)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(Self.fps),
                AVVideoMaxKeyFrameIntervalKey: Int(Self.fps) * 2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw RecorderError.writer("can't add the video input") }
        writer.add(input)
        guard writer.startWriting() else { throw RecorderError.writer(writer.error?.localizedDescription ?? "startWriting failed") }
        writer.startSession(atSourceTime: .zero)
    }

    func mark(_ name: String) { marks.append((name: name, time: videoTime)) }

    // MARK: Caption

    func setCaption(_ title: String, speed: String) {
        let key = title + "|" + speed
        guard key != captionKey else { return }
        captionKey = key
        stripImage = Self.drawStrip(title: title, speed: speed)
    }

    /// The Scribble caption strip: dotted paper, a card with the title in New York italic and one red marker
    /// underline, and the speed on a smaller card at the right.
    private static func drawStrip(title: String, speed: String) -> CGImage? {
        let width = Int(canvasSize.width), height = Int(stripPixels)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ScribbleTexture.fillPaper(ctx, rect: CGRect(x: 0, y: 0, width: width, height: height), dark: false, scale: 1)
        let ink = AereTheme.Swatch.ink.resolved(dark: false)
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: AereTheme.nsTitleFont(size: 40, weight: .bold), .foregroundColor: ink]
        let speedAttrs: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 30, weight: .semibold),
                                                         .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: false)]
        let titleText = NSAttributedString(string: title, attributes: titleAttrs)
        let speedText = NSAttributedString(string: speed, attributes: speedAttrs)
        let titleSize = titleText.size(), speedSize = speedText.size()
        let cardHeight: CGFloat = 66, y: CGFloat = 16
        let titleCard = CGRect(x: 32, y: y, width: titleSize.width + 56, height: cardHeight)
        let speedWidth = speedSize.width + 48
        let speedCard = CGRect(x: CGFloat(width) - 32 - speedWidth - 6, y: y, width: speedWidth, height: cardHeight)
        ScribbleCardPainter.drawCard(ctx, rect: titleCard, seed: AereTheme.seed(for: title), dark: false)
        ScribbleCardPainter.drawCard(ctx, rect: speedCard, seed: AereTheme.seed(for: speed), dark: false, face: .paper)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        titleText.draw(at: NSPoint(x: titleCard.minX + 28, y: titleCard.midY - titleSize.height / 2 + 1))
        speedText.draw(at: NSPoint(x: speedCard.minX + 24, y: speedCard.midY - speedSize.height / 2))
        NSGraphicsContext.current = previous
        // The one red accent: a marker underline under the title.
        let underline = ScribblePen.underline(in: CGRect(x: titleCard.minX + 26, y: titleCard.minY + 9, width: titleSize.width + 4, height: 6),
                                              seed: AereTheme.seed(for: title))
        ctx.addPath(underline.cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: false))
        ctx.setLineWidth(AereTheme.marker)
        ctx.setLineCap(.round)
        ctx.strokePath()
        return ctx.makeImage()
    }

    // MARK: Capture

    /// Forget the pictures taken of web views (call when a page's pixels changed).
    func forgetSnapshots() { snapshots.removeAll() }

    private func snapshot(of web: WKWebView) async -> NSImage? {
        let key = "\(ObjectIdentifier(web).hashValue)-\(Int(web.bounds.width))x\(Int(web.bounds.height))"
        if let cached = snapshots[key] { return cached }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(web.bounds.width * captureScale))
        let image: NSImage? = await withCheckedContinuation { continuation in
            var finished = false
            web.takeSnapshot(with: configuration) { image, _ in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: image)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    guard !finished else { return }
                    finished = true
                    continuation.resume(returning: nil)
                }
            }
        }
        if let image { snapshots[key] = image }
        return image
    }

    /// Renders `layer` with the animated properties at the values they show now. `CALayer.render(in:)` on a
    /// presentation layer mirrors everything under a flipped AppKit view (positions and contents), so the MODEL tree
    /// is rendered instead: each animated property (an attached `CABasicAnimation` of any key path) is set to its
    /// presentation value for the render and put back after, with no commit in between. `render(in:)` applies the
    /// sublayers' opacity and transform but not the receiver's own, so those are applied here.
    private func render(_ layer: CALayer, in ctx: CGContext) {
        let previousActions = CATransaction.disableActions()
        CATransaction.setDisableActions(true)
        var saved: [(layer: CALayer, keyPath: String, value: Any?)] = []
        func materialize(_ node: CALayer) {

            if let keys = node.animationKeys(), let shown = node.presentation() {
                var seen = Set<String>()
                for key in keys {
                    guard let animation = node.animation(forKey: key) as? CABasicAnimation, let keyPath = animation.keyPath,
                          seen.insert(keyPath).inserted else { continue }
                    saved.append((node, keyPath, node.value(forKeyPath: keyPath)))
                    node.setValue(shown.value(forKeyPath: keyPath), forKeyPath: keyPath)
                }
            }
            node.sublayers?.forEach(materialize)
        }
        materialize(layer)
        ctx.saveGState()
        let alpha = CGFloat(layer.opacity)
        if alpha < 1 {
            ctx.setAlpha(alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let anchor = layer.anchorPoint, bounds = layer.bounds
        let cx = bounds.width * anchor.x, cy = bounds.height * anchor.y
        ctx.translateBy(x: cx, y: cy)
        ctx.concatenate(CATransform3DGetAffineTransform(layer.transform))
        ctx.translateBy(x: -cx, y: -cy)
        // AppKit's root layer is geometry flipped (y down); `render(in:)` ignores the receiver's own flag.
        if layer.isGeometryFlipped {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        layer.render(in: ctx)
        if alpha < 1 { ctx.endTransparencyLayer() }
        ctx.restoreGState()
        for entry in saved.reversed() { entry.layer.setValue(entry.value, forKeyPath: entry.keyPath) }
        CATransaction.setDisableActions(previousActions)
    }

    /// The window (and any panels floating over it, e.g. the Command Bar) as the user would see it now: 1920 x 1080.
    func capture(window: NSWindow, panels: [NSWindow] = []) async -> CGImage? {
        guard let content = window.contentView else { failedCaptures += 1; return lastContent }
        content.layoutSubtreeIfNeeded()
        var webViews: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView {
                if !web.isHiddenOrHasHiddenAncestor, web.bounds.width > 1, web.bounds.height > 1 { webViews.append(web) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(content)
        var stand: [NSView] = []
        for web in webViews {
            guard let superview = web.superview, let image = await snapshot(of: web) else { continue }
            let picture = PictureView(frame: web.frame, image: image)
            // A web view moved by its layer (the history swipe's nudge) shows its picture moved the same way.
            if let transform = (web.layer?.presentation() ?? web.layer)?.transform, !CATransform3DIsIdentity(transform) {
                picture.wantsLayer = true
                picture.layer?.transform = transform
            }
            superview.addSubview(picture, positioned: .above, relativeTo: web)
            stand.append(picture)
        }
        defer { stand.forEach { $0.removeFromSuperview() } }
        window.displayIfNeeded()
        for panel in panels where panel.isVisible { panel.displayIfNeeded() }
        CATransaction.flush()
        let width = Int((content.bounds.width * captureScale).rounded()), height = Int((content.bounds.height * captureScale).rounded())
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let root = content.layer else { failedCaptures += 1; return lastContent }
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: darkPaper))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: captureScale, y: captureScale)
        render(root, in: ctx)
        let origin = window.contentRect(forFrameRect: window.frame).origin
        for panel in panels where panel.isVisible {
            guard let layer = panel.contentView?.layer else { continue }
            ctx.saveGState()
            ctx.translateBy(x: panel.frame.minX - origin.x, y: panel.frame.minY - origin.y)
            render(layer, in: ctx)
            ctx.restoreGState()
        }
        lastContent = ctx.makeImage()
        return lastContent
    }

    /// A separate window (Settings) drawn centred on the same paper canvas.
    func capture(centred window: NSWindow) async -> CGImage? {
        guard let content = window.contentView, let root = content.layer else { failedCaptures += 1; return lastContent }
        content.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let width = Int(Self.contentPixels.width), height = Int(Self.contentPixels.height)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { failedCaptures += 1; return lastContent }
        ScribbleTexture.fillPaper(ctx, rect: CGRect(x: 0, y: 0, width: width, height: height), dark: false, scale: 1)
        ctx.interpolationQuality = .high
        let size = content.bounds.size
        let zoom = Self.scale * 1.6
        let frame = CGRect(x: (CGFloat(width) - size.width * zoom) / 2, y: CGFloat(height) - 50 - size.height * zoom,
                           width: size.width * zoom, height: size.height * zoom)
        // A checker shadow and an ink outline stand in for the window's frame.
        let shadow = CGPath(roundedRect: frame.offsetBy(dx: 8, dy: -8), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: false), cell: AereTheme.checkerCell)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.clip()
        ctx.translateBy(x: frame.minX, y: frame.minY)
        ctx.scaleBy(x: zoom, y: zoom)
        render(root, in: ctx)
        ctx.restoreGState()
        ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: false))
        ctx.setLineWidth(2)
        ctx.strokePath()
        lastContent = ctx.makeImage()
        return lastContent
    }

    // MARK: Frames

    /// Appends the picture as the next frame under the current caption.
    func append(_ content: CGImage?) async throws {
        guard let content = content ?? lastContent else { throw RecorderError.writer("no picture for frame \(frames)") }
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        guard let pool = adaptor.pixelBufferPool else { throw RecorderError.writer("no pixel buffer pool") }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw RecorderError.writer("no pixel buffer") }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = Int(Self.canvasSize.width), height = Int(Self.canvasSize.height)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RecorderError.writer("no frame context") }
        ctx.draw(content, in: CGRect(x: 0, y: 0, width: Self.contentPixels.width, height: Self.contentPixels.height))
        if let stripImage {
            ctx.draw(stripImage, in: CGRect(x: 0, y: Self.contentPixels.height, width: Self.canvasSize.width, height: Self.stripPixels))
        }
        let time = CMTime(value: CMTimeValue(frames), timescale: Self.fps)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw RecorderError.writer(writer.error?.localizedDescription ?? "append failed at frame \(frames)")
        }
        frames += 1
    }

    /// `seconds` of the last picture, unchanged.
    func still(_ seconds: TimeInterval) async throws {
        for _ in 0..<max(1, Int((seconds * TimeInterval(Self.fps)).rounded())) { try await append(lastContent) }
    }

    func finish() async throws -> Summary {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RecorderError.writer(writer.error?.localizedDescription ?? "finishWriting ended with status \(writer.status.rawValue)")
        }
        return Summary(url: output, frames: frames, duration: videoTime, pixelSize: Self.canvasSize, marks: marks)
    }
}
