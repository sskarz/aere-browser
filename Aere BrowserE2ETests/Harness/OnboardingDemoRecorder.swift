import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@testable import Aere_Browser

/// (M8) Records a scripted walkthrough of the onboarding window to an H.264 `.mp4`, deterministically and off
/// screen: the onboarding runs on a manual clock that the recorder moves one frame (1/30 s) at a time, every frame
/// is drawn with `cacheDisplay` (which calls `draw(_:)`, where the scenes sample the clock) into a 2x bitmap, and
/// the bitmaps are appended to an `AVAssetWriter`. A drawn pointer (`OnboardingPointerView`) glides to the real
/// controls, which are pressed with `performClick`, so the video shows the real panels, imports and window
/// hand-over, not a mock-up. Nothing is shown on the desktop and no screen recording permission is needed.
///
/// Used by the opt-in `OnboardingDemoVideoE2ETests` (set `TEST_RUNNER_AERE_RECORD_ONBOARDING_DEMO=1`).
@MainActor
final class OnboardingDemoRecorder {
    enum RecorderError: LocalizedError {
        case needsManualClock
        case writer(String)
        case stuck(String)

        var errorDescription: String? {
            switch self {
            case .needsManualClock: "The demo recorder needs the onboarding's manual clock (--onboarding-manual-clock)."
            case .writer(let message): "Video writer: \(message)"
            case .stuck(let message): "Demo script stuck: \(message)"
            }
        }
    }

    /// What was recorded.
    struct Summary {
        var url: URL
        var frames: Int
        var duration: TimeInterval
        var pixelSize: CGSize
        /// Video time at which each scene (and the browser window) first appears.
        var marks: [(name: String, time: TimeInterval)]
    }

    static let fps: Int32 = 30
    let pointSize: CGSize
    let scale: CGFloat
    private let controller: OnboardingWindowController
    private let clock: ManualOnboardingClock
    private let output: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let bitmap: NSBitmapImageRep
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private var frames = 0
    private var lastImage: CGImage?
    private var marks: [(name: String, time: TimeInterval)] = []
    private var lastScene: OnboardingScene?
    private var pointer: CGPoint
    private var pointerShown = false

    private var pixelWidth: Int { Int(pointSize.width * scale) }
    private var pixelHeight: Int { Int(pointSize.height * scale) }
    private var frameDuration: TimeInterval { 1 / TimeInterval(Self.fps) }
    var videoTime: TimeInterval { TimeInterval(frames) / TimeInterval(Self.fps) }

    init(controller: OnboardingWindowController, output: URL, pointSize: CGSize = CGSize(width: 1440, height: 900),
         scale: CGFloat = 2, bitrate: Int = 9_000_000) throws {
        guard let clock = controller.clock as? ManualOnboardingClock else { throw RecorderError.needsManualClock }
        self.controller = controller
        self.clock = clock
        self.output = output
        self.pointSize = pointSize
        self.scale = scale
        pointer = CGPoint(x: pointSize.width * 0.62, y: pointSize.height * 0.78)

        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let width = Int(pointSize.width * scale), height = Int(pointSize.height * scale)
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

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else {
            throw RecorderError.writer("can't allocate the frame bitmap")
        }
        rep.size = NSSize(width: pointSize.width, height: pointSize.height)
        bitmap = rep
    }

    // MARK: The walkthrough

