//
//  PhoneMedia.swift
//  AerePhoneKit
//
//  (Media in chats, 2026-12-25) The pictures, videos and sounds of a Mac's chats, as the phone has them (docs/features/chat-media.md, "On
//  the iPhone"). That Mac says what each one is and gives it, by its own rules of what may load without a press; the phone asks no
//  website for a picture. What each is, the phone asks as soon as the chat is there, so that every row has its height before somebody
//  reads up to it; a picture itself comes when it is about to be seen, and a whole file when it is opened or played.
//

import AereAgentKit
import Foundation
import Observation

/// One that an answer, a step or a message names.
public struct PhoneMediaName: Hashable, Sendable {
    public var target: String
    /// The agent's words for it, or the file's name.
    public var words: String
    /// Where a press on it leads (a picture that is a link).
    public var link: URL?

    public init(target: String, words: String = "", link: URL? = nil) {
        self.target = target
        self.words = words
        self.link = link
    }

    init(_ item: AgentPaneMediaItem) {
        self.init(target: item.target, words: item.words, link: item.link.flatMap(AgentPaneMediaItem.webAddress))
    }
    public init(_ name: RemoteMediaName) { self.init(target: name.target, words: name.words) }

    private var item: AgentPaneMediaItem { AgentPaneMediaItem(target: target, words: words) }
    /// For the person. Empty: it has none.
    public var name: String { target.hasPrefix(RemoteMediaName.sentScheme) && words.isEmpty ? "" : RemoteNames.oneLine(item.name, limit: 120) }
    public var address: URL? { item.webAddress }
    /// As far as its name tells.
    public var kind: AgentMediaType.Kind { AgentMediaType(fileName: words)?.kind ?? item.kind }
}

@MainActor @Observable
public final class PhoneMediaItem {
    public enum State: Equatable, Sendable {
        /// That Mac hasn't said yet.
        case looking
        case known(RemoteMedia.State)
    }

    public nonisolated let name: PhoneMediaName
    public private(set) var state = State.looking
    /// The person pressed it, and nothing has come yet.
    public private(set) var isWaiting = false
    public private(set) var type: AgentMediaType?
    /// Its own size. Nil: not known, or it has none.
    public private(set) var size: CGSize?
    public private(set) var moves = false
    public private(set) var bytes: Int?
    /// A still picture of it.
    public private(set) var picture: Data?
    /// One can see through it.
    public private(set) var isSeeThrough = false
    /// How much of the file is here, from 0 to 1. Nil: none is on its way.
    public private(set) var progress: Double?

    /// It has a type, and still nothing here plays it.
    public var cantPlay = false

    public var kind: AgentMediaType.Kind { type?.kind ?? name.kind }

    /// How it stands on the page. A line: what isn't shown, and sounds.
    public var shape: PhoneMediaRows.Shape {
        guard kind != .audio, !cantPlay else { return .line }
        let own = size.map(PhoneMediaRows.Shape.picture), wide = PhoneMediaRows.Shape.picture(CGSize(width: 480, height: 270))
        return switch state {
        case .known(.here): own ?? wide
        // (Its first picture isn't asked for: that is a visit too.)
        case .known(.web): wide
        case .known: .line
        // Most pictures of other websites wait for a press.
        case .looking: own ?? (name.address != nil ? .line : kind == .video ? wide : .picture(CGSize(width: 240, height: 180)))
        }
    }

    /// Counts the pictures it had: another one is drawn anew.
    public private(set) var version = 0

    /// (A chat goes on with another agent under another id: `PhoneMedia.moves`.)
    @ObservationIgnored fileprivate(set) var chat: UUID
    @ObservationIgnored private weak var media: PhoneMedia?
    /// Where it stands about to be seen. (The same one can stand in a step and in the answer.)
    @ObservationIgnored private var near: Set<UUID> = []
    var isNear: Bool { !near.isEmpty }
    @ObservationIgnored private(set) var used = Date()
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var asksAgain = false
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var asked = Date.distantPast
    /// The version of the file as that Mac last said, and the one `picture` was made of.
    @ObservationIgnored private var mark: String?
    @ObservationIgnored private var shownMark: String?
    /// The whole file, once it is here.
    @ObservationIgnored private(set) var file: URL?
    @ObservationIgnored private var loading: Task<URL?, Never>?
    /// How many wait for it.
    @ObservationIgnored private var waiters = 0
    /// Where it plays or is open: it isn't deleted under them.
    @ObservationIgnored private var holders: Set<UUID> = []
    var isHeld: Bool { !holders.isEmpty }
    @ObservationIgnored private var asking: Task<URL?, Never>?

