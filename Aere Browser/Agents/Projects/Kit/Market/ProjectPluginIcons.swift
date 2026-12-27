//
//  ProjectPluginIcons.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) A plugin's own picture, as its marketplace shows it. Codex has them as files on this
//  Mac, Antigravity on the server its marketplace is on; Claude Code's marketplace has none, so its plugins have the
//  picture another marketplace has for the same one, else their first letter.
//
//  A picture is read off the main thread, made small once, and kept while Aere runs. One from the web is also kept in the
//  caches folder, so a project's tools have their pictures without asking for them again. Asked for: only what is on screen,
//  only from Antigravity's server, with no cookies.
//

import AppKit
import CryptoKit
import Foundation
import ImageIO

@MainActor
enum ProjectPluginIcons {
    nonisolated struct Icon: @unchecked Sendable {
        let image: CGImage
        /// It has a ground of its own out to its edges; the others stand on a white tile.
        let fillsTile: Bool
    }

    /// Posted when a picture came in (its `logo` is the object).
    static let didLoad = Notification.Name("aere.projectPluginIcons.didLoad")
    /// (Tests) Instead of the web.
    static var testFetch: ((URL) async throws -> Data)?

    /// Two points to a pixel for the largest it is drawn (50 points).
    nonisolated static let side = 104
    nonisolated static let maxBytes = 2 * 1_048_576
    /// A small file can be a huge picture.
    nonisolated private static let maxPixels = 4096
    private static let maxKept = 400

    private static var kept: [String: Icon] = [:]
    private static var loading: Set<String> = []
    /// Ones that couldn't be read: not asked for again until Aere starts again, or the web is there for another look.
    private static var missing: [String: Date] = [:]

    // MARK: Where one may be

    nonisolated private static func isPicture(_ path: String) -> Bool { [".png", ".svg"].contains { path.lowercased().hasSuffix($0) } }

    /// A file on this Mac.
    nonisolated static func isFile(_ logo: String) -> Bool { logo.hasPrefix("/") && isPicture(logo) }

    /// On the server Antigravity's marketplace is on, or in OpenAI's public repository of plugins, and nowhere else.
    nonisolated static func isWeb(_ logo: String) -> Bool {
        guard let parts = URLComponents(string: logo), parts.scheme == "https",
              parts.host == "www.gstatic.com" || logo.hasPrefix(ProjectPluginCatalog.codexHome), parts.user == nil, parts.password == nil,
              parts.port == nil else { return false }
        return isPicture(parts.path) && !parts.path.contains("/..")
    }

    // MARK: Getting one

    /// The picture, when it is here; else it is on its way (`didLoad`).
    static func icon(_ logo: String?) -> Icon? {
        guard let logo else { return nil }
        if let icon = kept[logo] { return icon }
        load(logo)
        return nil
    }

    private static func load(_ logo: String) {
        guard isFile(logo) || isWeb(logo), !loading.contains(logo), missing[logo].map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        loading.insert(logo)
        Task { @MainActor in
            let icon = await read(logo)
            loading.remove(logo)
            guard let icon else { return missing[logo] = Date() }
            missing[logo] = nil
            if kept.count >= maxKept { kept = [:] }
            kept[logo] = icon
            NotificationCenter.default.post(name: didLoad, object: logo)
        }
    }

