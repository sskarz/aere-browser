//
//  DownloadResumeFixtures.swift
//  Aere BrowserE2ETests
//
//  (Decisions 2026-12-13) Fixture routes for Pause / Resume / Try Again: a slow file that honours byte ranges (so a
//  paused download carries on), a slow file whose server ignores ranges (so Resume starts again from 0), and a file whose
//  first answer hangs up half-way (Try Again).
//

@testable import Aere_Browser
import Foundation

/// What the resumable routes were asked: every request's path and Range header (thread-safe; the server answers off the
/// main thread).
final class DownloadRangeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(path: String, range: String?)] = []
    private var counts: [String: Int] = [:]

    /// Records one request and returns how many requests that path has had (this one included).
    func record(_ path: String, range: String?) -> Int {
        lock.lock()
        defer { lock.unlock() }
        entries.append((path, range))
        counts[path, default: 0] += 1
        return counts[path] ?? 1
    }

    func ranges(for path: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { $0.path == path }.compactMap(\.range)
    }

    func count(for path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[path] ?? 0
    }
}

extension AereE2ETestCase {
    /// 1.5 MB of deterministic bytes (the file every resumable route serves).
    nonisolated static let resumableBody = Data((0..<(1_536 * 1024)).map { UInt8(truncatingIfNeeded: ($0 &* 13) ^ ($0 >> 9)) })

    /// Registers:
    /// - `/dl/slow.bin?name=<n>` 1.5 MB over ~16 s, ETag + Last-Modified + `Accept-Ranges: bytes`; a `Range: bytes=N-` gets
    ///   206 with the rest (also slow);
    /// - `/dl/norange.bin` the same bytes and validators, but every request gets the whole file (200, no ranges);
    /// - `/dl/drop.bin?name=<n>` the first request announces 1.5 MB and hangs up after 256 KB; later ones honour ranges
    ///   and finish quickly;
    /// - `/dl/gone.bin` the first request hangs up after 256 KB like `drop.bin`; later ones answer 404 (an expired link).
    @discardableResult
    func registerResumableDownloadRoutes() -> DownloadRangeLog {
        let log = DownloadRangeLog()
        let body = Self.resumableBody
        fixtureServer.registerRoute("/dl/slow.bin") { request in
            _ = log.record(request.path, range: request.headers["range"])
            return ResumableRoute.slice(request, name: ResumableRoute.name(request, "slow.bin"), trickle: 16, chunks: 160, body: body)
        }
        fixtureServer.registerRoute("/dl/norange.bin") { request in
            _ = log.record(request.path, range: request.headers["range"])
            return .init(contentType: "application/octet-stream", headers: ResumableRoute.headers("norange.bin", ranges: false), body: body,
                         trickle: 8, chunks: 80)
        }
        fixtureServer.registerRoute("/dl/drop.bin") { request in
            let n = log.record(request.path + "?" + request.query, range: request.headers["range"])
            let file = ResumableRoute.name(request, "drop.bin")
            if n == 1 {
                return .init(contentType: "application/octet-stream", headers: ResumableRoute.headers(file, ranges: true),
                             body: body.prefix(256 * 1024), trickle: 0.8, chunks: 8, declaredLength: body.count)
            }
            return ResumableRoute.slice(request, name: file, trickle: 0.6, chunks: 6, body: body)
        }
        fixtureServer.registerRoute("/dl/gone.bin") { request in
            let n = log.record(request.path, range: request.headers["range"])
            if n == 1 {
                return .init(contentType: "application/octet-stream", headers: ResumableRoute.headers("gone.bin", ranges: true),
                             body: body.prefix(256 * 1024), trickle: 0.8, chunks: 8, declaredLength: body.count)
            }
            return .init(statusCode: 404, statusText: "Not Found", contentType: "text/html",
                         body: Data("<h1>This link has expired</h1>".utf8))
        }
        return log
    }
}

/// Pure helpers for the resumable routes (the server answers off the main thread).
nonisolated enum ResumableRoute {
    nonisolated static func headers(_ name: String, ranges: Bool) -> [String: String] {
        [
            "Content-Disposition": "attachment; filename=\"\(name)\"",
            "ETag": "\"aere-resumable-v1\"",
            "Last-Modified": "Wed, 09 Dec 2026 10:00:00 GMT",
            "Accept-Ranges": ranges ? "bytes" : "none",
            "Cache-Control": "no-store",
        ]
    }
    nonisolated static func start(of range: String?) -> Int? {
        guard let range, range.hasPrefix("bytes=") else { return nil }
        return Int(range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false).first ?? "")
    }
    nonisolated static func name(_ request: LocalHTTPFixtureServer.RecordedRequest, _ fallback: String) -> String {
        let pairs = request.query.split(separator: "&").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        return pairs.first { $0.first == "name" && $0.count == 2 }?[1] ?? fallback
    }
    nonisolated static func slice(_ request: LocalHTTPFixtureServer.RecordedRequest, name: String, trickle: TimeInterval, chunks: Int, body: Data)
        -> LocalHTTPFixtureServer.HTTPResponse {
        var h = headers(name, ranges: true)
        if let from = start(of: request.headers["range"]), from > 0, from < body.count {
            h["Content-Range"] = "bytes \(from)-\(body.count - 1)/\(body.count)"
            let rest = body.subdata(in: from..<body.count)
            return .init(statusCode: 206, statusText: "Partial Content", contentType: "application/octet-stream",
                         headers: h, body: rest, trickle: trickle * Double(rest.count) / Double(body.count),
                         chunks: max(1, chunks * rest.count / body.count))
        }
        return .init(contentType: "application/octet-stream", headers: h, body: body, trickle: trickle, chunks: chunks)
    }
}