    init(_ name: PhoneMediaName, in chat: UUID, of media: PhoneMedia) {
        self.name = name
        self.chat = chat
        self.media = media
    }

    // MARK: What it is

    /// An agent can write the file at a path again. (What Aere keeps, what was sent and what the web gave stays as it is.)
    private var mayChange: Bool {
        name.address == nil && ![AgentPaneMediaItem.keptScheme, RemoteMediaName.sentScheme, "data:"].contains { name.target.hasPrefix($0) }
    }

    /// Asks what it is, unless that is known. A new answer that names a file again may mean a new one.
    public func look() {
        if state == .looking || state == .known(.here) && mayChange && !isAsking && Date().timeIntervalSince(asked) > (media?.second ?? 1) { Task { await ask() } } else { load() }
    }

    /// That Mac may say something else now.
    func lookAgain() {
        switch state {
        case .looking, .known(.asks): break
        case .known(.here) where mayChange: break
        // (An address that led nowhere doesn't lead anywhere because a step ended.)
        case .known(.missing) where name.address == nil: break
        default: return load()
        }
        if isAsking { asksAgain = true } else { Task { await ask() } }
    }

    /// The person pressed one that isn't shown.
    public func press() {
        guard !isWaiting else { return }
        switch state {
        case .known(.asks): Task { await ask(.show) }
        case .known(.offline), .known(.missing): Task { await ask(.again) }
        default: break
        }
    }

    private func ask(_ press: RemoteMediaAsk.Press? = nil) async {
        guard let media, press != nil || !isAsking else { return }
        isAsking = true
        asked = Date()
        if press != nil { isWaiting = true }
        let place = chat, answer = await media.ask(.init(name.target, press: press, part: isNear && kind != .audio ? .init(of: .small) : nil), in: place)
        isAsking = false
        if press != nil { isWaiting = false }
        // (Another agent took over meanwhile: asked for in the chat's old place.)
        if let answer { take(answer) } else if place != chat { asksAgain = true } else if media.isOn(chat), press != nil || state == .looking { state = .known(.offline) }
        guard asksAgain else { return }
        asksAgain = false
        lookAgain()
    }

    private func take(_ new: RemoteMedia) {
        if let type = new.mediaType { self.type = type }
        if let width = new.width, let height = new.height, width >= 1, height >= 1, width.isFinite, height.isFinite { size = CGSize(width: width, height: height) }
        moves = new.moves == true
        bytes = new.bytes
        if new.mark != mark {
            mark = new.mark
            forgetFile()
        }
        if new.state != .here { (picture, isSeeThrough) = (nil, false) }
        if new.state != .here, new.state != .web { size = nil }
        if state != .known(new.state) { state = .known(new.state) }
        guard new.state == .here else { return }
        load(new.part)
    }

    /// How large it is, said with the chat.
    func take(_ size: CGSize) { if self.size == nil, state == .looking { self.size = size } }

    /// The person sent it from here a moment ago.
    func has(_ picture: Data?, size: CGSize?) {
        if let size { take(size) }
        guard self.picture == nil, let picture else { return }
        version += 1
        self.picture = picture
    }

    // MARK: Its picture

    /// About to be seen at `place`, or no longer.
    public func comes(near isNear: Bool, at place: UUID) {
        guard isNear else { return _ = near.remove(place) }
        near.insert(place)
        used = Date()
        load()
    }

    func leaves() {
        near = []
        cancel()
    }

    /// The file is another one by now.
    private var isOld: Bool {
        guard let mark, let shownMark else { return false }
        return !shownMark.hasPrefix(mark)
    }

    /// `first`: what came with the answer to what it is.
    private func load(_ first: RemoteMedia.Part? = nil) {
        guard state == .known(.here), isNear, picture == nil || isOld, !isLoading, kind != .audio, kind == .picture || size != nil else { return }
        isLoading = true
        Task {
            let whole = await parts(of: .small, first: first, atMost: 8 * 1024 * 1024) { data, part in data.append(part.data) }
            isLoading = false
            if let whole {
                (isSeeThrough, shownMark) = (whole.type == AgentMediaType.png.rawValue, whole.mark)
                version += 1
                picture = whole.data
                media?.trim()
            } else if kind == .picture, picture == nil { gaveUp() }
        }
    }

