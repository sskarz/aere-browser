//
//  CrashReportReader.swift
//  Aere Browser
//
//  (Report Bug) Finds and reads the crash report macOS wrote when Aere quit unexpectedly: an `.ips` file in
//  ~/Library/Logs/DiagnosticReports (Aere isn't sandboxed, so it can read its own). An .ips is two JSON documents: a
//  one-line header (app name, version, bundle id) and the report (exception, termination, threads, images).
//
//  Only what says where Aere failed is taken: the exception and signal, the messages Swift or AppKit left ("Fatal error:
//  …", "*** Terminating app due to uncaught exception …"), and the failing thread's frames as "image  symbol + offset" or
//  "image  +0x1a2b" (Release builds are stripped; the build number finds the dSYM). Everything else in the file (the
//  crash reporter key, boot and incident ids, the user id, paths, register state, other threads) stays on the Mac.
//

import Foundation

nonisolated struct CrashSummary: Equatable, Sendable {
    /// The .ips file it was read from (never sent).
    var file: URL
    /// The incident id from the file, so the same crash is offered once (never sent).
    var incident: String
    var captured: Date?
    var appVersion: String?
    var appBuild: String?
    var exceptionType: String
    var signal: String?
    var messages: [String]
    var thread: String?
    var frames: [String]
    var exceptionFrames: [String]
    /// The first frames in Aere's own code, for the summary and the fingerprint.
    var ownFrames: [String]
}

nonisolated enum CrashReportReader {
    /// Where macOS keeps the person's crash reports.
    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    }

    /// The newest crash report of `processName` with `bundleID` written at or after `since`, or nil.
    static func newestCrash(in folder: URL = defaultFolder, processName: String, bundleID: String, since: Date) -> CrashSummary? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return nil }
        let candidates = files.filter { url in
            url.pathExtension == "ips" && url.lastPathComponent.hasPrefix(processName + "-")
        }.compactMap { url -> (URL, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let modified = values.contentModificationDate,
                  modified >= since, (values.fileSize ?? 0) < 8 * 1024 * 1024 else { return nil }
            return (url, modified)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in candidates {
            guard let data = try? Data(contentsOf: url),
                  let summary = parse(data, file: url, bundleID: bundleID) else { continue }
            return summary
        }
        return nil
    }

    /// Reads one .ips. Nil when it isn't a crash of `bundleID` (another app, a hang or spin report, a damaged file).
    static func parse(_ data: Data, file: URL, bundleID: String) -> CrashSummary? {
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")),
              let header = try? JSONSerialization.jsonObject(with: data[data.startIndex..<newline]) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: data[data.index(after: newline)...]) as? [String: Any]
        else { return nil }
        // 309 is a crash; hangs (288), spins and resource reports (other types) are not offered. The header says what the
        // file is; the body is asked only when the header doesn't say.
        guard ((header["bug_type"] as? String) ?? (body["bug_type"] as? String)) == "309" else { return nil }
        let bundle = body["bundleInfo"] as? [String: Any]
        guard ((header["bundleID"] as? String) ?? (bundle?["CFBundleIdentifier"] as? String)) == bundleID else { return nil }

        let exception = body["exception"] as? [String: Any] ?? [:]
        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { image in
            (image["name"] as? String) ?? ((image["path"] as? String).map { ($0 as NSString).lastPathComponent }) ?? "?"
        }
        let threads = body["threads"] as? [[String: Any]] ?? []
        let faulting = (body["faultingThread"] as? Int).flatMap { threads.indices.contains($0) ? threads[$0] : nil }
            ?? threads.first { ($0["triggered"] as? Bool) == true }
        let ownName = (header["name"] as? String) ?? (body["procName"] as? String) ?? ""
        let frames = render(faulting?["frames"] as? [[String: Any]] ?? [], images: images)
        let thrown = render(body["lastExceptionBacktrace"] as? [[String: Any]] ?? [], images: images)

        // "asi": what libraries wrote as the app died (Swift's fatal error, AppKit's uncaught exception).
        var messages: [String] = []
        if let asi = body["asi"] as? [String: Any] {
            for key in asi.keys.sorted() {
                messages += (asi[key] as? [String] ?? []).filter { !$0.isEmpty }
            }
        }
        if let indicator = (body["termination"] as? [String: Any])?["indicator"] as? String { messages.append(indicator) }

        let thread = (faulting?["queue"] as? String) ?? (faulting?["name"] as? String)
        let own = (thrown.isEmpty ? frames : thrown).filter { isOwn($0, processName: ownName) }
        return CrashSummary(
            file: file,
            incident: (header["incident_id"] as? String) ?? (body["incident"] as? String) ?? file.lastPathComponent,
            captured: (body["captureTime"] as? String).flatMap(parseDate),
            appVersion: (header["app_version"] as? String) ?? (bundle?["CFBundleShortVersionString"] as? String),
            appBuild: (header["build_version"] as? String) ?? (bundle?["CFBundleVersion"] as? String),
            exceptionType: (exception["type"] as? String) ?? "Crash",
            signal: exception["signal"] as? String,
            messages: Array(messages.prefix(6)),
            thread: thread == "com.apple.main-thread" ? "main" : thread,
            frames: Array(frames.prefix(48)),
            exceptionFrames: Array(thrown.prefix(48)),
            ownFrames: Array(own.prefix(5)))
    }

    /// "3  Aere Browser  BrowserWindowController.performSwitch(to:) + 120", or "3  Aere Browser  +0x1a2b3c" when stripped.
    static func render(_ frames: [[String: Any]], images: [String]) -> [String] {
        frames.enumerated().map { index, frame in
            let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0] : nil } ?? "?"
            let place: String
            if let symbol = frame["symbol"] as? String {
                place = "\(symbol) + \((frame["symbolLocation"] as? Int) ?? 0)"
            } else {
                place = "+0x" + String((frame["imageOffset"] as? Int) ?? 0, radix: 16)
            }
            return "\(index)  \(image)  \(place)"
        }
    }

    /// A frame in Aere's own code: the app's binary or its AereAgentKit framework.
    static func isOwn(_ frame: String, processName: String) -> Bool {
        // A Debug build's code is in "<name>.debug.dylib".
        frame.contains("  \(processName)  ") || frame.contains("  \(processName).debug.dylib  ") || frame.contains("  AereAgentKit  ")
    }

    private static func parseDate(_ text: String) -> Date? {
        // "2026-12-18 10:41:07.5421 -0800"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSSS Z", "yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
