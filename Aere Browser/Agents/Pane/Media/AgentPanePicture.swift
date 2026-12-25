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
import UniformTypeIdentifiers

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
    static func read(_ file: URL, _ type: AgentMediaType, atMost pixels: CGFloat = maxPixels) async -> AgentPanePicture? {
        if type.kind == .video { return await poster(of: file) }
        if type == .svg { return vector(file, atMost: pixels) }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let size = size(in: source) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(pixels, max(size.width, size.height))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, best(in: source), options as CFDictionary) else { return nil }
        return AgentPanePicture(image: image, size: size,
                                moves: [.gif, .png, .webp].contains(type) && size.width * size.height <= maxMovingArea && CGImageSourceGetCount(source) > 1)
    }

    /// From the file's first bytes.
    static func size(of file: URL) -> NSSize? { CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(size(in:)) }

    static func size(of data: Data) -> NSSize? { CGImageSourceCreateWithData(data as CFData, nil).flatMap(size(in:)) }

    /// An icon holds the same picture in several sizes: the biggest.
    private static func best(in source: CGImageSource) -> Int {
        guard CGImageSourceGetType(source) as String? == UTType.ico.identifier else { return 0 }
        func width(_ index: Int) -> Int {
            ((CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        }
        return (0..<min(32, CGImageSourceGetCount(source))).max { width($0) < width($1) } ?? 0
    }

    private static func size(in source: CGImageSource) -> NSSize? {
        guard let about = CGImageSourceCopyPropertiesAtIndex(source, best(in: source), nil) as? [CFString: Any], let width = (about[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (about[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width >= 1, height >= 1, width * height <= maxArea else { return nil }
        let turned = ((about[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
    }

    /// A drawing as a png file of its own, big and on white, as Quick Look has it. Nil: it can't be drawn.
    @concurrent static func large(_ file: URL) async -> URL? {
        guard let picture = await read(file, .svg, atMost: 2400) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(AgentPaneMediaPlayer.folderPrefix + UUID().uuidString, isDirectory: true)
        let page = CGRect(x: 0, y: 0, width: picture.image.width, height: picture.image.height), out = folder.appendingPathComponent("picture.png")
        guard let context = CGContext(data: nil, width: picture.image.width, height: picture.image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(page)
        context.draw(picture.image, in: page)
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              (try? data.write(to: out)) != nil else { return nil }
        return out
    }

    static func forget(_ large: URL?) { if let large { try? FileManager.default.removeItem(at: large.deletingLastPathComponent()) } }

    private static func vector(_ file: URL, atMost pixels: CGFloat) -> AgentPanePicture? {
        guard let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, bytes <= AgentPaneMediaDesk.maxVectorBytes,
              let data = try? Data(contentsOf: file), AgentPaneVectorCheck.isFine(data),
              let drawing = NSImage(data: data), drawing.size.width >= 1, drawing.size.height >= 1, drawing.size.width.isFinite, drawing.size.height.isFinite else { return nil }
        let scale = min(pixels > maxPixels ? 16 : 2, pixels / max(drawing.size.width, drawing.size.height))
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
        let frames = AVAssetImageGenerator(asset: AVURLAsset(url: file, options: [
            // (A video file can name others, on the web too.)
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ]))
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        guard let image = try? await frames.image(at: .zero).image else { return nil }
        return AgentPanePicture(image: image, size: NSSize(width: image.width, height: image.height), moves: false)
    }
}

/// A drawing is a program for its reader: one that unfolds without end, or asks for something else, isn't opened.
nonisolated final class AgentPaneVectorCheck: NSObject, XMLParserDelegate {
    private static let maxParts = 100_000
    /// The parts of each piece, and the pieces drawn in it, with how often: "" is the whole drawing, "#name" an element with
    /// a name, ".class" and "<element" what the style gives to those.
    private var parts: [String: Int] = [:]
    private var uses: [String: [String: Int]] = [:]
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
        guard parser.parse(), !check.isBad, check.takeStyle() else { return false }
        var sums: [String: Int] = [:]
        var path: Set<String> = []
        func sum(_ name: String) -> Int {
            if let sum = sums[name] { return sum }
            guard path.insert(name).inserted, path.count < 600 else { return maxParts + 1 }
            defer { path.remove(name) }
            var total = check.parts[name] ?? 0
            for (used, times) in check.uses[name] ?? [:] where total <= maxParts {
                let (more, isTooMany) = sum(used).multipliedReportingOverflow(by: times)
                total = isTooMany ? maxParts + 1 : min(maxParts + 1, total + min(more, maxParts + 1))
            }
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
        // (A backslash can spell any of it another way.)
        guard !style.contains("\\"), !style.localizedCaseInsensitiveContains("@import") else { return false }
        return addresses(in: style).allSatisfy { isOwn($0) || $0.lowercased().hasPrefix("data:") && !$0.lowercased().hasPrefix("data:image/svg") }
    }

    private static func addresses(in style: String) -> [String] {
        style.matches(of: #/url\(\s*["']?([^"')]*)/#.ignoresCase()).map { String($0.output.1).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// The style sheet's own uses, by the element or class they are for.
    private func takeStyle() -> Bool {
        let style = style.replacing(#/(?s:/\*.*?\*/)/#, with: " ")
        guard Self.isOwn(style: style) else { return false }
        for rule in style.matches(of: #/([^{}]*)\{([^{}]*)\}/#) {
            let used = Self.addresses(in: String(rule.output.2)).filter { $0.hasPrefix("#") }
            guard !used.isEmpty else { continue }
            for selector in rule.output.1.split(separator: ",") {
                // (The last part says which element it is.)
                guard let last = selector.split(whereSeparator: { $0.isWhitespace || ">+~".contains($0) }).last,
                      let own = last.firstMatch(of: #/^([A-Za-z][\w\-]*)?(?:([.\#])([\w\-]+))?/#) else { return false }
                let piece: String
                if let mark = own.output.2, let name = own.output.3 { piece = mark + String(name) }
                else if let element = own.output.1 { piece = "<" + element.lowercased() }
                else { return false }
                for address in used { uses[piece, default: [:]][address, default: 0] += 1 }
            }
        }
        return true
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let element = element.lowercased().split(separator: ":").last.map(String.init) ?? ""
        let name = attributes["id"].flatMap { $0.isEmpty ? nil : "#" + $0 }
        if let name {
            // (A piece is part of the one it stands in.)
            use(name)
            names.append(name)
        }
        open.append((element, name))
        parts[names[names.count - 1], default: 0] += 1
        use("<" + element)
        if element == "style" { isInStyle = true }
        if element == "script" || element == "foreignobject" { isBad = true }
        for (key, value) in attributes {
            let key = key.lowercased()
            if key == "src" || key.hasSuffix(":src") || key.hasPrefix("on") {
                isBad = true
            } else if key == "class" {
                for name in value.split(whereSeparator: \.isWhitespace).prefix(20) { use("." + name) }
            } else if key == "href" || key.hasSuffix(":href") {
                // (Where a link in it leads to isn't drawn.)
                guard element != "a" else { continue }
                if Self.isOwn(value) { useAddress(value) } else { isBad = true }
            } else if !key.contains(":"), key == "style" || value.localizedCaseInsensitiveContains("url") || value.contains("\\") {
                if !Self.isOwn(style: value) { isBad = true }
                Self.addresses(in: value).forEach(useAddress)
            }
        }
        if isBad || open.count > 256 { isBad = true; parser.abortParsing() }
    }

    private func use(_ piece: String) { uses[names[names.count - 1], default: [:]][piece, default: 0] += 1 }

    private func useAddress(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("#"), address.count > 1 { use(address) }
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        if target.lowercased() == "xml-stylesheet" { isBad = true; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard let ended = open.popLast() else { return }
        if ended.name != nil { names.removeLast() }
        if ended.element == "style" { isInStyle = false }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if isInStyle { style += string } }

    func parser(_ parser: XMLParser, foundCDATA block: Data) { if isInStyle { style += String(data: block, encoding: .utf8) ?? "" } }
}