    /// It is there, and still it didn't come or can't be drawn: a press tries again.
    public func gaveUp() {
        guard media?.isOn(chat) == true, state == .known(.here) || state == .known(.web) else { return }
        (picture, state) = (nil, .known(.offline))
    }

    func forgetPicture() { picture = nil }

    /// One part after the other; anew when the file became another one. Nil: it didn't come.
    /// `first`: the one that is here already.
    private func parts(of size: RemoteMediaAsk.Size, first: RemoteMedia.Part? = nil, atMost most: Int, _ add: (inout Data, RemoteMedia.Part) -> Void,
                       restart: () -> Void = {}) async -> (data: Data, type: String, mark: String)? {
        var data = Data(), from = 0, mark: String?, tries = 0
        if let first, first.from == 0, first.total <= most {
            if first.data.count == first.total { return (first.data, first.type, first.mark) }
            (data, from, mark) = (first.data, first.data.count, first.mark)
        }
        while true {
            let place = chat, answer = await media?.ask(.init(name.target, part: .init(of: size, from: from)), in: place)
            guard !Task.isCancelled else { return nil }
            guard let answer else {
                // (Another agent took over meanwhile.)
                if place != chat, media?.isOn(chat) == true { continue }
                return nil
            }
            guard let part = answer.part else {
                if answer.state != .here { take(answer) }
                return nil
            }
            guard mark == nil || mark == part.mark else {
                tries += 1
                guard tries < 3 else { return nil }
                (data, from, mark) = (Data(), 0, nil)
                restart()
                if progress != nil { progress = 0 }
                continue
            }
            mark = part.mark
            guard part.from == from, part.total > 0, part.total <= most, !part.data.isEmpty || part.total == from else { return nil }
            add(&data, part)
            from += part.data.count
            if progress != nil { progress = Double(from) / Double(part.total) }
            if from >= part.total { return (data, part.type, part.mark) }
        }
    }

    // MARK: The whole of it

    /// The file, brought here first. Nil: it didn't come, or `stop` was called.
    public func whole() async -> URL? {
        if let file, FileManager.default.fileExists(atPath: file.path) {
            media?.keeps(self)
            return file
        }
        waiters += 1
        defer { waiters -= 1 }
        if let loading { return await loading.value }
        let task = Task { await self.bring() }
        loading = task
        let file = await task.value
        if loading == task { loading = nil }
        return file
    }

    /// Where a video or sound plays from: its file, or the web, which a press alone may ask. Nil: from nowhere here.
    public func source() async -> URL? {
        guard state == .known(.web) else { return await whole() }
        // (Pressed again after a stop: that Mac still looks.)
        if let asking { return await asking.value }
        let task = Task { () -> URL? in
            guard let answer = await media?.ask(.init(name.target, press: .show), in: chat) else { return nil }
            if answer.state != .web { take(answer) }
            return answer.address.flatMap(AgentPaneMediaItem.webAddress)
        }
        asking = task
        defer { if asking == task { asking = nil } }
        return await task.value
    }

    /// One who waited for the file doesn't any more.
    public func stop() { if waiters < 2 { cancel() } }

    /// Its file plays or is open at `place`, or no longer.
    public func holds(_ isHeld: Bool, at place: UUID) { if isHeld { holders.insert(place) } else { holders.remove(place) } }

    private func cancel() {
        loading?.cancel()
        loading = nil
        progress = nil
    }

