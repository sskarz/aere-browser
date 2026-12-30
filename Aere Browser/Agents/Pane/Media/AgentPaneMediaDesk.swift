//
//  AgentPaneMediaDesk.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) What of the media an agent names a chat may show, and where it gets it. One for each chat.
//  The rules, and why (docs/features/chat-media.md):
//    • A web picture loads by itself only when asking for it tells nobody more than they could have learned already: it is on
//      a big public host where the picture's owner sees no requests (`openHosts`), the agent got a page of its site itself
//      and read exactly this address there, or the person let the agent read that site, wrote the address, or pressed it
//      (or another of that host that stood in the chat then). Any other waits for a press.
//    • A file is read by itself only from the chat's folders, its own media, temporary folders and where the agents put
//      the pictures they make, or when a finished step of this chat named it. Any other waits for a press.
//    • Video and sound load nothing before they are played.
//  Bytes an agent hands over, and pictures from the web, are kept in the chat's folder: opened again, it shows them without
//  asking the web, and they go with the chat.
//

import AereAgentKit
import AppKit
import CryptoKit
import Foundation
import os

/// What the desk found for one item.
nonisolated enum AgentPaneMediaFound: Equatable, Sendable {
    case file(URL, AgentMediaType)
    /// A video or sound on the web: played from there.
    case web(URL, AgentMediaType)
    /// A press shows it.
    case asks
    /// Not Aere's to load (this Mac or its network, another kind of address), or nothing it can show: a press opens the address,
    /// or shows the file in the Finder.
    case link(URL)
    /// It couldn't be reached, or took too long: a press tries again.
    case offline
    /// There is no such thing, or it is broken.
    case missing
}

@MainActor
final class AgentPaneMediaDesk {
    /// The person pressed a picture: others of its site may show too (the object is the desk).
    static let didAllowNotification = Notification.Name("aere.agentPane.media.didAllow")
    private nonisolated static let scheme = AgentPaneMediaItem.keptScheme
    nonisolated static let maxPictureBytes = 24 * 1024 * 1024
    nonisolated static let maxVectorBytes = 2 * 1024 * 1024

    private weak var chat: AgentPaneChat?
    /// The key of a saved chat whose rows alone are shown.
    private let savedKey: UUID?
    /// Web addresses the person pressed, and those of the same host that waited in the chat at that moment. An address written
    /// later waits for a press of its own: the agent could put anything into it.
    private var pressed: Set<String> = []
    private var waitedWithPressed: Set<String> = []
    private var waiting: Set<String> = []
    private var allowedFiles: Set<String> = []
    /// Web addresses whose site sends on to somewhere they may not go without a press. Each look would be another request there.
    private var sentElsewhere: Set<String> = []
    /// What took too long to look at. That work may still hold its thread, so only a press looks again.
    private var tookTooLong: Set<String> = []
    /// Asks the web (another in tests).
    var fetch: @Sendable @concurrent (URL, LinkFetcher.Want) async -> LinkFetchResult = { [agent = LinkPreviewService.userAgent] url, want in
        await LinkFetcher.fetch(url, userAgent: agent, timeout: 25, maxBytes: AgentPaneMediaDesk.maxPictureBytes, want: want)
    }
    /// What is on its way or was found, by address: the same picture twice in a chat loads once.
    private var finding: [String: Task<AgentPaneMediaFound, Never>] = [:]
    /// Pictures already drawn: a row made again shows them at once.
    private let pictures = NSCache<NSString, AgentPanePicture>()
    private var sizes: [String: NSSize] = [:]
    /// Kept files that say no size before they are drawn (a video, a drawing): not opened again to ask.
    private var sizeless: Set<String> = []
    /// Bytes on their way into the chats' folders, off the main thread and in order (`forget` waits its turn too).
    private static var writing: Task<Void, Never>?
    /// A file an answer names wasn't there, or no step had worked with it.
    private var waitsForFiles = false

    init(chat: AgentPaneChat) {
        self.chat = chat
        savedKey = nil
        pictures.totalCostLimit = 96 * 1024 * 1024
    }

    /// For a saved chat's rows without its agent: what was kept with it.
    init(savedChat key: UUID) {
        savedKey = key
        pictures.totalCostLimit = 32 * 1024 * 1024
    }

    private static let savedDesks = NSMapTable<NSUUID, AgentPaneMediaDesk>.strongToWeakObjects()

    /// The one desk of a saved chat, on this Mac's screen and on a phone's: a press on either counts for both.
    static func ofSaved(_ key: UUID) -> AgentPaneMediaDesk {
        if let desk = savedDesks.object(forKey: key as NSUUID) { return desk }
        let desk = AgentPaneMediaDesk(savedChat: key)
        savedDesks.setObject(desk, forKey: key as NSUUID)
        return desk
    }

