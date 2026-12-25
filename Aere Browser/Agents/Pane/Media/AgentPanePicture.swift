//
//  AgentPanePicture.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) A picture of a chat, read from its file no bigger than it is drawn (docs/features/chat-media.md).
//

import AereAgentKit
import AppKit
import AVFoundation
import ImageIO

nonisolated final class AgentPanePicture: @unchecked Sendable {
    let image: CGImage
    /// Its own size, upright.
    let size: NSSize
    /// It has more than one frame.
    let moves: Bool

    private init(image: CGImage, size: NSSize, moves: Bool) { (self.image, self.size, self.moves) = (image, size, moves) }

    var cost: Int { image.bytesPerRow * image.height }
    var isSeeThrough: Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) }

    /// The longest side drawn, in pixels.
    static let maxPixels: CGFloat = 1200
    /// A file may say it is a picture of any size: past this it isn't opened.
    static let maxArea: CGFloat = 150_000_000

    /// Off the main thread. Nil when it is no picture macOS can read.
    static func read(_ file: URL, _ type: AgentMediaType) async -> AgentPanePicture? {
        if type.kind == .video { return await poster(of: file) }
        if type == .svg { return vector(file) }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let size = size(in: source) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(size.width, size.height))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return AgentPanePicture(image: image, size: size, moves: [.gif, .png, .webp].contains(type) && CGImageSourceGetCount(source) > 1)
    }

    /// From the file's first bytes.
    static func size(of file: URL) -> NSSize? { CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(size(in:)) }

    private static func size(in source: CGImageSource) -> NSSize? {
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = (about[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (about[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width >= 1, height >= 1, width * height <= maxArea else { return nil }
        let turned = ((about[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
    }

    private static func vector(_ file: URL) -> AgentPanePicture? {
        // (No entities: a small file can unfold into gigabytes.)
        guard let data = try? Data(contentsOf: file), data.count <= AgentPaneMediaDesk.maxVectorBytes, data.range(of: Data("<!ENTITY".utf8)) == nil,
              let drawing = NSImage(data: data), drawing.size.width >= 1, drawing.size.height >= 1, drawing.size.width.isFinite, drawing.size.height.isFinite else { return nil }
        let scale = min(2, maxPixels / max(drawing.size.width, drawing.size.height))
        let width = Int((drawing.size.width * scale).rounded(.up)), height = Int((drawing.size.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        drawing.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage().map { AgentPanePicture(image: $0, size: drawing.size, moves: false) }
    }

    /// A video's first picture.
    private static func poster(of file: URL) async -> AgentPanePicture? {
        let frames = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        guard let image = try? await frames.image(at: .zero).image else { return nil }
        return AgentPanePicture(image: image, size: NSSize(width: image.width, height: image.height), moves: false)
    }
}
