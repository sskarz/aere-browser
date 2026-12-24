//
//  PhoneFeed.swift
//  AereBrowserKit
//
//  (iPhone browser) A folder that fills itself: a site's feed, or the open pull requests of a GitHub repository. The Mac's Live Folders on the
//  phone, with the same reading of feeds and the same rules for what comes and goes. Each phone and Mac has its own, sync leaves them out.
//

import Foundation

public nonisolated struct PhoneFeed: Codable, Equatable, Sendable {
    /// `https:`, or a repository as the Mac writes it (`GitHubSource.storedAddress`).
    public internal(set) var address: URL
    var etag: String?
    var lastModified: String?
    /// When it last answered.
    public internal(set) var readAt: Date?
    /// Why the last try brought nothing.
    public internal(set) var trouble: String?
    /// The person named the folder.
    var isNamed = false
    /// What the person took out: it doesn't come again. (Only its key: a feed's ids are mostly addresses, and this outlives History.)
    var gone: [String] = []

    /// A tab that came from it.
    public nonisolated struct Entry: Codable, Equatable, Sendable {
        let key: String
        var date: Date?
        /// Not opened yet.
        public internal(set) var isNew = true

        init(key: String, date: Date? = nil, isNew: Bool = true) { (self.key, self.date, self.isNew) = (key, date, isNew) }

        public init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            key = try box.decode(String.self, forKey: .key)
            date = try? box.decodeIfPresent(Date.self, forKey: .date)
            isNew = (try? box.decode(Bool.self, forKey: .isNew)) ?? false
        }
    }

    static let maxTabs = LiveFeedLimits.maxItemsKept, maxGone = 200
    static let interval: TimeInterval = 30 * 60

    init(address: URL) { self.address = address }

    /// A newer or older version may have kept more or less: only the address has to be there.
    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        address = try box.decode(URL.self, forKey: .address)
        etag = try? box.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try? box.decodeIfPresent(String.self, forKey: .lastModified)
        readAt = try? box.decodeIfPresent(Date.self, forKey: .readAt)
        trouble = try? box.decodeIfPresent(String.self, forKey: .trouble)
        isNamed = (try? box.decode(Bool.self, forKey: .isNamed)) ?? true
        gone = (try? box.decode([String].self, forKey: .gone)) ?? []
    }

    mutating func leave(out entry: Entry) {
        gone.removeAll { $0 == entry.key }
        gone = (gone + [entry.key]).suffix(Self.maxGone)
    }

    /// FNV-1a: the same after every start, unlike `hashValue`.
    static func key(_ guid: String) -> String { String(guid.utf8.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }, radix: 36) }
}

/// What a feed's server said.
nonisolated enum PhoneFeedAnswer: Sendable {
    case news(ParsedFeed, etag: String?, lastModified: String?)
    case nothingNew
    case trouble(String)
}

extension PhoneSidebar {
    public func newCount(in folder: UUID) -> Int { items.count { $0.parent == folder && $0.entry?.isNew == true } }

    /// At the end of the Space's pinned tabs, with what is in it already.
    mutating func addFeed(_ address: URL, in space: UUID, _ news: ParsedFeed, etag: String?, lastModified: String?, now: Date = Date()) -> UUID? {
        guard let id = makeFolder("Feed", in: space), let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        items[index].feed = PhoneFeed(address: address)
        read(id, .news(news, etag: etag, lastModified: lastModified), now: now)
        return id
    }

    /// The answer, put into the folder: what is new comes, newest first, and what the feed doesn't have any more goes, unless the person
    /// opened it. Those stay until the folder is full, the oldest go first, never the one on screen.
    mutating func read(_ folder: UUID, _ answer: PhoneFeedAnswer, now: Date = Date()) {
        guard let place = items.firstIndex(where: { $0.id == folder }), var feed = items[place].feed else { return }
        defer { if let index = items.firstIndex(where: { $0.id == folder }) { items[index].feed = feed } }
        switch answer {
        case .trouble(let text): feed.trouble = text
        case .nothingNew: (feed.trouble, feed.readAt) = (nil, now)
        case .news(let news, let etag, let lastModified):
            (feed.trouble, feed.readAt, feed.etag, feed.lastModified) = (nil, now, etag, lastModified)
            if !feed.isNamed, let title = news.title.map({ SharedSpaceText.line($0) }), !title.isEmpty { items[place].title = String(title.prefix(Self.maxName)) }
            let shown = Set(spaces.compactMap(\.selected)), gone = Set(feed.gone)
            var old: [String: PhoneItem] = [:]
            for item in items where item.parent == folder { if let key = item.entry?.key { old[key] = item } }
            var list: [PhoneItem] = [], seen = Set<String>()
            for one in news.items {
                let key = PhoneFeed.key(one.guid)
                guard !gone.contains(key), seen.insert(key).inserted, let url = SharedSpaceText.address(one.url.absoluteString) else { continue }
                var item = old.removeValue(forKey: key)
                    ?? PhoneItem(id: UUID(), kind: .tab, section: .pinned, space: items[place].space, parent: folder, url: url, title: one.title, used: .distantPast)
                if item.page == nil { item.title = one.title }
                item.entry = PhoneFeed.Entry(key: key, date: one.published, isNew: item.entry?.isNew ?? true)
                list.append(item)
            }
            let opened = old.values.filter { $0.entry?.isNew == false || shown.contains($0.id) }.sorted { ($0.entry?.date ?? .distantPast, $0.id.uuidString) > ($1.entry?.date ?? .distantPast, $1.id.uuidString) }
            var room = PhoneFeed.maxTabs - list.count - opened.count { shown.contains($0.id) }
            for item in opened {
                let isShown = shown.contains(item.id)
                if !isShown { room -= 1 }
                if isShown || room >= 0 { list.append(item) }
            }
            items.removeAll { $0.parent == folder && $0.entry != nil }
            let index = items.firstIndex { $0.id == folder } ?? 0
            items.insert(contentsOf: list, at: index + 1)
        }
    }

    mutating func markAllRead(_ folder: UUID) { for index in items.indices where items[index].parent == folder { items[index].entry?.isNew = false } }
}
