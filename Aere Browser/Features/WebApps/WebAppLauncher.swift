//
//  WebAppLauncher.swift
//  Aere Browser
//
//  (Apps 2026-12-10) The Dock launcher of a web app: a tiny app bundle in `~/Applications/Aere Web Apps/` (Dev builds:
//  "Aere Web Apps (Dev)") with the app's own name and icon, so it can be kept in the Dock, found by Spotlight and
//  Launchpad. Its executable is a two-line `/bin/sh` script, `open -b <the bundle id of the Aere that made it>
//  "aere-webapp://open?id=<uuid>"`, and it exits at once: the app's window then belongs to Aere (Safari 17 makes a
//  real app per web app, Chrome an "app shim" that talks to Chrome over IPC; a script needs no compiler, no signing
//  identity and no project change, and opens the build that made it, so Dev launchers open Dev).
//
//  (Polish 2026-12-13) `open -b` alone let LaunchServices pick any copy with that bundle id, and a Release build left in
//  DerivedData or a /tmp build folder could win over the installed app. The script (launcher v2) now finds the Aere
//  that made it itself: `<dir>/Aere Browser.app` (Dev: "Aere Browser Dev.app"), then any `<dir>/Aere*.app`, in
//  /Applications, then ~/Applications, opening the first whose CFBundleIdentifier is the maker's; only when neither
//  folder has one does it fall back to `open -b` (LaunchServices' choice). When that Aere is already running (`lsappinfo`)
//  the address goes to the running copy (`open -b`), so a launcher never starts a second copy from another folder. Launchers written before v2 are rewritten
//  when Aere loads its web apps (`needsUpgrade`). `AERE_LAUNCHER_DIRS` (":"-separated folders) and
//  `AERE_LAUNCHER_DRY_RUN` (print the command instead of running it) and `AERE_LAUNCHER_ASSUME_RUNNING` (0 / 1 instead of
//  asking lsappinfo) let the tests run the real script on fake folders.
//  (Bundle fixes 2026-12-13) Only Dev builds (the E2E test host, Xcode runs, install-dev) write those three test hooks
//  into a script; a Release build writes a script that ignores the environment and searches only /Applications and
//  ~/Applications. A Release launcher still carrying the hooks (written by beta 26) counts as old and is rewritten once
//  when the apps load (same path, name and icon; the marker stays v2, so Dev launchers and hook-free ones are untouched).
//
//  Nothing user-supplied is spliced into the script: the bundle id is checked against [A-Za-z0-9.-] and the id is a
//  UUID. The app's name only goes into the Info.plist (a property list, written by PropertyListSerialization) and the
//  bundle's folder name (cleaned: no "/", ":", leading ".", control characters). The bundle is ad-hoc signed
//  (`codesign -s -`) when that works (it needs no keychain and asks nothing); a bundle written on this Mac carries no
//  quarantine flag, so Gatekeeper never checks it either way. Every removal or rewrite touches only paths inside the
//  launcher root (standardized path prefix) whose Info.plist names the same web app.
//

import Foundation
import ImageIO

nonisolated struct WebAppLauncherSpec: Sendable {
    var appID: UUID
    var profileID: UUID
    var name: String
    /// The bundle id of the Aere that opens it (`AereBuildIdentity.current.bundleIdentifier`).
    var hostBundleID: String
    /// The app's icon (a square PNG); nil = no icon file.
    var iconPNG: Data?
}

