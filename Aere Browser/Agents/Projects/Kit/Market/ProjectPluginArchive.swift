//
//  ProjectPluginArchive.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) Takes one plugin's folder out of a repository's `.tar.gz`, as GitHub makes them, or
//  out of a `.zip` of its own, as Antigravity's marketplace has them.
//
//  The archive comes from the web, so nothing in it is trusted: only plain files, folders and links that stay inside the
//  plugin come out, under names that can't lead elsewhere, up to a number of files and bytes; the rest of the repository is
//  read past and never written. `/usr/bin/gzip` unpacks the stream, the reading of it is here (git isn't used: on a Mac
//  without Apple's developer tools, asking for it opens an installer). A zip is read by `SafeZip`, as an extension's is.
//

import Foundation

nonisolated enum ProjectPluginArchive {
    static let maxFiles = 2000
    static let maxBytes = 50 * 1_048_576
    /// All that is read past on the way: a small archive can hold a huge one.
    static let maxStream = 2_000 * 1_048_576

    /// Unpacks `path` ("": all) of the repository in `archive` into `target`, which must not be there yet. The commit it was
    /// made from, when it says. Throws, in a sentence.
    @discardableResult
    static func unpack(_ archive: URL, path: String, to target: URL) throws -> String? {
        let gzip = Process(), output = Pipe()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-dc"]
        gzip.standardInput = try FileHandle(forReadingFrom: archive)
        gzip.standardOutput = output
        gzip.standardError = FileHandle.nullDevice
        try gzip.run()
        let reader = output.fileHandleForReading
        defer {
            if gzip.isRunning { gzip.terminate() }
            try? reader.close()
        }
        var stream = Stream(handle: reader)
        let commit = try unpack(&stream, path: path, to: target)
        // (What follows the end is empty; gzip says whether what it was given was whole.)
        while try stream.next(1 << 16) != nil {}
        gzip.waitUntilExit()
        guard gzip.terminationStatus == 0 else { throw broken }
        return commit
    }

    private struct Stream {
        let handle: FileHandle
        private var buffer = Data()
        private var start = 0
        private var total = 0

        init(handle: FileHandle) { self.handle = handle }

        /// The next `count` bytes; nil at the end.
        mutating func next(_ count: Int) throws -> Data? {
            while buffer.count - start < count {
                try Task.checkCancellation()
                guard let more = try handle.read(upToCount: 1 << 18), !more.isEmpty else { return nil }
                total += more.count
                guard total <= maxStream else { throw tooBig }
                buffer.removeSubrange(0..<start)
                start = 0
                buffer.append(more)
            }
            defer { start += count }
            return buffer.subdata(in: start..<(start + count))
        }

        mutating func skip(_ count: Int) throws {
            var left = count
            while left > 0 {
                let step = min(left, 1 << 18)
                guard try next(step) != nil else { throw broken }
                left -= step
            }
        }
    }

    static let tooBig = AgentToolsFailure("It’s too big for a project (more than \(maxFiles) files or \(maxBytes / 1_048_576) MB).")
    private static let badName = AgentToolsFailure("The plugin has a file with a name Aere can’t use.")
    static let broken = AgentToolsFailure("The download was incomplete. Try again.")

    private static func unpack(_ stream: inout Stream, path wanted: String, to target: URL) throws -> String? {
        let manager = FileManager.default, wanted = try parts(wanted)
        var commit: String?, extra: [String: String] = [:], links: [(path: [String], to: String)] = []
        var files = 0, bytes = 0, found = false
        while true {
            guard let header = try stream.next(512) else { throw broken }
            // (The end: two empty blocks.)
            guard header.contains(where: { $0 != 0 }) else { break }
            guard isWhole(header) else { throw broken }
            let kind = header[156], size = try number(header[124..<136])
            let padding = (512 - size % 512) % 512
            // Words about the next entry (a long name), or about all of them (the commit).
            if [UInt8(ascii: "x"), UInt8(ascii: "g"), UInt8(ascii: "L"), UInt8(ascii: "K")].contains(kind) {
                guard size <= 1 << 20, let data = try stream.next(size) else { throw broken }
                try stream.skip(padding)
                switch kind {
                case UInt8(ascii: "x"): extra.merge(records(data)) { _, new in new }
                case UInt8(ascii: "g"): commit = records(data)["comment"] ?? commit
                case UInt8(ascii: "L"): extra["path"] = text(data)
                default: extra["linkpath"] = text(data)
                }
                continue
            }
            let said = extra
            extra = [:]
            let realSize = try said["size"].map { text in
                guard let size = Int(text), size >= 0 else { throw broken }
                return size
            } ?? size
            guard realSize <= maxStream else { throw tooBig }
            let rest = (512 - realSize % 512) % 512
            let prefix = text(header[345..<500])
            let name = said["path"] ?? (prefix.isEmpty ? "" : prefix + "/") + text(header[0..<100])
            // The first folder is the repository's own ("skills-4f1c…").
            guard let all = try? parts(name), all.count > 1, all.dropFirst().starts(with: wanted) else {
                try stream.skip(realSize + rest)
                continue
            }
            let inside = Array(all.dropFirst(1 + wanted.count))
            if inside.isEmpty {
                // The plugin's own folder (a file of that name isn't one).
                found = found || kind == UInt8(ascii: "5")
                try stream.skip(realSize + rest)
                continue
            }
            found = true
            guard !inside.contains(".git"), inside.last != ".DS_Store" else {
                try stream.skip(realSize + rest)
                continue
            }
            files += 1
            guard files <= maxFiles else { throw tooBig }
            let place = target.appendingPathComponent(inside.joined(separator: "/"))
            switch kind {
            case UInt8(ascii: "5"):
                try manager.createDirectory(at: place, withIntermediateDirectories: true)
                try stream.skip(realSize + rest)
            case UInt8(ascii: "0"), 0:
                bytes += realSize
                guard bytes <= maxBytes else { throw tooBig }
                guard let data = try stream.next(realSize) else { throw broken }
                try stream.skip(rest)
                try manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: place)
                let runs = try number(header[100..<108]) & 0o100 != 0
                try manager.setAttributes([.posixPermissions: runs ? 0o700 : 0o600], ofItemAtPath: place.path)
            case UInt8(ascii: "2"):
                // (Made last: nothing is written through one.)
                links.append((inside, said["linkpath"] ?? text(header[157..<257])))
                try stream.skip(realSize + rest)
            default:
                try stream.skip(realSize + rest)
            }
        }
        guard found else { throw AgentToolsFailure("The plugin isn’t where its marketplace says it is.") }
        for link in links where ProjectSkillCopies.stays(link.to, from: link.path.joined(separator: "/")) {
            let place = target.appendingPathComponent(link.path.joined(separator: "/"))
            // (Nor is one made through another, or in the place of something.)
            func kind(_ count: Int) -> FileAttributeType? {
                (try? manager.attributesOfItem(atPath: target.appendingPathComponent(link.path.prefix(count).joined(separator: "/")).path))?[.type] as? FileAttributeType
            }
            guard kind(link.path.count) == nil, (1..<link.path.count).allSatisfy({ [nil, .typeDirectory].contains(kind($0)) }) else { continue }
            try manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: place.path, withDestinationPath: link.to)
        }
        return commit
    }

    /// Unpacks the plugin's own zip into `target`, which must not be there yet. Throws, in a sentence.
    static func unzip(_ archive: Data, to target: URL) throws {
        let manager = FileManager.default
        do {
            let entries = try SafeZip.centralDirectory(of: archive).filter { entry in
                let parts = try parts(entry.name)
                return !parts.contains(".git") && parts.last != ".DS_Store" && parts.first != "__MACOSX"
            }
            guard entries.count <= maxFiles, entries.reduce(0, { $0 + $1.uncompressedSize }) <= UInt64(maxBytes) else { throw tooBig }
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            for entry in entries {
                try Task.checkCancellation()
                let place = target.appendingPathComponent(entry.name)
                guard !entry.isDirectory else {
                    try manager.createDirectory(at: place, withIntermediateDirectories: true)
                    continue
                }
                try manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try SafeZip.read(entry, from: archive).write(to: place, options: .withoutOverwriting)
                try manager.setAttributes([.posixPermissions: entry.isProgram ? 0o700 : 0o600], ofItemAtPath: place.path)
            }
        } catch let failure as SafeZip.Failure {
            switch failure {
            case .tooLarge: throw tooBig
            case .unsafeName: throw badName
            case .symbolicLink, .unsupported: throw AgentToolsFailure("Its files are packed in a way Aere can’t open.")
            case .notAZip, .damaged: throw broken
            }
        }
    }

    /// "a/b/" as its names. Throws for one that could lead elsewhere.
    static func parts(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !path.hasPrefix("/"), !parts.contains(".."), !path.contains("\0") else { throw badName }
        return parts
    }

    /// A header's own sum, with the eight bytes it is in read as spaces.
    private static func isWhole(_ header: Data) -> Bool {
        let sum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
        return (try? number(header[148..<156])) == sum
    }

    private static func text(_ data: Data) -> String { String(decoding: data.prefix { $0 != 0 }, as: UTF8.self) }

    /// Octal digits, or (for big ones) bytes after a first one of 0x80.
    private static func number(_ data: Data) throws -> Int {
        if data.first == 0x80 {
            guard data.dropFirst().dropLast(7).allSatisfy({ $0 == 0 }) else { throw broken }
            return data.suffix(7).reduce(0) { $0 << 8 | Int($1) }
        }
        let digits = text(data).trimmingCharacters(in: .whitespaces)
        guard let number = digits.isEmpty ? 0 : Int(digits, radix: 8), number >= 0 else { throw broken }
        return number
    }

    /// "27 path=some/long/name\n", one after another.
    private static func records(_ data: Data) -> [String: String] {
        var values: [String: String] = [:]
        var rest = data[...]
        while let space = rest.firstIndex(of: UInt8(ascii: " ")), let length = Int(String(decoding: rest[rest.startIndex..<space], as: UTF8.self)),
              length > rest.distance(from: rest.startIndex, to: space) + 1, length <= rest.count {
            let end = rest.index(rest.startIndex, offsetBy: length)
            let record = String(decoding: rest[rest.index(after: space)..<rest.index(before: end)], as: UTF8.self)
            if let mark = record.firstIndex(of: "=") { values[String(record[..<mark])] = String(record[record.index(after: mark)...]) }
            rest = rest[end...]
        }
        return values
    }
}
