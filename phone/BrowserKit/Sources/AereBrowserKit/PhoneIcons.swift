//
//  PhoneIcons.swift
//  AereBrowserKit
//
//  (iPhone browser) The sites' own icons. A page says which ones it has once it is open. A tab that came from a Mac was never open here:
//  its site is asked for its start page, without cookies, and only for tabs the person has, never for what a search or History shows.
//  Kept for each profile where iOS may clean up by itself. What is fetched and what is refused is decided as on the Mac (`SiteIconFetch`).
//

import Foundation
import Observation

@MainActor @Observable
public final class PhoneIcons {
    /// A PNG, 64 pixels a side.
    typealias Fetch = @Sendable (_ icons: [URL]) async -> Answer
    /// The start of a site's start page, and the address it ended up at.
    typealias Read = @Sendable (_ page: URL) async -> (html: String, address: URL)?

    nonisolated enum Answer: Equatable, Sendable {
        case icon(Data)
        case none
        /// Nobody answered: there may be no connection.
        case unreachable
    }

    public nonisolated struct Icon: Equatable, Sendable {
        public let id = UUID()
        public let png: Data
        public static func == (one: Icon, other: Icon) -> Bool { one.id == other.id }
    }

    private nonisolated struct Key: Hashable {
        let profile: UUID
        let origin: String
    }

    private struct Entry {
        let icon: Icon
        let date: Date
    }

    /// What a page says about its icons counts for so long.
    nonisolated static let staysNew: TimeInterval = 7 * 24 * 3600
    /// A tab nobody opens has its icon asked for again after so long.
    nonisolated static let staysGuessed: TimeInterval = 30 * 24 * 3600
    private nonisolated static let mostAtOnce = 4

    /// Read by every view that shows an icon: one has come or gone.
    private var changes = 0
    /// Nil: looked for on the disk, and not there.
    @ObservationIgnored private var known: [Key: Entry?] = [:]
    @ObservationIgnored private var busy: Set<Key> = []
    @ObservationIgnored private var waiting: [(key: Key, page: URL)] = []
    @ObservationIgnored private var guessing = 0
    /// Not asked again before then.
    @ObservationIgnored private var rests: [Key: Date] = [:]
    /// Icons were deleted: what was asked for before that doesn't come back.
    @ObservationIgnored private var round = 0
    /// The last ones `forget(but:)` heard of.
    @ObservationIgnored private var profiles: Set<UUID>?
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let read: Read

    /// `folder`: nil keeps nothing.
    init(folder: URL?, fetch: Fetch? = nil, read: Read? = nil) {
        self.folder = folder
        self.fetch = fetch ?? Self.askServer
        self.read = read ?? Self.askSite
    }

    /// What is there now, read from the disk the first time: a list has its icons from its first moment on.
    public func icon(for url: URL?, profile: UUID) -> Icon? {
        _ = changes
        return Self.key(url, profile).flatMap(entry)?.icon
    }

    /// The person has a tab there. Nothing happens when its icon is known.
    public func want(_ url: URL?, profile: UUID, now: Date = Date()) {
        guard let url, let key = Self.key(url, profile), let start = URL(string: key.origin + "/"), Self.isPublic(url), mayAsk(key, now) else { return }
        if let entry = entry(key), now.timeIntervalSince(entry.date) < Self.staysNew + Self.staysGuessed { return }
        busy.insert(key)
        waiting.append((key, start))
        goOn()
    }

    /// A page is there and named its icons. `message`: as `script` sends it, so whatever the page likes.
    public func said(_ message: Any?, page: URL?, profile: UUID, now: Date = Date()) {
        guard let page, let key = Self.key(page, profile), Self.isPublic(page), mayAsk(key, now) else { return }
        if let entry = entry(key), now.timeIntervalSince(entry.date) < Self.staysNew { return }
        let icons = Self.icons(Self.declared(message), origin: key.origin), round = round
        busy.insert(key)
        Task { [fetch] in arrived(await fetch(icons), for: key, round, isGuess: false) }
    }

    /// The person deleted what sites left on this phone, or History. `urls`: nil is all of the profile's.
    public func forget(profile: UUID, _ urls: [URL]? = nil) {
        let keys = urls.map { Set($0.compactMap { Self.key($0, profile) }) }
        round += 1
        busy = []
        waiting = []
        for key in Set(known.keys).union(rests.keys) where key.profile == profile && keys?.contains(key) != false {
            known[key] = nil
            rests[key] = nil
        }
        changes += 1
        guard let folder else { return }
        if let keys { keys.forEach { file($0).map { try? FileManager.default.removeItem(at: $0) } } } else { try? FileManager.default.removeItem(at: folder.appending(path: profile.uuidString)) }
    }

