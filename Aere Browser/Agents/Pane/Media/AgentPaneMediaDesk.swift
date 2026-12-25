//
//  AgentPaneMediaDesk.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) What of the media an agent names a chat may show, and where it gets it. One for each chat.
//  The rules, and why (docs/features/chat-media.md):
//    • A web picture loads by itself only when its address can't carry the chat to someone: the agent read exactly this
//      address on the web, it is on a big public host whose owner of the picture sees no requests (`openHosts`), or the
//      person let the agent read that site or pressed a picture of it. Any other waits for a press.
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

/// What the desk found for one item.
nonisolated enum AgentPaneMediaFound: Equatable, Sendable {
    case file(URL, AgentMediaType)
    /// A video or sound on the web: played from there.
    case web(URL, AgentMediaType)
    /// A press shows it.
    case asks
    /// Not Aere's to load (this Mac or its network, another kind of address): a press opens the address.
    case link(URL)
    case offline
    case missing
}

@MainActor
final class AgentPaneMediaDesk {
    /// The person pressed a picture: others of its site may show too (the object is the desk).
    static let didAllowNotification = Notification.Name("aere.agentPane.media.didAllow")
    nonisolated static let scheme = "aere-media:"
    nonisolated static let maxPictureBytes = 24 * 1024 * 1024
    nonisolated static let maxVectorBytes = 2 * 1024 * 1024

    private weak var chat: AgentPaneChat?
    private var allowedHosts: Set<String> = []
    private var allowedFiles: Set<String> = []
    /// What is on its way or was found, by address: the same picture twice in a chat loads once.
    private var finding: [String: Task<AgentPaneMediaFound, Never>] = [:]
    /// Pictures already drawn: a row made again shows them at once.
    let pictures = NSCache<NSString, AgentPanePicture>()

    init(chat: AgentPaneChat) {
        self.chat = chat
        pictures.totalCostLimit = 96 * 1024 * 1024
    }

    // MARK: The chat's folder

