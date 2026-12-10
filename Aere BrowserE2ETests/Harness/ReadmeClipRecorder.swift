@testable import Aere_Browser
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import WebKit

/// Writes one README clip: each frame is the window (captured from its own layers by `SmoothnessDemoRecorder`, at
/// 2.5x for sharp zoom-ins) laid on Aere's dot-grid paper with a hard checker shadow and an ink outline, seen through
/// a camera that can ease in on a part of the window and back out. Nothing is shown on screen.
///
/// The camera is a rectangle in "stage" coordinates (the output canvas at zoom 1). `camera(focus:zoom:seconds:)`
/// eases it to a new rectangle over the next frames, whether they are new captures (`frame()`) or repeats of the last
/// one (`hold(_:)`).
@MainActor
final class ReadmeClipRecorder {
    static let fps: Int32 = 30
    static let outputSize = CGSize(width: 1600, height: 1000)
    /// Where the window sits on the stage at zoom 1 (CG coordinates, y up).
    static let windowRect: CGRect = {
        let width: CGFloat = 1440, height = width * SmoothnessDemoRecorder.windowPoints.height / SmoothnessDemoRecorder.windowPoints.width
        return CGRect(x: (outputSize.width - width) / 2, y: (outputSize.height - height) / 2 + 6, width: width, height: height)
    }()

    let output: URL
    let dark: Bool
    private let capturer: SmoothnessDemoRecorder
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let scratch: URL
    private(set) var frames = 0
    private var lastWindow: CGImage?
    private var camera = CGRect(origin: .zero, size: outputSize)
    private var cameraFrom = CGRect(origin: .zero, size: outputSize)
    private var cameraTo = CGRect(origin: .zero, size: outputSize)
    private var cameraStep = 0
    private var cameraSteps = 0