nonisolated enum WebAppLauncherWriter {
    static let scheme = "aere-webapp"
    static let executableName = "launcher"
    static let iconFileName = "AppIcon"
    /// Info.plist key naming the web app a launcher opens (also how Aere recognises its own launchers).
    static let appIDKey = "AereWebAppID"
    static let hostKey = "AereWebAppHost"
    static let profileKey = "AereWebAppProfile"

    enum Failure: Error, Equatable {
        case badBundleID, outsideRoot, writeFailed(String)
    }

    /// The address a launcher hands to Aere.
    static func launchURL(for id: UUID) -> URL {
        URL(string: "\(scheme)://open?id=\(id.uuidString)")!
    }

    /// The web app a launch address names, or nil for anything else (another host, a missing or malformed id, extra
    /// parts).
    static func appID(from url: URL) -> UUID? {
        guard url.scheme?.lowercased() == scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "open", components.path.isEmpty || components.path == "/",
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 1, items[0].name == "id",
              let value = items[0].value, value.count == 36 else { return nil }
        return UUID(uuidString: value)
    }

    static func isSafeBundleID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 155 && !value.hasPrefix(".") && !value.contains("..")
            && value.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || $0 == "." || $0 == "-" }
    }

    /// The line every v2 script carries (older launchers lack it and are rewritten).
    static let scriptMarker = "# Aere web app launcher v2"

    /// The app bundle name the maker is normally installed as ("Aere Browser.app", Dev "Aere Browser Dev.app").
    static func preferredAppName(forHost hostBundleID: String) -> String {
        hostBundleID == AereBuildIdentity.releaseBundleIdentifier ? "Aere Browser.app" : "Aere Browser Dev.app"
    }

    /// The environment variables only a Dev build's launcher reads (tests run the real script on fake folders).
    static let testHookNames = ["AERE_LAUNCHER_DRY_RUN", "AERE_LAUNCHER_ASSUME_RUNNING", "AERE_LAUNCHER_DIRS"]

    /// Whether this build writes the test hooks into its launchers: Dev builds only, never Release.
    static var writesTestHooks: Bool { AereBuildIdentity.current.isDev }

    /// The script a launcher runs (see the file header for the search order). `testHooks` (Dev builds only) adds the
    /// three environment variables the tests use; without them the script reads nothing from its environment but HOME.
    static func script(appID: UUID, hostBundleID: String, testHooks: Bool = writesTestHooks) -> String? {
        guard isSafeBundleID(hostBundleID) else { return nil }
        let name = preferredAppName(forHost: hostBundleID)
        let dryRun = testHooks ? "\n  if [ -n \"$AERE_LAUNCHER_DRY_RUN\" ]; then echo \"$@\"; exit 0; fi" : ""
        let running = testHooks ? "running=\"${AERE_LAUNCHER_ASSUME_RUNNING-}\"" : "running="
        let dirs = testHooks ? "dirs=\"${AERE_LAUNCHER_DIRS:-/Applications:$HOME/Applications}\"" : "dirs=\"/Applications:$HOME/Applications\""
        return """
        #!/bin/sh
        \(scriptMarker): opens the web app in the Aere that made it (found by its bundle id), then exits.
        id='\(hostBundleID)'
        url='\(launchURL(for: appID).absoluteString)'
        run() {\(dryRun)
          exec "$@"
        }
        # Already running (from wherever it was started): hand the address to that copy, never start a second one.
        \(running)
        if [ -z "$running" ]; then
          if /usr/bin/lsappinfo info -only pid -app "$id" 2>/dev/null | /usr/bin/grep -q '=[0-9]'; then running=1; else running=0; fi
        fi
        if [ "$running" = 1 ]; then run /usr/bin/open -b "$id" "$url"; fi
        \(dirs)
        old_ifs=$IFS
        IFS=:
        set -f
        set -- $dirs
        set +f
        IFS=$old_ifs
        for dir in "$@"; do
          [ -n "$dir" ] || continue
          for app in "$dir/\(name)" "$dir"/Aere*.app; do
            [ -f "$app/Contents/Info.plist" ] || continue
            found=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)
            if [ "$found" = "$id" ]; then run /usr/bin/open -a "$app" "$url"; fi
          done
        done
        run /usr/bin/open -b "$id" "$url"

        """
    }

    /// True when the launcher at `bundle` still runs a script from before v2, or (a build that writes no test hooks) a
    /// script that still reads them (it is rewritten).
    static func needsUpgrade(_ bundle: URL, testHooks: Bool = writesTestHooks) -> Bool {
        let executable = bundle.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard let data = try? Data(contentsOf: executable), data.count < 64 * 1024 else { return false }
        let script = String(decoding: data, as: UTF8.self)
        if !script.contains(scriptMarker) { return true }
        return !testHooks && testHookNames.contains { script.contains($0) }
    }

    /// A folder name for `name`: no path separators, colons, control characters or leading dots; ≤ 60 characters.
    static func bundleBaseName(for name: String) -> String {
        var cleaned = String(Workspace.cleanedName(name).map { $0 == "/" || $0 == ":" || $0 == "\\" ? "-" : $0 })
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        if cleaned.count > 60 { cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: .whitespaces) }
        return cleaned.isEmpty ? "Web App" : cleaned
    }

    /// True when `url` is strictly inside `root` (standardized, symlinks resolved).
    static func isInside(_ url: URL, root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") && path != rootPath
    }

    /// The web app id a bundle's Info.plist names (nil: not one of Aere's launchers).
    static func appID(ofBundle url: URL) -> UUID? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist), data.count < 64 * 1024,
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let value = dict[appIDKey] as? String else { return nil }
        return UUID(uuidString: value)
    }

    /// Writes (or rewrites) the launcher for `spec` under `root`, replacing `existing` (the app's old launcher) when it is
    /// inside the root and names the same app. Returns the bundle's URL. Another app's bundle with the same name is
    /// never touched: the name gets " 2", " 3", ….
    static func write(_ spec: WebAppLauncherSpec, root: URL, replacing existing: URL?, sign: Bool = true,
                      testHooks: Bool = writesTestHooks) throws -> URL {
        guard let script = script(appID: spec.appID, hostBundleID: spec.hostBundleID, testHooks: testHooks) else {
            throw Failure.badBundleID
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        } catch {
            throw Failure.writeFailed("root")
        }
        if let existing, isInside(existing, root: root), appID(ofBundle: existing) == spec.appID {
            try? fm.removeItem(at: existing)
        }
        // Any other bundle of this app left under the root (a rename interrupted earlier) goes too.
        for leftover in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where leftover.pathExtension == "app" && appID(ofBundle: leftover) == spec.appID {
            try? fm.removeItem(at: leftover)
        }
        let base = bundleBaseName(for: spec.name)
        var target = root.appendingPathComponent("\(base).app", isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: target.path) {
            guard suffix < 100 else { throw Failure.writeFailed("names") }
            target = root.appendingPathComponent("\(base) \(suffix).app", isDirectory: true)
            suffix += 1
        }
        guard isInside(target, root: root) else { throw Failure.outsideRoot }

        // Built under a hidden name, then moved into place in one step.
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString).app", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let contents = staging.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        do {
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            let executable = macOS.appendingPathComponent(executableName)
            try Data(script.utf8).write(to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            var info: [String: Any] = [
                "CFBundleExecutable": executableName,
                "CFBundleIdentifier": "\(spec.hostBundleID).webapp.\(spec.appID.uuidString.lowercased())",
                "CFBundleName": String(spec.name.prefix(60)),
                "CFBundleDisplayName": String(spec.name.prefix(60)),
                "CFBundlePackageType": "APPL",
                "CFBundleInfoDictionaryVersion": "6.0",
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
                "LSMinimumSystemVersion": "26.0",
                // The script exits at once: no Dock tile of its own while it runs.
                "LSUIElement": true,
                "NSHighResolutionCapable": true,
                appIDKey: spec.appID.uuidString,
                profileKey: spec.profileID.uuidString,
                hostKey: spec.hostBundleID,
            ]
            if let png = spec.iconPNG, let icns = icns(fromPNG: png) {
                try icns.write(to: resources.appendingPathComponent("\(iconFileName).icns"))
                info["CFBundleIconFile"] = iconFileName
            }
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
            try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"))
            try fm.moveItem(at: staging, to: target)
        } catch {
            throw Failure.writeFailed(String(describing: error))
        }
        if sign { _ = adHocSign(target) }
        return target
    }

    /// Deletes a launcher: only a bundle inside `root` whose Info.plist names `appID`. True when it is gone.
    @discardableResult
    static func remove(_ url: URL, appID: UUID, root: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        guard isInside(url, root: root), url.pathExtension == "app", self.appID(ofBundle: url) == appID else { return false }
        return (try? fm.removeItem(at: url)) != nil
    }

    /// Deletes every launcher under `root` made for a web app of `profileID` (the profile was deleted). Returns how
    /// many went.
    @discardableResult
    static func removeAll(ofProfile profileID: UUID, root: URL) -> Int {
        let fm = FileManager.default
        var removed = 0
        for bundle in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where bundle.pathExtension == "app" {
            let plist = bundle.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plist), data.count < 64 * 1024,
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  dict[profileKey] as? String == profileID.uuidString, let id = (dict[appIDKey] as? String).flatMap(UUID.init(uuidString:))
            else { continue }
            if remove(bundle, appID: id, root: root) { removed += 1 }
        }
        return removed
    }

    /// An .icns with 16–512 px images (and their @2x) made from a square PNG with ImageIO.
    static func icns(fromPNG png: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let sizes = [16, 32, 64, 128, 256, 512]
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "com.apple.icns" as CFString, sizes.count, nil) else { return nil }
        for size in sizes {
            guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            guard let scaled = ctx.makeImage() else { return nil }
            CGImageDestinationAddImage(destination, scaled, nil)
        }
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// `codesign -s - --force` (no identity, no keychain, no prompt). False when it couldn't run or failed.
    static func adHocSign(_ bundle: URL) -> Bool {
        let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
        guard FileManager.default.isExecutableFile(atPath: codesign.path) else { return false }
        let process = Process()
        process.executableURL = codesign
        process.arguments = ["-s", "-", "--force", bundle.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// True when the bundle carries a valid signature (`codesign --verify`).
    static func isSigned(_ bundle: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", bundle.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
