//
//  FaviconStore.swift
//  Aere Browser
//
//  (M9) Site icons. AerePageScript reports a page's `<link rel=icon|apple-touch-icon>` candidates (from the
//  isolated "aere" world); this store picks the best ones, falls back to `/favicon.ico`, fetches them with a
//  credential-less ephemeral URLSession (no cookies, no cache, no stored credentials — the icon request never
//  touches the profile's WKWebsiteDataStore, so it can't set or send a site's cookies), decodes them off the main
//  actor with ImageIO, downscales to 32 and 64 px and keeps them per profile and origin:
//
//    <storage root>/Favicons/<profile id>/<sha256(origin)>-32.png / -64.png
//
//  Incognito profiles keep icons in memory only. A profile's folder goes when the profile is deleted.
//
//  Hardening (M7 rules): http/https only (never file:, data:, blob:, …), at most `maxBytes` per response (the
//  download is cut off past it), only formats ImageIO decodes from an allow-list (PNG, ICO, JPEG, GIF, BMP,
//  TIFF, WebP, HEIC — not SVG), at most `maxSourcePixels` per side, short timeouts, and no work on the main actor
//  beyond bookkeeping. Anything that fails just leaves the tab's letter badge in place.
//

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One `<link>` the page declared (untrusted text, already bounded by the page script and WebKitTab).
nonisolated struct DeclaredIcon: Sendable, Equatable {
    let href: String
    let rel: String
    let sizes: String
    let type: String
}