    private func bring() async -> URL? {
        guard state == .known(.here) else { return nil }
        let folder = PhoneMedia.folder.appendingPathComponent(UUID().uuidString, isDirectory: true), files = FileManager.default
        let raw = folder.appendingPathComponent("part")
        guard (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil, files.createFile(atPath: raw.path, contents: nil),
              let out = try? FileHandle(forWritingTo: raw) else { return nil }
        progress = 0
        var isWritten = true
        let whole = await parts(of: .whole, atMost: RemoteWire.maxFileBytes) { _, part in if (try? out.write(contentsOf: part.data)) == nil { isWritten = false } } restart: {
            try? out.truncate(atOffset: 0)
            try? out.seek(toOffset: 0)
        }
        try? out.close()
        if !Task.isCancelled { progress = nil }
        guard isWritten, !Task.isCancelled, let whole, let type = AgentMediaType(rawValue: whole.type) else {
            try? files.removeItem(at: folder)
            return nil
        }
        let file = folder.appendingPathComponent(Self.fileName(name.name, type))
        guard (try? files.moveItem(at: raw, to: file)) != nil else { return nil }
        self.file = file
        media?.keeps(self)
        return file
    }

    func forgetFile() {
        // (One that plays stays until the app starts again.)
        if let file, !isHeld { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        file = nil
    }

    /// The person reads it, over the picture and when they share it.
    nonisolated static func fileName(_ name: String, _ type: AgentMediaType) -> String {
        let plain = name.map { "/:\\\n".contains($0) ? " " : $0 }, words = String(String(plain).prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = words.isEmpty ? (type.kind == .picture ? "Picture" : type.kind == .video ? "Video" : "Sound") : words
        return AgentMediaType(fileName: base) == type ? base : base + "." + type.fileExtension
    }
}

/// Those of one Mac.
@MainActor
public final class PhoneMedia {
    private struct Key: Hashable {
        var chat: UUID
        var target: String
    }
    private var items: [Key: PhoneMediaItem] = [:]
    private weak var link: PhoneLink?
    private var files: [PhoneMediaItem] = []
    /// A few are asked for at once, so that what is said comes through. The one asked last goes first: it is nearest to the reader.
    @MainActor final class Lane {
        var places: Int
        var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ places: Int) { self.places = places }
    }
    /// Bytes. And what each one is: that Mac may have to ask a slow website first, which must not hold up the rest.
    private let parts = Lane(4), looks = Lane(10)
    private var changed: [UUID: Task<Void, Never>] = [:]

    /// Of all pictures that aren't near.
    static let maxBytes = 40 * 1024 * 1024
    static let maxFiles = 6

    /// Empty at every start of the app (`PhoneMacs`).
    static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-media", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        return folder
    }()

    init(_ link: PhoneLink) { self.link = link }

    public func item(_ name: PhoneMediaName, in chat: UUID) -> PhoneMediaItem {
        let chat = now(chat), key = Key(chat: chat, target: name.target)
        if let item = items[key] { return item }
        let item = PhoneMediaItem(name, in: chat, of: self)
        if let size = sizes[key] { item.take(size) }
        items[key] = item
        return item
    }

    // MARK: From the link

    private var sizes: [Key: CGSize] = [:]
    /// The id a chat goes on under. The page may still ask for what is in the earlier one.
    private var moved: [UUID: UUID] = [:]
    private func now(_ chat: UUID) -> UUID {
        var chat = chat
        while let next = moved[chat] { chat = next }
        return chat
    }

    /// The chat goes on with another agent as `new`: what is on screen stays as it is.
    func moves(from old: UUID, to new: UUID) {
        guard moved[old] == nil, now(new) != old else { return }
        moved[old] = new
        for (key, item) in items where key.chat == old {
            items[key] = nil
            let key = Key(chat: new, target: key.target)
            // (What was sent with the message that went on is there already.)
            guard items[key] == nil else { continue }
            item.chat = new
            items[key] = item
        }
        for (key, size) in sizes where key.chat == old {
            sizes[key] = nil
            sizes[Key(chat: new, target: key.target)] = size
        }
    }

    /// All of a chat came. Before the page has it.
    func comes(_ chat: RemoteChat) {
        // (That Mac went back to the agent before.)
        moved[chat.id] = nil
        for (target, size) in chat.sizes ?? [:] where size.count == 2 && size.allSatisfy({ $0 >= 1 && $0.isFinite }) {
            let key = Key(chat: chat.id, target: target), size = CGSize(width: size[0], height: size[1])
            sizes[key] = size
            items[key]?.take(size)
        }
        lookAgain(chat.id)
    }

    /// Steps can end quickly one after the other.
    func changed(_ chat: UUID) {
        guard changed[chat] == nil else { return }
        let seconds = 0.5 * second
        changed[chat] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.changed[chat] = nil
            self?.lookAgain(chat)
        }
    }

