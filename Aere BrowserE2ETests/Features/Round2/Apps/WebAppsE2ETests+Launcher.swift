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

        // (Bundle fixes 2026-12-13) A Release build's launcher carries no test hooks: it reads nothing from its
        // environment (no dry run, no fake folders, no "already running" answer), and is still a valid v2 script. A
        // Release launcher written by beta 26 (with the hooks) counts as old for a Release build, never for a Dev one.
        try scenario("a Release build writes no test hooks; an old hooked Release launcher is rewritten") {
            let spec = WebAppLauncherSpec(appID: appID, profileID: UUID(), name: "Mail Shipped", hostBundleID: release, iconPNG: nil)
            let shipped = try WebAppLauncherWriter.write(spec, root: roots.appendingPathComponent("shipped"), replacing: nil,
                                                         sign: false, testHooks: false)
            let executable = shipped.appendingPathComponent("Contents/MacOS/\(WebAppLauncherWriter.executableName)")
            let script = try String(contentsOf: executable, encoding: .utf8)
            for hook in WebAppLauncherWriter.testHookNames {
                XCTAssertFalse(script.contains(hook), "No \(hook) in a Release launcher:\n\(script)")
            }
            XCTAssertTrue(script.contains(WebAppLauncherWriter.scriptMarker))
            XCTAssertTrue(script.contains("dirs=\"/Applications:$HOME/Applications\""), script)
            XCTAssertTrue(script.contains("url='\(url)'"))
            // Never run (it would open the real app): /bin/sh only checks it parses.
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/bin/sh")
            check.arguments = ["-n", executable.path]
            try check.run()
            check.waitUntilExit()
            XCTAssertEqual(check.terminationStatus, 0, "The hook-free script is valid sh")
            XCTAssertFalse(WebAppLauncherWriter.needsUpgrade(shipped, testHooks: false), "Nothing to rewrite")
            XCTAssertFalse(WebAppLauncherWriter.needsUpgrade(releaseLauncher, testHooks: true), "A Dev build keeps hooked launchers")
            XCTAssertTrue(WebAppLauncherWriter.needsUpgrade(releaseLauncher, testHooks: false),
                          "A Release build rewrites a launcher that still reads the hooks (beta 26)")
            XCTAssertTrue(WebAppLauncherWriter.writesTestHooks, "The test host is a Dev build")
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