    private static func read(_ logo: String) async -> Icon? {
        guard isWeb(logo) else {
            return await AgentToolsFiles.offMain {
                let url = URL(fileURLWithPath: logo)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true, size.fileSize ?? .max <= maxBytes else { return nil }
                return (try? Data(contentsOf: url)).flatMap(made)
            }
        }
        let file = await AgentToolsFiles.offMain { cacheFile(logo) }
        if let file, let icon = await AgentToolsFiles.offMain({ (try? Data(contentsOf: file)).flatMap(made) }) { return icon }
        guard let url = URL(string: logo), let data = try? await fetch(url) else { return nil }
        return await AgentToolsFiles.offMain {
            guard let icon = made(data) else { return nil }
            if let file {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            return icon
        }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        if let testFetch { return try await testFetch(url) }
        // (Tests never ask the web.)
        guard !AereLaunchOptions.current.isXCTestHost else { throw CancellationError() }
        return try await ProjectPluginDownload.get(url, limit: maxBytes, staysOnHost: true, tries: 6)
    }

    /// Nil in tests: they leave nothing behind.
    nonisolated private static func cacheFile(_ logo: String) -> URL? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return nil }
        let name = SHA256.hash(data: Data(logo.utf8)).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Aere", isDirectory: true)
            .appendingPathComponent("Plugin Icons", isDirectory: true).appendingPathComponent(name)
    }

    // MARK: Making it small

    /// The picture in `data`, no larger than it is ever drawn.
    nonisolated static func made(_ data: Data) -> Icon? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let whole = CGRect(x: 0, y: 0, width: side, height: side)
        func fitted(_ size: CGSize) -> CGRect? {
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
            let scale = min(whole.width / size.width, whole.height / size.height), width = size.width * scale, height = size.height * scale
            return CGRect(x: (whole.width - width) / 2, y: (whole.height - height) / 2, width: width, height: height)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side * 2,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
            guard CGImageSourceGetType(source) as String? == "public.png",
                  let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int,
                  max(width, height) <= maxPixels,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            guard let place = fitted(CGSize(width: image.width, height: image.height)) else { return nil }
            context.draw(image, in: place)
        } else {
            // (Drawings: ImageIO doesn't read them. Nothing else is tried.)
            guard String(decoding: data.prefix(4096), as: UTF8.self).contains("<svg"), let image = NSImage(data: data), image.isValid, let place = fitted(image.size) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = context.makeImage(), let pixels = context.data else { return nil }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow, middle = side / 2, edge = 2
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[y * row + x * 4 + 3] }
        // (Nothing at all: a drawing this Mac can't read.)
        guard stride(from: 0, to: side, by: 4).contains(where: { y in stride(from: 0, to: side, by: 4).contains { alpha($0, y) > 0 } }) else { return nil }
        defer { withExtendedLifetime(context) {} }
        let edges = [alpha(middle, edge), alpha(middle, side - 1 - edge), alpha(edge, middle), alpha(side - 1 - edge, middle)]
        return Icon(image: image, fillsTile: edges.allSatisfy { $0 > 240 })
    }

    static func resetForTests() {
        kept = [:]
        loading = []
        missing = [:]
        testFetch = nil
    }
}