    static var rootFolder: URL { AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Chat Media", isDirectory: true) }

    static func folder(of key: UUID) -> URL { rootFolder.appendingPathComponent(key.uuidString, isDirectory: true) }

    private var folder: URL { Self.folder(of: chat?.projectKey ?? UUID()) }

    /// Keeps `data`; its file's name (the same bytes are one file). Nil when it can't be written.
    private nonisolated static func keep(_ data: Data, _ type: AgentMediaType, in folder: URL, as name: String? = nil) -> String? {
        let file = (name ?? hash(data)) + "." + type.fileExtension
        let url = folder.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: url.path) { return file }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            return file
        } catch { return nil }
    }

    private nonisolated static func hash(_ data: Data) -> String { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }

    /// What an agent put into its answer, as Markdown; nil when it can't be shown.
    func markdown(for media: AgentChatMedia) -> String? {
        let target: String
        switch media.source {
        case .data(let data):
            guard let file = Self.keep(data, media.type, in: folder) else { return nil }
            target = Self.scheme + file
        case .file(let path): target = path
        case .web(let address): target = address
        }
        let words = (media.name ?? "").filter { !"[]\\`\n".contains($0) }
        return "![\(words)](<\(target.filter { !"<>\n".contains($0) })>)"
    }

    /// The step with its media's bytes in the chat's folder instead of in memory.
    func kept(_ call: AgentChatToolCall) -> AgentChatToolCall {
        guard !call.media.isEmpty else { return call }
        var out = call
        let folder = folder
        out.media = call.media.compactMap { media in
            guard case .data(let data) = media.source else { return media }
            guard let file = Self.keep(data, media.type, in: folder) else { return nil }
            return AgentChatMedia(source: .file(folder.appendingPathComponent(file).path), type: media.type, name: media.name)
        }
        return out
    }

    /// The size of a picture that is here already, before it is drawn, so its row has its height from the start.
    func knownSize(of item: AgentPaneMediaItem) -> NSSize? {
        if let picture = pictures.object(forKey: item.target as NSString) { return picture.size }
        let folder = folder
        if item.target.hasPrefix(Self.scheme) { return AgentPanePicture.size(of: folder.appendingPathComponent(String(item.target.dropFirst(Self.scheme.count)))) }
        if item.target.hasPrefix(folder.path + "/") { return AgentPanePicture.size(of: URL(fileURLWithPath: item.target)) }
        return Self.webAddress(item.target).flatMap { Self.keptPicture(of: $0, in: folder) }.flatMap { AgentPanePicture.size(of: $0) }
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

    /// The chats were deleted for good.
    static func forget(_ keys: [UUID]) {
        let folders = keys.map(folder(of:))
        Task.detached(priority: .utility) { for folder in folders { try? FileManager.default.removeItem(at: folder) } }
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

    // MARK: Finding

    func find(_ item: AgentPaneMediaItem) async -> AgentPaneMediaFound {
        if let running = finding[item.target] { return await running.value }
        let task = Task { await look(for: item.target) }
        finding[item.target] = task
        let found = await task.value
        // (Asked again after a press, or when the connection is back.)
        switch found {
        case .asks, .offline, .missing: finding[item.target] = nil
        default: break
        }
        return found
    }

    /// The person pressed it: it shows, and so do others of its site.
    func allow(_ item: AgentPaneMediaItem) {
        if let url = Self.webAddress(item.target) {
            if let host = url.host()?.lowercased() { allowedHosts.insert(host) }
        } else if let path = Self.path(item.target, base: base) {
            allowedFiles.insert(path)
        }
        NotificationCenter.default.post(name: Self.didAllowNotification, object: self)
    }

    /// The kind as far as its address tells (a web address without an ending is most likely a picture).
    nonisolated static func kind(of target: String) -> AgentMediaType.Kind {
        if target.prefix(5).lowercased() == "data:" {
            return AgentMediaType(mime: String(target.dropFirst(5).prefix { $0 != ";" && $0 != "," }))?.kind ?? .picture
        }
        let path = target.contains("://") ? URL(string: target)?.path ?? target : target
        return AgentMediaType(fileName: path)?.kind ?? .picture
    }

    /// What the person reads for one that isn't shown.
    nonisolated static func name(of item: AgentPaneMediaItem) -> String {
        if !item.words.isEmpty { return item.words }
        if item.target.hasPrefix(scheme) || item.target.prefix(5).lowercased() == "data:" { return "" }
        let path = webAddress(item.target)?.path ?? item.target
        return ((path.removingPercentEncoding ?? path) as NSString).lastPathComponent
    }

    /// The https address (an http one is asked for over https); nil for anything else.
    nonisolated static func webAddress(_ target: String) -> URL? {
        guard let url = URL(string: target), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host()?.isEmpty == false else { return nil }
        guard scheme == "http", url.port == nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "https"
        return parts.url ?? url
    }

    /// The file an address names ("/…", "~/…", "file:", or one from `base`).
    nonisolated static func path(_ target: String, base: URL?) -> String? {
        if target.hasPrefix("/") { return target }
        if target.hasPrefix("~/") { return (target as NSString).expandingTildeInPath }
        if target.prefix(5).lowercased() == "file:" { return URL(string: target)?.path ?? String(target.dropFirst(target.hasPrefix("file://") ? 7 : 5)) }
        guard let base, !target.contains(":") else { return nil }
        return base.appendingPathComponent(target).path
    }

    private var base: URL? { chat.flatMap { ArtifactMCPTools.roots(of: $0).base } }

    private func look(for target: String) async -> AgentPaneMediaFound {
        guard let chat else { return .missing }
        let folder = folder
        if target.hasPrefix(Self.scheme) {
            let name = String(target.dropFirst(Self.scheme.count))
            guard !name.contains("/"), !name.hasPrefix("."), let type = AgentMediaType(fileName: name) else { return .missing }
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? .file(url, type) : .missing
        }
        if target.prefix(5).lowercased() == "data:" {
            return await Task.detached(priority: .userInitiated) {
                guard let media = AgentChatMedia.dataAddress(target), case .data(let data) = media.source,
                      let file = Self.keep(data, media.type, in: folder) else { return .missing }
                return .file(folder.appendingPathComponent(file), media.type)
            }.value
        }
        if let url = Self.webAddress(target) { return await web(url, in: folder) }
        let (base, roots) = ArtifactMCPTools.roots(of: chat)
        guard let path = Self.path(target, base: base) else { return .missing }
        let isNamed = allowedFiles.contains(path) || Self.namesFile(path, in: chat.entries)
        let places = roots + [folder] + AgentPaneMediaPlaces.agentFolders(home: FileManager.default.homeDirectoryForCurrentUser)
        return await Task.detached(priority: .userInitiated) { AgentPaneMediaPlaces.find(path, inside: places, isAllowed: isNamed) }.value
    }

    /// Whether a finished step of the chat worked with this very file: the agent has read or made it already.
    private static func namesFile(_ path: String, in entries: [AgentPaneEntry]) -> Bool {
        tools(in: entries).contains { call in
            call.status == .completed && (call.paths.contains(path) || call.media.contains { $0.source == .file(path) })
        }
    }

    private static func tools(in entries: [AgentPaneEntry]) -> some Sequence<AgentChatToolCall> {
        entries.reversed().lazy.compactMap { entry -> [AgentChatToolCall]? in
            if case .activity(let activity) = entry.kind { activity.tools } else { nil }
        }.joined()
    }

    // MARK: The web

    /// Big public hosts of pictures: whoever put a picture there doesn't see who asked for it, so its address tells nobody
    /// anything. Only hosts that serve the picture themselves (none that fetch another address for you).
    nonisolated static let openHosts: Set<String> = [
        "upload.wikimedia.org", "m.media-amazon.com", "images-na.ssl-images-amazon.com", "images-eu.ssl-images-amazon.com",
        "images.unsplash.com", "images.pexels.com", "i.ytimg.com", "img.youtube.com", "raw.githubusercontent.com",
        "user-images.githubusercontent.com", "avatars.githubusercontent.com", "i.redd.it", "pbs.twimg.com",
        "lh3.googleusercontent.com", "encrypted-tbn0.gstatic.com", "encrypted-tbn1.gstatic.com", "encrypted-tbn2.gstatic.com",
        "encrypted-tbn3.gstatic.com", "is1-ssl.mzstatic.com", "i.scdn.co", "image.tmdb.org", "i.ebayimg.com",
    ]

    private enum Leave { case asks, openHostsOnly, anywhere }

    private func leave(for url: URL) -> Leave {
        guard let host = url.host()?.lowercased() else { return .asks }
        if allowedHosts.contains(host) { return .anywhere }
        if let session = chat?.session, let context = AgentSessionDirectory.session(session.id), let origin = AgentOrigin.string(of: url),
           AgentSafety.shared?.grants.coverage(origin: origin, needed: .read, session: context) != nil { return .anywhere }
        guard !AereSettings.shared.agentsStrict else { return .asks }
        // (In a project other agents write to a chat too, so what stands in a message there isn't always the person's.)
        if Self.wasRead(url.absoluteString, in: chat?.entries ?? [], countsMessages: chat?.projectSpaceID == nil) { return .anywhere }
        return Self.openHosts.contains(host) ? .openHostsOnly : .asks
    }

    /// Whether the agent got this very address from the web, or the person wrote it. What a shell or a file says doesn't count:
    /// an agent can put anything there.
    static func wasRead(_ address: String, in entries: [AgentPaneEntry], countsMessages: Bool) -> Bool {
        let spellings = [address, address.replacingOccurrences(of: "https:", with: "http:")].flatMap {
            [$0, $0.replacingOccurrences(of: "&", with: "&amp;"), $0.replacingOccurrences(of: "/", with: "\\/")]
        }
        func has(_ text: String?) -> Bool { text.map { text in spellings.contains { names($0, in: text) } } ?? false }
        if countsMessages, entries.contains(where: { if case .user(let words, _) = $0.kind { $0.from == nil && has(words) } else { false } }) { return true }
        return tools(in: entries).contains { call in
            guard call.status == .completed, has(call.output), !has(call.detail), !has(call.title) else { return false }
            return call.kind == "fetch" || AgentPanePermissionText.aereTool(call) != nil
        }
    }

    /// `address` stands whole in `text`, not as the beginning of a longer one.
    private static func names(_ address: String, in text: String) -> Bool {
        var from = text.startIndex
        while let found = text.range(of: address, range: from..<text.endIndex) {
            guard let next = text[found.upperBound...].first, next.isLetter || next.isNumber || "/?&=%-_+~#".contains(next) else { return true }
            from = found.upperBound
        }
        return false
    }

    private func web(_ url: URL, in folder: URL) async -> AgentPaneMediaFound {
        if let refusal = LinkSafety.refusal(for: url), refusal != .actionLike { return .link(url) }
        guard url.scheme?.lowercased() == "https" || LinkSafety.loopbackAllowedForTests else { return .link(url) }
        let type = AgentMediaType(fileName: url.path)
        if let type, type.kind != .picture { return .web(url, type) }
        let name = Self.webName(url)
        if let file = Self.keptPicture(of: url, in: folder), let type = AgentMediaType(fileName: file.path) { return .file(file, type) }
        let leave = leave(for: url)
        let isAskedFor = url.host().map { allowedHosts.contains($0.lowercased()) } ?? false
        // (An address with a key or a "delete" in it isn't asked for unless the person said so.)
        guard leave != .asks, isAskedFor || !LinkSafety.looksLikeAction(url) else { return .asks }
        let agent = LinkPreviewService.userAgent
        let hosts = leave == .openHostsOnly ? Self.openHosts : nil
        return await AgentPaneMediaGate.shared.run {
            let want = LinkFetcher.Want(accept: "image/avif,image/webp,image/png,image/svg+xml,image/*;q=0.9,video/*;q=0.5,audio/*;q=0.5",
                                        takes: { !$0.hasPrefix("text/html") && !$0.hasPrefix("application/xhtml") },
                                        follows: { next in next.scheme == "https" && hosts.map { $0.contains(next.host()?.lowercased() ?? "") } ?? true },
                                        isAskedFor: isAskedFor)
            switch await LinkFetcher.fetch(url, userAgent: agent, timeout: 25, maxBytes: Self.maxPictureBytes, want: want) {
            case .page(let data, let mime, _, let truncated):
                guard let type = AgentMediaType.sniffed(data) ?? AgentMediaType(mime: mime ?? "") else { return .missing }
                // (A video behind an address without an ending: played from there.)
                if type.kind != .picture { return .web(url, type) }
                guard !truncated, let file = Self.keep(data, type, in: folder, as: name) else { return .missing }
                return .file(folder.appendingPathComponent(file), type)
            case .failed(let why): return ["offline", "timedOut", "unreachable", "network"].contains(why) ? .offline : .missing
            case .refused(.notWeb) where hosts != nil: return .asks  // (sent on to another host)
            case .refused(.unresolvable), .refused(.privateAddress): return .offline
            case .refused, .unsupported: return .missing
            }
        }
    }
}

/// A few pictures come from the web at once, not forty.
actor AgentPaneMediaGate {
    static let shared = AgentPaneMediaGate()
    private var free = 4
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @Sendable () async -> T) async -> T {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        return await work()
    }
}

