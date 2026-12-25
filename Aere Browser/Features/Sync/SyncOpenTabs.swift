//
//  SyncOpenTabs.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md, "Open tabs") What is open in Today on each of the person's devices, for the others to show as a
//  list. Each device writes its own into its `mac` record and only reads the others': no list ever goes through `plan`, so one that is lost,
//  old or empty can't open or close a tab anywhere.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum SyncDeviceKind: String, Sendable { case laptop, desktop, phone }

nonisolated struct SyncTab: Equatable, Sendable {
    var url: URL
    var title: String
    /// The id of its Space on this device (in iCloud: the one the Space has there).
    var space: String
}

/// Another device, and what is open on it.
nonisolated struct SyncTabDevice: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var kind: SyncDeviceKind
    var seen: Date
    /// The one used last first.
    var tabs: [SyncTab]

    /// How old its list is, when that is worth saying.
    func age(now: Date) -> String? {
        let hours = Int(now.timeIntervalSince(seen) / 3600)
        return switch hours {
        case ..<2: nil
        case ..<24: "\(hours) hours ago"
        case ..<48: "yesterday"
        default: "\(hours / 24) days ago"
        }
    }
}

/// A list of tabs as the fields of a record. In pieces, because an Aere takes a field that is too long for something Aere didn't write, and
/// skips the whole record (`SyncPayload.maxValueLength`).
nonisolated enum SyncTabFields {
    static let tabs = ["tabs", "tabs2", "tabs3", "tabs4"], kind = "device"
    static let maxTabs = 200, maxAddress = 2000, maxTitle = 160, maxPiece = 30_000

    private struct Wire: Codable {
        var u: String
        var t: String
        var s: String
    }

    /// What fits, from the front.
    static func pack(_ list: [SyncTab]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var pieces: [[String]] = [], length = 0
        for tab in list.prefix(maxTabs) {
            guard let data = try? encoder.encode(Wire(u: tab.url.absoluteString, t: tab.title, s: tab.space)), data.count + 2 <= maxPiece else { continue }
            if pieces.isEmpty || length + data.count + 1 > maxPiece {
                if pieces.count == tabs.count { break }
                pieces.append([])
                length = 2
            }
            pieces[pieces.count - 1].append(String(decoding: data, as: UTF8.self))
            length += data.count + 1
        }
        return pieces.map { "[" + $0.joined(separator: ",") + "]" }
    }

    /// Only what may be shown and opened. A piece that can't be read is left out.
    static func unpack(_ pieces: [String]) -> [SyncTab] {
        let all = pieces.flatMap { (try? JSONDecoder().decode([Wire].self, from: Data($0.utf8))) ?? [] }
        return all.prefix(maxTabs).compactMap { SyncTab(address: $0.u, title: $0.t, space: $0.s) }
    }

    static func pieces(in payload: SyncPayload) -> [String] { tabs.compactMap { payload[$0] } }
}

extension SyncTab {
    /// Nil: not an address of a website, or longer than any that is worth keeping.
    nonisolated init?(address: String, title: String, space: String) {
        guard address.utf8.count <= SyncTabFields.maxAddress, let url = SharedSpaceText.address(address) else { return nil }
        self.init(url: url, title: SharedSpaceText.line(title, limit: SyncTabFields.maxTitle), space: space)
    }

    nonisolated var shownTitle: String { title.isEmpty ? URLDisplay.host(of: url) : title }
}

extension SyncLedger {
    /// Takes a device's list out of its record.
    nonisolated mutating func clearTabs(of name: String, now: Date) {
        guard let payload = records[name]?.payload else { return }
        let left = SyncTabFields.tabs.filter { payload[$0] != nil }
        if !left.isEmpty { write(name, Dictionary(uniqueKeysWithValues: left.map { ($0, nil) }), now: now) }
    }
}