    /// Those of profiles that are gone.
    public func forget(but profiles: Set<UUID>) {
        guard let folder, profiles != self.profiles else { return }
        self.profiles = profiles
        let kept = Set(profiles.map(\.uuidString))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(name) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    // MARK: Asking

    private func mayAsk(_ key: Key, _ now: Date) -> Bool { !busy.contains(key) && rests[key].map { $0 > now } != true }

    /// A few at a time: a Mac can bring a hundred tabs at once.
    private func goOn() {
        while guessing < Self.mostAtOnce, !waiting.isEmpty {
            let (key, page) = waiting.removeFirst(), round = round
            guessing += 1
            Task { [read, fetch] in
                let answer = await Self.guess(page, origin: key.origin, read, fetch)
                guessing -= 1
                arrived(answer, for: key, round, isGuess: true)
                goOn()
            }
        }
    }

    @concurrent private nonisolated static func guess(_ page: URL, origin: String, _ read: Read, _ fetch: Fetch) async -> Answer {
        let start = await read(page)
        // Sent on to another site, often to sign in: its icons aren't this one's.
        let said = start.flatMap { isSameSite($0.address, page) ? links(in: $0.html, at: $0.address) : nil } ?? []
        return await fetch(icons(said, origin: origin))
    }

    private func arrived(_ answer: Answer, for key: Key, _ round: Int, isGuess: Bool, now: Date = Date()) {
        guard round == self.round else { return }
        busy.remove(key)
        guard case .icon(let png) = answer else {
            rests[key] = now + (answer == .unreachable ? 60 : 3600)
            return
        }
        rests[key] = nil
        // A guess is old from the start: the page itself knows better, once it is open.
        let date = isGuess ? now - Self.staysNew : now
        known[key] = .some(Entry(icon: Icon(png: png), date: date))
        changes += 1
        guard let file = file(key) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? png.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private func entry(_ key: Key) -> Entry? {
        if let entry = known[key] { return entry }
        let entry = file(key).flatMap { file -> Entry? in
            guard let png = try? Data(contentsOf: file), let date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date else { return nil }
            return Entry(icon: Icon(png: png), date: date)
        }
        known[key] = .some(entry)
        return entry
    }

    private func file(_ key: Key) -> URL? { folder?.appending(path: key.profile.uuidString).appending(path: Self.fileName(key.origin)) }

    // MARK: What a page says

    /// Runs in every page, in a world of its own.
    public nonisolated static let name = "aereIcons"
    public nonisolated static let script = """
        (() => {
          const icons = [];
          for (const link of document.querySelectorAll('link[rel][href]')) {
            const text = (name) => String(link.getAttribute(name) || '').slice(0, 64), rel = text('rel').toLowerCase();
            if (!/(^|\\s)(icon|apple-touch-icon|apple-touch-icon-precomposed)(\\s|$)/.test(rel)) continue;
            icons.push({ href: String(link.href || '').slice(0, 2049), rel, sizes: text('sizes'), type: text('type') });
            if (icons.length >= 16) break;
          }
          window.webkit.messageHandlers.\(name).postMessage(icons);
        })();
        """

    nonisolated static func declared(_ message: Any?) -> [DeclaredIcon] {
        (message as? [[String: Any]] ?? []).prefix(16).compactMap { icon in
            guard let href = icon["href"] as? String, !href.isEmpty, href.utf8.count <= 2048 else { return nil }
            func text(_ name: String) -> String { String((icon[name] as? String ?? "").prefix(64)) }
            return DeclaredIcon(href: href, rel: text("rel"), sizes: text("sizes"), type: text("type"))
        }
    }

    /// The same from the text of a page that isn't open. Whoever wrote it can't keep the phone busy: so many tags, and only so long.
    nonisolated static func links(in html: String, at page: URL) -> [DeclaredIcon] {
        let base = tags("base", in: html, most: 1).first?["href"].flatMap { URL(string: $0, relativeTo: page) } ?? page
        return Array(tags("link", in: html, most: 200).compactMap { link in
            let rel = link["rel"]?.lowercased() ?? ""
            guard !Set(rel.split(whereSeparator: \.isWhitespace).map(String.init)).isDisjoint(with: ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"]),
                  let href = link["href"]?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty, href.utf8.count <= 2048,
                  let url = URL(string: href, relativeTo: base)?.absoluteURL else { return nil }
            return DeclaredIcon(href: url.absoluteString, rel: String(rel.prefix(64)), sizes: String((link["sizes"] ?? "").prefix(64)), type: String((link["type"] ?? "").prefix(64)))
        }.prefix(16))
    }

    private nonisolated static func tags(_ name: String, in html: String, most: Int) -> [[String: String]] {
        var found: [[String: String]] = [], rest = html[...]
        while found.count < most, let start = rest.range(of: "<" + name, options: .caseInsensitive) {
            rest = rest[start.upperBound...]
            guard rest.first?.isWhitespace == true else { continue }
            // (An address in quotes may hold a ">".)
            var quote: Character?
            let tag = rest.prefix(3000).prefix { letter in
                if let open = quote { if letter == open { quote = nil } } else if letter == "\"" || letter == "'" { quote = letter } else if letter == ">" { return false }
                return true
            }
            found.append(attributes(String(tag)))
        }
        return found
    }

    /// `name="value"`, `name='value'` or `name=value`, read once from front to back, however it is written.
    private nonisolated static func attributes(_ text: String) -> [String: String] {
        var found: [String: String] = [:], rest = text[...]
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == "/" || $0 == "=" }
            let name = rest.prefix { !$0.isWhitespace && $0 != "=" && $0 != "/" }
            guard !name.isEmpty else { return found }
            rest = rest[name.endIndex...].drop(while: \.isWhitespace)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            let value: Substring
            if let quote = rest.first, quote == "\"" || quote == "'" {
                value = rest.dropFirst().prefix { $0 != quote }
                rest = rest[value.endIndex...].dropFirst()
            } else {
                value = rest.prefix { !$0.isWhitespace }
                rest = rest[value.endIndex...]
            }
            if found[name.lowercased()] == nil { found[name.lowercased()] = String(value).replacing("&amp;", with: "&") }
        }
    }

    /// Best first. iOS lets the app itself ask only over https, and a page can't send it into the person's own network.
    nonisolated static func icons(_ declared: [DeclaredIcon], origin: String) -> [URL] {
        SiteIconCandidates.ordered(declared, origin: origin).urls.filter(isPublic).compactMap { icon in
            guard icon.scheme?.lowercased() == "http", var parts = URLComponents(url: icon, resolvingAgainstBaseURL: true) else { return icon }
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            return parts.url
        }
    }

    // MARK: Addresses

    private nonisolated static func key(_ url: URL?, _ profile: UUID) -> Key? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        // (One picture for both, and asked for over https.)
        let port = url.port.flatMap { [80, 443].contains($0) ? nil : ":\($0)" } ?? ""
        return Key(profile: profile, origin: "https://\(host)\(port)")
    }

