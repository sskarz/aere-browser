//
//  RemoteScreenEncoder.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) Pixels into H.264 pictures that travel (`RemotePicture`), by the hardware: for a Mac's screen
//  (`ScreenCamera`), and on the phone for that of the Mac that isn't there. One picture at a time, no picture ever waits for a later one.
//  Used on one queue only.
//

#if canImport(VideoToolbox)
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

nonisolated public final class RemoteScreenEncoder {
    private var session: VTCompressionSession?
    private var size = RemoteScreenSize(0, 0)
    private var needsWhole = true
    /// It keeps a picture until the next one comes, unless it is told that there is none.
    private var holdsBack = false
    private var lastTime = CMTime.zero
    /// Bits in a second.
    public var rate: Double { didSet { if let session { setRate(session) } } }

    public init(rate: Double) { self.rate = rate }
    deinit { drop() }

    /// The next one builds on nothing before.
    public func startOver() { needsWhole = true }

    public func drop() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        needsWhole = true
    }

    /// `done` is called once, on a queue of the system's; nil: it came to nothing. False: there is no encoder now, and `done` isn't called.
    public func encode(_ pixels: CVPixelBuffer, done: @escaping @Sendable (RemotePicture?) -> Void) -> Bool {
        let now = RemoteScreenSize(CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
        if session == nil || now != size { make(now) }
        guard let session else { return false }
        var time = CMClockGetTime(CMClockGetHostTimeClock())
        if time <= lastTime { time = CMTimeAdd(lastTime, CMTime(value: 1, timescale: 1_000)) }
        lastTime = time
        let options = needsWhole ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue as Any] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: time, duration: .invalid, frameProperties: options, infoFlagsOut: nil) { status, _, sample in
            done(status == noErr ? sample.flatMap { Self.picture($0, now) } : nil)
        }
        if status == noErr {
            needsWhole = false
            if holdsBack { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
        } else {
            // (After sleep the hardware wants a new one.)
            drop()
            done(nil)
        }
        return true
    }

    private func make(_ size: RemoteScreenSize) {
        drop()
        func made(_ specification: CFDictionary?) -> VTCompressionSession? {
            var session: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_H264, encoderSpecification: specification,
                                                    imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            return status == noErr ? session : nil
        }
        // One without delay; a virtual Mac has none, and no iPhone in the Simulator.
        let quick = made([kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue as Any] as CFDictionary)
        guard let session = quick ?? made(nil) else { return }
        holdsBack = quick == nil
        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(session, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, RemoteScreenPace.most as CFNumber)
        // Whole ones only when the device asks: they are many times larger.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, Int32.max as CFNumber)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setRate(session)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.session = session
        self.size = size
    }

    private func setRate(_ session: VTCompressionSession) { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(rate) as CFNumber) }

    private static func picture(_ sample: CMSampleBuffer, _ size: RemoteScreenSize) -> RemotePicture? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = Data(count: length)
        guard length > 0, bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }) == noErr,
              var units = RemotePicture.units(of: bytes), !units.isEmpty else { return nil }
        let about = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
        let isWhole = about?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        if isWhole {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
            var sets: [Data] = []
            for index in 0..<2 {
                var start: UnsafePointer<UInt8>?, length = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &start, parameterSetSizeOut: &length,
                                                                         parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let start else { return nil }
                sets.append(Data(bytes: start, count: length))
            }
            units = sets + units
        }
        return RemotePicture(isWhole: isWhole, size: size, units: units)
    }
}
#endif