/// This device's list on its way out. A page that is read moves a tab every few seconds, and the others needn't know that at once: sent is what
/// is open a moment after it opened, then every two minutes at most, and when the person leaves.
nonisolated struct SyncTabSender: Sendable {
    /// `leaving`: the app won't run on. `aside`: the person went to another app, and may be back in a second.
    enum Moment: Sendable { case inFront, behind, aside, leaving }
    static let settles: TimeInterval = 10, between: TimeInterval = 120, betweenBehind: TimeInterval = 3600, betweenAside: TimeInterval = 30

    /// Since when something is open or closed that the others don't know of.
    private var noticed: Date?
    private var sent = Date.distantPast

    /// Writes `list` (nil: this device shares none) into the record `name` when it is time. Returns when to come again for what still waits.
    mutating func note(_ list: [SyncTab]?, as name: String, kind: SyncDeviceKind, in ledger: inout SyncLedger, _ moment: Moment, now: Date) -> Date? {
        guard let record = ledger.records[name], record.isAlive, record.payload["removed"] != "1" else { return nil }
        guard let list else {
            noticed = nil
            ledger.clearTabs(of: name, now: now)
            return nil
        }
        let pieces = SyncTabFields.pack(list.map { SyncTab(url: $0.url, title: $0.title, space: ledger.syncID(ofSpace: $0.space)) })
        let old = SyncTabFields.pieces(in: record.payload)
        guard pieces != old else {
            noticed = nil
            return nil
        }
        func places(_ pieces: [String]) -> Set<String> { Set(SyncTabFields.unpack(pieces).map { "\($0.space) \($0.url.absoluteString)" }) }
        if places(pieces) != places(old) {
            let first = noticed ?? now
            noticed = first
            let time = switch moment {
            case .leaving: now
            case .aside: sent + Self.betweenAside
            case .inFront: max(first + Self.settles, sent + Self.between)
            case .behind: max(first + Self.settles, sent + Self.betweenBehind)
            }
            guard time <= now else { return time }
        } else {
            // Only another title or order: it goes along with the rest.
            noticed = nil
            guard moment == .leaving || moment == .aside, sent + Self.between <= now else { return nil }
        }
        var fields: [String: String?] = [SyncTabFields.kind: kind.rawValue, "seen": String(Int64(now.timeIntervalSince1970 * 1000))]
        for (index, field) in SyncTabFields.tabs.enumerated() where index < pieces.count || record.payload[field] != nil {
            fields[field] = .some(index < pieces.count ? pieces[index] : nil)
        }
        ledger.write(name, fields, now: now)
        noticed = nil
        sent = now
        return nil
    }
}

/// The other devices' lists, read again only when one changed.
nonisolated struct SyncTabReader: Sendable {
    /// A device nobody used for that long isn't one to look for tabs on.
    static let keepsFor: TimeInterval = 30 * 24 * 3600

    private var read: [String: (pieces: [String], tabs: [SyncTab])] = [:]
    /// Old lists that were cleared. One that is back at once, and still old, is a device whose clock is wrong, or this one's is: clearing it
    /// again would go back and forth between the two without end.
    private var cleared: Set<String> = []

    /// The one used last first. Lists of devices that were removed or not used for a month go from iCloud too; one that comes back sends its
    /// own again.
    mutating func devices(in ledger: inout SyncLedger, besides own: String, now: Date) -> [SyncTabDevice] {
        var devices: [SyncTabDevice] = []
        for record in ledger.records.values where record.kind == .mac && record.name != own && record.isAlive {
            let pieces = SyncTabFields.pieces(in: record.payload)
            guard !pieces.isEmpty else { continue }
            let seen = record.payload["seen"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
            guard record.payload["removed"] != "1", now.timeIntervalSince(seen) < Self.keepsFor else {
                if cleared.insert(record.name).inserted { ledger.clearTabs(of: record.name, now: now) }
                continue
            }
            cleared.remove(record.name)
            if read[record.name]?.pieces != pieces { read[record.name] = (pieces, SyncTabFields.unpack(pieces)) }
            let name = SharedSpaceText.line(record.payload["name"] ?? "", limit: 60)
            let kind = record.payload[SyncTabFields.kind].flatMap(SyncDeviceKind.init) ?? .desktop
            let tabs = read[record.name]!.tabs.map { SyncTab(url: $0.url, title: $0.title, space: ledger.localID(ofSpace: $0.space)) }
            if !tabs.isEmpty { devices.append(SyncTabDevice(id: record.syncID, name: name.isEmpty ? kind == .phone ? "iPhone" : "Mac" : name, kind: kind, seen: seen, tabs: tabs)) }
        }
        return devices.sorted { ($0.seen, $0.id) > ($1.seen, $1.id) }
    }
}

extension [SyncTabDevice] {
    /// What stands under Today of a Space. A tab whose Space isn't on this device stands in the first one, never nowhere.
    nonisolated func open(in space: String, of spaces: [String]) -> [SyncTabDevice] {
        let known = Set(spaces)
        return compactMap { device in
            var device = device
            device.tabs = device.tabs.filter { (known.contains($0.space) ? $0.space : spaces.first) == space }
            return device.tabs.isEmpty ? nil : device
        }
    }
}