    /// Not a router, a printer or this iPhone: asking those would bring up iOS's question about the local network.
    nonisolated static func isPublic(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.contains(":"), !host.hasPrefix("["), url.user == nil else { return false }
        let labels = host.split(separator: ".")
        guard labels.count > 1, let last = labels.last, last.contains(where: \.isLetter), !last.hasPrefix("0x") else { return false }
        return !["local", "localhost", "localdomain", "internal", "intranet", "lan", "home", "corp", "private", "arpa"].contains(String(last))
    }

    private nonisolated static func isSameSite(_ one: URL, _ other: URL) -> Bool {
        func name(_ url: URL) -> String {
            let host = url.host()?.lowercased() ?? ""
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return name(one) == name(other)
    }

    // MARK: The server

    #if os(Linux)
    private nonisolated static func fileName(_ origin: String) -> String { origin.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() }
    private nonisolated static let askServer: Fetch = { _ in .none }
    private nonisolated static let askSite: Read = { _ in nil }
    #else
    private nonisolated static func fileName(_ origin: String) -> String { SiteIconFetch.fileStem(for: origin) + ".png" }

    private nonisolated static let askServer: Fetch = { icons in
        let outcome = await SiteIconFetch.fetchFirst(icons, userAgent: PhoneBrowser.userAgent)
        if let png = outcome.png64 { return .icon(png) }
        return !outcome.rejections.isEmpty && outcome.rejections.allSatisfy { $0.hasPrefix("failed:") } ? .unreachable : .none
    }

    private nonisolated static let askSite: Read = { page in
        var request = URLRequest(url: page)
        request.httpShouldHandleCookies = false
        request.setValue(PhoneBrowser.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await SiteIconFetch.session.bytes(for: request) else { return nil }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), http.mimeType?.contains("html") == true, let address = http.url else { return nil }
        // Icons are named at the start.
        var data = Data()
        do { for try await byte in bytes {
            data.append(byte)
            if data.count >= SiteIconFetch.maxBytes || (byte == UInt8(ascii: ">") && data.suffix(7).elementsEqual("</head>".utf8)) { break }
        } } catch {}
        return (String(decoding: data, as: UTF8.self), address)
    }
    #endif
}
