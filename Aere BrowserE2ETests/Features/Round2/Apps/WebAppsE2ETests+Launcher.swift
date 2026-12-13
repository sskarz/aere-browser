@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Polish 2026-12-13, J2) A Dock launcher must open the installed Aere that made it, not a stray build of the same
/// bundle id (a Release build left in DerivedData or /tmp, which `open -b` alone could pick). The real launcher script
/// runs here against fake Applications folders (`AERE_LAUNCHER_DIRS`) in dry-run mode (`AERE_LAUNCHER_DRY_RUN`: it
/// prints the `open` command instead of running it); nothing is launched. A launcher from before v2 is rewritten when
/// Aere loads its apps.
extension WebAppsE2ETests {
    /// A fake app bundle `name` in `folder` whose Info.plist says `bundleID`.
    private func fakeApp(_ name: String, in folder: URL, bundleID: String) throws -> URL {
        let app = folder.appendingPathComponent(name, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    /// Runs the launcher's script with `dirs` as the folders it searches; returns the command it would run.
    private func dryRun(_ launcher: URL, dirs: [URL], running: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = launcher.appendingPathComponent("Contents/MacOS/\(WebAppLauncherWriter.executableName)")
        process.environment = ["AERE_LAUNCHER_DRY_RUN": "1", "AERE_LAUNCHER_DIRS": dirs.map(\.path).joined(separator: ":"),
                               "AERE_LAUNCHER_ASSUME_RUNNING": running ? "1" : "0",
                               "PATH": "/usr/bin:/bin", "HOME": "/nonexistent"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testLauncherOpensTheInstalledAereByBundleIDAndOldLaunchersAreUpgraded() async throws {
        let release = AereBuildIdentity.releaseBundleIdentifier
        let dev = AereBuildIdentity.devBundleIdentifier
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aere-launcher-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let system = scratch.appendingPathComponent("Applications", isDirectory: true)
        let user = scratch.appendingPathComponent("home/Applications", isDirectory: true)
        let stray = scratch.appendingPathComponent("DerivedData/Build/Products/Release", isDirectory: true)
        for folder in [system, user, stray] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let roots = scratch.appendingPathComponent("launchers", isDirectory: true)
        let appID = UUID()
        func launcher(host: String) throws -> URL {
            let spec = WebAppLauncherSpec(appID: appID, profileID: UUID(), name: "Mail \(host.hasSuffix(".dev") ? "Dev" : "Release")",
                                          hostBundleID: host, iconPNG: nil)
            return try WebAppLauncherWriter.write(spec, root: roots.appendingPathComponent(host), replacing: nil, sign: false)
        }
        let releaseLauncher = try launcher(host: release)
        let devLauncher = try launcher(host: dev)
        let url = WebAppLauncherWriter.launchURL(for: appID).absoluteString
        // A Release build in a build folder: never searched, so never chosen while an install exists.
        _ = try fakeApp("Aere Browser.app", in: stray, bundleID: release)

        try scenario("nothing installed: LaunchServices' choice by bundle id") {
            XCTAssertEqual(try dryRun(releaseLauncher, dirs: [system, user]), "/usr/bin/open -b \(release) \(url)")
        }

        try scenario("installed in ~/Applications only (a Dev copy in /Applications doesn't count): that copy") {
            _ = try fakeApp("Aere Browser.app", in: system, bundleID: dev)  // wrong id under the usual name
            let mine = try fakeApp("Aere Browser.app", in: user, bundleID: release)
            XCTAssertEqual(try dryRun(releaseLauncher, dirs: [system, user]), "/usr/bin/open -a \(mine.path) \(url)")
        }

        try scenario("installed in /Applications too (renamed copy): /Applications wins") {
            let renamed = try fakeApp("Aere Browser 2.app", in: system, bundleID: release)
            XCTAssertEqual(try dryRun(releaseLauncher, dirs: [system, user]), "/usr/bin/open -a \(renamed.path) \(url)")
        }

        try scenario("Aere already running from anywhere: the address goes to that copy (no second copy)") {
            XCTAssertEqual(try dryRun(releaseLauncher, dirs: [system, user], running: true), "/usr/bin/open -b \(release) \(url)")
        }

        try scenario("a Dev launcher opens the Dev app, never the Release one") {
            XCTAssertEqual(try dryRun(devLauncher, dirs: [system, user]), "/usr/bin/open -a \(system.appendingPathComponent("Aere Browser.app").path) \(url)",
                           "the Dev build installed as 'Aere Browser.app' is found by its id")
            try FileManager.default.removeItem(at: system.appendingPathComponent("Aere Browser.app"))
            let devApp = try fakeApp("Aere Browser Dev.app", in: user, bundleID: dev)
            XCTAssertEqual(try dryRun(devLauncher, dirs: [system, user]), "/usr/bin/open -a \(devApp.path) \(url)")
            try FileManager.default.removeItem(at: devApp)
            XCTAssertEqual(try dryRun(devLauncher, dirs: [system, user]), "/usr/bin/open -b \(dev) \(url)")
        }

        try await scenario("a launcher from before v2 is rewritten when the apps load; it still opens the same app") {
            let storageID = UUID()
            _ = relaunchSession(storageID: storageID)
            registerSite()
            let browser = try browser
            let tab = try await openTabAndWait(fixtureURL("/wa/app/index.html"))
            let app = try await makeApp(from: tab, profileID: browser.currentSpace.profileID, name: "Old Mail")
            let bundle = URL(fileURLWithPath: try XCTUnwrap(app.launcherPath))
            let executable = bundle.appendingPathComponent("Contents/MacOS/\(WebAppLauncherWriter.executableName)")
            let host = AereBuildIdentity.current.bundleIdentifier
            let old = "#!/bin/sh\n# Aere web app launcher: opens the web app in the Aere that made it, then exits.\n"
                + "exec /usr/bin/open -b '\(host)' '\(WebAppLauncherWriter.launchURL(for: app.id).absoluteString)'\n"
            try Data(old.utf8).write(to: executable)
            XCTAssertTrue(WebAppLauncherWriter.needsUpgrade(bundle))
            _ = relaunchSession(storageID: storageID)
            await center.waitUntilIdle()
            XCTAssertEqual(center.upgradedLaunchers, 1)
            let path = try XCTUnwrap(center.app(app.id)?.launcherPath)
            XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, "Old Mail.app", "same place, same name")
            XCTAssertFalse(WebAppLauncherWriter.needsUpgrade(URL(fileURLWithPath: path)))
            let script = try String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("Contents/MacOS/launcher"), encoding: .utf8)
            XCTAssertTrue(script.contains("url='\(WebAppLauncherWriter.launchURL(for: app.id).absoluteString)'"))
            XCTAssertEqual(WebAppLauncherWriter.appID(ofBundle: URL(fileURLWithPath: path)), app.id)
            // A second load finds nothing to upgrade.
            _ = relaunchSession(storageID: storageID)
            await center.waitUntilIdle()
            XCTAssertEqual(center.upgradedLaunchers, 0)
        }
    }
}
