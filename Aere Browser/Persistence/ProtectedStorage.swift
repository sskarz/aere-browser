//
//  ProtectedStorage.swift
//  Aere Browser
//
//  (Beta 54) Where the database, its backups, tab titles, site icons, the lists of downloads and everything WebKit keeps are:
//  in Aere's app group container (`~/Library/Group Containers/<team>.<bundle id>/`), the folder macOS keeps for the apps of one team.
//
//      <container>/Storage/     what was in ~/Library/Application Support/Aere Browser/ (`storageNames`)
//      <container>/WebKit/      what was in ~/Library/WebKit/<bundle id>/
//      <container>/Set Aside/   what had to make way for a newer one (30 days)
//
//  Everything else stays in Application Support: programs that aren't Aere read it (agents, their helper's socket).
//
//  `settle` runs at every launch, before the database opens and before WebKit starts. Both places are on one volume, so nothing is
//  copied: a rename moves an item in one step, however large it is, and a link takes its old place. The link is made first,
//  beside the old item, so a full disk is noticed while nothing has changed. Stopped at any point, an item is either in the old
//  place or in the new one, whole, and the next launch carries on. WebKit finds its folder through the link (it has no public way
//  to name another one), and so does an Aere from before beta 54.
//

import Foundation
import os
import Security

nonisolated struct ProtectedStorage: Sendable {
    /// `~/Library/Application Support/<Aere Browser>`.
    let storageRoot: URL
    /// `~/Library/WebKit/<bundle id>`.
    let webKitFolder: URL
    /// The app group container.
    let container: URL

    var protectedRoot: URL { container.appendingPathComponent("Storage", isDirectory: true) }
    var protectedWebKit: URL { container.appendingPathComponent("WebKit", isDirectory: true) }
    var setAsideRoot: URL { container.appendingPathComponent("Set Aside", isDirectory: true) }

    /// What moves out of `storageRoot`, after the database. Whoever adds one: nothing but Aere may have to read it.
    static let storageNames = ["Backups", "TabTitles", "Favicons", "Paused Downloads.json", "Finished Downloads.json",
                               "StrictTransportSecurity.json"]
    static let databaseName = "aere.sqlite"
    /// How long what was set aside is kept.
    static let keepSeconds: TimeInterval = 30 * 24 * 3600

    static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "protected-storage")

    /// Test: called before each change on the disk. One that throws from some step on stands for a crash there.
    var beforeStep: @Sendable (String) throws -> Void = { _ in }

    // MARK: At launch

    /// The storage root of this launch: the container's, with everything in it, or `storageRoot` as it was when this build has no
    /// container, another Aere has the data open, or the database can't move now (the next launch tries again).
    static func rootAtLaunch(storageRoot: URL, bundleIdentifier: String, anotherIsRunning: Bool) -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
        guard let library, let group = ownGroup(),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              // (A session with another home folder, as the import tests start one, must not reach the person's container.)
              container.standardizedFileURL.path.hasPrefix(library.standardizedFileURL.path + "/") else { return storageRoot }
        let storage = ProtectedStorage(storageRoot: storageRoot,
                                       webKitFolder: library.appendingPathComponent("WebKit/\(bundleIdentifier)", isDirectory: true),
                                       container: container)
        if anotherIsRunning {
            // Nothing moves under a running Aere. What it uses is what this one uses.
            return Self.kind(of: storage.storageRoot.appendingPathComponent(databaseName)) == .item ? storageRoot : storage.protectedRoot
        }
        return storage.settle()
    }

    /// The app group this program was signed for by its own team. macOS lets it into that container without a question, and only into
    /// that one: a group that doesn't begin with the signer's team would need a profile. Nil for a build signed for this Mac only.
    static func ownGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              let team = ownTeam() else { return nil }
        return groups.first { $0.hasPrefix(team + ".") }
    }

    private static func ownTeam() -> String? {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
        return team
    }
}