    /// The scripted tour: the opening, the four story scenes, importing from a (fake) Chrome and Arc, changing
    /// the Space colour, name and search engine, then "Start Browsing" into the browser window.
    func recordWalkthrough() async throws -> Summary {
        guard let window = controller.window else { throw RecorderError.writer("the onboarding window is gone") }
        window.setContentSize(NSSize(width: pointSize.width, height: pointSize.height))
        controller.rootView.layoutSubtreeIfNeeded()
        controller.importPace = 2.2
        guard writer.startWriting() else { throw RecorderError.writer(writer.error?.localizedDescription ?? "startWriting failed") }
        writer.startSession(atSourceTime: .zero)

        // Opening: the mark draws itself, "Aere" is written, the tagline typed. The pointer arrives late.
        try await hold(5.6)
        showPointer()
        try await click(controller.bar.nextButton, travel: 0.9, dwell: 0.3)
        hidePointer()

        // Story scenes: let each one draw, then Next. The pointer only comes in for the click, so it never sits
        // next to the scenes' own drawn pointer (Peek), and it sets off as the drawing finishes (no dead air).
        for scene in [OnboardingScene.spaces, .split, .peek, .littleArc] {
            try await hold(OnboardingTimeline.wipeDuration + scene.introDuration - 0.45)
            showPointer(at: restingPoint)
            try await click(controller.bar.nextButton, travel: 0.55, dwell: 0.15)
            hidePointer()
        }
        showPointer(at: restingPoint)

        // Import: Chrome and Arc were found (generated fake profiles). Import both.
        try await hold(OnboardingTimeline.wipeDuration + 1.2)
        try await waitFor("browser detection") { !self.controller.importPanel.tiles.isEmpty }
        try await click(controller.importPanel.importButton, travel: 0.8, dwell: 0.3)
        try await finishImport()
        try await hold(1.0)
        if let arc = controller.importPanel.tiles.first(where: { $0.browser.kind == .arc }) {
            try await click(arc, travel: 0.6, dwell: 0.35)
            try await click(controller.importPanel.importButton, travel: 0.55, dwell: 0.25)
            try await finishImport()
            try await hold(1.1)
        }
        try await click(controller.bar.nextButton, travel: 0.7, dwell: 0.15)

        // Where the tabs go: as they are.
        try await hold(OnboardingTimeline.wipeDuration + 1.6)
        try await click(controller.bar.nextButton, travel: 0.5, dwell: 0.15)

        // Customize: rename the Space, give it a colour, pick a search engine (the Chrome import already switched it
        // to the DuckDuckGo it found). The preview follows live.
        try await hold(OnboardingTimeline.wipeDuration + 0.9)
        let panel = controller.customizePanel
        try await click(panel.spaceField, travel: 0.7, dwell: 0.2)
        try await type("Studio", into: panel.spaceField.field)
        if let green = panel.swatches.first(where: { $0.theme == .green }) {
            try await click(green, travel: 0.6, dwell: 0.45)
        }
        if let index = SearchEngine.allCases.firstIndex(of: .kagi), panel.engineChips.indices.contains(index) {
            try await click(panel.engineChips[index], travel: 0.6, dwell: 0.45)
        }
        try await click(controller.bar.nextButton, travel: 0.7, dwell: 0.15)
        hidePointer()

        // You're all set (held briefly on its text), then the closing flourish into the browser window.
        try await hold(OnboardingTimeline.wipeDuration + OnboardingScene.done.introDuration - 0.2)
        showPointer(at: restingPoint)
        try await click(controller.bar.nextButton, travel: 0.6, dwell: 0.1)
        hidePointer()
        try await recordExit()
        return try await finish()
    }

    // MARK: Script steps

    func hold(_ seconds: TimeInterval) async throws {
        for _ in 0..<max(1, Int((seconds * TimeInterval(Self.fps)).rounded())) { try await step() }
    }

    /// Where the pointer comes in from for a click on the bar: lower right, above the buttons.
    private var restingPoint: CGPoint { CGPoint(x: pointSize.width * 0.74, y: pointSize.height * 0.72) }

    func showPointer(at point: CGPoint? = nil) {
        if let point { pointer = point }
        pointerShown = true
        controller.rootView.pointer.isHidden = false
        controller.rootView.pointer.tip = pointer
    }

    func hidePointer() {
        pointerShown = false
        controller.rootView.pointer.isHidden = true
    }

