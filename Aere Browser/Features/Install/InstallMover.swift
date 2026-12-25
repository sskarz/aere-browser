//
//  InstallMover.swift
//  Aere Browser
//
//  (Install 2026-12-16) "Move to Applications": copies the running app from the disk image into /Applications (an
//  older copy there goes to the Trash last), then hands over to the copy: a small shell waits for this process to
//  quit, ejects the disk image and opens the copy with `--installed-from-disk-image`, which shows "Aere is in
//  Applications" once. Nothing needs sudo: /Applications is writable by an admin account; when it isn't, the copy
//  fails and the person is shown the disk image window to drag it themselves.
//

import AppKit
import Darwin
import Foundation

nonisolated enum InstallMover {
    /// The launch argument the moved copy is opened with.
    static let installedArgument = "--installed-from-disk-image"

    enum Failure: Error, Equatable, Sendable {
        case noPermission
        /// Another copy is running from the destination.
        case inUse
        /// Another app (not an Aere) has this name in Applications.
        case anotherApp(String)
        case copyFailed(String)
    }

    /// Where the app goes: `/Applications/<the bundle's name>`.
    static func destination(for app: URL, applications: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) -> URL {
        applications.appendingPathComponent(app.lastPathComponent, isDirectory: true)
    }

    /// Copies `app` to `destination`. The copy is made under a temporary name next to the destination first and only
    /// then swapped in, so a failed copy never costs the app already there; that older app goes to the Trash
    /// (recoverable), never deleted. The copy loses the download quarantine flag: the person already opened this signed,
    /// notarized app, so the copy should open without asking again. Runs on the caller's thread (call it off the main
    /// thread: the app is large). `isRunning` answers whether the destination is open now (`isRunning(at:)`, on
    /// the main thread), and is asked again after the copy, which takes a while; `trash` is a seam for tests.
    static func copy(_ app: URL, to destination: URL, fileManager: FileManager = .default,
                     isRunning: (URL) -> Bool = { _ in false },
                     trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        throws(Failure) {
        let folder = destination.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: folder.path) else { throw .noPermission }
        if fileManager.fileExists(atPath: destination.path) {
            // (Security review N5, SEC-E1) Only an older Aere is ever replaced: a disk image whose Aere was renamed
            // ("Slack.app") must not send another app of that name to the Trash and take its place.
            if let theirs = bundleIdentifier(at: destination), theirs != bundleIdentifier(at: app) {
                throw .anotherApp(destination.lastPathComponent)
            }
            if isRunning(destination) { throw .inUse }
        }
        let staging = folder.appendingPathComponent(".\(destination.lastPathComponent).aere-moving-\(UUID().uuidString)",
                                                    isDirectory: true)
        // The older app waits beside its place, under its own name, until the new one is there: only then does it go to the Trash.
        // (#2413) It went there first, and with a move that failed no Aere was left.
        let aside = folder.appendingPathComponent(".aere-older-\(UUID().uuidString)", isDirectory: true)
        let older = aside.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        var isAside = false, isIn = false, isTrashing = false
        defer { rmdir(aside.path) }  // (only when it is empty)
        do {
            try fileManager.copyItem(at: app, to: staging)
            removeQuarantine(under: staging, fileManager: fileManager)
            if fileManager.fileExists(atPath: destination.path) {
                if isRunning(destination) { throw Failure.inUse }
                try fileManager.createDirectory(at: aside, withIntermediateDirectories: false)
                try fileManager.moveItem(at: destination, to: older)
                isAside = true
            }
            try fileManager.moveItem(at: staging, to: destination)
            isIn = true
            isTrashing = true
            if isAside { try trash(older) }
        } catch {
            if isAside {
                if isIn { try? fileManager.moveItem(at: destination, to: staging) }
                try? fileManager.moveItem(at: older, to: destination)
            }
            try? fileManager.removeItem(at: staging)
            if let failure = error as? Failure { throw failure }
            let error = error as NSError
            // (A Trash that refuses says the same, but Applications let Aere in.)
            if !isTrashing, error.domain == NSCocoaErrorDomain,
               [NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError].contains(error.code) {
                throw .noPermission
            }
            throw .copyFailed(error.localizedDescription)
        }
    }

    /// (Review 2026-12-16) The Aere already at `destination` is a newer build than `app` (an old disk image opened after
    /// Aere updated itself): it is kept, and the hand-over opens it, rather than trading it for the older one.
    static func installedIsNewer(at destination: URL, than app: URL) -> Bool {
        func info(_ bundle: URL) -> (id: String, build: Int)? {
            let plist = bundle.appendingPathComponent("Contents/Info.plist")
            guard let dictionary = NSDictionary(contentsOf: plist) as? [String: Any],
                  let id = dictionary["CFBundleIdentifier"] as? String,
                  let build = (dictionary["CFBundleVersion"] as? String).flatMap({ Int($0) }) else { return nil }
            return (id, build)
        }
        guard let installed = info(destination), let ours = info(app), installed.id == ours.id else { return false }
        return installed.build > ours.build
    }

    /// The bundle identifier in `app`'s Info.plist, read from disk (not `Bundle(url:)`, which caches); nil when none.
    static func bundleIdentifier(at app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    /// Whether an app is running from `url` (an older Aere already open from Applications).
    @MainActor
    static func isRunning(at url: URL) -> Bool {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath().path == target
        }
    }

    /// Drops `com.apple.quarantine` from the bundle and everything in it (symlinks themselves, not their targets).
    static func removeQuarantine(under root: URL, fileManager: FileManager = .default) {
        let name = "com.apple.quarantine"
        removexattr(root.path, name, XATTR_NOFOLLOW)
        guard let items = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in items { removexattr(url.path, name, XATTR_NOFOLLOW) }
    }

    /// The hand-over script: waits for `pid` to end, ejects the volume, opens the copy. Arguments arrive as `$1…$3`, so
    /// no path is ever spliced into shell text.
    static let handOverScript = """
    while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
    for try in 1 2 3 4 5; do
      /usr/bin/hdiutil detach -quiet "$2" >/dev/null 2>&1 && break
      /bin/sleep 1
      [ "$try" = 5 ] && /usr/bin/hdiutil detach -quiet -force "$2" >/dev/null 2>&1
    done
    /usr/bin/open "$3" --args \(installedArgument)
    """

    /// Starts the hand-over and quits this copy.
    @MainActor
    static func handOver(to destination: URL, ejecting volume: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", handOverScript, "aere-hand-over",
                             String(ProcessInfo.processInfo.processIdentifier), volume.path, destination.path]
        do {
            try process.run()
        } catch {
            // No shell: open the copy now (it shows the celebration), leave the disk image mounted.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = [installedArgument]
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
        }
        KeepWorking.shared.lettingQuit { NSApp.terminate(nil) }
    }
}
