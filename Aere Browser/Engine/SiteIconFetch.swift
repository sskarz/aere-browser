//
//  SiteIconFetch.swift
//  Aere Browser
//
//  (M9) Getting a site's icon, off the main actor: the download, the decoding and the files. `FaviconStore` on the Mac and `PhoneIcons` on the
//  iPhone decide when. What is refused and why: FaviconStore.swift, "Hardening".
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum SiteIconFetch {
    /// Largest icon response accepted, in bytes.
    static let maxBytes = 512 * 1024
    /// Largest source image side (pixels) decoded; bigger images are refused (decompression bombs).
    static let maxSourcePixels = 4096
    /// ImageIO types accepted (`CGImageSourceGetType`).
    static let allowedTypes: Set<String> = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.bmp.identifier,
        UTType.tiff.identifier, UTType.ico.identifier, UTType.webP.identifier, UTType.heic.identifier,
    ]

    /// The icon files' name for an origin: its SHA-256 in lower-case hex.
    static func fileStem(for origin: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(origin.utf8)) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    /// A cached icon decoded off the main actor (CGImage is immutable, safe to hand over).
    struct DecodedIcon: @unchecked Sendable {
        let small: CGImage?
        let large: CGImage?
        let date: Date
    }

    /// Decodes a PNG we wrote ourselves (already checked when it was fetched) into a bitmap now, not at first draw. Nil for one with nothing to
    /// see in it: they were kept until 2026-12-25.
    static func decode(_ png: Data) -> CGImage? { bitmap(png).flatMap { isBlank($0) ? nil : $0 } }

    /// A picture with nothing to see in it.
    static func isBlank(_ png: Data) -> Bool { bitmap(png).map(isBlank) ?? false }

    private static func bitmap(_ png: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 256, height <= 256 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Some sites have an empty picture, so that nobody asks again: the letter is better than nothing at all.
    private static func isBlank(_ image: CGImage) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let drawn = context.data else { return false }
        let bytes = UnsafeRawBufferPointer(start: drawn, count: context.bytesPerRow * image.height)
        return !stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 12 }
    }

    struct IconFiles: Sendable {
        let small: URL
        let large: URL
    }

    struct FetchOutcome: Sendable {
        var png32: Data?
        var png64: Data?
        var fromDisk = false
        var date = Date()
        var rejections: [String] = []
    }

    /// No cookies, credentials or cache; short timeouts.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.httpAdditionalHeaders = ["Accept": "image/webp,image/png,image/*;q=0.8,*/*;q=0.5"]
        return URLSession(configuration: configuration)
    }()

    /// `userAgent`: nil is the system's own. `redirects` may refuse where a site sends the request on to.
    static func fetchFirst(_ candidates: [URL], userAgent: String? = nil, redirects: (any URLSessionTaskDelegate)? = nil) async -> FetchOutcome {
        var outcome = FetchOutcome()
        for url in candidates {
            if Task.isCancelled { break }
            switch await download(url, userAgent: userAgent, redirects: redirects) {
            case .success(let data):
                if let (png32, png64) = decode(data) {
                    outcome.png32 = png32
                    outcome.png64 = png64
                    return outcome
                }
                outcome.rejections.append("undecodable:\(url.absoluteString)")
            case .failure(let reason):
                outcome.rejections.append("\(reason):\(url.absoluteString)")
            }
        }
        return outcome
    }

    enum DownloadResult {
        case success(Data)
        case failure(String)
    }

    /// GET `url`, cut off past `maxBytes`. http(s) only, also after redirects.
    static func download(_ url: URL, userAgent: String? = nil, redirects: (any URLSessionTaskDelegate)? = nil) async -> DownloadResult {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .failure("refused") }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                return .failure("failed")
            }
            guard let final = http.url?.scheme?.lowercased(), final == "http" || final == "https" else {
                bytes.task.cancel()
                return .failure("refused")
            }
            guard (200..<300).contains(http.statusCode) else {
                bytes.task.cancel()
                return .failure("http-\(http.statusCode)")
            }
            if http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return .failure("too-large")
            }
            var data = Data()
            data.reserveCapacity(Int(min(max(0, http.expectedContentLength), Int64(maxBytes))))
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    bytes.task.cancel()
                    return .failure("too-large")
                }
            }
            return data.isEmpty ? .failure("undecodable") : .success(data)
        } catch {
            return .failure("failed")
        }
    }

    /// Decodes an icon (largest frame of an allowed type, at most `maxSourcePixels` a side) into square 32 and
    /// 64 px PNGs, aspect-fit on a transparent canvas. Nil for anything else, and for one with nothing to see in it.
    static func decode(_ data: Data) -> (Data, Data)? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type) else { return nil }
        var best = -1
        var bestArea = 0
        for index in 0..<min(CGImageSourceGetCount(source), 16) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= maxSourcePixels, height <= maxSourcePixels else { continue }
            if width * height > bestArea {
                bestArea = width * height
                best = index
            }
        }
        guard best >= 0 else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, best, thumbnailOptions),
              let png64 = squarePNG(thumbnail, pixels: 64), let png32 = squarePNG(thumbnail, pixels: 32) else { return nil }
        return (png32, png64)
    }

    static func squarePNG(_ image: CGImage, pixels: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let scale = min(CGFloat(pixels) / CGFloat(image.width), CGFloat(pixels) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(image, in: CGRect(x: (CGFloat(pixels) - size.width) / 2, y: (CGFloat(pixels) - size.height) / 2,
                                       width: size.width, height: size.height))
        guard let square = context.makeImage(), !isBlank(square) else { return nil }
        return png(square)
    }

    static func readDisk(_ files: IconFiles) -> (png32: Data, png64: Data, date: Date)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: files.large.path),
              let date = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? Int, size < maxBytes,
              let png64 = try? Data(contentsOf: files.large), let png32 = try? Data(contentsOf: files.small) else { return nil }
        return (png32, png64, date)
    }

    static func writeDisk(_ files: IconFiles, png32: Data, png64: Data) {
        let folder = files.large.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png32.write(to: files.small, options: .atomic)
        try? png64.write(to: files.large, options: .atomic)
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