    // MARK: The chat's folder

    static var rootFolder: URL { AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Chat Media", isDirectory: true) }

    static func folder(of key: UUID) -> URL { rootFolder.appendingPathComponent(key.uuidString, isDirectory: true) }

    private var folder: URL { Self.folder(of: chat?.projectKey ?? savedKey ?? UUID()) }

    /// Keeps `data`; its file's name (the same bytes are one file). Nil when it can't be written.
    private nonisolated static func keep(_ data: Data, _ type: AgentMediaType, in folder: URL, as name: String? = nil) -> String? {
        let file = (name ?? hash(data)) + "." + type.fileExtension
        let url = folder.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: url.path) { return file }
        guard !isDeleted(folder) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            // (Deleted while it was written: `forget` may have been here already.)
            if isDeleted(folder) {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
            return file
        } catch { return nil }
    }

    private nonisolated static func hash(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }

    /// Folders of chats deleted since launch: a picture that comes late doesn't bring one back.
    private nonisolated static let deleted = OSAllocatedUnfairLock(initialState: Set<String>())
    private nonisolated static func isDeleted(_ folder: URL) -> Bool { deleted.withLock { $0.contains(folder.path) } }

    /// The name of the file `data` will be in. The bytes follow off the main thread (`writeAll`).
    private func keepSoon(_ data: Data, of media: AgentChatMedia) -> String {
        let type = media.type, folder = folder, name = (media.digest ?? Self.hash(data)) + "." + type.fileExtension
        if type.kind == .picture, type != .svg { sizes[Self.scheme + name] = AgentPanePicture.size(of: data) }
        let before = Self.writing
        Self.writing = Task.detached(priority: .userInitiated) {
            await before?.value
            _ = Self.keep(data, type, in: folder)
        }
        return name
    }

    /// Everything handed over so far is in the folder.
    func writeAll() async { await Self.writing?.value }

    /// What an agent put into its answer, as Markdown.
    func markdown(for media: AgentChatMedia) -> String {
        let target = switch media.source {
        case .data(let data): Self.scheme + keepSoon(data, of: media)
        // (A step's media is in the folder already.)
        case .file(let path): keptFile(path).map { Self.scheme + $0.lastPathComponent } ?? path
        case .web(let address): address
        }
        let words = (media.name ?? "").filter { !"[]\\`\n".contains($0) }
        return "![\(words)](<\(target.filter { !"<>\n".contains($0) })>)"
    }

    /// The step with its media's bytes in the chat's folder instead of in memory.
    func kept(_ call: AgentChatToolCall) -> AgentChatToolCall {
        guard !call.media.isEmpty else { return call }
        var out = call
        let folder = folder
        out.media = call.media.map { media in
            guard case .data(let data) = media.source else { return media }
            return AgentChatMedia(source: .file(folder.appendingPathComponent(keepSoon(data, of: media)).path), type: media.type, name: media.name)
        }
        return out
    }

    /// The file directly in the chat's folder that `target` names. Nil for any other, and for a name that leads out of it.
    private func keptFile(_ target: String) -> URL? {
        let folder = folder
        let name: String
        if target.hasPrefix(Self.scheme) { name = String(target.dropFirst(Self.scheme.count)) }
        else if target.hasPrefix(folder.path + "/") { name = String(target.dropFirst(folder.path.count + 1)) }
        else { return nil }
        guard !name.contains("/"), !name.hasPrefix("."), AgentMediaType(fileName: name) != nil else { return nil }
        return folder.appendingPathComponent(name)
    }

    /// Web pictures the chat had when it was opened, by their names without the ending.
    private lazy var keptWebPictures: [String: URL] = {
        let folder = folder, names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Dictionary(names.filter { $0.hasPrefix("web-") }.map { (($0 as NSString).deletingPathExtension, folder.appendingPathComponent($0)) }, uniquingKeysWith: { first, _ in first })
    }()

    /// The size of a picture that is here already, before it is drawn, so its row has its height from the start.
    func knownSize(of item: AgentPaneMediaItem) -> NSSize? {
        if let size = sizes[item.target] { return size }
        // (Only what Aere keeps itself is opened here. Anything else goes through `find`.)
        guard !sizeless.contains(item.target), let file = keptFile(item.target) ?? item.webAddress.flatMap({ keptWebPictures[Self.webName($0)] }) else { return nil }
        let size = AgentPanePicture.size(of: file)
        if let size { sizes[item.target] = size } else { sizeless.insert(item.target) }
        return size
    }

