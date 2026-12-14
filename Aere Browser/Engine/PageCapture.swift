//
//  PageCapture.swift
//  Aere Browser
//
//  (M14 Capture) Pictures of a page: a region of what is on screen, or the whole page from its top to its bottom.
//
//  Region: `WKWebView.takeSnapshot` with `rect` (web view points), `afterScreenUpdates` true, at the screen's
//  backing scale (the image's own best bitmap, never the 1x proposed rect).
//
//  Whole page: WebKit's own page PDF (`createPDF` with a rect from the top of the page), rasterised into one bitmap.
//  A snapshot only holds what is inside the web view, and scrolling to stitch would move the page under the person
//  using it; the PDF path reads the whole page with no visible change. The page's height is measured in Aere's
//  script world (the page can't see or change it), the capture is cut at `maxPageHeight` points and at
//  `pixelBudget` pixels (whichever is less), and the cut is reported. The document is marked in Aere's world first
//  and checked afterwards, so a page that navigates away meanwhile is refused instead of captured half and half.
//
//  PNG encoding, the thumbnail and the PDF rasterising run off the main actor (`CaptureImage`).
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// What kind of capture a picture came from.
nonisolated enum CaptureKind: String, Codable, Sendable {
    case region
    case page
}

/// Why a capture wasn't made; `message` is what the notice says.
nonisolated enum CaptureError: Error, Equatable {
    case noPage
    case unsupportedPage
    case crashed
    case pageChanged
    /// A region of less than a few points (a click, not a drag).
    case tooSmall
    case failed(String)

    var message: String {
        switch self {
        case .noPage: "There's no page to capture here."
        case .unsupportedPage: "This page can't be captured."
        case .crashed: "This page crashed. Reload it, then try again."
        case .pageChanged: "The page changed while it was being captured. Try again."
        case .tooSmall: "That area is too small to capture."
        case .failed(let reason): "Couldn't capture this page: \(reason)"
        }
    }

    init(_ error: PageOutputError) {
        switch error {
        case .noPage, .easel: self = .noPage
        case .unsupportedPage: self = .unsupportedPage
        case .crashed: self = .crashed
        case .pageChanged: self = .pageChanged
        case .busy: self = .failed("another capture is still running.")
        case .failed(let reason): self = .failed(reason)
        }
    }
}

/// A made picture: PNG bytes (never an `NSImage` / `CGImage` of the whole thing, which can be 100+ MB), its pixel
/// size, and a small picture for the result card.
nonisolated struct RenderedCapture: Sendable {
    var png: Data
    var pixelWidth: Int
    var pixelHeight: Int
    /// The whole picture, reduced to fit `CaptureImage.thumbnailMaxShortSide` / `thumbnailMaxPixels` (never cut: the
    /// result card shows all of it, scrolling when its shape is extreme). The full PNG when it is small enough already.
    var thumbnail: Data
}

/// A whole-page capture and, when the page was longer than a capture can be, what was left out.
struct PageCaptureResult {
    var rendered: RenderedCapture
    /// "The page is too long for one picture, so only the top 12 screens of about 30 were captured." (nil: the whole page).
    var cutNote: String?
}

