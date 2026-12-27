//
//  SyncText.swift
//  Aere Browser
//
//  (Sync) What sync says, in one place.
//

import Foundation

enum SyncText {
    static func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }

    static func when(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    /// The line under "Sync with iCloud".
    static func status(_ center: SyncCenter, now: Date = Date()) -> String {
        guard center.isOn else {
            return switch center.offReason {
            case .removedFromAnotherMac: "This Mac was removed on another one. Everything on it stays."
            case .copyDeleted: "The copy in iCloud was deleted. Everything on this Mac stays."
            case .backupRestored: "Off because you restored a backup. Turn it on again when you like what you see."
            case .movedToNewMac: "Your things moved to a new Mac. Turn sync on to go on here."
            case nil: "Your Spaces, pinned tabs, notes and choices, the same on all your Macs. They’re encrypted in iCloud."
            }
        }
        let waiting = center.waitingCount
        // The line under it says what is the matter.
        if center.problem != nil { return "" }
        if let mac = center.macAhead { return "Your \(mac) is still sending its things. This Mac goes next." }
        if !center.isUpToDate { return "Asking iCloud what’s new…" }
        if waiting > 0 { return "Sending \(count(waiting, "change"))…" }
        guard let last = center.lastChange else { return "Up to date." }
        return "Up to date. Last change \(when(last.date, now: now)), from \(last.mac == center.macID ? "this Mac" : center.name(ofMac: last.mac))."
    }

    static func lines(_ problem: SyncProblem, waiting: Int = 0) -> (title: String, detail: String) {
        switch problem {
        case .offline: ("Waiting for the internet", waiting == 0 ? "Aere goes on when you’re back online." : "\(count(waiting, "change")) will go out when you’re back online.")
        case .storageFull: ("Your iCloud storage is full", "Sync is paused. Changes are safe on this Mac.")
        case .signedOut: ("You’re signed out of iCloud", "Everything stays on this Mac. Sign in to carry on.")
        case .notAllowed: ("iCloud is off for Aere", "Turn it on in System Settings to carry on. Everything stays on this Mac.")
        case .otherAccount: ("A different Apple Account is signed in", "Choose before anything is mixed together.")
        case .failed(let why): (why.hasSuffix(".") ? String(why.dropLast()) : why, "Aere tries again by itself.")
        }
    }

    static func seen(_ mac: SyncCenter.Mac, now: Date = Date()) -> String {
        if mac.isThisOne { return "This Mac" }
        guard let date = mac.lastSeen else { return "" }
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Last here today at \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Last here yesterday at \(time)" }
        return "Last here on \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    /// Another Mac deleted a Space that had this here (nil: nothing). `goneNotes`: those are deleted everywhere, and only Put It Back brings them.
    static func deletedSpace(tabs: Int, notes: Int, goneNotes: Int = 0, sketchbooks: Int, liveFolders: Int) -> String? {
        let kept = [(tabs, "pinned tab"), (notes, "note"), (sketchbooks, "Sketchbook")].filter { $0.0 > 0 }.map { count($0.0, $0.1) }
        let went = [(goneNotes, "note"), (liveFolders, "Live Folder")].filter { $0.0 > 0 }.map { count($0.0, $0.1) }
        let gone = went.isEmpty ? nil : "\(went.joined(separator: " and ")) went with it."
        guard let last = kept.last else { return gone }
        let list = kept.count == 1 ? last : "\(kept.dropLast().joined(separator: ", ")) and \(last)"
        let words = "That Space had \(list) here. Aere keeps \(tabs + notes + sketchbooks == 1 ? "it" : "them") for 30 days in the Library."
        return gone.map { "\(words) \($0)" } ?? words
    }

    /// Under "What you’ll have on both Macs".
    static func result(_ preview: SyncJoin.Preview, _ way: SyncJoin.Way, mac: String?) -> String {
        let there = mac.map { "the \($0)" } ?? "iCloud"
        switch way {
        case .useCloud: return "\(count(preview.tabsInCloud, "pinned tab")), all from \(there)."
        case .keepBoth:
            var parts = "\(count(preview.tabsTogether, "pinned tab")). \(preview.tabsInCloud) from \(there), \(preview.tabsHere) from here"
            if preview.tabsOnBoth > 0 { parts += ", \(preview.tabsOnBoth) \(preview.tabsOnBoth == 1 ? "was" : "were") the same" }
            return parts + "."
        }
    }
}