    /// The picture when it was drawn before and can't have changed since (what Aere keeps is never written again).
    func drawn(_ item: AgentPaneMediaItem) -> AgentPanePicture? {
        keptFile(item.target) != nil || item.webAddress != nil ? pictures.object(forKey: item.target as NSString) : nil
    }

    func picture(of item: AgentPaneMediaItem, in file: URL, _ type: AgentMediaType) async -> AgentPanePicture? {
        var key = item.target
        if keptFile(key) == nil, AgentPaneMediaItem.webAddress(key) == nil {
            // (The person's file: another version of it is another picture.)
            key = await Task.detached(priority: .userInitiated) {
                let about = try? FileManager.default.attributesOfItem(atPath: file.path)
                return "\(file.path)|\((about?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(about?[.size] ?? 0)"
            }.value
        }
        if let picture = pictures.object(forKey: key as NSString) { return picture }
        let drawn = await AgentPaneMediaGate.drawing.run(atMost: 20) { await AgentPanePicture.read(file, type) }
        if drawn == nil { gaveUp(on: item) }
        guard let picture = drawn ?? nil else {
            // (Maybe it is still being written.)
            finding[item.target] = nil
            waitsForFiles = true
            return nil
        }
        pictures.setObject(picture, forKey: key as NSString, cost: picture.cost)
        sizes[item.target] = picture.size
        return picture
    }

    private nonisolated static func webName(_ url: URL) -> String { "web-" + hash(Data(url.absoluteString.utf8)) }