    func lookAgain(_ chat: UUID) { for (key, item) in items where key.chat == chat { item.lookAgain() } }

    /// Nobody looks at it any more. What is known of its pictures stays, for the next time.
    func leaves(_ chat: UUID) {
        for (key, item) in items where key.chat == chat {
            item.leaves()
        }
        trim()
    }

    /// The chat is gone for good. Nil: the Mac is.
    func forget(_ chat: UUID? = nil) {
        func isGone(_ one: UUID) -> Bool { chat == nil || one == chat }
        for (key, item) in items where isGone(key.chat) {
            item.leaves()
            item.forgetPicture()
            item.forgetFile()
        }
        items = items.filter { !isGone($0.key.chat) }
        sizes = sizes.filter { !isGone($0.key.chat) }
        files.removeAll { isGone($0.chat) }
    }

    var second: Double { link?.second ?? 1 }
    func isOn(_ chat: UUID) -> Bool { link?.isOn == true && link?.isWatching(chat) == true && (link?.chats[chat] != nil || !isMoved(to: chat)) }
    /// Its Mac may not have it yet.
    private func isMoved(to chat: UUID) -> Bool { moved.values.contains(chat) }

    func ask(_ ask: RemoteMediaAsk, in chat: UUID) async -> RemoteMedia? {
        // (What the person pressed waits for nothing.)
        let lane = ask.press != nil ? nil : (ask.part?.from ?? 0) > 0 || ask.part?.of == .whole ? parts : looks
        if let lane { if lane.places > 0 { lane.places -= 1 } else { await withCheckedContinuation { lane.waiting.append($0) } } }
        defer { if let lane { if let next = lane.waiting.popLast() { next.resume() } else { lane.places += 1 } } }
        guard isOn(chat) else { return nil }
        let answer = await link?.media(ask, in: chat)
        // (Left meanwhile: that Mac answers nothing about a chat nobody looks at.)
        return isOn(chat) ? answer : nil
    }

    // MARK: Room

    func trim() {
        var bytes = 0
        for item in items.values.sorted(by: { $0.used > $1.used }) where !item.isNear {
            bytes += item.picture?.count ?? 0
            if bytes > Self.maxBytes { item.forgetPicture() }
        }
    }

    func keeps(_ item: PhoneMediaItem) {
        files.removeAll { $0 === item }
        files.append(item)
        while files.count > Self.maxFiles, let oldest = files.firstIndex(where: { !$0.isHeld && $0 !== item }) { files.remove(at: oldest).forgetFile() }
    }
}

/// Where those of one answer stand (`AgentPaneMediaRows`).
public enum PhoneMediaRows {
    public enum Shape: Equatable, Sendable {
        case picture(CGSize)
        /// As wide as the page.
        case line
    }

    public static let gap = AgentPaneMediaRows.gap

    public static func frames(_ shapes: [Shape], width: CGFloat, lineHeight: CGFloat) -> [CGRect] {
        AgentPaneMediaRows(lineHeight: lineHeight, most: CGSize(width: 520, height: 340)).frames(shapes.map { shape in
            switch shape {
            case .picture(let size): .picture(size)
            case .line: .line(.greatestFiniteMagnitude)
            }
        }, width: width)
    }
}

/// The page a video or sound plays in: WebKit's own player, which reads every format a page can play, and nothing else. No scripts, and
/// it may load only media.
public enum PhoneMediaPage {
    /// Beside `file`, in the folder that has only the two. Nil: it couldn't be written.
    public static func write(for file: URL, kind: AgentMediaType.Kind) -> URL? {
        let page = file.deletingLastPathComponent().appendingPathComponent("player.html")
        let name = file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.lastPathComponent
        return (try? Data(html("./" + name, kind: kind).utf8).write(to: page)).map { page }
    }

    public static func html(_ address: String, kind: AgentMediaType.Kind) -> String {
        let safe = address.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        let tag = kind == .audio ? "audio" : "video"
        return """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file: https:; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}html,body{margin:0;height:100%;overflow:hidden;background:\(kind == .audio ? "transparent" : "#000")}
        video,audio{display:block;width:100%;height:100%}</style><\(tag) id="m" src="\(safe)" controls autoplay playsinline></\(tag)>
        """
    }
}