nonisolated enum CaptureImage {
    /// (Polish 2026-12-13) The note for a capture cut at the limits, in plain words: how much was captured counted in
    /// screens (the window's visible page height), never in points ("pt" leaked here before).
    static func cutNote(subject: String, captured: CGFloat, total: CGFloat, screen: CGFloat) -> String {
        // No count when it would mislead: a collapsed view, or less than one screen captured (a very wide region).
        guard screen >= 100, captured >= screen else {
            return "\(subject) is too long for one picture, so only its top part was captured."
        }
        let kept = Int((captured / screen).rounded(.down))
        let whole = max(kept + 1, Int((total / screen).rounded(.up)))
        let screens = kept == 1 ? "screen" : "screens"
        let verb = kept == 1 ? "was" : "were"
        return "\(subject) is too long for one picture, so only the top \(kept.formatted()) \(screens) of about "
            + "\(whole.formatted()) \(verb) captured."
    }

    /// The tallest page capture, in points.
    static let maxPageHeight: CGFloat = 16_384
    /// The tallest rect asked of `createPDF` at once. WebKit cuts its own PDF pages at 14,400 pt; slices stay well under
    /// that (9,000 pt in one rect was measured fine, larger was not tried), and each is checked against the mark.
    static let sliceHeight: CGFloat = 4_096
    /// The longest side of the bitmap, so one capture never needs a context larger than 16,384 px (a safety limit; a larger
    /// bitmap was not tried after the per-page clip fixed the blank picture).
    static let maxPixelSide: CGFloat = 16_384
    /// The most pixels a capture holds (4 bytes each while it is drawn): the scale drops from the screen's to 1x,
    /// then the page is cut, to stay under it.
    static let pixelBudget: CGFloat = 40_000_000
    /// A region smaller than this (points, either side) is a click, not a capture.
    static let minimumRegion: CGFloat = 4
    /// (2026-12-14) The result card's picture keeps the whole capture, uniformly reduced: its shorter side at most this
    /// (pixels)…
    static let thumbnailMaxShortSide: CGFloat = 1_600
    /// …and at most this many pixels, so a page capture 20 screens tall stays a light picture to draw.
    static let thumbnailMaxPixels: CGFloat = 4_000_000
    /// …except that the shorter side is kept at least this (or its own size): about 2x the card's width.
    static let thumbnailMinShortSide: CGFloat = 900
    /// Never more pixels than this, whatever the shape (about 48 MB decoded).
    static let thumbnailHardMaxPixels: CGFloat = 12_000_000

    /// PNG bytes + thumbnail of `image` (nil if encoding failed).
    static func encode(_ image: CGImage) -> RenderedCapture? {
        guard let png = pngData(image) else { return nil }
        let thumbnail = thumbnailData(of: image) ?? png
        return RenderedCapture(png: png, pixelWidth: image.width, pixelHeight: image.height, thumbnail: thumbnail)
    }

    static func pngData(_ image: CGImage) -> Data? { encoded(image, as: .png) }

    /// TIFF bytes for the pasteboard (a few apps only read TIFF).
    static func tiffData(fromPNG png: Data) -> Data? {
        decoded(png).flatMap { encoded($0, as: .tiff) }
    }

    private static func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// An sRGB bitmap context with premultiplied alpha.
    private static func bitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The picture reduced to `maxWidth` px wide (the top is kept when `maxHeight` is exceeded).
    static func reduced(_ image: CGImage, maxWidth: Int, maxHeight: Int) -> CGImage? {
        let scale = min(1, CGFloat(maxWidth) / CGFloat(image.width))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let fullHeight = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let height = min(maxHeight, fullHeight)
        guard let context = bitmapContext(width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        // The top of the picture sits at the top of the thumbnail.
        context.draw(image, in: CGRect(x: 0, y: CGFloat(height - fullHeight), width: CGFloat(width), height: CGFloat(fullHeight)))
        return context.makeImage()
    }

    /// The thumbnail's pixel size for a picture of `width` × `height` px: the same shape, reduced (never enlarged) to
    /// stay inside `thumbnailMaxShortSide` and `thumbnailMaxPixels`.
    static func thumbnailSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let w = CGFloat(max(1, width)), h = CGFloat(max(1, height))
        // The short side never drops under `thumbnailMinShortSide` for the pixel cap: a long page's scrolling preview is
        // drawn at the card's width and must stay sharp there.
        let budget = max((thumbnailMaxPixels / (w * h)).squareRoot(), thumbnailMinShortSide / min(w, h))
        let scale = min(1, thumbnailMaxShortSide / min(w, h), budget, (thumbnailHardMaxPixels / (w * h)).squareRoot())
        // The height follows the rounded width exactly as `reduced` works it out, so the bitmap has this size.
        let width = max(1, Int((w * scale).rounded()))
        return (width, max(1, Int((h * CGFloat(width) / w).rounded())))
    }

    /// The whole picture reduced for the result card, or nil when it is small enough to be its own thumbnail (or
    /// reducing failed): `encode` then uses the full PNG.
    static func thumbnailData(of image: CGImage) -> Data? {
        let size = thumbnailSize(width: image.width, height: image.height)
        guard size.width < image.width || size.height < image.height else { return nil }
        // Exactly `size` (the whole picture, never cut): deriving the height from the rounded width would drift a few
        // pixels on a long page.
        guard let context = bitmapContext(width: size.width, height: size.height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage().flatMap(pngData)
    }

    /// (Add to Easel) The picture as a PNG a clip card can keep: at most `maxPixelWidth` wide and `maxBytes` of file.
    /// Nil if even a small version doesn't fit.
    static func easelPicture(fromPNG png: Data, maxPixelWidth: Int = 1_280, maxBytes: Int) -> (png: Data, width: Int, height: Int)? {
        guard let image = decoded(png) else { return nil }
        var width = min(maxPixelWidth, image.width)
        for _ in 0..<4 {
            if width == image.width, png.count <= maxBytes { return (png, image.width, image.height) }
            let fullHeight = Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded())
            if let smaller = reduced(image, maxWidth: width, maxHeight: max(1, fullHeight)),
               let data = pngData(smaller), data.count <= maxBytes {
                return (data, smaller.width, smaller.height)
            }
            width = max(64, width / 2)
        }
        return nil
    }

    /// The page PDF `data` drawn top to bottom into one bitmap, at `maxScale` (lowered to stay inside
    /// `pixelBudget`). White behind the page.
    static func rasterize(pdfs datas: [Data], maxScale: CGFloat) -> RenderedCapture? {
        var documents: [CGPDFDocument] = []
        var pages: [(page: CGPDFPage, box: CGRect)] = []
        var width: CGFloat = 0, height: CGFloat = 0
        for data in datas {
            guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
                  document.numberOfPages > 0 else { return nil }
            documents.append(document)
            for index in 1...document.numberOfPages {
                guard let page = document.page(at: index) else { continue }
                let box = page.getBoxRect(.mediaBox)
                guard box.width > 0, box.height > 0 else { continue }
                pages.append((page, box))
                width = max(width, box.width)
                height += box.height
            }
        }
        guard !pages.isEmpty, width > 0, height > 0 else { return nil }
        let scale = max(0.1, min(maxScale, (pixelBudget / (width * height)).squareRoot(), maxPixelSide / height, maxPixelSide / width))
        let pixelWidth = max(1, Int((width * scale).rounded())), pixelHeight = max(1, Int((height * scale).rounded()))
        guard let context = bitmapContext(width: pixelWidth, height: pixelHeight) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.interpolationQuality = .high
        var top: CGFloat = 0
        for (page, box) in pages {
            // The bitmap's origin is bottom-left: the first page goes at the top.
            let bottom = CGFloat(pixelHeight) - (top + box.height) * scale
            context.saveGState()
            context.translateBy(x: 0, y: bottom)
            context.scaleBy(x: scale, y: scale)
            // WebKit's page content is not clipped to its media box: without this the next page's white background
            // painted over the page above it.
            context.clip(to: CGRect(origin: .zero, size: box.size))
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: box.size), rotate: 0,
                                                         preserveAspectRatio: true))
            context.drawPDFPage(page)
            context.restoreGState()
            top += box.height
        }
        return context.makeImage().flatMap(encode)
    }
}

