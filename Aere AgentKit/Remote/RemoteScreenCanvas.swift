//
//  RemoteScreenCanvas.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) Draws another Mac's screen (`RemotePicture`, RemoteScreen.swift) on this device: one layer that both apps
//  put on their page. Apple's decoder runs in a process of its own, so what that Mac sends is never read in the app itself.
//

#if canImport(AVFoundation) && canImport(CoreMedia)
import AVFoundation
import CoreMedia
import Foundation

@MainActor
public final class RemoteScreenCanvas {
    public let layer = AVSampleBufferDisplayLayer()
    /// What the picture there is measures; nil: there is none.
    public private(set) var size: RemoteScreenSize?
    public var onSize: ((RemoteScreenSize) -> Void)?
    /// It can't go on from what it has: a whole picture, please.
    public var onBroken: (() -> Void)?
    private var format: CMVideoFormatDescription?
    private var observer: (any NSObjectProtocol)?

    public init() {
        layer.videoGravity = .resizeAspect
        observer = NotificationCenter.default.addObserver(forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification, object: layer.sampleBufferRenderer, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.broken() }
        }
    }

    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    public func show(_ picture: RemotePicture) {
        let renderer = layer.sampleBufferRenderer
        // After a fault, or while the app was away.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            guard picture.isWhole else { return broken() }
        }
        // More than it can draw: nothing piles up, and it goes on with a whole one.
        guard renderer.isReadyForMoreMediaData else { return broken() }
        if picture.isWhole {
            guard let sets = picture.parameters, let made = Self.format(sets.sequence, sets.picture) else { return broken() }
            format = made
        }
        guard let format, let sample = Self.sample(picture.slices, format) else { return broken() }
        renderer.enqueue(sample)
        guard picture.size != size else { return }
        size = picture.size
        onSize?(picture.size)
    }

    /// Nothing of it stays to be seen.
    public func clear() {
        format = nil
        size = nil
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    private func broken() {
        format = nil
        onBroken?()
    }

    private static func format(_ sequence: Data, _ picture: Data) -> CMVideoFormatDescription? {
        var made: CMVideoFormatDescription?
        let status = sequence.withUnsafeBytes { first in
            picture.withUnsafeBytes { second -> OSStatus in
                guard let one = first.bindMemory(to: UInt8.self).baseAddress, let two = second.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: [one, two], parameterSetSizes: [first.count, second.count],
                                                                           nalUnitHeaderLength: 4, formatDescriptionOut: &made)
            }
        }
        guard status == noErr, let made else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(made)
        return size.width > 0 && size.height > 0 && size.width <= 5_120 && size.height <= 5_120 ? made : nil
    }

    private static func sample(_ data: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard !data.isEmpty, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                                dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              data.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }) == noErr else { return nil }
        var sample: CMSampleBuffer?, length = data.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // No clock of its own: each is drawn as soon as it is there.
        if let about = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(about) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(about, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
#endif