    /// The picture of a web address, when the chat has it.
    private nonisolated static func keptPicture(of url: URL, in folder: URL) -> URL? {
        let name = webName(url)
        return AgentMediaType.allCases.lazy.filter { $0.kind == .picture }.map { folder.appendingPathComponent(name + "." + $0.fileExtension) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Whether a step makes pictures, videos or sounds: then they are the answer, not something the agent looked at.
    static func makesMedia(_ title: String) -> Bool {
        let words = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        let made: Set = ["image", "images", "picture", "pictures", "photo", "illustration", "drawing", "logo", "icon", "video", "videos", "clip", "animation",
                         "audio", "speech", "sound", "sounds", "music", "song", "voice", "voiceover"]
        let making: Set = ["generate", "generates", "generated", "create", "created", "make", "made", "draw", "paint", "render", "compose", "edit", "synthesize", "imagine"]
        return !words.isDisjoint(with: made) && (!words.isDisjoint(with: making) || words.isSuperset(of: ["text", "to"]))
    }

    /// Steps whose media stand in the answer already.
    private var shownSteps: Set<String> = []
    func showsOnce(_ step: String) -> Bool { shownSteps.insert(step).inserted }

    func title(ofStep id: String) -> String { Self.tools(in: chat?.entries ?? []).first { $0.id == id }?.title ?? "" }

    static func items(of call: AgentChatToolCall) -> [AgentPaneMediaItem] {
        call.media.compactMap { media in
            switch media.source {
            case .file(let path): AgentPaneMediaItem(target: path, words: media.name ?? "")
            case .web(let address): AgentPaneMediaItem(target: address, words: media.name ?? "")
            case .data: nil
            }
        }
    }

    /// The chats were deleted for good. Their terminals end too.
    static func forget(_ keys: [UUID]) {
        guard !keys.isEmpty else { return }
        MacTerminals.shared.closeAll(in: keys)
        let folders = keys.map { folder(of: $0) }, before = writing
        deleted.withLock { $0.formUnion(folders.map(\.path)) }
        writing = Task.detached(priority: .utility) {
            await before?.value
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Aere quits: nothing waits for the tasks any more.
    static func removeDeletedAtQuit() {
        for path in deleted.withLock({ $0 }) { try? FileManager.default.removeItem(atPath: path) }
    }

    /// The chat goes on under another key (a project's coordinator got another agent), with its rows, what they show and its terminals.
    static func move(from old: UUID, to new: UUID) {
        guard old != new else { return }
        MacTerminals.shared.move(from: old, to: new)
        let from = folder(of: old), to = folder(of: new), before = writing
        writing = Task.detached(priority: .userInitiated) {
            await before?.value
            let files = FileManager.default
            guard let names = try? files.contentsOfDirectory(atPath: from.path) else { return }
            try? files.createDirectory(at: to, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for name in names { try? files.moveItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name)) }
            try? files.removeItem(at: from)
        }
    }

    nonisolated static let maxKeptBytes = 1024 * 1024 * 1024
    nonisolated static let keptFor: TimeInterval = 90 * 24 * 60 * 60

    /// Once a launch: folders nothing was added to for long go, and the oldest while all are too big together.
    nonisolated static func tidy(_ root: URL, now: Date = Date(), maxBytes: Int = maxKeptBytes) {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var kept: [(url: URL, date: Date, bytes: Int)] = []
        for folder in folders {
            let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > keptFor { try? files.removeItem(at: folder); continue }
            let inside = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            kept.append((folder, date, inside.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }))
        }
        var total = kept.reduce(0) { $0 + $1.bytes }
        for folder in kept.sorted(by: { $0.date < $1.date }) where total > maxBytes {
            try? files.removeItem(at: folder.url)
            total -= folder.bytes
        }
    }

    /// Once a launch: what a player of an Aere that crashed left behind.
    nonisolated static func sweepPlayers(_ folder: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        let files = FileManager.default
        for left in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where left.lastPathComponent.hasPrefix(AgentPaneMediaPlayer.folderPrefix) {
            // (Another Aere may be playing.)
            let date = (try? left.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > 24 * 60 * 60 { try? files.removeItem(at: left) }
        }
    }

    // MARK: Finding

    func find(_ item: AgentPaneMediaItem) async -> AgentPaneMediaFound {
        if tookTooLong.contains(item.target) { return .offline }
        if let running = finding[item.target] { return await running.value }
        let task = Task { await look(for: item.target) }
        finding[item.target] = task
        let found = await task.value
        // (Looked for again after a press, when the connection is back, or once a step made the file.)
        switch found {
        case .asks, .offline, .missing:
            finding[item.target] = nil
            waitsForFiles = true
            if found == .asks, waiting.count < 500, let url = item.webAddress { waiting.insert(url.absoluteString) }
        default: break
        }
        return found
    }

    /// A step ended, as the agent sent it: what an answer named before may be there now, or read.
    func stepEnded(_ call: AgentChatToolCall) {
        guard call.status == .completed else { return }
        noteRead(call)
        guard waitsForFiles else { return }
        waitsForFiles = false
        NotificationCenter.default.post(name: Self.didAllowNotification, object: self)
    }

    /// What was found but gives no picture. (One of the web is there, so its address may still show it.)
    func unshown(_ item: AgentPaneMediaItem) -> AgentPaneMediaFound {
        tookTooLong.contains(item.target) ? .offline : item.webAddress.map(AgentPaneMediaFound.link) ?? .missing
    }

    func gaveUp(on item: AgentPaneMediaItem) { tookTooLong.insert(item.target) }

    /// The person pressed one that didn't show.
    func lookAfresh(_ item: AgentPaneMediaItem) { tookTooLong.remove(item.target) }

    /// The person pressed it: it shows, and so do others of its host that wait beside it.
    func allow(_ item: AgentPaneMediaItem) {
        if let url = item.webAddress {
            let host = url.host()?.lowercased()
            pressed.insert(url.absoluteString)
            let others = waiting.filter { URL(string: $0)?.host()?.lowercased() == host }
            waitedWithPressed.formUnion(others)
            waiting.subtract(others)
            if let place = Self.place(of: url), let before = askedByItself.removeValue(forKey: place), !Self.isOpen(url) { askedOfSites -= before.count }
        } else if let path = Self.path(item.target, base: roots.base) {
            allowedFiles.insert(path)
        }
        NotificationCenter.default.post(name: Self.didAllowNotification, object: self)
    }

    /// macOS may ask about the file's folder before it can be shown, and only somebody at this Mac can answer. (Pressed on a phone.)
    func needsItsMac(_ item: AgentPaneMediaItem) async -> Bool {
        guard item.webAddress == nil, let path = Self.path(item.target, base: roots.base) else { return false }
        return await AgentPaneMediaGate.finding.run(atMost: 10) { AgentPaneMediaPlaces.needsItsMac(path) } ?? true
    }

    /// The file an address names ("/…", "~/…", "file:", or one from `base`).
    nonisolated static func path(_ target: String, base: URL?) -> String? {
        if target.hasPrefix("/") { return target }
        if target.hasPrefix("~/") { return (target as NSString).expandingTildeInPath }
        if target.prefix(5).lowercased() == "file:" { return URL(string: target)?.path ?? String(target.dropFirst(target.hasPrefix("file://") ? 7 : 5)) }
        guard let base, !target.contains(":") else { return nil }
        return base.appendingPathComponent(target).path
    }

    /// The chat's folders. One opened again has its session's folder before its agent says so (its replay comes first).
    private var roots: (base: URL?, roots: [URL]) {
        guard let chat else { return (nil, []) }
        let known = ArtifactMCPTools.roots(of: chat)
        guard known.base == nil, let folder = chat.resume?.cwd, folder.hasPrefix("/") else { return known }
        let earlier = URL(fileURLWithPath: folder, isDirectory: true)
        return (earlier, known.roots + [earlier])
    }

    private func look(for target: String) async -> AgentPaneMediaFound {
        await writeAll()
        let folder = folder
        if target.hasPrefix(Self.scheme) {
            guard let url = keptFile(target), let type = AgentMediaType(fileName: url.path) else { return .missing }
            return await Task.detached(priority: .userInitiated) { FileManager.default.fileExists(atPath: url.path) }.value ? .file(url, type) : .missing
        }
        if target.prefix(5).lowercased() == "data:" {
            return await Task.detached(priority: .userInitiated) {
                guard let media = AgentChatMedia.dataAddress(target), case .data(let data) = media.source,
                      let file = Self.keep(data, media.type, in: folder) else { return .missing }
                return .file(folder.appendingPathComponent(file), media.type)
            }.value
        }
        if let url = AgentPaneMediaItem.webAddress(target) { return await web(url, in: folder) }
        let (base, roots) = roots
        guard let path = Self.path(target, base: base) else { return .missing }
        let isNamed = allowedFiles.contains(path) || Self.namesFile(path, in: chat?.entries ?? [])
        let home = FileManager.default.homeDirectoryForCurrentUser
        let found = await AgentPaneMediaGate.finding.run(atMost: 10) {
            let places = AgentPaneMediaPlaces.chatFolders(roots, home: home) + [folder] + AgentPaneMediaPlaces.agentFolders(home: home)
            return AgentPaneMediaPlaces.find(path, inside: places, isAllowed: isNamed)
        }
        if found == nil { tookTooLong.insert(target) }
        return found ?? .offline
    }

    /// Whether a finished step of the chat worked with this very file: the agent has read or made it already.
    private static func namesFile(_ path: String, in entries: [AgentPaneEntry]) -> Bool {
        // (Not the media in its result: a tool's server can name any file there.)
        tools(in: entries).contains { $0.status == .completed && $0.paths.contains(path) }
    }

    private static func tools(in entries: [AgentPaneEntry]) -> some Sequence<AgentChatToolCall> {
        entries.reversed().lazy.compactMap { entry -> [AgentChatToolCall]? in
            if case .activity(let activity) = entry.kind { activity.tools } else { nil }
        }.joined()
    }

    // MARK: The web

    /// Big public hosts of pictures: whoever put a picture there can't see that it was asked for, so its address tells nobody
    /// anything. None that fetches another address for you, and none that shows how often a picture was seen (Unsplash,
    /// Pexels, Imgur): with many pictures to choose from, a count says which one was chosen.
    nonisolated static let openHosts: Set<String> = [
        "upload.wikimedia.org", "thumb.wikimedia.org", "m.media-amazon.com", "images-na.ssl-images-amazon.com", "images-eu.ssl-images-amazon.com",
        "i.ytimg.com", "img.youtube.com", "raw.githubusercontent.com", "user-images.githubusercontent.com",
        "avatars.githubusercontent.com", "i.redd.it", "pbs.twimg.com", "lh3.googleusercontent.com", "encrypted-tbn0.gstatic.com",
        "encrypted-tbn1.gstatic.com", "encrypted-tbn2.gstatic.com", "encrypted-tbn3.gstatic.com", "is1-ssl.mzstatic.com",
        "i.scdn.co", "image.tmdb.org", "i.ebayimg.com",
    ]

    nonisolated static func isOpen(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.port == nil, let host = url.host()?.lowercased(), openHosts.contains(host) else { return false }
        // (Google's picture results. The same hosts also fetch any site's icon.)
        return !host.hasSuffix(".gstatic.com") || url.path == "/images"
    }

    /// How many pictures a chat asks for by itself, of one site (or one open host) and of all sites it read. A page can offer
    /// thousands and have the agent choose, and the choice says something too. (Wikimedia publishes a count for each picture
    /// and day.)
    nonisolated static func most(of place: String) -> Int { place == "upload.wikimedia.org" ? 4 : 8 }
    nonisolated static let mostOfAllSites = 32
    private var askedByItself: [String: Set<String>] = [:]
    private var askedOfSites = 0

    /// What is counted together. (A site has as many hosts as it likes.)
    private nonisolated static func place(of url: URL) -> String? {
        guard isOpen(url), let host = url.host()?.lowercased() else { return site(url) }
        // (Wikimedia's two are one.)
        return host == "thumb.wikimedia.org" ? "upload.wikimedia.org" : host
    }

    private func hasRoom(for url: URL) -> Bool {
        let isOpen = Self.isOpen(url), address = url.absoluteString
        guard let place = Self.place(of: url) else { return false }
        if askedByItself[place]?.contains(address) == true { return true }
        guard askedByItself[place, default: []].count < Self.most(of: place), isOpen || askedOfSites < Self.mostOfAllSites else { return false }
        askedByItself[place, default: []].insert(address)
        if !isOpen { askedOfSites += 1 }
        return true
    }

    /// Sites the agent got pages of with its own web tool, and the addresses that stood in them.
    private var fetchedSites: Set<String> = []
    private var readAddresses: Set<String> = []

    /// Before the chat cuts the step's texts. Only a page the agent got with its own web tool counts: it can ask that site for
    /// any address already, so a picture of it tells the site nothing new. What a shell printed, a script returned, a search
    /// listed or a file holds can come from anywhere.
    private func noteRead(_ call: AgentChatToolCall) {
        guard call.kind == "fetch", let output = call.output, readAddresses.count < 5000 else { return }
        let pages = Self.fetched(by: call)
        guard !pages.isEmpty else { return }
        var found = Self.addresses(in: output)
        if Self.hasQuestion(call) {
            // (Claude Code's answers a question about the page, so the agent has a say in what stands there: then only the very
            // hosts it asked.)
            let hosts = Set(pages.compactMap { $0.host()?.lowercased() })
            found = found.filter { URL(string: $0)?.host().map { hosts.contains($0.lowercased()) } ?? false }
        }
        fetchedSites.formUnion(pages.compactMap { Self.site($0) })
        readAddresses.formUnion(found)
    }

    private static func fields(of call: AgentChatToolCall) -> [String: Any] {
        guard let input = call.input ?? call.detail else { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
    }

    /// The addresses in the input's own fields for them, not those in a question that goes with them.
    static func fetched(by call: AgentChatToolCall) -> [URL] {
        fields(of: call).filter { ["url", "urls", "uri"].contains($0.key.lowercased()) }.values
            .flatMap { ($0 as? String).map { [$0] } ?? $0 as? [String] ?? [] }.compactMap(AgentPaneMediaItem.webAddress)
    }

    private static func hasQuestion(_ call: AgentChatToolCall) -> Bool {
        fields(of: call).contains { ["prompt", "question", "query", "instructions"].contains($0.key.lowercased()) && ($0.value as? String)?.isEmpty == false }
    }

    private nonisolated static func site(_ url: URL) -> String? { url.host().map { SiteIdentity.site(ofHost: $0) } }

    /// Every whole web address in `text`, as `webAddress` spells it. (In HTML and JSON too.)
    static func addresses(in text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "\\/", with: "/")
        return plain.matches(of: #/https?://[^\s"'<>()\[\]\\`]+/#.ignoresCase()).prefix(2000).compactMap { match in
            var address = match.output
            while let last = address.last, ".,;:!?*".contains(last) { address.removeLast() }
            return AgentPaneMediaItem.webAddress(String(address))?.absoluteString
        }
    }

    /// Whether a picture is asked for, and where it may be sent on to.
    private nonisolated enum Leave { case asks, openHosts, itsSite, anywhere }

    private func leave(for url: URL) -> Leave {
        let address = url.absoluteString, isStrict = AereSettings.shared.agentsStrict
        if pressed.contains(address) { return .anywhere }
        // (An address with a key or a "delete" in it, or one no agent may open, isn't asked for unless the person pressed it.)
        guard Self.mayBeAsked(url) else { return .asks }
        if !isStrict, waitedWithPressed.contains(address), hasRoom(for: url) { return Self.isOpen(url) ? .openHosts : .itsSite }
        guard let chat else { return .asks }
        if let session = chat.session, let context = AgentSessionDirectory.session(session.id), let origin = AgentOrigin.string(of: url),
           AgentSafety.shared?.grants.coverage(origin: origin, needed: .read, session: context) != nil, hasRoom(for: url) { return .itsSite }
        guard !isStrict else { return .asks }
        if Self.isOpen(url) { return hasRoom(for: url) ? .openHosts : .asks }
        // (In a project other agents write to a chat too, so what stands in a message there isn't always the person's.)
        if chat.projectSpaceID == nil, Self.personWrote(url, in: chat.entries), hasRoom(for: url) { return .anywhere }
        return wasRead(url) && hasRoom(for: url) ? .itsSite : .asks
    }

    nonisolated static func mayBeAsked(_ url: URL) -> Bool { !LinkSafety.looksLikeAction(url) && AgentHardBlocks.reason(for: url) == nil }

    /// Whether this very address stood in a page the agent got, and the agent got a page of the address's own site.
    func wasRead(_ url: URL) -> Bool {
        guard readAddresses.contains(url.absoluteString), let site = Self.site(url) else { return false }
        return fetchedSites.contains(site)
    }

    static func personWrote(_ url: URL, in entries: [AgentPaneEntry]) -> Bool {
        entries.contains { entry in
            // (An agent's replay has the pages and files that went with a message in it too.)
            guard case .user(let words, _) = entry.kind, entry.from == nil, !entry.isReplayed else { return false }
            return addresses(in: entry.typed ?? words).contains(url.absoluteString)
        }
    }

    private func web(_ url: URL, in folder: URL) async -> AgentPaneMediaFound {
        if let refusal = LinkSafety.refusal(for: url), refusal != .actionLike { return .link(url) }
        guard url.scheme?.lowercased() == "https" || LinkSafety.loopbackAllowedForTests else { return .link(url) }
        let type = AgentMediaType(fileName: url.path)
        if let type, type.kind != .picture { return .web(url, type) }
        let name = Self.webName(url)
        if let file = await Task.detached(priority: .userInitiated, operation: { Self.keptPicture(of: url, in: folder) }).value, let type = AgentMediaType(fileName: file.path) { return .file(file, type) }
        let isPressed = pressed.contains(url.absoluteString)
        guard isPressed || !sentElsewhere.contains(url.absoluteString) else { return .asks }
        let leave = leave(for: url)
        guard leave != .asks else { return .asks }
        let site = Self.site(url), fetch = fetch
        let found: AgentPaneMediaFound? = await AgentPaneMediaGate.loading.run(atMost: 40) {
            let want = LinkFetcher.Want(accept: "image/avif,image/webp,image/png,image/svg+xml,image/*;q=0.9,video/*;q=0.5,audio/*;q=0.5",
                                        takes: { !$0.hasPrefix("text/html") && !$0.hasPrefix("application/xhtml") },
                                        // (Video and sound load nothing before they are played.)
                                        endsAt: { $0.hasPrefix("video/") || $0.hasPrefix("audio/") },
                                        follows: { next in
                                            guard next.scheme?.lowercased() == "https", isPressed || Self.mayBeAsked(next) else { return false }
                                            return switch leave {
                                            case .anywhere: true
                                            case .itsSite: Self.isOpen(next) || Self.site(next) == site
                                            case .openHosts, .asks: Self.isOpen(next)
                                            }
                                        },
                                        isAskedFor: isPressed)
            switch await fetch(url, want) {
            case .page(let data, let mime, _, let truncated):
                guard let type = AgentMediaType.sniffed(data) ?? AgentMediaType(mime: mime ?? "") else { return .link(url) }
                // (A video behind an address without an ending: played from there.)
                if type.kind != .picture { return .web(url, type) }
                guard !truncated, let file = Self.keep(data, type, in: folder, as: name) else { return .link(url) }
                return .file(folder.appendingPathComponent(file), type)
            case .failed(let why): return ["offline", "timedOut", "unreachable", "network"].contains(why) ? .offline : ["http404", "http410"].contains(why) ? .missing : .link(url)
            case .refused(.notWeb) where !isPressed: return .asks  // (sent on to where only a press may go)
            case .refused(.unresolvable), .refused(.privateAddress): return .offline
            case .refused, .unsupported: return .link(url)
            }
        }
        if found == .asks { sentElsewhere.insert(url.absoluteString) }
        return found ?? .offline
    }
}

/// A few pictures come from the web, or are drawn, at once, not forty. One that never ends (a drive that is gone) gives its place
/// back after a while.
actor AgentPaneMediaGate {
    static let loading = AgentPaneMediaGate(4), drawing = AgentPaneMediaGate(2), finding = AgentPaneMediaGate(4)
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ places: Int) { free = places }

    /// Nil when it took longer than `seconds` (it can't be stopped, and may still hold its thread).
    func run<T: Sendable>(atMost seconds: Double, _ work: @escaping @Sendable @concurrent () async -> T) async -> T? {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let answer = AgentPaneFirstAnswer(continuation)
            let limit = Task.detached {
                try await Task.sleep(for: .seconds(seconds))
                answer.give(nil)
            }
            Task.detached(priority: .userInitiated) {
                answer.give(await work())
                limit.cancel()
            }
        }
    }
}

/// Only the first answer counts.
private nonisolated final class AgentPaneFirstAnswer<T: Sendable>: Sendable {
    private let waiting: OSAllocatedUnfairLock<CheckedContinuation<T, Never>?>
    init(_ continuation: CheckedContinuation<T, Never>) { waiting = OSAllocatedUnfairLock(initialState: continuation) }

    func give(_ value: T) {
        let continuation = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: value)
    }
}

