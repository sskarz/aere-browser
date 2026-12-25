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
    static let maxArea: CGFloat = 64_000_000
    /// Every frame of one that moves is opened whole: a bigger one stands still.
    static let maxMovingArea: CGFloat = 4_000_000

    /// Off the main thread. Nil when it is no picture macOS can read.
    static func read(_ file: URL, _ type: AgentMediaType) async -> AgentPanePicture? {
        if type.kind == .video { return await poster(of: file) }
        if type == .svg { return vector(file) }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let size = size(in: source) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(size.width, size.height))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return AgentPanePicture(image: image, size: size,
                                moves: [.gif, .png, .webp].contains(type) && size.width * size.height <= maxMovingArea && CGImageSourceGetCount(source) > 1)
    }

    /// From the file's first bytes.
    static func size(of file: URL) -> NSSize? { CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(size(in:)) }

    static func size(of data: Data) -> NSSize? { CGImageSourceCreateWithData(data as CFData, nil).flatMap(size(in:)) }

    private static func size(in source: CGImageSource) -> NSSize? {
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = (about[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (about[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width >= 1, height >= 1, width * height <= maxArea else { return nil }
        let turned = ((about[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
    }

    private static func vector(_ file: URL) -> AgentPanePicture? {
        guard let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, bytes <= AgentPaneMediaDesk.maxVectorBytes,
              let data = try? Data(contentsOf: file), AgentPaneVectorCheck.isFine(data),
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

/// A drawing is a program for its reader: one that unfolds without end, or asks for something else, isn't opened.
nonisolated final class AgentPaneVectorCheck: NSObject, XMLParserDelegate {
    private static let maxParts = 100_000
    /// The parts of each named element (the whole drawing is ""), and the named ones it draws again.
    private var parts: [String: Int] = [:]
    private var uses: [String: [String]] = [:]
    private var open: [(element: String, name: String?)] = []
    private var names: [String] = [""]
    private var isInStyle = false
    private var style = ""
    private var isBad = false

    static func isFine(_ data: Data) -> Bool {
        // (No entities: a small file can unfold into gigabytes. In another encoding they couldn't be seen here.)
        guard let text = String(data: data, encoding: .utf8), !text.localizedCaseInsensitiveContains("<!ENTITY") else { return false }
        let check = AgentPaneVectorCheck()
        let parser = XMLParser(data: data)
        parser.delegate = check
        guard parser.parse(), !check.isBad, isOwn(style: check.style) else { return false }
        var sums: [String: Int] = [:]
        var path: Set<String> = []
        func sum(_ name: String) -> Int {
            if let sum = sums[name] { return sum }
            guard path.insert(name).inserted, path.count < 200 else { return maxParts + 1 }
            defer { path.remove(name) }
            var total = check.parts[name] ?? 0
            for used in check.uses[name] ?? [] where total <= maxParts { total += sum(used) }
            sums[name] = total
            return total
        }
        return sum("") <= maxParts
    }

    private static func isOwn(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return address.isEmpty || address.hasPrefix("#") || address.hasPrefix("data:image/") && !address.hasPrefix("data:image/svg")
    }

    private static func isOwn(style: String) -> Bool {
        guard !style.localizedCaseInsensitiveContains("@import") else { return false }
        return style.matches(of: #/url\(\s*["']?([^"')]*)/#.ignoresCase()).allSatisfy { isOwn(String($0.output.1)) || $0.output.1.lowercased().hasPrefix("data:") }
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let element = element.lowercased().split(separator: ":").last.map(String.init) ?? ""
        let name = attributes["id"].flatMap { $0.isEmpty ? nil : $0 }
        open.append((element, name))
        if let name { names.append(name) }
        for name in names { parts[name, default: 0] += 1 }
        if element == "style" { isInStyle = true }
        for (key, value) in attributes {
            let key = key.lowercased()
            if key == "href" || key.hasSuffix(":href") {
                // (Where a link in it leads to isn't drawn.)
                guard element != "a" else { continue }
                if Self.isOwn(value) { use(value) } else { isBad = true }
            } else if value.contains("url(") {
                if !Self.isOwn(style: value) { isBad = true }
                for match in value.matches(of: #/url\(\s*["']?(\#[^"')]*)/#) { use(String(match.output.1)) }
            }
        }
        if isBad || open.count > 256 { isBad = true; parser.abortParsing() }
    }

    private func use(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.hasPrefix("#"), address.count > 1 else { return }
        for name in names { uses[name, default: []].append(String(address.dropFirst())) }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard let ended = open.popLast() else { return }
        if ended.name != nil { names.removeLast() }
        if ended.element == "style" { isInStyle = false }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if isInStyle { style += string } }

    func parser(_ parser: XMLParser, foundCDATA block: Data) { if isInStyle { style += String(data: block, encoding: .utf8) ?? "" } }
}