/// A plugin's picture on a white tile (many are black, and wouldn't be seen on dark paper), or its first letter.
enum ProjectPluginPicture {
    static func draw(_ ctx: CGContext, _ name: String, logo: String?, in rect: NSRect, dark: Bool, radius: CGFloat? = nil) {
        let radius = radius ?? rect.height * 0.24
        let tile = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard let icon = ProjectPluginIcons.icon(logo) else { return drawLetter(ctx, name, tile: tile, in: rect, dark: dark) }
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.clip()
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        let place = icon.fillsTile ? rect : rect.insetBy(dx: rect.width * 0.17, dy: rect.height * 0.17)
        // (The views are flipped, pictures aren't.)
        ctx.translateBy(x: 0, y: place.minY + place.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(icon.image, in: place)
        ctx.restoreGState()
        ScribbleFlat.stroke(ctx, tile, .rule, width: 1, dark: dark)
    }

    private static let tints: [AereTheme.Swatch] = [
        .init(light: 0xF3DED8, dark: 0x4A2F2A), .init(light: 0xDCE4F5, dark: 0x2B3756), .init(light: 0xDDEBDD, dark: 0x2A4232),
        .init(light: 0xF4E8CC, dark: 0x4A3F24), .init(light: 0xE8DEF0, dark: 0x3E3050),
    ]

    private static func drawLetter(_ ctx: CGContext, _ name: String, tile: CGPath, in rect: NSRect, dark: Bool) {
        ScribbleFlat.fill(ctx, tile, tints[AereTheme.seed(for: name) % tints.count], dark: dark)
        let letter = NSAttributedString(string: String(name.prefix(1)).uppercased(), attributes: [
            .font: AereTheme.nsTitleFont(size: rect.height * 0.5, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        let size = letter.size()
        letter.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

/// The picture of something a project has: a plugin's own (it blends in when it comes later than the view), or a drawing of a
/// tool, a skill or a folder, on a tile. A red mark at its corner: it needs the person.
final class ProjectItemPictureView: ScribbleDrawnView {
    enum Face: Equatable {
        case plugin(name: String, logo: String?)
        case glyph(ScribbleGlyph)

        fileprivate var logo: String? {
            if case .plugin(_, let logo) = self { return logo }
            return nil
        }
    }

    var face: Face { didSet { if face != oldValue { needsDisplay = true } } }
    /// It is turned off.
    var isDim = false { didSet { if isDim != oldValue { needsDisplay = true } } }
    var needsYou = false { didSet { if needsYou != oldValue { needsDisplay = true } } }
    private var observer: NSObjectProtocol?

    /// Room round the tile for the mark.
    private static let room: CGFloat = 6

    init(_ face: Face) {
        self.face = face
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        observer = NotificationCenter.default.addObserver(forName: ProjectPluginIcons.didLoad, object: nil, queue: .main) { [weak self] note in
            let logo = note.object as? String
            MainActor.assumeIsolated { self?.came(logo) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Its tile fills `tile`.
    func place(_ tile: NSRect) { frame = tile.insetBy(dx: -Self.room, dy: -Self.room) }

    private func came(_ logo: String?) {
        guard let logo, logo == face.logo else { return }
        if window != nil, !AereTheme.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer?.add(fade, forKey: "aere.pluginPicture")
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), tile = bounds.insetBy(dx: Self.room + 0.5, dy: Self.room + 0.5)
        ctx.saveGState()
        if isDim {
            ctx.setAlpha(ScribbleFlat.dimmed)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        switch face {
        case .plugin(let name, let logo):
            ProjectPluginPicture.draw(ctx, name, logo: logo, in: tile, dark: dark)
        case .glyph(let glyph):
            let radius = tile.height * 0.24
            ScribbleFlat.fill(ctx, CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil), .settingsField, dark: dark)
            let inset = tile.width * 0.16
            ScribbleFlat.stroke(ctx, glyph.path(in: tile.insetBy(dx: inset, dy: inset), seed: AereTheme.seed(for: glyph.rawValue)), .ink,
                                width: tile.width > 40 ? 1.7 : 1.4, dark: dark)
        }
        if isDim { ctx.endTransparencyLayer() }
        ctx.restoreGState()
        guard needsYou else { return }
        let side: CGFloat = tile.width > 40 ? 16 : 13, mark = CGRect(x: tile.maxX - side * 0.62, y: tile.minY - side * 0.38, width: side, height: side)
        ScribbleFlat.fill(ctx, CGPath(ellipseIn: mark.insetBy(dx: -1.5, dy: -1.5), transform: nil), .card, dark: dark)
        ScribbleFlat.fill(ctx, CGPath(ellipseIn: mark, transform: nil), .accent, dark: dark)
        let line = CGMutablePath()
        line.addLines(between: [CGPoint(x: mark.midX, y: mark.minY + side * 0.25), CGPoint(x: mark.midX, y: mark.minY + side * 0.55)])
        line.addLines(between: [CGPoint(x: mark.midX, y: mark.maxY - side * 0.25), CGPoint(x: mark.midX, y: mark.maxY - side * 0.245)])
        ScribbleFlat.stroke(ctx, line, .settingsOnTile, width: side * 0.13, dark: dark)
    }
}