/// Which files are read without a press.
nonisolated enum AgentPaneMediaPlaces {
    /// Where the agents put the pictures they make.
    static func agentFolders(home: URL) -> [URL] {
        [".codex/generated_images", ".gemini/antigravity/brain", ".gemini/antigravity-cli/brain"].map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// The chat's folders whose files are read without a press. Not the home folder, one it is in, or a folder macOS asks the
    /// person about: all of the person's own files are in there.
    static func chatFolders(_ roots: [URL], home: URL) -> [URL] {
        func real(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }
        let home = real(home)
        let own = Set(personsFolders.map { home.appendingPathComponent($0).path })
        return roots.filter { root in
            let root = real(root)
            return !ArtifactFiles.isInside(home, root) && root.path != "/" && !own.contains(root.path)
        }
    }

    private static let personsFolders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library"]

    /// In a folder macOS asks the person about, on another disk or only in iCloud. Nothing there is opened to find out.
    /// Links are followed one at a time, so nothing behind one that leads there is looked at.
    static func needsItsMac(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        func real(_ path: String) -> String {
            guard let found = realpath(path, nil) else { return path }
            defer { free(found) }
            return String(cString: found)
        }
        // (macOS tells big letters from small ones in no name.)
        let places = Set([home.path, real(home.path)]).flatMap { home in personsFolders.map { (home + "/" + $0).lowercased() } } + ["/volumes"]
        func isThere(_ path: String) -> Bool {
            let path = path.precomposedStringWithCanonicalMapping.lowercased()
            return places.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        return Set([path, path.removingPercentEncoding ?? path]).contains { spelling in
            var left = spelling.split(separator: "/").map(String.init), at: [String] = [], links = 0
            while !left.isEmpty {
                let name = left.removeFirst()
                if name == "." { continue }
                if name == ".." {
                    _ = at.popLast()
                    continue
                }
                at.append(name)
                let here = "/" + at.joined(separator: "/")
                if isThere(here) { return true }
                guard let end = try? FileManager.default.destinationOfSymbolicLink(atPath: here) else { continue }
                links += 1
                if links > 40 { return true }
                if end.hasPrefix("/") { at = [] } else { at.removeLast() }
                left = end.split(separator: "/").map(String.init) + left
            }
            return isFar(URL(fileURLWithPath: "/" + at.joined(separator: "/")))
        }
    }

    private static func isFar(_ file: URL) -> Bool {
        let about = try? file.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return about?.volumeIsLocal == false || about?.isUbiquitousItem == true && about?.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    static var temporaryFolders: [URL] { [URL(fileURLWithPath: "/tmp", isDirectory: true), FileManager.default.temporaryDirectory] }

    /// `path` as a file to show. Links are followed first: the file itself has to be in one of the places.
    static func find(_ path: String, inside places: [URL], isAllowed: Bool) -> AgentPaneMediaFound {
        // (Agents write "My%20Folder" and "My Folder".) Nothing outside the places is even looked at before the person says so.
        let spellings = [path, path.removingPercentEncoding ?? path]
        func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        func isIn(_ file: URL, _ folders: [URL]) -> Bool { folders.contains { ArtifactFiles.isInside(file, URL(fileURLWithPath: real($0))) } }
        var isGone = false
        for spelling in spellings {
            let plain = URL(fileURLWithPath: spelling).standardizedFileURL
            guard isAllowed || isIn(plain, places + temporaryFolders) || places.contains(where: { ArtifactFiles.isInside(plain, $0.standardizedFileURL) })
                || temporaryFolders.contains(where: { ArtifactFiles.isInside(plain, $0.standardizedFileURL) }) else { continue }
            let file = URL(fileURLWithPath: real(plain))
            let isTemporary = isIn(file, temporaryFolders)
            guard isAllowed || isTemporary || isIn(file, places) else { continue }
            guard let about = try? FileManager.default.attributesOfItem(atPath: file.path) else { isGone = true; continue }
            guard about[.type] as? FileAttributeType == .typeRegular, isAllowed || !isTemporary || (about[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return .missing }
            guard let type = AgentMediaType(fileName: file.path) ?? AgentMediaType(fileName: spelling) else { return .link(file) }
            // (Opening a file that is only in iCloud brings it here, and one on another machine can take for ever.)
            if !isAllowed, isFar(file) { return .asks }
            return .file(file, type)
        }
        return isGone ? .missing : .asks
    }
}