@MainActor
final class FaviconStore {
    /// Largest icon response accepted, in bytes.
    nonisolated static let maxBytes = 512 * 1024
    /// Candidates tried per origin (declared ones, best first), plus `/favicon.ico`.
    nonisolated static let maxCandidates = 6
    /// Largest source image side (pixels) decoded; bigger images are refused (decompression bombs).
    nonisolated static let maxSourcePixels = 4096
    /// Cached icons are fetched again after this long.
    nonisolated static let refreshInterval: TimeInterval = 7 * 24 * 3600
    /// An origin with no usable icon isn't tried again for this long.
    nonisolated static let retryInterval: TimeInterval = 3600
    /// ImageIO types accepted (`CGImageSourceGetType`).
    nonisolated static let allowedTypes: Set<String> = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.bmp.identifier,
        UTType.tiff.identifier, UTType.ico.identifier, UTType.webP.identifier, UTType.heic.identifier,
    ]

    struct Key: Hashable, Sendable {
        let profileID: UUID
        let origin: String
    }

    private struct Entry {
        let image: NSImage
        let fetchedAt: Date
    }

    /// Where icons are saved (nil: memory only, e.g. no storage root).
    let directory: URL?
    weak var engine: WebKitTabEngine?

    private var memory: [Key: Entry] = [:]
    private var inFlight: Set<Key> = []
    private var diskLookups: Set<Key> = []
    /// Disk lookups asked for in this main-actor turn: read together off the main actor and applied in one pass.
    private var pendingDiskReads: [(key: Key, files: IconFiles, generation: Int)] = []
    /// Bumped by `removeAll(for:)`: work that started before it (a disk batch, a fetch) never stores or writes after it (#1006).
    private var generations: [UUID: Int] = [:]
    /// Origins with no icon file on disk (asked again only after a fetch stores one or the profile's icons go).
    private var diskMisses: Set<Key> = []
    private var failures: [Key: Date] = [:]

    /// (Tests / diagnostics) Why candidates were skipped: "refused:<url>", "svg:<url>", "too-large:<url>",
    /// "undecodable:<url>", "http-<status>:<url>", "failed:<url>". Bounded.
    private(set) var rejections: [String] = []
    /// (Tests) Icons fetched from the network / read from disk.
    private(set) var networkHits = 0
    private(set) var diskHits = 0

    init(directory: URL?) {
        self.directory = directory
    }

    // MARK: Lookups

    /// The icon for `url`'s origin in `profile`, if it is in memory. On a miss it starts a disk lookup (off the
    /// main actor); tabs of that origin get the icon when it arrives. The lookups asked for in one main-actor turn (a
    /// restored session makes a handle per sidebar row) are read in one background job and applied in one pass.
    func image(for url: URL?, profile: TabProfile) -> NSImage? {
        guard let origin = Workspace.origin(of: url) else { return nil }
        let key = Key(profileID: profile.id, origin: origin)
        if let entry = memory[key] { return entry.image }
        guard !profile.isIncognito, !inFlight.contains(key), !diskMisses.contains(key), !diskLookups.contains(key),
              let files = files(for: key, profile: profile) else { return nil }
        diskLookups.insert(key)
        pendingDiskReads.append((key, files, generations[key.profileID, default: 0]))
        if pendingDiskReads.count == 1 {
            Task { [weak self] in await self?.readPendingFromDisk() }
        }
        return nil
    }

    private func readPendingFromDisk() async {
        let batch = pendingDiskReads
        pendingDiskReads.removeAll()
        let files = batch.map(\.files)
        // The PNGs are decoded there too (the main actor only wraps the decoded pictures).
        let results = await Task.detached(priority: .utility) {
            files.map { file in Self.readDisk(file).map { DecodedIcon(small: Self.decode($0.png32), large: Self.decode($0.png64), date: $0.date) } }
        }.value
        var arrived: [Key: NSImage] = [:]
        for (entry, cached) in zip(batch, results) {
            let key = entry.key
            diskLookups.remove(key)
            guard entry.generation == generations[key.profileID, default: 0] else { continue }
            // A missing or undecodable (corrupt, truncated) file is a miss: not read again until a fetch replaces it (#1007).
            guard let cached, let small = cached.small, let large = cached.large else {
                if memory[key] == nil, !inFlight.contains(key) { diskMisses.insert(key) }
                continue
            }
            guard memory[key] == nil else { continue }
            let image = Self.makeImage(NSBitmapImageRep(cgImage: small), NSBitmapImageRep(cgImage: large))
            diskHits += 1
            memory[key] = Entry(image: image, fetchedAt: cached.date)
            arrived[key] = image
        }
        show(arrived)
    }

    /// A page finished parsing and reported its declared icons: fetch (or refresh) the origin's icon unless a
    /// fresh one is known, one is on its way, or the origin recently had none.
    func pageReportedIcons(_ declared: [DeclaredIcon], pageURL: URL, profile: TabProfile) {
        guard let origin = Workspace.origin(of: pageURL) else { return }
        let key = Key(profileID: profile.id, origin: origin)
        let now = Date()
        if let entry = memory[key], now.timeIntervalSince(entry.fetchedAt) < Self.refreshInterval { return }
        if inFlight.contains(key) { return }
        if let failed = failures[key], now.timeIntervalSince(failed) < Self.retryInterval { return }
        let (candidates, skipped) = Self.orderedCandidates(declared, origin: origin)
        note(skipped)
        let files = files(for: key, profile: profile)
        let generation = generations[key.profileID, default: 0]
        inFlight.insert(key)
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> FetchOutcome in
                if let files, let cached = Self.readDisk(files), Date().timeIntervalSince(cached.date) < Self.refreshInterval,
                   Self.decode(cached.png32) != nil, Self.decode(cached.png64) != nil {
                    return FetchOutcome(png32: cached.png32, png64: cached.png64, fromDisk: true, date: cached.date,
                                        rejections: [])
                }
                var outcome = await Self.fetchFirst(candidates)
                if let files, let png32 = outcome.png32, let png64 = outcome.png64 {
                    Self.writeDisk(files, png32: png32, png64: png64)
                }
                outcome.date = Date()
                return outcome
            }.value
            self?.finish(key, result, generation: generation)
        }
    }

    /// Forgets a profile's icons and deletes its folder (profile deleted).
    func removeAll(for profileID: UUID) {
        memory = memory.filter { $0.key.profileID != profileID }
        failures = failures.filter { $0.key.profileID != profileID }
        diskMisses = diskMisses.filter { $0.profileID != profileID }
        generations[profileID, default: 0] += 1
        guard let folder = directory?.appendingPathComponent(profileID.uuidString, isDirectory: true) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The profile's icon folder (tests check it).
    func folder(for profileID: UUID) -> URL? {
        directory?.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    // MARK: Bookkeeping (main actor)

    private func finish(_ key: Key, _ outcome: FetchOutcome, generation: Int) {
        inFlight.remove(key)
        note(outcome.rejections)
        guard generation == generations[key.profileID, default: 0] else {
            // The profile's icons were removed while this fetch ran: it may have written files after the removal.
            if let folder = folder(for: key.profileID) { Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) } }
            return
        }
        guard let png32 = outcome.png32, let png64 = outcome.png64, let image = Self.makeImage(png32, png64) else {
            failures[key] = Date()
            return
        }
        if outcome.fromDisk { diskHits += 1 } else { networkHits += 1 }
        failures[key] = nil
        store(image, for: key, fetchedAt: outcome.date)
    }

    private func store(_ image: NSImage, for key: Key, fetchedAt: Date) {
        memory[key] = Entry(image: image, fetchedAt: fetchedAt)
        diskMisses.remove(key)
        show([key: image])
    }

    /// Hands newly known icons to the open tabs of their profile and origin (one pass over the tabs).
    private func show(_ icons: [Key: NSImage]) {
        guard !icons.isEmpty else { return }
        let profiles = Set(icons.keys.map(\.profileID))
        for tab in engine?.openTabs ?? [] where profiles.contains(tab.profile.id) {
            guard let origin = Workspace.origin(of: tab.state.url),
                  let image = icons[Key(profileID: tab.profile.id, origin: origin)] else { continue }
            tab.setFavicon(image)
        }
    }

    private func note(_ reasons: [String]) {
        rejections.append(contentsOf: reasons)
        if rejections.count > 200 { rejections.removeFirst(rejections.count - 200) }
    }

    private func files(for key: Key, profile: TabProfile) -> IconFiles? {
        guard !profile.isIncognito, let folder = folder(for: key.profileID) else { return nil }
        let digest = Self.fileStem(for: key.origin)
        return IconFiles(small: folder.appendingPathComponent("\(digest)-32.png"),
                         large: folder.appendingPathComponent("\(digest)-64.png"))
    }

    /// The icon files' name for an origin: its SHA-256 in lower-case hex.
    nonisolated static func fileStem(for origin: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(origin.utf8)) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    /// One image with a 32 px (1×) and a 64 px (2×) representation, 32 × 32 points.
    static func makeImage(_ png32: Data, _ png64: Data) -> NSImage? {
        guard let small = NSBitmapImageRep(data: png32), let large = NSBitmapImageRep(data: png64) else { return nil }
        return makeImage(small, large)
    }

    private static func makeImage(_ small: NSBitmapImageRep, _ large: NSBitmapImageRep) -> NSImage {
        let size = NSSize(width: 32, height: 32)
        small.size = size
        large.size = size
        let image = NSImage(size: size)
        image.addRepresentation(small)
        image.addRepresentation(large)
        return image
    }

    // MARK: Candidates

    /// Declared icons, best first (the smallest that is at least 64 px, then larger, then smaller ones), then
    /// `/favicon.ico`. Non-http(s) and SVG candidates are skipped (and reported).
    nonisolated static func orderedCandidates(_ declared: [DeclaredIcon], origin: String) -> (urls: [URL], skipped: [String]) {
        var skipped: [String] = []
        var scored: [(url: URL, score: Int, order: Int)] = []
        for (order, icon) in declared.enumerated() {
            guard let url = URL(string: icon.href), let scheme = url.scheme?.lowercased() else { continue }
            guard scheme == "http" || scheme == "https", url.host() != nil else {
                skipped.append("refused:\(String(icon.href.prefix(80)))")
                continue
            }
            if icon.type.lowercased().contains("svg") || url.path.lowercased().hasSuffix(".svg") {
                skipped.append("svg:\(url.absoluteString)")
                continue
            }
            let rel = icon.rel.lowercased()
            var size = icon.sizes.lowercased().split(separator: " ").compactMap { token -> Int? in
                let parts = token.split(separator: "x")
                guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
                return max(w, h)
            }.max() ?? 0
            if size == 0 { size = rel.contains("apple-touch-icon") ? 180 : 32 }
            // Closest to 64 px from above wins; then bigger ones; small ones last.
            let score = size >= 64 ? 100_000 - (size - 64) : size
            scored.append((url, score, order))
        }
        var urls: [URL] = []
        for entry in scored.sorted(by: { ($0.score, -$0.order) > ($1.score, -$1.order) })
        where !urls.contains(entry.url) {
            urls.append(entry.url)
            if urls.count == maxCandidates { break }
        }
        if let fallback = URL(string: origin + "/favicon.ico"), !urls.contains(fallback) { urls.append(fallback) }
        return (urls, skipped)
    }

    // MARK: Off the main actor: network, decoding, disk

    /// A cached icon decoded off the main actor (CGImage is immutable, safe to hand over).
    nonisolated struct DecodedIcon: @unchecked Sendable {
        let small: CGImage?
        let large: CGImage?
        let date: Date
    }

    /// Decodes a PNG we wrote ourselves (already checked when it was fetched) into a bitmap now, not at first draw.
    nonisolated static func decode(_ png: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 256, height <= 256 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    nonisolated struct IconFiles: Sendable {
        let small: URL
        let large: URL
    }

    nonisolated struct FetchOutcome: Sendable {
        var png32: Data?
        var png64: Data?
        var fromDisk = false
        var date = Date()
        var rejections: [String] = []
    }

    /// No cookies, credentials or cache; short timeouts.
    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.httpAdditionalHeaders = ["Accept": "image/webp,image/png,image/*;q=0.8,*/*;q=0.5"]
        return URLSession(configuration: configuration)
    }()

    nonisolated static func fetchFirst(_ candidates: [URL]) async -> FetchOutcome {
        var outcome = FetchOutcome()
        for url in candidates {
            if Task.isCancelled { break }
            switch await download(url) {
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

    nonisolated enum DownloadResult {
        case success(Data)
        case failure(String)
    }

    /// GET `url`, cut off past `maxBytes`. http(s) only, also after redirects.
    nonisolated static func download(_ url: URL) async -> DownloadResult {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .failure("refused") }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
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
    /// 64 px PNGs, aspect-fit on a transparent canvas. Nil for anything else.
    nonisolated static func decode(_ data: Data) -> (Data, Data)? {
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

    nonisolated static func squarePNG(_ image: CGImage, pixels: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let scale = min(CGFloat(pixels) / CGFloat(image.width), CGFloat(pixels) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(image, in: CGRect(x: (CGFloat(pixels) - size.width) / 2, y: (CGFloat(pixels) - size.height) / 2,
                                       width: size.width, height: size.height))
        guard let output = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, output, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    nonisolated static func readDisk(_ files: IconFiles) -> (png32: Data, png64: Data, date: Date)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: files.large.path),
              let date = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? Int, size < maxBytes,
              let png64 = try? Data(contentsOf: files.large), let png32 = try? Data(contentsOf: files.small) else { return nil }
        return (png32, png64, date)
    }

    nonisolated static func writeDisk(_ files: IconFiles, png32: Data, png64: Data) {
        let folder = files.large.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png32.write(to: files.small, options: .atomic)
        try? png64.write(to: files.large, options: .atomic)
    }
}
