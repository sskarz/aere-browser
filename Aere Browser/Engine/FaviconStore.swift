//
//  FaviconStore.swift
//  Aere Browser
//
//  (M9) Site icons. AerePageScript reports a page's `<link rel=icon|apple-touch-icon>` candidates (from the
//  isolated "aere" world); this store picks the best ones, falls back to `/favicon.ico`, fetches them with a
//  credential-less ephemeral URLSession (no cookies, no cache, no stored credentials — the icon request never
//  touches the profile's WKWebsiteDataStore, so it can't set or send a site's cookies), decodes them off the main
//  actor with ImageIO (`SiteIconFetch`), downscales to 32 and 64 px and keeps them per profile and origin:
//
//    <storage root>/Favicons/<profile id>/<sha256(origin)>-32.png / -64.png
//
//  Incognito profiles keep icons in memory only. A profile's folder goes when the profile is deleted.
//
//  Hardening (M7 rules): http/https only (never file:, data:, blob:, …), at most `maxBytes` per response (the
//  download is cut off past it), only formats ImageIO decodes from an allow-list (PNG, ICO, JPEG, GIF, BMP,
//  TIFF, WebP, HEIC — not SVG), at most `maxSourcePixels` per side, short timeouts, and no work on the main actor
//  beyond bookkeeping. Anything that fails just leaves the tab's letter badge in place.
//

import AppKit
import Foundation

@MainActor
final class FaviconStore {
    /// Cached icons are fetched again after this long.
    nonisolated static let refreshInterval: TimeInterval = 7 * 24 * 3600
    /// An origin with no usable icon isn't tried again for this long.
    nonisolated static let retryInterval: TimeInterval = 3600

    struct Key: Hashable, Sendable {
        let profileID: UUID
        let origin: String
    }

    private struct Entry {
        let image: NSImage
        let fetchedAt: Date
    }

    /// Where icons are saved (nil: memory only, e.g. no storage root).
    let directory: URL?
    weak var engine: WebKitTabEngine?

    private var memory: [Key: Entry] = [:]
    private var inFlight: Set<Key> = []
    private var diskLookups: Set<Key> = []
    /// Disk lookups asked for in this main-actor turn: read together off the main actor and applied in one pass.
    private var pendingDiskReads: [(key: Key, files: SiteIconFetch.IconFiles, generation: Int)] = []
    /// Bumped by `removeAll(for:)`: work that started before it (a disk batch, a fetch) never stores or writes after it (#1006).
    private var generations: [UUID: Int] = [:]
    /// Origins with no icon file on disk (asked again only after a fetch stores one or the profile's icons go).
    private var diskMisses: Set<Key> = []
    private var failures: [Key: Date] = [:]

    /// (Tests / diagnostics) Why candidates were skipped: "refused:<url>", "svg:<url>", "too-large:<url>",
    /// "undecodable:<url>", "http-<status>:<url>", "failed:<url>". Bounded.
    private(set) var rejections: [String] = []
    /// (Tests) Icons fetched from the network / read from disk.
    private(set) var networkHits = 0
    private(set) var diskHits = 0

    init(directory: URL?) {
        self.directory = directory
    }

    // MARK: Lookups

    /// The icon for `url`'s origin in `profile`, if it is in memory. On a miss it starts a disk lookup (off the
    /// main actor); tabs of that origin get the icon when it arrives. The lookups asked for in one main-actor turn (a
    /// restored session makes a handle per sidebar row) are read in one background job and applied in one pass.
    func image(for url: URL?, profile: TabProfile) -> NSImage? {
        if let icon = PracticePage.icon(for: url, profileID: profile.id) { return icon }
        guard let origin = Workspace.origin(of: url) else { return nil }
        let key = Key(profileID: profile.id, origin: origin)
        if let entry = memory[key] { return entry.image }
        guard !profile.isIncognito, !inFlight.contains(key), !diskMisses.contains(key), !diskLookups.contains(key),
              let files = files(for: key, profile: profile) else { return nil }
        diskLookups.insert(key)
        pendingDiskReads.append((key, files, generations[key.profileID, default: 0]))
        if pendingDiskReads.count == 1 {
            Task { [weak self] in await self?.readPendingFromDisk() }
        }
        return nil
    }

    private func readPendingFromDisk() async {
        let batch = pendingDiskReads
        pendingDiskReads.removeAll()
        let files = batch.map(\.files)
        // The PNGs are decoded there too (the main actor only wraps the decoded pictures).
        let results = await Task.detached(priority: .utility) {
            files.map { file in SiteIconFetch.readDisk(file).map { SiteIconFetch.DecodedIcon(small: SiteIconFetch.decode($0.png32), large: SiteIconFetch.decode($0.png64), date: $0.date) } }
        }.value
        var arrived: [Key: NSImage] = [:]
        for (entry, cached) in zip(batch, results) {
            let key = entry.key
            diskLookups.remove(key)
            guard entry.generation == generations[key.profileID, default: 0] else { continue }
            // A missing or undecodable (corrupt, truncated) file is a miss: not read again until a fetch replaces it (#1007).
            guard let cached, let small = cached.small, let large = cached.large else {
                if memory[key] == nil, !inFlight.contains(key) { diskMisses.insert(key) }
                continue
            }
            guard memory[key] == nil else { continue }
            let image = Self.makeImage(NSBitmapImageRep(cgImage: small), NSBitmapImageRep(cgImage: large))
            diskHits += 1
            memory[key] = Entry(image: image, fetchedAt: cached.date)
            arrived[key] = image
        }
        show(arrived)
    }

