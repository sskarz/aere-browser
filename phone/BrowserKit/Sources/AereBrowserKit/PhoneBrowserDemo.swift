//
//  PhoneBrowserDemo.swift
//  AereBrowserKit
//
//  (iPhone browser) A browser with a pretend iCloud that a pretend Mac has filled, for tests and for pictures of the screens
//  (`-demo YES`). Only in Debug builds.
//

#if DEBUG
import Foundation

extension PhoneBrowser {
    /// Keeps nothing and never touches the person's iCloud. It has joined the pretend Mac once `sync.look` and `sync.turnOn` were called.
    public static func demo() -> PhoneBrowser {
        PhoneBrowser(folder: nil, transport: PracticeSyncTransport(cloud: demoCloud()), phoneName: "iPhone", machine: { "demo" },
                     defaults: UserDefaults(suiteName: "aere-browser-demo") ?? .standard, feeds: PhoneFeeds { _, _, _ in .news(demoFeed, etag: nil, lastModified: nil) })
    }

    /// `-sync-practice-cloud <folder>`: a pretend iCloud in a file that a Dev Aere on the Mac (`--sync-practice-cloud=<folder>`) or a second simulator shares.
    /// Files in that folder switch it while the app runs: `offline`, `signedout`, `full`. And from the next start on `account2`: another Apple Account, with a copy of its own.
    /// A folder `rules` in it, made by phone/FilterRules, takes the place of the ad rules everybody gets.
    public static func practice(cloud folder: URL, keptIn kept: URL, phoneName: String, machine: @escaping () -> String) -> PhoneBrowser {
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: name).path) }
        let isSecond = has("account2"), cloud = PracticeCloud(file: folder.appending(path: isSecond ? "cloud2.json" : "cloud.json")), transport = PracticeSyncTransport(cloud: cloud, interval: 1)
        if isSecond { transport.accountID = "practice2" }
        func look() {
            transport.isOffline = has("offline")
            transport.isSignedOut = has("signedout")
            cloud.isFull = has("full")
        }
        look()
        Task { [weak transport] in
            while transport != nil {
                look()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        let rules = folder.appending(path: "rules/1", directoryHint: .isDirectory)
        return PhoneBrowser(folder: kept, transport: transport, phoneName: phoneName, machine: machine, icons: PhoneIcons(folder: kept.appending(path: "Site Icons", directoryHint: .isDirectory)), rules: has("rules") ? rules : adRules)
    }

    static let demoFeed = ParsedFeed(items: [("Tide tables, explained", "Tide_table"), ("How paper is made", "Papermaking"), ("The first subways", "Rapid_transit"), ("Why the sky is blue", "Rayleigh_scattering")]
        .enumerated().map { ParsedFeedItem(guid: "\($0)", title: $1.0, url: URL(string: "https://en.wikipedia.org/wiki/\($1.1)")!, published: Date(timeIntervalSinceNow: -3600 * Double($0 + 1))) },
        title: "Daily Reading", skipped: 0)

    static func demoCloud() -> PracticeCloud {
        let profile = UUID().uuidString, home = UUID().uuidString, work = UUID().uuidString, weekend = UUID().uuidString, folder = UUID().uuidString
        func color(_ hex: UInt32) -> String? { SpaceColor(stops: [SpaceColor.stop(rgb: hex)], intensity: 0.8).encoded }
        func space(_ id: String, _ name: String, _ hex: UInt32, _ icon: String?) -> SyncEntity {
            SyncEntity(kind: .space, id: id, fields: ["name": name, "profile": profile, "theme": "paper", "color": color(hex), "icon": icon], list: SyncKind.space.rawValue)
        }
        func tab(_ title: String, _ url: String, _ space: String?, parent: String? = nil) -> SyncEntity {
            SyncEntity(kind: .item, id: UUID().uuidString,
                       fields: ["section": space == nil ? "favorite" : "pinned", "type": "tab", "title": title, "url": url, "space": space, "profile": space == nil ? profile : nil,
                                "parent": parent, "name": nil],
                       list: space.map { "pinned|\($0)|\(parent ?? "")" } ?? "favorite|\(profile)")
        }
        let entities = [
            SyncEntity(kind: .profile, id: profile, fields: ["name": "Personal"], list: SyncKind.profile.rawValue),
            space(home, "Personal", 0xEC9576, "sf:house"), space(work, "Work", 0x8DB2E8, "sf:briefcase"), space(weekend, "Weekend", 0x9DC7A4, "sf:leaf"),
            tab("Wikipedia", "https://en.wikipedia.org/wiki/Main_Page", nil), tab("OpenStreetMap", "https://www.openstreetmap.org/", nil),
            tab("MDN", "https://developer.mozilla.org/en-US/", nil), tab("Swift", "https://www.swift.org/", nil),
            SyncEntity(kind: .item, id: folder, fields: ["section": "pinned", "type": "folder", "title": "Inspiration", "space": home, "profile": nil, "parent": nil], list: "pinned|\(home)|"),
            tab("Origami", "https://en.wikipedia.org/wiki/Origami", home, parent: folder), tab("Woodblock printing", "https://en.wikipedia.org/wiki/Woodblock_printing", home, parent: folder),
            tab("Tide", "https://en.wikipedia.org/wiki/Tide", home), tab("Web docs", "https://developer.mozilla.org/en-US/docs/Web", work),
            tab("Sourdough", "https://en.wikipedia.org/wiki/Sourdough", weekend),
        ]
        var ledger = SyncLedger(mac: "demo-mac")
        _ = ledger.observe(entities, parts: [.sidebar], now: Date())
        func note(_ id: String, _ name: String, _ kind: SyncDeviceKind, _ hours: Double, _ tabs: [(String, String, String)]) {
            let record = SyncKind.mac.recordName(id), seen = Date(timeIntervalSinceNow: -3600 * hours)
            var sender = SyncTabSender()
            ledger.write(record, ["name": name], now: seen)
            _ = sender.note(tabs.compactMap { SyncTab(address: "https://en.wikipedia.org/wiki/\($0.1)", title: $0.0, space: $0.2) }, as: record, kind: kind, in: &ledger, .leaving, now: seen)
        }
        note("demo-laptop", "MacBook Pro", .laptop, 0, [("Bookbinding", "Bookbinding", home), ("Fountain pen", "Fountain_pen", home), ("Harbor", "Harbor", home), ("Lamp", "Lamp", home),
                                                       ("Night train", "Night_train", home), ("Chess", "Chess", home), ("Seed bank", "Seed_bank", home), ("Typography", "Typography", work), ("Tide pool", "Tide_pool", weekend)])
        note("demo-mac", "Mac mini", .desktop, 73, [("Kettle", "Kettle", home), ("Lighthouse", "Lighthouse", home), ("Rail transport", "Rail_transport", work)])
        let cloud = PracticeCloud()
        for name in ledger.waiting { if let record = ledger.records[name] { _ = cloud.save(SyncCloudRecord(name: name, payload: record.payload)) } }
        return cloud
    }
}
#endif