    init(output: URL, dark: Bool = false) throws {
        self.output = output
        self.dark = dark
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-readme-\(UUID().uuidString).mp4")
        capturer = try SmoothnessDemoRecorder(output: scratch, bitrate: 1_000_000)
        capturer.captureScale = 2.5
        capturer.darkPaper = dark
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let width = Int(Self.outputSize.width), height = Int(Self.outputSize.height)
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
                AVVideoAverageBitRateKey: 6_000_000,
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
        writer.add(input)
        guard writer.startWriting() else {
            throw SmoothnessDemoRecorder.RecorderError.writer(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)
    }

    // MARK: Camera

    /// Converts a point in window content coordinates (AppKit, y up) to stage coordinates.
    static func stagePoint(_ point: NSPoint, windowSize: NSSize = SmoothnessDemoRecorder.windowPoints) -> CGPoint {
        CGPoint(x: windowRect.minX + point.x * windowRect.width / windowSize.width,
                y: windowRect.minY + point.y * windowRect.height / windowSize.height)
    }

    /// Eases the camera over `seconds` to `zoom` x centred on `focus` (window content coordinates; nil = the whole
    /// stage). The rectangle is kept on the stage.
    func camera(focus: NSPoint?, zoom: CGFloat, seconds: TimeInterval) {
        let size = CGSize(width: Self.outputSize.width / max(1, zoom), height: Self.outputSize.height / max(1, zoom))
        let centre = focus.map { Self.stagePoint($0) } ?? CGPoint(x: Self.outputSize.width / 2, y: Self.outputSize.height / 2)
        var rect = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        rect.origin.x = min(max(0, rect.minX), Self.outputSize.width - size.width)
        rect.origin.y = min(max(0, rect.minY), Self.outputSize.height - size.height)
        cameraFrom = camera
        cameraTo = rect
        cameraStep = 0
        cameraSteps = max(1, Int((seconds * Double(Self.fps)).rounded()))
    }

    var cameraIsMoving: Bool { cameraStep < cameraSteps }

    private func advanceCamera() {
        guard cameraStep < cameraSteps else { camera = cameraTo; return }
        cameraStep += 1
        let t = Double(cameraStep) / Double(cameraSteps)
        let e = CGFloat(t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
        camera = CGRect(x: lerp(cameraFrom.minX, cameraTo.minX), y: lerp(cameraFrom.minY, cameraTo.minY),
                        width: lerp(cameraFrom.width, cameraTo.width), height: lerp(cameraFrom.height, cameraTo.height))
    }

    // MARK: Frames

    /// Forget the pictures taken of web views (call after a page changed).
    func forgetSnapshots() { capturer.forgetSnapshots() }

    /// Captures the window now and appends it as the next frame.
    func frame(_ window: NSWindow, panels: [NSWindow] = []) async throws {
        if let image = await capturer.capture(window: window, panels: panels) { lastWindow = image }
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        try append()
    }

    /// `seconds` of the last captured window (the camera keeps moving).
    func hold(_ seconds: TimeInterval) async throws {
        for _ in 0..<max(1, Int((seconds * Double(Self.fps)).rounded())) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            try append()
        }
    }

    /// Holds until the camera has arrived.
    func settleCamera() async throws {
        while cameraIsMoving { try await hold(1 / Double(Self.fps)) }
    }

    private func append() throws {
        guard let window = lastWindow else { throw SmoothnessDemoRecorder.RecorderError.writer("no picture yet") }
        advanceCamera()
        guard let pool = adaptor.pixelBufferPool else { throw SmoothnessDemoRecorder.RecorderError.writer("no pixel buffer pool") }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw SmoothnessDemoRecorder.RecorderError.writer("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = Int(Self.outputSize.width), height = Int(Self.outputSize.height)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw SmoothnessDemoRecorder.RecorderError.writer("no frame context") }
        Self.drawStage(window, camera: camera, dark: dark, in: ctx)
        let time = CMTime(value: CMTimeValue(frames), timescale: Self.fps)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw SmoothnessDemoRecorder.RecorderError.writer(writer.error?.localizedDescription ?? "append failed at frame \(frames)")
        }
        frames += 1
    }

    /// Paper, the window's checker shadow, the window and its ink outline, seen through `camera`.
    static func drawStage(_ window: CGImage, camera: CGRect, dark: Bool, in ctx: CGContext) {
        let scale = outputSize.width / camera.width
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -camera.minX, y: -camera.minY)
        ctx.interpolationQuality = .high
        ScribbleTexture.fillPaper(ctx, rect: CGRect(origin: .zero, size: outputSize), dark: dark, scale: 1)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let frame = windowRect
        let radius: CGFloat = 14
        let shadow = CGPath(roundedRect: frame.offsetBy(dx: 10, dy: -10), cornerWidth: radius, cornerHeight: radius, transform: nil)
        ScribbleTexture.fillChecker(ctx, area: shadow, color: ink, cell: AereTheme.checkerCell)
        let outline = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        ctx.draw(window, in: frame)
        ctx.restoreGState()
        ctx.addPath(outline)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(2.2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// One still of the stage at zoom 1 as a PNG (no video frame).
    func writeStill(to url: URL, window: NSWindow, size: CGSize = CGSize(width: 1600, height: 1000)) async throws {
        if let image = await capturer.capture(window: window) { lastWindow = image }
        guard let image = lastWindow,
              let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw SmoothnessDemoRecorder.RecorderError.writer("no still") }
        ctx.scaleBy(x: size.width / Self.outputSize.width, y: size.height / Self.outputSize.height)
        Self.drawStage(image, camera: CGRect(origin: .zero, size: Self.outputSize), dark: dark, in: ctx)
        guard let still = ctx.makeImage() else { throw SmoothnessDemoRecorder.RecorderError.writer("no still image") }
        let rep = NSBitmapImageRep(cgImage: still)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        _ = try? await capturer.finish()
        try? FileManager.default.removeItem(at: scratch)
        guard writer.status == .completed else {
            throw SmoothnessDemoRecorder.RecorderError.writer(writer.error?.localizedDescription ?? "finishWriting failed")
        }
    }
}