    /// A page finished parsing and reported its declared icons: fetch (or refresh) the origin's icon unless a
    /// fresh one is known, one is on its way, or the origin recently had none.
    func pageReportedIcons(_ declared: [DeclaredIcon], pageURL: URL, profile: TabProfile) {
        guard let origin = Workspace.origin(of: pageURL) else { return }
        let key = Key(profileID: profile.id, origin: origin)
        let now = Date()
        if let entry = memory[key], now.timeIntervalSince(entry.fetchedAt) < Self.refreshInterval { return }
        if inFlight.contains(key) { return }
        if let failed = failures[key], now.timeIntervalSince(failed) < Self.retryInterval { return }
        let (candidates, skipped) = SiteIconCandidates.ordered(declared, origin: origin)
        note(skipped)
        let files = files(for: key, profile: profile)
        let generation = generations[key.profileID, default: 0]
        inFlight.insert(key)
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> SiteIconFetch.FetchOutcome in
                if let files, let cached = SiteIconFetch.readDisk(files), Date().timeIntervalSince(cached.date) < Self.refreshInterval,
                   SiteIconFetch.decode(cached.png32) != nil, SiteIconFetch.decode(cached.png64) != nil {
                    return SiteIconFetch.FetchOutcome(png32: cached.png32, png64: cached.png64, fromDisk: true, date: cached.date,
                                                      rejections: [])
                }
                var outcome = await SiteIconFetch.fetchFirst(candidates)
                if let files, let png32 = outcome.png32, let png64 = outcome.png64 {
                    SiteIconFetch.writeDisk(files, png32: png32, png64: png64)
                }
                outcome.date = Date()
                return outcome
            }.value
            self?.finish(key, result, generation: generation)
        }
    }

    /// Forgets a profile's icons and deletes its folder (profile deleted).
    func removeAll(for profileID: UUID) {
        memory = memory.filter { $0.key.profileID != profileID }
        failures = failures.filter { $0.key.profileID != profileID }
        diskMisses = diskMisses.filter { $0.profileID != profileID }
        generations[profileID, default: 0] += 1
        guard let folder = folder(for: profileID) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The profile's icon folder (tests check it).
    func folder(for profileID: UUID) -> URL? {
        directory?.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    // MARK: Bookkeeping (main actor)

    private func finish(_ key: Key, _ outcome: SiteIconFetch.FetchOutcome, generation: Int) {
        inFlight.remove(key)
        note(outcome.rejections)
        guard generation == generations[key.profileID, default: 0] else {
            // The profile's icons were removed while this fetch ran: it may have written files after the removal.
            if let folder = folder(for: key.profileID) { Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) } }
            return
        }
        guard let png32 = outcome.png32, let png64 = outcome.png64, let image = Self.makeImage(png32, png64) else {
            failures[key] = Date()
            return
        }
        if outcome.fromDisk { diskHits += 1 } else { networkHits += 1 }
        failures[key] = nil
        store(image, for: key, fetchedAt: outcome.date)
    }

    private func store(_ image: NSImage, for key: Key, fetchedAt: Date) {
        memory[key] = Entry(image: image, fetchedAt: fetchedAt)
        diskMisses.remove(key)
        show([key: image])
    }

    /// Hands newly known icons to the open tabs of their profile and origin (one pass over the tabs).
    private func show(_ icons: [Key: NSImage]) {
        guard !icons.isEmpty else { return }
        defer { RecentPagesMenu.shared.iconsArrived() }
        let profiles = Set(icons.keys.map(\.profileID))
        for tab in engine?.openTabs ?? [] where profiles.contains(tab.profile.id) {
            guard let origin = Workspace.origin(of: tab.state.url),
                  let image = icons[Key(profileID: tab.profile.id, origin: origin)] else { continue }
            tab.setFavicon(image)
        }
        NotificationCenter.default.post(name: Self.didArriveNotification, object: self)
    }

    /// Icons that weren't in memory when they were asked for are now.
    static let didArriveNotification = Notification.Name("AereFaviconsDidArrive")

    private func note(_ reasons: [String]) {
        rejections.append(contentsOf: reasons)
        if rejections.count > 200 { rejections.removeFirst(rejections.count - 200) }
    }

    private func files(for key: Key, profile: TabProfile) -> SiteIconFetch.IconFiles? {
        guard !profile.isIncognito, let folder = folder(for: key.profileID) else { return nil }
        let digest = SiteIconFetch.fileStem(for: key.origin)
        return SiteIconFetch.IconFiles(small: folder.appendingPathComponent("\(digest)-32.png"),
                                       large: folder.appendingPathComponent("\(digest)-64.png"))
    }

    /// One image with a 32 px (1×) and a 64 px (2×) representation, 32 × 32 points.
    static func makeImage(_ png32: Data, _ png64: Data) -> NSImage? {
        guard let small = NSBitmapImageRep(data: png32), let large = NSBitmapImageRep(data: png64) else { return nil }
        return makeImage(small, large)
    }

    private static func makeImage(_ small: NSBitmapImageRep, _ large: NSBitmapImageRep) -> NSImage {
        let size = NSSize(width: 32, height: 32)
        small.size = size
        large.size = size
        let image = NSImage(size: size)
        image.addRepresentation(small)
        image.addRepresentation(large)
        return image
    }
}
