//
//  PhoneFiles.swift
//  AereBrowserKit
//
//  (iPhone browser) The files that pages gave: those that are here, those on their way, and those that wait to go on. Each has a folder
//  of its own, by its id, so two can have one name. What isn't all there yet is never under the file's name. WebKit does the loading
//  (`PageDownloads` in the app); here is what is kept, and how a file goes on where it stopped (the Mac's docs/features/download-pause-retry-2026-12-13.md
//  says why it isn't WebKit's own way).
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

public nonisolated struct PhoneFile: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case coming, paused, here, failed }

    public let id: UUID
    public internal(set) var name: String
    public internal(set) var state: State
    public internal(set) var date: Date
    /// The sign-ins it is loaded with.
    public let website: UUID
    /// Where it can be asked for again. Nil: it came with a form, or was made by its page.
    public internal(set) var address: URL?
    var referrer: String?
    /// How much of it is here, and how much there is, where the site says so.
    public internal(set) var got: Int64 = 0
    public internal(set) var size: Int64?
    /// The site's word for this very version of the file. Without one it can only start over.
    var version: String?
    /// "application/zip", as the site first called it.
    var kind: String?
    /// All there is, where the site said so while it gave a part.
    var whole: Int64?
    /// The rest is written beside what was there: `got` counts from here.
    var before: Int64 = 0
    /// It stopped by itself, and goes on by itself.
    public internal(set) var wasCut = false
    /// It hasn't been shown to the person yet.
    public internal(set) var isNew = false

    public var canGoOn: Bool { address != nil }
    public var share: Double? { size.flatMap { $0 > 0 ? min(1, max(0, Double(got) / Double($0))) : nil } }
}

/// What a site said about a file.
public nonisolated struct PhoneFileAnswer: Equatable, Sendable {
    public var status = 200
    public var length: Int64?
    /// "bytes 100-199/200"
    public var range: String?
    public var version: String?
    public var kind: String?

    public init(status: Int = 200, length: Int64? = nil, range: String? = nil, version: String? = nil, kind: String? = nil) {
        (self.status, self.length, self.range, self.version, self.kind) = (status, length, range, version, kind)
    }

    public init(_ response: URLResponse) {
        length = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        kind = response.mimeType?.lowercased()
        guard let web = response as? HTTPURLResponse else { return }
        status = web.statusCode
        range = web.value(forHTTPHeaderField: "Content-Range")
        // What is written down isn't what was sent: the places in it are others, and so is its length.
        if let coding = web.value(forHTTPHeaderField: "Content-Encoding"), !["", "identity"].contains(coding.lowercased()) { length = nil; return }
        let tag = web.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") || $0.isEmpty ? nil : $0 }
        version = tag ?? web.value(forHTTPHeaderField: "Last-Modified")
    }

    var total: Int64? { range?.split(separator: "/").last.flatMap { Int64($0) } }
    func goesOn(from place: Int64) -> Bool { status == 206 && range?.lowercased().hasPrefix("bytes \(place)-") == true }
}

@Observable
public final class PhoneFiles {
    /// The newest first. Those of private tabs aren't among them.
    public private(set) var files: [PhoneFile] = []
    /// They are written where iOS throws things away, and nothing says that they were there.
    private var hidden: [PhoneFile] = []

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let coming: URL
    /// The list is there and can't be read: the phone hasn't been unlocked since it started. Nothing may be written over it.
    @ObservationIgnored private var isUnread = false
    /// Pressed quickly, a file may be asked to go on while the last time isn't over yet: only the newest turn counts.
    @ObservationIgnored private var turns: [UUID: Int] = [:]
    /// Two at once would write into each other.
    @ObservationIgnored private var joins: [UUID: Task<Join, Never>] = [:]

    public init(folder: URL, coming: URL) {
        self.folder = folder
        self.coming = coming
        // (Halves of private files, or of an earlier version's.)
        try? FileManager.default.removeItem(at: coming)
        read()
    }