/// Which files are read without a press.
nonisolated enum AgentPaneMediaPlaces {
    /// Where the agents put the pictures they make.
    static func agentFolders(home: URL) -> [URL] {
        [".codex/generated_images", ".gemini/antigravity/brain", ".gemini/antigravity-cli/brain"].map { home.appendingPathComponent($0, isDirectory: true) }
    }

    static var temporaryFolders: [URL] { [URL(fileURLWithPath: "/tmp", isDirectory: true), FileManager.default.temporaryDirectory] }

    /// `path` as a file to show. Links are followed first: the file itself has to be in one of the places.
    static func find(_ path: String, inside places: [URL], isAllowed: Bool) -> AgentPaneMediaFound {
        // (Agents write "My%20Folder" and "My Folder".) Nothing outside the places is even looked at before the person says so.
        let spellings = [path, path.removingPercentEncoding ?? path]
        func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        func isIn(_ file: URL, _ folders: [URL]) -> Bool { folders.contains { ArtifactFiles.isInside(file, URL(fileURLWithPath: real($0))) } }
        for spelling in spellings {
            let plain = URL(fileURLWithPath: spelling).standardizedFileURL
            guard isAllowed || isIn(plain, places + temporaryFolders) || places.contains(where: { ArtifactFiles.isInside(plain, $0.standardizedFileURL) })
                || temporaryFolders.contains(where: { ArtifactFiles.isInside(plain, $0.standardizedFileURL) }) else { continue }
            let file = URL(fileURLWithPath: real(plain))
            let isTemporary = isIn(file, temporaryFolders)
            guard isAllowed || isTemporary || isIn(file, places) else { continue }
            guard let type = AgentMediaType(fileName: file.path) ?? AgentMediaType(fileName: spelling),
                  let about = try? FileManager.default.attributesOfItem(atPath: file.path) else { return .missing }
            guard about[.type] as? FileAttributeType == .typeRegular, isAllowed || !isTemporary || (about[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return .missing }
            return .file(file, type)
        }
        return .asks
    }
}