    /// Glides the pointer to `view`'s centre, presses it (ink ring), then waits `dwell`.
    func click(_ view: NSView, travel: TimeInterval, dwell: TimeInterval) async throws {
        controller.rootView.layoutSubtreeIfNeeded()
        guard !view.isHiddenOrHasHiddenAncestor else { throw RecorderError.stuck("\(view.accessibilityIdentifier()) is hidden") }
        let target = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: controller.rootView)
        try await move(to: CGPoint(x: target.x + 6, y: target.y + 4), duration: travel)
        let pressFrames = 8
        for index in 0..<pressFrames {
            controller.rootView.pointer.press = Double(index + 1) / Double(pressFrames + 1)
            if index == pressFrames / 2 {
                if let button = view as? NSButton {
                    button.performClick(nil)
                } else if let box = view as? ScribbleFieldBox {
                    controller.window?.makeFirstResponder(box.field)
                }
            }
            try await step()
        }
        controller.rootView.pointer.press = 0
        try await hold(dwell)
    }

    func move(to target: CGPoint, duration: TimeInterval) async throws {
        let start = pointer
        let count = max(1, Int((duration * TimeInterval(Self.fps)).rounded()))
        // A slight arc, like a hand moving a mouse.
        let control = CGPoint(x: (start.x + target.x) / 2 + (target.y - start.y) * 0.12,
                              y: (start.y + target.y) / 2 - abs(target.x - start.x) * 0.08)
        for index in 1...count {
            let t = CGFloat(OnboardingEase.seg(Double(index) / Double(count), 0, 1))
            let a = 1 - t
            pointer = CGPoint(x: a * a * start.x + 2 * a * t * control.x + t * t * target.x,
                              y: a * a * start.y + 2 * a * t * control.y + t * t * target.y)
            controller.rootView.pointer.tip = pointer
            try await step()
        }
    }

    /// Replaces the field's text one character at a time, as typing would (the panel's delegate applies it live).
    /// A red caret follows the text: steady while typing, one blink after.
    func type(_ text: String, into field: NSTextField) async throws {
        field.stringValue = ""
        notifyChange(field)
        showCaret(in: field)
        try await hold(0.25)
        var typed = ""
        for character in text {
            typed.append(character)
            field.stringValue = typed
            notifyChange(field)
            showCaret(in: field)
            try await hold(0.11)
        }
        try await hold(0.25)
        controller.rootView.pointer.caret = nil
        try await hold(0.2)
        showCaret(in: field)
        try await hold(0.25)
        controller.rootView.pointer.caret = nil
        controller.window?.makeFirstResponder(nil)
    }

    private func showCaret(in field: NSTextField) {
        controller.rootView.layoutSubtreeIfNeeded()
        let box = field.convert(field.bounds, to: controller.rootView)
        let textWidth = field.attributedStringValue.size().width
        let height = min(box.height - 4, (field.font?.pointSize ?? 14) + 5)
        controller.rootView.pointer.caret = CGRect(x: (box.minX + 2 + textWidth + 1).rounded(), y: (box.midY - height / 2).rounded(),
                                                   width: 2, height: height)
    }

    private func notifyChange(_ field: NSTextField) {
        controller.customizePanel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    /// Records frames until the import has finished (the reading itself runs off the main actor).
    private func finishImport() async throws {
        let deadline = Date().addingTimeInterval(20)
        while controller.isImporting {
            guard Date() < deadline else { throw RecorderError.stuck("the import didn't finish") }
            try await step()
            if controller.isImporting { try await Task.sleep(for: .milliseconds(4)) }
        }
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { throw RecorderError.stuck("waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.rootView.layoutSubtreeIfNeeded()
    }

    /// The closing flourish, then a short crossfade into the real browser window, held for a moment.
    private func recordExit() async throws {
        let deadline = Date().addingTimeInterval(20)
        while !controller.isComplete {
            guard Date() < deadline else { throw RecorderError.stuck("the closing flourish didn't end") }
            clock.advance(by: frameDuration)
            controller.tick()
            if controller.isComplete { break }
            try await appendFrame(view: controller.rootView)
        }
        let browser = AereAppController.shared.browserControllers.last
        guard let view = browser?.window?.contentView else { throw RecorderError.stuck("no browser window after onboarding") }
        marks.append((name: "browser", time: videoTime))
        let fade = lastImage
        let fadeFrames = 12
        for index in 0..<Int(2.8 * TimeInterval(Self.fps)) {
            try await Task.sleep(for: .milliseconds(4))  // let the window's first layout and the start page settle
            let alpha = index < fadeFrames ? 1 - CGFloat(index + 1) / CGFloat(fadeFrames + 1) : 0
            try await appendFrame(view: view, overlay: alpha > 0 ? fade : nil, overlayAlpha: alpha)
        }
    }

    private func finish() async throws -> Summary {
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RecorderError.writer(writer.error?.localizedDescription ?? "finishWriting ended with status \(writer.status.rawValue)")
        }
        return Summary(url: output, frames: frames, duration: videoTime,
                       pixelSize: CGSize(width: pixelWidth, height: pixelHeight), marks: marks)
    }

    // MARK: Frames

    /// One frame: the clock moves 1/30 s, the onboarding updates, and the window is drawn.
    private func step() async throws {
        clock.advance(by: frameDuration)
        controller.tick()
        if pointerShown { controller.rootView.pointer.tip = pointer }
        try await appendFrame(view: controller.rootView)
        await Task.yield()
    }

    private func appendFrame(view: NSView, overlay: CGImage? = nil, overlayAlpha: CGFloat = 0) async throws {
        let scene = controller.timeline.scene
        if view === controller.rootView, scene != lastScene {
            lastScene = scene
            marks.append((name: scene.id, time: videoTime))
        }
        let image: CGImage? = autoreleasepool {
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap.cgImage
        }
        guard let image else { throw RecorderError.writer("couldn't draw frame \(frames)") }
        if view === controller.rootView { lastImage = image }
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(2))
        }
        guard let pool = adaptor.pixelBufferPool else { throw RecorderError.writer("no pixel buffer pool") }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw RecorderError.writer("no pixel buffer") }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: pixelWidth, height: pixelHeight,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw RecorderError.writer("no frame context") }
        let rect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        context.setFillColor(AereTheme.Swatch.paper.cgColor(dark: false))
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        if let overlay, overlayAlpha > 0 {
            context.setAlpha(overlayAlpha)
            context.draw(overlay, in: rect)
        }
        let time = CMTime(value: CMTimeValue(frames), timescale: Self.fps)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw RecorderError.writer(writer.error?.localizedDescription ?? "append failed at frame \(frames)")
        }
        frames += 1
    }
}