// MARK: - Tab

extension WebKitTab {
    /// Tests only: runs after WebKit made the picture and before the page is checked against its mark, so a test can
    /// navigate the tab at exactly that point ("rendered").
    static var captureStageHook: (@MainActor (String) async -> Void)?

    /// Why this tab can't be captured right now, or nil if it can.
    var captureProblem: CaptureError? {
        pageOutputProblem.map(CaptureError.init)
    }

    /// Marks the current document in Aere's script world (as `window.<mark>`; the PDF export uses its own); a new
    /// document (navigation or reload) starts with a fresh world, so the mark is gone. Nil if the script couldn't run
    /// (the check is then skipped).
    func beginCaptureMark(_ mark: String = "__aereCaptureMark") async -> String? {
        guard let webView else { return nil }
        let token = UUID().uuidString
        let ok = await Self.runCaptureScript("window.\(mark) = token; return true;", token: token, in: webView)
        return ok ? token : nil
    }

    /// Whether the document marked with `token` is still the page.
    func captureMarkHolds(_ token: String?, mark: String = "__aereCaptureMark") async -> Bool {
        guard let token, let webView else { return true }
        return await Self.runCaptureScript("return window.\(mark) === token;", token: token, in: webView)
    }

    /// Runs a one-line mark script in Aere's world (also used by the PDF export's marks); false on any failure.
    static func runCaptureScript(_ script: String, token: String, in webView: WKWebView) async -> Bool {
        await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(script, arguments: ["token": token], in: nil, in: AerePageScript.world) { result in
                continuation.resume(returning: ((try? result.get()) as? Bool) ?? false)
            }
        }
    }

    /// The backing scale of the screen the page is on.
    private var captureScale: CGFloat {
        webView?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    /// The part of the page in `rect` (web view points, top-left origin), as it is on screen now. Refused when the
    /// page isn't the one marked with `token` any more.
    func captureRegion(_ rect: CGRect, token: String?) async throws -> RenderedCapture {
        if let problem = captureProblem { throw problem }
        guard let webView else { throw CaptureError.noPage }
        let area = rect.standardized.intersection(webView.bounds)
        guard area.width >= CaptureImage.minimumRegion, area.height >= CaptureImage.minimumRegion else {
            throw CaptureError.tooSmall
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = area
        configuration.afterScreenUpdates = true
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: CaptureError.failed(error?.localizedDescription ?? "WebKit made no picture."))
                }
            }
        }
        await Self.captureStageHook?("rendered")
        guard await captureMarkHolds(token) else { throw CaptureError.pageChanged }
        if isClosed || state.isCrashed { throw CaptureError.crashed }
        guard let cgImage = Self.bestImage(of: image, points: area.size, scale: captureScale) else {
            throw CaptureError.failed("WebKit's picture couldn't be read.")
        }
        let box = UncheckedImage(image: cgImage)
        guard let rendered = await Task.detached(priority: .userInitiated, operation: { CaptureImage.encode(box.image) }).value else {
            throw CaptureError.failed("The picture couldn't be saved as a PNG.")
        }
        return rendered
    }

    /// The picture's largest bitmap (WebKit renders at the screen's scale; the proposed-rect route would give 1x).
    private static func bestImage(of image: NSImage, points: CGSize, scale: CGFloat) -> CGImage? {
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        if let best = bitmaps.max(by: { $0.pixelsWide < $1.pixelsWide }), let cgImage = best.cgImage { return cgImage }
        var proposed = CGRect(origin: .zero, size: CGSize(width: points.width * scale, height: points.height * scale))
        return image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
    }

    /// The whole page, from its top: its height measured in Aere's world, then WebKit's PDF of that area drawn into a
    /// bitmap. A page taller than `CaptureImage.maxPageHeight` (or than the pixel budget allows) is cut there and
    /// `cutNote` says so.
    func capturePage() async throws -> PageCaptureResult {
        if let problem = captureProblem { throw problem }
        guard let webView else { throw CaptureError.noPage }
        let token = await beginCaptureMark()
        let cssHeight = await measuredPageHeight(in: webView)
        let zoom = max(0.1, Double(webView.pageZoom))
        let width = max(1, webView.bounds.width)
        // The page's height in points; the viewport's when it couldn't be measured.
        let fullHeight = cssHeight.map { CGFloat($0 * zoom) } ?? webView.bounds.height
        let allowed = min(CaptureImage.maxPageHeight, (CaptureImage.pixelBudget / width).rounded(.down))
        let height = max(1, min(fullHeight, allowed))
        var cutNote: String?
        if fullHeight > allowed + 0.5 {
            cutNote = CaptureImage.cutNote(subject: "The page", captured: allowed, total: fullHeight,
                                           screen: webView.bounds.height)
        }
        let rendered = try await capturePDFArea(CGRect(x: 0, y: 0, width: width, height: height), token: token)
        return PageCaptureResult(rendered: rendered, cutNote: cutNote)
    }

    /// `rect` of the page (web view points from the top-left of the page, not of the viewport) drawn from WebKit's
    /// page PDF, in slices of `CaptureImage.sliceHeight` (one PDF page each), each checked against the mark `token`.
    /// The caller keeps `rect` inside the capture limits.
    func capturePDFArea(_ rect: CGRect, token: String?) async throws -> RenderedCapture {
        guard let webView else { throw CaptureError.noPage }
        var pdfs: [Data] = []
        var top = rect.minY
        while top < rect.maxY - 0.5 {
            let slice = min(CaptureImage.sliceHeight, rect.maxY - top)
            do {
                pdfs.append(try await Self.createPDF(webView, rect: CGRect(x: rect.minX, y: top, width: rect.width, height: slice),
                                                     emptyMessage: "WebKit made an empty picture."))
            } catch let error as PageOutputError {
                throw CaptureError(error)
            }
            top += slice
            if top < rect.maxY - 0.5 {
                guard await captureMarkHolds(token) else { throw CaptureError.pageChanged }
                if isClosed { throw CaptureError.noPage }
            }
        }
        await Self.captureStageHook?("rendered")
        guard await captureMarkHolds(token) else { throw CaptureError.pageChanged }
        if isClosed { throw CaptureError.noPage }
        if state.isCrashed { throw CaptureError.crashed }
        let scale = captureScale
        guard let rendered = await Task.detached(priority: .userInitiated, operation: {
            CaptureImage.rasterize(pdfs: pdfs, maxScale: scale)
        }).value else { throw CaptureError.failed("The picture couldn't be drawn.") }
        return rendered
    }

    /// The document's height in CSS pixels, read in Aere's world (nil if the script couldn't run).
    private func measuredPageHeight(in webView: WKWebView) async -> Double? {
        let script = """
        const d = document.documentElement, b = document.body;
        return Math.max(d ? d.scrollHeight : 0, b ? b.scrollHeight : 0);
        """
        return await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: AerePageScript.world) { result in
                let value = ((try? result.get()) as? NSNumber)?.doubleValue
                continuation.resume(returning: (value ?? 0) > 0 ? value : nil)
            }
        }
    }
}

private nonisolated struct UncheckedImage: @unchecked Sendable {
    let image: CGImage
}
