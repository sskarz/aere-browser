//
//  PhoneIcons.swift
//  AereBrowserKit
//
//  (iPhone browser) The sites' own icons. A page says which ones it has once it is open. A tab that came from a Mac was never open here:
//  its site is asked for its start page, without cookies, and only for tabs the person has (here, or in another device's list they
//  unfolded), never for what a search or History shows.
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
        /// The same with and without "www." or "m.": a phone is often sent from one to the other.
        let site: String
    }

    /// The page that is open and a guess about it don't stand in each other's way.
    private nonisolated struct Asked: Hashable {
        let key: Key
        let isGuess: Bool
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
    private nonisolated static let restsUnreached: TimeInterval = 60

    /// Read by every view that shows an icon: one has come or gone.
    private var changes = 0
    /// Another one: what was asked for with `want` and isn't there may be asked for again.
    public private(set) var turn = 0
    /// Nil: looked for on the disk, and not there.
    @ObservationIgnored private var known: [Key: Entry?] = [:]
    /// What is on its way, by its number: an answer that isn't waited for any more is dropped.
    @ObservationIgnored private var busy: [Key: (number: Int, isGuess: Bool)] = [:]
    @ObservationIgnored private var lastNumber = 0
    @ObservationIgnored private var waiting: [(key: Key, origin: String, number: Int)] = []
    @ObservationIgnored private var guessing = 0
    /// Not asked again before then.
    @ObservationIgnored private var rests: [Asked: Date] = [:]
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
        guard let url, let key = Self.key(url, profile), let origin = Self.origin(url), Self.isPublic(url), mayAsk(key, isGuess: true, now) else { return }
        if let entry = entry(key), now.timeIntervalSince(entry.date) < Self.staysNew + Self.staysGuessed { return }
        waiting.append((key, origin, begin(key, isGuess: true)))
        goOn()
    }

    /// A page is there and named its icons. `message`: as `script` sends it, so whatever the page likes.
    public func said(_ message: Any?, page: URL?, profile: UUID, now: Date = Date()) {
        guard let page, let key = Self.key(page, profile), let origin = Self.origin(page), Self.isPublic(page), mayAsk(key, isGuess: false, now) else { return }
        if let entry = entry(key), now.timeIntervalSince(entry.date) < Self.staysNew { return }
        let icons = Self.icons(Self.declared(message), origin: origin)
        // (It knows better than a guess that is on its way.)
        waiting.removeAll { $0.key == key }
        let number = begin(key, isGuess: false)
        Task { [fetch] in arrived(await Self.get(icons, fetch), for: key, number) }
    }

    /// There is a connection again, or the person came back.
    public func askAgain(now: Date = Date()) {
        rests = rests.filter { $0.value > now + Self.restsUnreached }
        turn += 1
    }

    /// The person deleted what sites left on this phone, or History. `urls`: nil is all of the profile's. `tabs`: what the person still has open there keeps its icon then.
    public func forget(profile: UUID, _ urls: [URL]? = nil, tabs: [URL] = []) {
        let kept = Set(tabs.compactMap { Self.key($0, profile) }), keys = urls.map { Set($0.compactMap { Self.key($0, profile) }).subtracting(kept) }
        drop { $0.profile == profile && keys?.contains($0) != false }
        guard let folder else { return }
        if let keys { keys.forEach { file($0).map { try? FileManager.default.removeItem(at: $0) } } } else { try? FileManager.default.removeItem(at: folder.appending(path: profile.uuidString)) }
    }

    /// Those of profiles that are gone.
    public func forget(but profiles: Set<UUID>) {
        guard profiles != self.profiles else { return }
        self.profiles = profiles
        drop { !profiles.contains($0.profile) }
        guard let folder else { return }
        let kept = Set(profiles.map(\.uuidString))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(name) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    private func drop(_ isGone: (Key) -> Bool) {
        known = known.filter { !isGone($0.key) }
        rests = rests.filter { !isGone($0.key.key) }
        busy = busy.filter { !isGone($0.key) }
        waiting.removeAll { isGone($0.key) }
        changes += 1
        turn += 1
    }

    // MARK: Asking

    private func mayAsk(_ key: Key, isGuess: Bool, _ now: Date) -> Bool {
        if let other = busy[key], isGuess || !other.isGuess { return false }
        return rests[Asked(key: key, isGuess: isGuess)].map { $0 > now } != true
    }

    private func begin(_ key: Key, isGuess: Bool) -> Int {
        lastNumber += 1
        busy[key] = (lastNumber, isGuess)
        return lastNumber
    }

    /// A few at a time: a Mac can bring a hundred tabs at once.
    private func goOn() {
        while guessing < Self.mostAtOnce, !waiting.isEmpty {
            let (key, origin, number) = waiting.removeFirst()
            guessing += 1
            Task { [read, fetch] in
                let answer = await Self.guess(origin, read, fetch)
                guessing -= 1
                arrived(answer, for: key, number)
                goOn()
            }
        }
    }

    /// Off the main actor: what is downloaded is decoded on the way.
    @concurrent private nonisolated static func get(_ icons: [URL], _ fetch: Fetch) async -> Answer { await fetch(icons) }

    @concurrent private nonisolated static func guess(_ origin: String, _ read: Read, _ fetch: Fetch) async -> Answer {
        guard let page = URL(string: origin + "/") else { return .none }
        // Google's apps all lead to one page with Google's own "G", and docs.google.com itself answers with Drive's icon: theirs are known here.
        if let app = googleApp(page) {
            let its = await fetch([app])
            if case .icon = its { return its }
        }
        let start = await read(page), isOwn = start.map { isSameSite($0.address, page) } ?? true
        let own = await fetch(icons(isOwn ? start.map { links(in: $0.html, at: $0.address) } ?? [] : [], origin: origin))
        guard own == .none else { return own }
        // (A connection that goes meanwhile is no answer: it is asked again soon.)
        var last = own
        func found(_ icons: [URL]) async -> Bool {
            let answer = await fetch(icons)
            if answer != .none { last = answer }
            if case .icon = answer { return true }
            return false
        }
        // Behind a sign-in.
        // Sent on within the family (app.example.com to login.example.com): its icon is the right one. Any other site's isn't.
        if let start, !isOwn, isSameFamily(start.address, page), let its = Self.origin(start.address), await found(icons(links(in: start.html, at: start.address), origin: its)) { return last }
        // Or that of the site it belongs to.
        if let host = host(of: page), let whole = family(host), whole != site(host), let home = URL(string: "https://\(whole)/"), let its = await read(home), isSameFamily(its.address, page),
           let there = Self.origin(its.address), await found(icons(links(in: its.html, at: its.address), origin: there)) { return last }
        return last
    }

    /// Where Google itself keeps the icon of an app that shows nothing without an account.
    nonisolated static func googleApp(_ page: URL) -> URL? {
        let names = ["calendar": "calendar_2020q4", "mail": "gmail_2020q4", "drive": "drive_2020q4", "docs": "docs_2020q4", "keep": "keep_2020q4", "meet": "meet_2020q4", "chat": "chat_2020q4", "photos": "photos", "tasks": "tasks"]
        guard let host = host(of: page), host.hasSuffix(".google.com"), let name = names[String(host.dropLast(".google.com".count))] else { return nil }
        return URL(string: "https://www.gstatic.com/images/branding/product/2x/\(name)_48dp.png")
    }

    private func arrived(_ answer: Answer, for key: Key, _ number: Int, now: Date = Date()) {
        guard let ask = busy[key], ask.number == number else { return }
        let isGuess = ask.isGuess, asked = Asked(key: key, isGuess: isGuess)
        busy[key] = nil
        guard case .icon(let png) = answer else {
            rests[asked] = now + (answer == .unreachable ? Self.restsUnreached : 3600)
            // (The guess it took the place of may still find one.)
            if !isGuess, entry(key) == nil { turn += 1 }
            return
        }
        rests[asked] = nil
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
            guard let png = try? Data(contentsOf: file), let date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, !Self.isBlank(png) else { return nil }
            return Entry(icon: Icon(png: png), date: date)
        }
        known[key] = .some(entry)
        return entry
    }

    private func file(_ key: Key) -> URL? { folder?.appending(path: key.profile.uuidString).appending(path: Self.fileName(key.site)) }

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
        // Nothing said to be sharp: where iOS itself looks for one.
        let touch = declared.contains { !$0.isSVG && $0.side >= 64 } ? nil : URL(string: origin + "/apple-touch-icon.png")
        return ([touch].compactMap { $0 } + SiteIconCandidates.ordered(declared, origin: origin).urls).filter(isPublic).compactMap { icon in
            guard icon.scheme?.lowercased() == "http", var parts = URLComponents(url: icon, resolvingAgainstBaseURL: true) else { return icon }
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            return parts.url
        }
    }

    // MARK: Addresses

    private nonisolated static func key(_ url: URL?, _ profile: UUID) -> Key? {
        guard let url, let host = Self.host(of: url), let port = Self.port(of: url) else { return nil }
        return Key(profile: profile, site: site(host) + port)
    }

    /// (One picture for http and https, and asked for over https.)
    private nonisolated static func origin(_ url: URL) -> String? {
        guard let host = Self.host(of: url), let port = Self.port(of: url) else { return nil }
        return "https://\(host)\(port)"
    }

    private nonisolated static func host(of url: URL) -> String? { url.host().flatMap { $0.isEmpty ? nil : $0.lowercased() } }

    /// Nil: no web page.
    private nonisolated static func port(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.port.flatMap { [80, 443].contains($0) ? nil : ":\($0)" } ?? ""
    }

    /// "youtube.com" for www.youtube.com and m.youtube.com.
    private nonisolated static func site(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard let first = labels.first, ["www", "m", "mobile"].contains(first), labels.count > URLDisplay.registrableLabelCount(labels) else { return host }
        return labels.dropFirst().joined(separator: ".")
    }

    /// Not a router, a printer or this iPhone: asking those would bring up iOS's question about the local network.
    nonisolated static func isPublic(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.contains(":"), !host.hasPrefix("["), url.user == nil else { return false }
        let labels = host.split(separator: ".")
        guard labels.count > 1, let last = labels.last, last.contains(where: \.isLetter), !last.hasPrefix("0x") else { return false }
        return !["local", "localhost", "localdomain", "internal", "intranet", "lan", "home", "corp", "private", "arpa"].contains(String(last))
    }

    /// The page a message came from, as WebKit has it: without a scheme or host for one that is shut off from its own site (`Content-Security-Policy: sandbox`).
    public nonisolated static func page(scheme: String, host: String, port: Int) -> URL? {
        guard ["http", "https"].contains(scheme), !host.isEmpty else { return nil }
        return URL(string: "\(scheme)://\(host)\(port > 0 ? ":\(port)" : "")/")
    }

    /// "example.com" for app.example.com. Nil: nothing above it, or a site where strangers have theirs side by side.
    private nonisolated static func family(_ host: String) -> String? {
        let labels = host.split(separator: ".").map(String.init), count = URLDisplay.registrableLabelCount(labels)
        guard labels.count >= count else { return nil }
        let whole = labels.suffix(count).joined(separator: ".")
        return strangers.contains(whole) ? nil : whole
    }
    private nonisolated static let strangers: Set<String> = [
        "github.io", "gitlab.io", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "herokuapp.com", "web.app", "firebaseapp.com", "appspot.com", "onrender.com", "fly.dev", "replit.app",
        "blogspot.com", "wordpress.com", "tumblr.com", "substack.com", "notion.site", "webflow.io", "wixsite.com", "squarespace.com", "myshopify.com", "itch.io", "neocities.org", "amazonaws.com", "cloudfront.net", "ngrok.io", "ngrok.app",
        "weebly.com", "azurewebsites.net", "sharepoint.com", "zendesk.com", "duckdns.org", "r2.dev", "hf.space", "glitch.me", "framer.app", "framer.website", "trycloudflare.com", "ngrok-free.app", "translate.goog", "medium.com", "atlassian.net",
    ]

    private nonisolated static func isSameFamily(_ one: URL, _ other: URL) -> Bool {
        guard let one = host(of: one).flatMap(family), let other = host(of: other).flatMap(family) else { return false }
        return one == other
    }

    private nonisolated static func isSameSite(_ one: URL, _ other: URL) -> Bool { host(of: one).map(site) == host(of: other).map(site) }

    // MARK: The server

    #if os(Linux)
    private nonisolated static func fileName(_ site: String) -> String { site.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() }
    private nonisolated static func isBlank(_ png: Data) -> Bool { false }
    private nonisolated static let askServer: Fetch = { _ in .none }
    private nonisolated static let askSite: Read = { _ in nil }
    #else
    private nonisolated static func fileName(_ site: String) -> String { SiteIconFetch.fileStem(for: site) + ".png" }

    /// (Pictures with nothing in them were kept until 2026-12-25.)
    private nonisolated static func isBlank(_ png: Data) -> Bool { SiteIconFetch.isBlank(png) }

    private nonisolated static let askServer: Fetch = { icons in
        let outcome = await SiteIconFetch.fetchFirst(icons, userAgent: PhoneBrowser.userAgent, redirects: StaysPublic())
        if let png = outcome.png64 { return .icon(png) }
        return !outcome.rejections.isEmpty && outcome.rejections.allSatisfy { $0.hasPrefix("failed:") } ? .unreachable : .none
    }

    private nonisolated static let askSite: Read = { page in
        var request = URLRequest(url: page)
        request.httpShouldHandleCookies = false
        request.setValue(PhoneBrowser.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await SiteIconFetch.session.bytes(for: request, delegate: StaysPublic()) else { return nil }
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

    /// A site can't send the app on to an address in the person's own network either.
    private nonisolated final class StaysPublic: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(PhoneIcons.isPublic) == true ? request : nil)
        }
    }
    #endif
}
