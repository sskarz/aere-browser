//
//  ScreenCamera.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) One display of this Mac as H.264 pictures, for one device that looks at it (`ScreenShare`).
//
//  A picture is made only when one is asked for (`next()`), from the newest there is: whatever changed meanwhile is in it, and nothing is made
//  that would only wait. A screen that stands still costs nothing. Its last picture is made better a few times, because one taken in the
//  middle of a movement is coarse, and then it is the one that is read.
//
//  Everything here happens on `queue`. macOS says when something on the screen changed (ScreenCaptureKit), and `RemoteScreenEncoder` makes
//  the pictures.
//

import AereAgentKit
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

nonisolated final class ScreenCamera: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// One that was asked for; nil: it came to nothing, ask again.
    private let onPicture: @MainActor (RemotePicture?) -> Void
    /// macOS ended it: the display is gone, or the person took the permission back. `isStopped`: they pressed macOS's own Stop.
    private let onEnd: @MainActor (_ isStopped: Bool) -> Void
    private let queue = DispatchQueue(label: "aere.screen.camera", qos: .userInteractive)
    private var stream: SCStream?
    private var isOver = false

    /// What the stream should be set to, and is. One change at a time, always to the newest.
    private struct Setting: Equatable {
        var display: CGDirectDisplayID
        var size: RemoteScreenSize
        var windows: Set<CGWindowID>
    }
    private var wanted: Setting?, applied: Setting?
    private var isRunning = false, isSetting = false

    private var newest: CVPixelBuffer?
    /// `newest` wasn't sent yet.
    private var isNew = false
    private var isAsked = false
    private var better = 0
    private static let betterTimes = 3, betterAfter: TimeInterval = 0.12
    private var step = 0

    private let encoder: RemoteScreenEncoder

    init(rate: Double, onPicture: @escaping @MainActor (RemotePicture?) -> Void, onEnd: @escaping @MainActor (_ isStopped: Bool) -> Void) {
        encoder = RemoteScreenEncoder(rate: rate)
        self.onPicture = onPicture
        self.onEnd = onEnd
    }

    /// (Tests) What there is to see instead of this Mac's screen, which nobody's test run may look at.
    @MainActor static var drawn: (@Sendable (RemoteScreenSize) -> CVPixelBuffer?)?
    /// macOS lets Aere see the screen.
    @MainActor static var isAllowed: Bool { MacScreen.systemForTests.map(\.shows) ?? (drawn != nil || CGPreflightScreenCaptureAccess()) }

    // MARK: On and off

    /// `leavingOut`: windows of Aere's own that only the person at this Mac is to see. False: it didn't start.
    func start(_ display: CGDirectDisplayID, size: RemoteScreenSize, leavingOut windows: Set<CGWindowID>) async -> Bool {
        if let drawn = await Self.drawn { return show(drawn(size)) }
        do {
            guard let (filter, found) = try await Self.filter(display, windows) else { return false }
            let stream = SCStream(filter: filter, configuration: Self.configuration(size), delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            guard queue.sync(execute: { () -> Bool in
                guard !isOver else { return false }
                self.stream = stream
                applied = Setting(display: display, size: size, windows: found)
                if wanted == nil { wanted = Setting(display: display, size: size, windows: windows) }
                return true
            }) else { return false }
            try await stream.startCapture()
            // It was ended while it started.
            if queue.sync(execute: { isOver }) { try? await stream.stopCapture() }
            queue.async { [self] in
                isRunning = true
                set()
            }
            return true
        } catch { return false }
    }

    private func show(_ picture: CVPixelBuffer?) -> Bool {
        queue.sync {
            guard !isOver, let picture else { return false }
            (newest, isNew) = (picture, true)
            if isAsked { make() }
            return true
        }
    }

    /// Another size, or other windows: a second device came, with a pill of its own. Also while it starts.
    func fit(_ size: RemoteScreenSize, of display: CGDirectDisplayID, leavingOut windows: Set<CGWindowID>) {
        queue.async { [self] in
            wanted = Setting(display: display, size: size, windows: windows)
            set()
        }
    }

    private func set() {
        guard isRunning, !isOver, !isSetting, let stream, let wanted, let applied, wanted != applied else { return }
        isSetting = true
        Task { [self] in
            var now = wanted
            if wanted.size != applied.size { try? await stream.updateConfiguration(Self.configuration(wanted.size)) }
            // (A window that is only just there may not be known yet: the next time it is.)
            if wanted.windows != applied.windows {
                now.windows = applied.windows
                if let (filter, found) = try? await Self.filter(wanted.display, wanted.windows), (try? await stream.updateContentFilter(filter)) != nil { now.windows = found }
            }
            queue.async { [self, now] in
                isSetting = false
                self.applied = now
                if self.wanted != wanted { set() }
            }
        }
    }

    /// And which of the windows macOS knows.
    private static func filter(_ display: CGDirectDisplayID, _ windows: Set<CGWindowID>) async throws -> (SCContentFilter, Set<CGWindowID>)? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let out = content.windows.filter { windows.contains($0.windowID) }
        return content.displays.first { $0.displayID == display }.map { (SCContentFilter(display: $0, excludingWindows: out), Set(out.map(\.windowID))) }
    }

    func end() {
        queue.async { [self] in
            guard !isOver else { return }
            isOver = true
            let stream = stream
            self.stream = nil
            newest = nil
            encoder.drop()
            Task { try? await stream?.stopCapture() }
        }
    }

    private static func configuration(_ size: RemoteScreenSize) -> SCStreamConfiguration {
        let it = SCStreamConfiguration()
        it.width = size.width
        it.height = size.height
        it.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(RemoteScreenPace.most))
        // One is kept here, and one is with the encoder.
        it.queueDepth = 5
        it.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        it.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        it.colorSpaceName = CGColorSpace.sRGB
        it.showsCursor = true
        it.capturesAudio = false
        return it
    }

    // MARK: Pictures

    /// The next one, as soon as there is something new to see.
    func next() {
        queue.async { [self] in
            isAsked = true
            if isNew { make() } else { improveSoon() }
        }
    }

    /// A whole one: the device has nothing to build on.
    func again() {
        queue.async { [self] in
            encoder.startOver()
            isNew = newest != nil
            better = 0
            if isAsked, isNew { make() }
        }
    }

    func carry(_ rate: Double) {
        queue.async { [self] in encoder.rate = rate }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !isOver, sample.isValid,
              let about = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = (about[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:)), status == .complete, let picture = sample.imageBuffer else { return }
        newest = picture
        isNew = true
        better = 0
        if isAsked { make() }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { [self] in
            guard !isOver else { return }
            let isStopped = (error as? SCStreamError)?.code == .userStopped
            Task { @MainActor in onEnd(isStopped) }
        }
    }

    private func improveSoon() {
        guard newest != nil, better < Self.betterTimes else { return }
        step += 1
        let step = step
        queue.asyncAfter(deadline: .now() + Self.betterAfter) { [self] in
            guard step == self.step, isAsked, !isNew, !isOver, newest != nil else { return }
            better += 1
            make()
        }
    }

    private func make() {
        guard let newest, !isOver else { return }
        step += 1
        // (Tried again with the next one the screen brings.)
        guard encoder.encode(newest, done: { [self] picture in
            if let picture { Task { @MainActor in onPicture(picture) } } else { lost() }
        }) else { return }
        isAsked = false
        isNew = false
    }

    /// The ones after it would build on a picture that nobody has: a new encoder, and a whole one. (Not at once, should it go on like that.)
    private func lost() {
        queue.asyncAfter(deadline: .now() + 0.1) { [self] in
            guard !isOver else { return }
            encoder.drop()
            isNew = newest != nil
            Task { @MainActor in onPicture(nil) }
        }
    }
}