    public subscript(id: UUID) -> PhoneFile? { files.first { $0.id == id } ?? hidden.first { $0.id == id } }
    public func isPrivate(_ id: UUID) -> Bool { hidden.contains { $0.id == id } }
    public var hiddenIDs: Set<UUID> { Set(hidden.map(\.id)) }

    /// Not shown yet, the oldest first.
    public var unseen: [PhoneFile] { (hidden + files).filter { $0.isNew && $0.state == .here }.sorted { $0.date < $1.date } }
    /// Those that go on as soon as they can.
    public var cut: [PhoneFile] { files.filter { $0.wasCut && $0.state == .paused && $0.canGoOn } }

    /// The newest few, as they stand in the list. What is on its way is always among them, however much came after it.
    public func newest(_ count: Int = 5) -> [PhoneFile] {
        let moving = files.filter { $0.state == .coming || $0.state == .paused }, rest = files.filter { $0.state != .coming && $0.state != .paused }
        let chosen = Set((moving + rest).prefix(count).map(\.id))
        return files.filter { chosen.contains($0.id) }
    }

    public func url(of id: UUID) -> URL? { self[id].flatMap { $0.state == .here ? place(of: $0, $0.name) : nil } }

    // MARK: On its way

    /// A new one. Where it is to be written, or nil: there is no room.
    public func begin(_ suggested: String, _ answer: PhoneFileAnswer, from request: URLRequest?, website: UUID, isPrivate: Bool, now: Date = .now) -> (id: UUID, url: URL)? {
        let address = (request?.httpMethod ?? "GET") == "GET" ? request?.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil } : nil
        var file = PhoneFile(id: UUID(), name: Self.name(suggested), state: .coming, date: now, website: website, address: isPrivate ? nil : address)
        file.referrer = request?.value(forHTTPHeaderField: "Referer")
        file.size = answer.length
        file.version = answer.version
        file.kind = answer.kind
        file.isNew = true
        if isPrivate { hidden.insert(file, at: 0) } else { files.insert(file, at: 0) }
        guard makeFolder(for: file) else {
            forget([file.id])
            return nil
        }
        save()
        return (file.id, place(of: file, Self.part))
    }

    public func came(_ id: UUID, _ got: Int64, of size: Int64?) {
        guard let file = self[id], file.state == .coming else { return }
        change(id) {
            $0.got = max($0.got, file.before + got)
            if $0.size == nil, let size, size > 0 { $0.size = file.before + size }
        }
    }

    /// All of it is here. Where it is now, or nil: it can't be put together.
    /// (Some sites give only a piece of the rest: then it has stopped, and goes on.)
    public func finished(_ id: UUID) async -> URL? {
        guard let file = self[id], file.state == .coming else { return nil }
        let join = await joined(file)
        // (Deleted meanwhile, or paused in the last moment: then it is all here once it goes on.)
        guard let file = self[id], file.state == .coming else { return nil }
        let part = place(of: file, Self.part), here = place(of: file, file.name)
        if join == .done, let whole = file.whole, let size = Self.size(part), size < whole {
            stopped(id, .cut)
            return nil
        }
        guard join == .done, (try? FileManager.default.moveItem(at: part, to: here)) != nil else {
            stopped(id, .failed)
            return nil
        }
        change(id) {
            ($0.state, $0.before, $0.wasCut) = (.here, 0, false)
            // Of no use any more, and it would say where the person was.
            ($0.address, $0.referrer) = (nil, nil)
            $0.got = Self.size(here) ?? $0.got
            $0.size = $0.got
        }
        save()
        return here
    }

    public enum Stop: Sendable { case byPerson, cut, failed }

    /// It doesn't go on for now. What is here of it stays, where it can be asked for the rest.
    public func stopped(_ id: UUID, _ why: Stop) {
        guard let file = self[id], file.state == .coming else { return }
        change(id) {
            $0.state = why != .failed && file.canGoOn ? .paused : .failed
            $0.wasCut = why == .cut && file.canGoOn
        }
        save()
    }

    // MARK: Going on

    /// What to ask the site for: the rest, or all of it again. Nil: it isn't waiting for that, or there is no room (then it has failed).
    public func goOn(_ id: UUID) async -> URLRequest? {
        guard let file = self[id], file.state == .paused || file.state == .failed, let address = file.address else { return nil }
        let turn = turn(of: id) + 1
        turns[id] = turn
        change(id) { ($0.state, $0.wasCut) = (.coming, false) }
        // (WebKit may still be writing for a moment after it was told to stop.)
        let part = place(of: file, Self.part), rest = place(of: file, Self.rest)
        await Self.settled([part, rest])
        guard isOn(id, turn) else { return nil }
        let join = await joined(file)
        guard isOn(id, turn) else { return nil }
        if join == .torn { empty(file) }
        guard join != .full, makeFolder(for: file) else {
            stopped(id, .failed)
            return nil
        }
        var request = URLRequest(url: address)
        if let referrer = file.referrer { request.setValue(referrer, forHTTPHeaderField: "Referer") }
        let here = Self.size(part) ?? 0
        if here > 0, let version = file.version {
            request.setValue("bytes=\(here)-", forHTTPHeaderField: "Range")
            request.setValue(version, forHTTPHeaderField: "If-Range")
            // (A cache would answer with all of it.)
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        change(id) { ($0.before, $0.got) = (here, here) }
        save()
        return request
    }

    /// Which time it goes on. What was asked for in an earlier one is of no use any more.
    public func turn(of id: UUID) -> Int { turns[id] ?? 0 }
    public func isOn(_ id: UUID, _ turn: Int) -> Bool { self[id]?.state == .coming && self.turn(of: id) == turn }

    /// `torn`: the first part isn't all there. `full`: there is no room to put them together; both stay.
    private enum Join: Sendable { case done, torn, full }

    private func joined(_ file: PhoneFile) async -> Join {
        if let last = joins[file.id] { return await last.value }
        let part = place(of: file, Self.part), rest = place(of: file, Self.rest)
        guard FileManager.default.fileExists(atPath: rest.path) else { return .done }
        let join = Task { await Self.join(rest, to: part, at: file.before) }
        joins[file.id] = join
        defer { joins[file.id] = nil }
        return await join.value
    }

    public enum Going: Equatable, Sendable {
        /// Write it there.
        case write(URL)
        /// All of it was here already.
        case isWhole
        /// It is another version now, and the site gives the end of that one: ask for all of it.
        case again
        /// It isn't the file: an expired link's page, say.
        case stop
    }

    /// The site's answer to `goOn`.
    public func answered(_ id: UUID, _ answer: PhoneFileAnswer) -> Going {
        guard let file = self[id], file.state == .coming else { return .stop }
        let part = place(of: file, Self.part), rest = place(of: file, Self.rest)
        // (A sign-in that has ended leads to a page that says so.)
        if answer.status < 300, answer.kind == "text/html", file.kind != "text/html" { return .stop }
        if file.before > 0, answer.goesOn(from: file.before) {
            func isOther<Value: Equatable>(_ new: Value?, _ old: Value?) -> Bool { new != nil && old != nil && new != old }
            // (`If-Range` should have seen to that. Not every site knows it.)
            if isOther(answer.version, file.version) || isOther(answer.total, file.whole ?? file.size) {
                empty(file)
                return .again
            }
            try? FileManager.default.removeItem(at: rest)
            change(id) { ($0.size, $0.whole) = (answer.total ?? $0.size, answer.total) }
            save()
            return .write(rest)
        }
        if answer.status == 416, file.before > 0 {
            if answer.total == file.before || answer.total == nil && file.size == file.before {
                try? FileManager.default.removeItem(at: rest)
                change(id) { $0.before = 0 }
                return .isWhole
            }
            // It is shorter now. The next time all of it is asked for.
            empty(file)
            return .stop
        }
        guard (200..<300).contains(answer.status), answer.status != 206 else { return .stop }
        // Another version, or a site that only gives all of it.
        empty(file)
        change(id) { ($0.size, $0.version) = (answer.length, answer.version) }
        save()
        return .write(part)
    }

    // MARK: Here

    /// Something this app made itself. Nil: there is no room for it.
    public func add(_ data: Data, named name: String, website: UUID, isPrivate: Bool, now: Date = .now) -> UUID? {
        guard let (id, url) = begin(name, PhoneFileAnswer(), from: nil, website: website, isPrivate: isPrivate, now: now), let file = self[id] else { return nil }
        guard (try? data.write(to: url)) != nil, (try? FileManager.default.moveItem(at: url, to: place(of: file, file.name))) != nil else {
            remove([id])
            return nil
        }
        change(id) { ($0.state, $0.got, $0.size) = (.here, Int64(data.count), Int64(data.count)) }
        save()
        return id
    }

    /// It comes up on screen, or stands in the list before the person's eyes.
    public func seen(_ id: UUID) {
        guard self[id]?.isNew == true else { return }
        change(id) { $0.isNew = false }
        save()
    }

    /// The person has put it away. Of a private tab's nothing is left then.
    public func closed(_ id: UUID) { if isPrivate(id) { remove([id]) } }

    /// The sign-ins it was loaded with are gone: it can't be asked for again.
    public func leaveBehind(_ id: UUID) {
        change(id) {
            $0.address = nil
            if $0.state != .here { ($0.state, $0.wasCut) = (.failed, false) }
        }
        save()
    }

    public func remove(_ ids: Set<UUID>) {
        let folders = ids.compactMap { self[$0] }.map(folder(of:))
        forget(ids)
        save()
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: On the disk

    private static let part = ".part", rest = ".rest", list = "files.json"

    /// As the site calls it, but always a name a file can have, with its ending.
    static func name(_ suggested: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        let marks: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x061C, 0xFEFF]
        let clean = String(String.UnicodeScalarView(suggested.unicodeScalars.filter { !marks.contains($0.value) })).components(separatedBy: bad).joined(separator: " ")
        let name = clean.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        guard !name.isEmpty else { return "File" }
        guard name.utf8.count > 200 else { return name }
        var ending = (name as NSString).pathExtension, start = ending.isEmpty ? name : (name as NSString).deletingPathExtension
        if ending.utf8.count > 16 { (ending, start) = ("", name) }
        while start.utf8.count > 180 { start.removeLast() }
        return ending.isEmpty ? start : "\(start).\(ending)"
    }

    private func folder(of file: PhoneFile) -> URL { (isPrivate(file.id) ? coming : folder).appending(path: file.id.uuidString, directoryHint: .isDirectory) }
    private func place(of file: PhoneFile, _ name: String) -> URL { folder(of: file).appending(path: name, directoryHint: .notDirectory) }

    private func makeFolder(for file: PhoneFile) -> Bool {
        guard (try? FileManager.default.createDirectory(at: folder(of: file), withIntermediateDirectories: true)) != nil else { return false }
        #if !os(Linux)
        // It can all be loaded again, and would fill the phone's backup.
        var values = URLResourceValues(), all = folder
        values.isExcludedFromBackup = true
        try? all.setResourceValues(values)
        #endif
        return true
    }

    private func empty(_ file: PhoneFile) {
        for name in [Self.part, Self.rest] { try? FileManager.default.removeItem(at: place(of: file, name)) }
        change(file.id) { ($0.before, $0.got, $0.whole) = (0, 0, nil) }
    }

    private func change(_ id: UUID, _ how: (inout PhoneFile) -> Void) {
        if let index = files.firstIndex(where: { $0.id == id }) {
            var file = files[index]
            how(&file)
            if file != files[index] { files[index] = file }
        } else if let index = hidden.firstIndex(where: { $0.id == id }) { how(&hidden[index]) }
    }

    private func forget(_ ids: Set<UUID>) {
        files.removeAll { ids.contains($0.id) }
        hidden.removeAll { ids.contains($0.id) }
    }

    private func save() {
        guard !isUnread, let data = try? JSONEncoder().encode(files) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: Self.list), options: .atomic)
    }

    /// Once the phone is unlocked.
    public func readAgain() { if isUnread { read() } }

    private func read() {
        let disk = FileManager.default, url = folder.appending(path: Self.list), isThere = disk.fileExists(atPath: url.path)
        var kept: [PhoneFile] = []
        if isThere {
            guard let data = try? Data(contentsOf: url) else {
                isUnread = true
                return
            }
            kept = (try? JSONDecoder().decode([PhoneFile].self, from: data)) ?? []
        }
        // (What came while it couldn't be read is newer.)
        let newer = files
        isUnread = false
        kept.removeAll { file in newer.contains { $0.id == file.id } }
        let old = kept.compactMap(asLeft)
        files = (newer + old).sorted { $0.date > $1.date }
        // From before there was a list, or it was damaged.
        let known = Set(files.map(\.id.uuidString))
        for other in (try? disk.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] where other.lastPathComponent != Self.list && !known.contains(other.lastPathComponent) {
            let inside = (try? disk.contentsOfDirectory(at: other, includingPropertiesForKeys: nil)) ?? []
            guard let id = UUID(uuidString: other.lastPathComponent) else { continue }
            guard let one = inside.first(where: { ![Self.part, Self.rest].contains($0.lastPathComponent) }) else {
                try? disk.removeItem(at: other)
                continue
            }
            var file = PhoneFile(id: id, name: one.lastPathComponent, state: .here, date: (try? other.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now, website: UUID())
            file.got = Self.size(one) ?? 0
            file.size = file.got
            file.isNew = !isThere
            files.append(file)
        }
        files.sort { $0.date > $1.date }
        if files != kept { save() }
    }

    /// As the app left it when it ended. Nil: it is gone.
    private func asLeft(_ file: PhoneFile) -> PhoneFile? {
        var file = file
        let disk = FileManager.default
        if disk.fileExists(atPath: place(of: file, file.name).path) {
            if file.state != .here { (file.state, file.size) = (.here, Self.size(place(of: file, file.name))) }
            return file
        }
        if file.state == .here {
            try? disk.removeItem(at: folder(of: file))
            return nil
        }
        if file.state == .coming { (file.state, file.wasCut) = file.canGoOn ? (.paused, true) : (.failed, false) }
        // (How far it came isn't written down while it comes.)
        file.got = Self.size(place(of: file, Self.rest)).map { file.before + $0 } ?? Self.size(place(of: file, Self.part)) ?? 0
        return file
    }

    private nonisolated static func size(_ url: URL) -> Int64? { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value }

    /// `rest` goes behind the first `place` bytes of `part`, however far that got the last time.
    @concurrent private nonisolated static func join(_ rest: URL, to part: URL, at place: Int64) async -> Join {
        do {
            let from = try FileHandle(forReadingFrom: rest), to = try FileHandle(forWritingTo: part)
            defer {
                try? from.close()
                try? to.close()
            }
            guard try to.seekToEnd() >= UInt64(place) else { return .torn }
            try to.truncate(atOffset: UInt64(place))
            while let more = try from.read(upToCount: 1 << 20), !more.isEmpty { try to.write(contentsOf: more) }
            try to.synchronize()
        } catch { return FileManager.default.fileExists(atPath: part.path) ? .full : .torn }
        try? FileManager.default.removeItem(at: rest)
        return .done
    }

    @concurrent private nonisolated static func settled(_ urls: [URL]) async {
        var last: [Int64?] = urls.map(size)
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(120))
            let now = urls.map(size)
            if now == last { return }
            last = now
        }
    }
}
