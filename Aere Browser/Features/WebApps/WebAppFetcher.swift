//
//  WebAppFetcher.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Fetching a manifest and its icons for "Add to Dock…", the way FaviconStore fetches icons: an
//  ephemeral session with no cookies, cache or credentials, no Referer, http(s) only (also after each redirect), at
//  most 3 redirects, a byte cap counted while streaming, 5 s (looking a name up not counted). A page on the public web can't make Aere fetch a
//  private-network or loopback address through its manifest, whether by a private name or by a public name that leads
//  to one; a local page can.
//  Icons are decoded with ImageIO only (PNG / JPEG / GIF / BMP / ICO / WebP / TIFF / HEIC; never SVG), from sources of
//  at most 2048 px a side, into a square 512 px PNG.
//

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum WebAppFetcher {
    static let maxManifestBytes = 256 * 1024
    static let maxIconBytes = 512 * 1024
    static let maxIconSourcePixels = 2048
    static let iconPixels = 512
    static let timeout: TimeInterval = 5
    static let maxRedirects = 3

    enum Failure: String, Error, Sendable {
        case refused, failed, tooLarge = "too-large", httpError = "http-error", notJSON = "not-json", undecodable,
             tooManyRedirects = "too-many-redirects", privateTarget = "private-target"
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.statelessEphemeral()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()

    /// Refuses redirects past `maxRedirects` and to anything but http(s) (or to a private target from a public page).
    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let documentHost: String?
        private let lock = NSLock()
        private var count = 0
        private var refused: Failure?
        var refusedReason: Failure? { lock.withLock { refused } }

        private func refuse(_ reason: Failure) -> URLRequest? {
            lock.withLock { refused = reason }
            return nil
        }

        init(documentHost: String?) { self.documentHost = documentHost }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(decide(request))
        }

        private func decide(_ request: URLRequest) -> URLRequest? {
            let count = lock.withLock {
                self.count += 1
                return self.count
            }
            guard count <= WebAppFetcher.maxRedirects else { return refuse(.tooManyRedirects) }
            guard let url = request.url, WebAppManifestParser.isWeb(url) else { return refuse(.refused) }
            // Looks the name up, which may block: this delegate runs off the main actor.
            if WebAppFetcher.isPrivateJump(to: url, from: documentHost) || WebAppFetcher.leadsToPrivateAddress(url, from: documentHost) {
                return refuse(.privateTarget)
            }
            var clean = request
            clean.setValue(nil, forHTTPHeaderField: "Referer")
            clean.setValue(nil, forHTTPHeaderField: "Cookie")
            clean.setValue(nil, forHTTPHeaderField: "Authorization")
            return clean
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            // Never answer a sign-in challenge (no credentials leave Aere); server trust goes to the default handling.
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    /// True when a page on a public host would reach a loopback / private / local-name host.
    static func isPrivateJump(to url: URL, from documentHost: String?) -> Bool {
        guard let documentHost, LinkSafety.refusal(forHost: documentHost) == nil else { return false }
        guard let host = url.host(percentEncoded: false) else { return true }
        return LinkSafety.refusal(forHost: host) != nil
    }

    /// The same for a public name whose addresses are private. Not when the page's own name leads only to private ones too:
    /// a company's site may keep its icons on its own network. Blocks while it looks names up. A name that changes its
    /// answer between this lookup and the connection still gets through, as in `LinkSafety`.
    static func leadsToPrivateAddress(_ url: URL, from documentHost: String?,
                                      isPublic: (String) -> Bool = LinkSafety.resolvesToPublicAddresses,
                                      isInside: (String) -> Bool = LinkSafety.resolvesOnlyToPrivateAddresses) -> Bool {
        guard let documentHost, LinkSafety.refusal(forHost: documentHost) == nil else { return false }
        guard let host = url.host(percentEncoded: false) else { return true }
        guard host.lowercased() != documentHost.lowercased() else { return false }
        return !isPublic(host) && !isInside(documentHost)
    }

    /// GET `url` with no cookies or credentials, at most `maxBytes`. `accept` checks the Content-Type.
    static func download(_ url: URL, maxBytes: Int, documentHost: String?, accept: String,
                         contentTypeAllowed: (String) -> Bool) async -> Result<Data, Failure> {
        guard WebAppManifestParser.isWeb(url) else { return .failure(.refused) }
        if isPrivateJump(to: url, from: documentHost) { return .failure(.privateTarget) }
        let leadsInside = await Task.detached(priority: .utility) { leadsToPrivateAddress(url, from: documentHost) }.value
        if leadsInside { return .failure(.privateTarget) }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let guardDelegate = RedirectGuard(documentHost: documentHost)
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: guardDelegate)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                return .failure(.failed)
            }
            guard let final = http.url, WebAppManifestParser.isWeb(final) else {
                bytes.task.cancel()
                return .failure(.refused)
            }
            guard (200..<300).contains(http.statusCode) else {
                bytes.task.cancel()
                return .failure(.httpError)
            }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            guard contentTypeAllowed(type) else {
                bytes.task.cancel()
                return .failure(.notJSON)
            }
            if http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return .failure(.tooLarge)
            }
            var data = Data()
            data.reserveCapacity(Int(min(max(0, http.expectedContentLength), Int64(maxBytes))))
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    bytes.task.cancel()
                    return .failure(.tooLarge)
                }
            }
            return data.isEmpty ? .failure(.undecodable) : .success(data)
        } catch {
            return .failure(guardDelegate.refusedReason ?? .failed)
        }
    }

    /// The manifest's JSON bytes. HTML and images are refused by type; anything else must parse as a JSON object.
    static func manifest(_ url: URL, documentHost: String?) async -> Result<Data, Failure> {
        await download(url, maxBytes: maxManifestBytes, documentHost: documentHost,
                       accept: "application/manifest+json, application/json;q=0.9, */*;q=0.1") { type in
            !(type.hasPrefix("text/html") || type.hasPrefix("image/") || type.hasPrefix("application/xhtml"))
        }
    }

    /// The first candidate that downloads and decodes to at least `minimumPixels` a side, as a 512 px PNG.
    static func firstIcon(_ candidates: [WebAppIconCandidate], documentHost: String?, minimumPixels: Int = 96)
        async -> (png: Data, source: URL, pixels: Int)? {
        for candidate in candidates {
            if Task.isCancelled { return nil }
            guard case .success(let data) = await download(candidate.url, maxBytes: maxIconBytes, documentHost: documentHost,
                                                           accept: "image/png,image/*;q=0.8",
                                                           contentTypeAllowed: { !$0.contains("svg") && !$0.hasPrefix("text/") }),
                  let decoded = decodeIcon(data), decoded.pixels >= minimumPixels else { continue }
            return (decoded.png, candidate.url, decoded.pixels)
        }
        return nil
    }

    /// Allowed ImageIO types (never SVG / PDF, which can carry scripts or be huge to render).
    static let allowedTypes: Set<String> = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.bmp.identifier, UTType.ico.identifier,
        UTType.webP.identifier, UTType.tiff.identifier, UTType.heic.identifier, "com.apple.icns",
    ]

    /// The largest frame of an allowed type (≤ `maxIconSourcePixels` a side) aspect-fit into a square `iconPixels`
    /// PNG on a transparent canvas, with its source size. Nil for anything else.
    static func decodeIcon(_ data: Data) -> (png: Data, pixels: Int)? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type) else { return nil }
        var bestIndex: Int?
        var bestSide = 0
        for index in 0..<min(CGImageSourceGetCount(source), 32) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= maxIconSourcePixels, height <= maxIconSourcePixels else { continue }
            let side = min(width, height)
            if side > bestSide {
                bestSide = side
                bestIndex = index
            }
        }
        guard let bestIndex, let image = CGImageSourceCreateImageAtIndex(source, bestIndex, options),
              let png = squarePNG(image, pixels: iconPixels) else { return nil }
        return (png, bestSide)
    }

    static func squarePNG(_ image: CGImage, pixels: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let scale = min(CGFloat(pixels) / CGFloat(image.width), CGFloat(pixels) / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        ctx.draw(image, in: CGRect(x: (CGFloat(pixels) - w) / 2, y: (CGFloat(pixels) - h) / 2, width: w, height: h))
        guard let output = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
