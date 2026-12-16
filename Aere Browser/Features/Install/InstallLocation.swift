//
//  InstallLocation.swift
//  Aere Browser
//
//  (Install 2026-12-16) Where this copy of Aere is running from: an Applications folder, the downloaded disk image
//  (directly, or through Gatekeeper's App Translocation, which runs a quarantined app from a hidden read-only mirror of
//  its folder), or anywhere else (Xcode's build folder, a Dev build, a test host). Only the disk image case offers
//  "Move to Applications" (InstallGreeter).
//
//  The rule is pure (`classify`), fed by a mount lookup, so unit tests cover it without mounting anything.
//

import Darwin
import Foundation

nonisolated enum InstallLocation: Equatable, Sendable {
    /// `/Applications/…` or `~/Applications/…`.
    case applications
    /// A read-only volume under `/Volumes` (the disk image). `volume` is its mount point, `app` the app bundle on it.
    case diskImage(volume: URL, app: URL)
    /// Anywhere else: nothing is offered.
    case elsewhere

    /// What `statfs` says about the volume holding a path.
    struct Mount: Equatable, Sendable {
        /// Where the volume is mounted (`f_mntonname`), e.g. `/Volumes/Aere Browser`.
        var mountedOn: String
        /// What is mounted there (`f_mntfromname`): a device (`/dev/disk4s1`) or, for App Translocation's mirror, the
        /// original folder's path.
        var mountedFrom: String
        var readOnly: Bool
    }

    /// Where the running app is.
    static var current: InstallLocation {
        classify(bundlePath: Bundle.main.bundleURL.path, home: NSHomeDirectory(), mount: mount(ofPath:))
    }

    /// The rule. `mount` answers for a path (nil when it can't be read).
    static func classify(bundlePath: String, home: String, mount: (String) -> Mount?) -> InstallLocation {
        var path = (bundlePath as NSString).standardizingPath
        // App Translocation: `/private/var/folders/…/AppTranslocation/<uuid>/d/Aere Browser.app` mirrors the original
        // folder, whose path is what the mirror is mounted from.
        if path.contains("/AppTranslocation/") {
            guard let mirror = mount(path), mirror.mountedFrom.hasPrefix("/") else { return .elsewhere }
            path = ((mirror.mountedFrom as NSString).appendingPathComponent((path as NSString).lastPathComponent)
                    as NSString).standardizingPath
            if path.contains("/AppTranslocation/") { return .elsewhere }
        }
        let homeApplications = ((home as NSString).appendingPathComponent("Applications") as NSString).standardizingPath
        if isInside(path, folder: "/Applications") || isInside(path, folder: homeApplications) { return .applications }
        guard isInside(path, folder: "/Volumes"), let volume = mount(path), volume.readOnly,
              isInside(path, folder: volume.mountedOn), volume.mountedOn != "/" else { return .elsewhere }
        return .diskImage(volume: URL(fileURLWithPath: volume.mountedOn, isDirectory: true),
                          app: URL(fileURLWithPath: path, isDirectory: true))
    }

    private static func isInside(_ path: String, folder: String) -> Bool {
        path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// `statfs` of a path.
    static func mount(ofPath path: String) -> Mount? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        func string<T>(_ tuple: T) -> String {
            withUnsafeBytes(of: tuple) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
        }
        return Mount(mountedOn: string(info.f_mntonname), mountedFrom: string(info.f_mntfromname),
                     readOnly: (info.f_flags & UInt32(MNT_RDONLY)) != 0)
    }
}
