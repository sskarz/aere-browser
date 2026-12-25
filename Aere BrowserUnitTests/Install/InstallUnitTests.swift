@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import SwiftUI
import XCTest

/// (Install 2026-12-16) Where Aere runs from, what the install card shows at launch, and the copy into Applications.
@MainActor
final class InstallUnitTests: AereUnitTestCase {
    private typealias Mount = InstallLocation.Mount

    private func classify(_ path: String, mounts: [String: Mount]) -> InstallLocation {
        InstallLocation.classify(bundlePath: path, home: "/Users/ana") { query in
            mounts.first { query == $0.key || query.hasPrefix($0.key + "/") }?.value
        }
    }

    func testApplicationsFoldersAndOtherPlaces() {
        XCTAssertEqual(classify("/Applications/Aere Browser.app", mounts: [:]), .applications)
        XCTAssertEqual(classify("/Users/ana/Applications/Aere Browser.app", mounts: [:]), .applications)
        XCTAssertEqual(classify("/Applications/Tools/Aere Browser.app", mounts: [:]), .applications)
        XCTAssertEqual(classify("/ApplicationsOld/Aere Browser.app", mounts: [:]), .elsewhere)
        XCTAssertEqual(classify("/Users/ana/Library/Developer/Xcode/DerivedData/x/Aere Browser.app", mounts: [:]), .elsewhere)
        XCTAssertEqual(classify("/Users/ana/Downloads/Aere Browser.app", mounts: [:]), .elsewhere)
    }

    func testReadOnlyVolumeIsTheDiskImageAndAWritableOneIsNot() {
        let image = Mount(mountedOn: "/Volumes/Aere Browser", mountedFrom: "/dev/disk4s1", readOnly: true)
        XCTAssertEqual(classify("/Volumes/Aere Browser/Aere Browser.app", mounts: ["/Volumes/Aere Browser": image]),
                       .diskImage(volume: URL(fileURLWithPath: "/Volumes/Aere Browser", isDirectory: true),
                                  app: URL(fileURLWithPath: "/Volumes/Aere Browser/Aere Browser.app", isDirectory: true)))
        let drive = Mount(mountedOn: "/Volumes/Backup", mountedFrom: "/dev/disk5s1", readOnly: false)
        XCTAssertEqual(classify("/Volumes/Backup/Aere Browser.app", mounts: ["/Volumes/Backup": drive]), .elsewhere)
        XCTAssertEqual(classify("/Volumes/Gone/Aere Browser.app", mounts: [:]), .elsewhere, "No mount answer: nothing offered")
    }

    func testTranslocatedCopyIsTracedBackToTheDiskImage() {
        let mirrorRoot = "/private/var/folders/xy/T/AppTranslocation/1A2B/d"
        let mirror = Mount(mountedOn: mirrorRoot, mountedFrom: "/Volumes/Aere Browser", readOnly: true)
        let image = Mount(mountedOn: "/Volumes/Aere Browser", mountedFrom: "/dev/disk4s1", readOnly: true)
        let location = classify(mirrorRoot + "/Aere Browser.app", mounts: [mirrorRoot: mirror, "/Volumes/Aere Browser": image])
        XCTAssertEqual(location, .diskImage(volume: URL(fileURLWithPath: "/Volumes/Aere Browser", isDirectory: true),
                                            app: URL(fileURLWithPath: "/Volumes/Aere Browser/Aere Browser.app", isDirectory: true)))
        // Translocated from Downloads: not a disk image, nothing offered.
        let fromDownloads = Mount(mountedOn: mirrorRoot, mountedFrom: "/Users/ana/Downloads", readOnly: true)
        XCTAssertEqual(classify(mirrorRoot + "/Aere Browser.app", mounts: [mirrorRoot: fromDownloads]), .elsewhere)
        // A mirror whose source isn't a path.
        let odd = Mount(mountedOn: mirrorRoot, mountedFrom: "map auto_home", readOnly: true)
        XCTAssertEqual(classify(mirrorRoot + "/Aere Browser.app", mounts: [mirrorRoot: odd]), .elsewhere)
    }

    func testWhatTheLaunchShows() {
        let image = InstallLocation.diskImage(volume: URL(fileURLWithPath: "/Volumes/A"), app: URL(fileURLWithPath: "/Volumes/A/A.app"))
        func step(_ arguments: [String] = [], xctest: Bool = false, uiTesting: Bool = false, at location: InstallLocation,
                  databaseExisted: Bool = false, celebrated: Bool = false, dev: Bool = true) -> InstallGreeterModel.Step? {
            InstallGreeter.step(arguments: arguments, isXCTestHost: xctest, isUITesting: uiTesting, location: location,
                                databaseExisted: databaseExisted, celebrated: celebrated, allowsPreview: dev)
        }
        XCTAssertEqual(step(at: image), .offer)
        XCTAssertEqual(step(at: image, databaseExisted: true, celebrated: true), .offer, "Every launch from the disk image offers")
        XCTAssertEqual(step(at: .applications), .installed, "Fresh install in Applications")
        XCTAssertNil(step(at: .applications, databaseExisted: true), "An update or an existing profile: no card")
        XCTAssertNil(step(at: .applications, celebrated: true), "Shown once")
        XCTAssertEqual(step([InstallMover.installedArgument], at: .applications, databaseExisted: true), .installed,
                       "The copy just moved from the disk image")
        XCTAssertNil(step(at: .elsewhere))
        XCTAssertNil(step(uiTesting: true, at: image), "UI tests never see it")
        XCTAssertNil(step(["--install-greeter=offer"], xctest: true, at: image), "Never under the XCTest host")
        XCTAssertEqual(step(["--install-greeter=offer"], uiTesting: true, at: .elsewhere), .offer)
        XCTAssertEqual(step(["--install-greeter=installed"], uiTesting: true, at: .elsewhere), .installed)
        XCTAssertNil(step(["--install-greeter=nonsense"], at: image))
        XCTAssertNil(step(["--install-greeter=offer"], uiTesting: true, at: .elsewhere, dev: false), "Release builds ignore the preview")
    }

    /// The callbacks are set after the view is built, as InstallGreeter does: every button must still reach them.
    func testEveryButtonReachesACallbackSetAfterTheCardWasDrawn() throws {
        func press(_ identifier: String, at step: InstallGreeterModel.Step, leftover: Bool = false) throws -> [String] {
            let model = InstallGreeterModel(step: step)
            if leftover { model.leftoverDiskImage = URL(fileURLWithPath: "/Volumes/A") }
            let host = NSHostingView(rootView: InstallCardView(model: model))
            host.frame = NSRect(x: 0, y: 0, width: 480, height: 400)
            host.layoutSubtreeIfNeeded()
            var called: [String] = []
            model.onMove = { called.append("move") }
            model.onLater = { called.append("later") }
            model.onContinue = { called.append("continue") }
            model.onShowDiskImage = { called.append("show") }
            model.onEject = { called.append("eject") }
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.identifier?.rawValue == identifier { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            try XCTUnwrap(find(host), "No \(identifier) button").performClick(nil)
            return called
        }
        XCTAssertEqual(try press("aere.install.move", at: .offer), ["move"])
        XCTAssertEqual(try press("aere.install.later", at: .offer), ["later"])
        XCTAssertEqual(try press("aere.install.continue", at: .installed), ["continue"])
        XCTAssertEqual(try press("aere.install.eject", at: .installed, leftover: true), ["eject"])
        XCTAssertEqual(try press("aere.install.later", at: .failed(.noPermission)), ["later"])
        XCTAssertEqual(try press("aere.install.show", at: .failed(.noPermission)), ["show"])
    }

    func testCopyTrashesTheOldAppAndDropsQuarantine() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let source = root.appendingPathComponent("image/Aere Browser.app", isDirectory: true)
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        try fileManager.createDirectory(at: source.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: applications, withIntermediateDirectories: true)
        let marker = source.appendingPathComponent("Contents/Info.plist")
        try Data("new".utf8).write(to: marker)
        let quarantine = "0081;00000000;Safari;"
        for path in [source.path, marker.path] {
            XCTAssertEqual(setxattr(path, "com.apple.quarantine", quarantine, quarantine.utf8.count, 0, 0), 0)
        }
        let destination = InstallMover.destination(for: source, applications: applications)
        XCTAssertEqual(destination.lastPathComponent, "Aere Browser.app")
        // An older copy is already there.
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: destination.appendingPathComponent("old"))

        var trashed: [URL] = []
        try InstallMover.copy(source, to: destination, trash: { trashed.append($0); try fileManager.removeItem(at: $0) })
        XCTAssertEqual(trashed.map(\.lastPathComponent), [destination.lastPathComponent], "The older copy goes to the Trash (a stand-in here: no real Trash in tests)")
        let leftovers = try fileManager.contentsOfDirectory(atPath: applications.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(leftovers, [], "No temporary copy left behind")

        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Contents/Info.plist"), encoding: .utf8), "new")
        XCTAssertFalse(fileManager.fileExists(atPath: destination.appendingPathComponent("old").path), "The old copy is gone")
        for path in [destination.path, destination.appendingPathComponent("Contents/Info.plist").path] {
            XCTAssertEqual(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0), -1, "Quarantine dropped: \(path)")
        }
        XCTAssertGreaterThan(getxattr(marker.path, "com.apple.quarantine", nil, 0, 0, 0), 0, "The source is left alone")
    }

    func testCopyIntoAReadOnlyFolderSaysNoPermission() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
        let locked = root.appendingPathComponent("Applications", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Aere Browser.app", isDirectory: true)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fileManager.removeItem(at: root)
        }
        XCTAssertThrowsError(try InstallMover.copy(source, to: InstallMover.destination(for: source, applications: locked))) {
            XCTAssertEqual($0 as? InstallMover.Failure, .noPermission)
        }
    }

    func testAFailedCopyKeepsTheAppAlreadyThere() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let destination = applications.appendingPathComponent("Aere Browser.app", isDirectory: true)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        let missing = root.appendingPathComponent("gone/Aere Browser.app", isDirectory: true)
        XCTAssertThrowsError(try InstallMover.copy(missing, to: destination, trash: { _ in XCTFail("Nothing is trashed") }))
        XCTAssertTrue(fileManager.fileExists(atPath: destination.path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: applications.path), ["Aere Browser.app"])
        // A copy already open from Applications is never replaced.
        XCTAssertThrowsError(try InstallMover.copy(destination, to: destination, isRunning: { _ in true })) {
            XCTAssertEqual($0 as? InstallMover.Failure, .inUse)
        }
    }

    /// Bug class (#2413): the older Aere was in the Trash already when the new one couldn't take its place.
    func testTheOlderAppComesBackWhenTheSwapFails() throws {
        for failsAtTheTrash in [false, true] {
            let fileManager = failsAtTheTrash ? FileManager() : RefusingFileManager()
            let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: root) }
            let applications = root.appendingPathComponent("Applications", isDirectory: true)
            let destination = applications.appendingPathComponent("Aere Browser.app", isDirectory: true)
            let source = root.appendingPathComponent("image/Aere Browser.app", isDirectory: true)
            for app in [destination, source] { try fileManager.createDirectory(at: app, withIntermediateDirectories: true) }
            try Data("old".utf8).write(to: destination.appendingPathComponent("old"))
            XCTAssertThrowsError(try InstallMover.copy(source, to: destination, fileManager: fileManager, trash: { _ in
                XCTAssertTrue(failsAtTheTrash, "nothing is trashed before the new app is there")
                throw CocoaError(.fileWriteNoPermission)
            })) {
                if failsAtTheTrash, case .noPermission? = $0 as? InstallMover.Failure { XCTFail("Applications let Aere in: only the Trash refused") }
            }
            XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: applications.path), ["Aere Browser.app"], "nothing else is left")
            XCTAssertTrue(fileManager.fileExists(atPath: destination.appendingPathComponent("old").path), "the older Aere is back")
        }
    }

    /// (Review 2026-12-16) An old disk image opened after Aere updated itself never trades the newer app for its own.
    func testANewerAppInApplicationsIsKept() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        func app(_ folder: String, id: String = "com.example.aere", build: String?) throws -> URL {
            let url = root.appendingPathComponent("\(folder)/Aere Browser.app", isDirectory: true)
            try fileManager.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundleIdentifier": id]
            if let build { info["CFBundleVersion"] = build }
            XCTAssertTrue((info as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"), atomically: true))
            return url
        }
        let ours = try app("image", build: "914")
        XCTAssertTrue(InstallMover.installedIsNewer(at: try app("newer", build: "930"), than: ours))
        XCTAssertFalse(InstallMover.installedIsNewer(at: try app("older", build: "900"), than: ours))
        XCTAssertFalse(InstallMover.installedIsNewer(at: try app("same", build: "914"), than: ours))
        XCTAssertFalse(InstallMover.installedIsNewer(at: try app("other", id: "com.example.other", build: "999"), than: ours),
                       "Another app is never a newer Aere (copy refuses to replace it)")
        XCTAssertFalse(InstallMover.installedIsNewer(at: try app("nobuild", build: nil), than: ours))
        XCTAssertFalse(InstallMover.installedIsNewer(at: root.appendingPathComponent("none/Aere Browser.app"), than: ours))
    }

    /// (Security review N5, SEC-E1) A renamed Aere never replaces another app of that name.
    func testCopyNeverReplacesAnotherApp() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("aere-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        func app(_ path: String, id: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            try fileManager.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            try plist.write(to: url.appendingPathComponent("Contents/Info.plist"))
            return url
        }
        let source = try app("image/Slack.app", id: "com.sanskarthapa.Aere-Browser")
        let other = try app("Applications/Slack.app", id: "com.tinyspeck.slackmacgap")
        XCTAssertEqual(InstallMover.bundleIdentifier(at: other), "com.tinyspeck.slackmacgap")
        XCTAssertThrowsError(try InstallMover.copy(source, to: other, trash: { _ in XCTFail("Another app is never trashed") })) {
            XCTAssertEqual($0 as? InstallMover.Failure, .anotherApp("Slack.app"))
        }
        XCTAssertThrowsError(try InstallMover.copy(source, to: other, isRunning: { _ in true })) {
            XCTAssertEqual($0 as? InstallMover.Failure, .anotherApp("Slack.app"), "An open Slack isn't called another Aere")
        }
        XCTAssertEqual(InstallMover.bundleIdentifier(at: other), "com.tinyspeck.slackmacgap", "Left as it was")
        // An older Aere (same identifier) is still replaced, but not one that was opened while the new one was copied.
        let older = try app("Applications/Aere Browser.app", id: "com.sanskarthapa.Aere-Browser")
        var asked = 0
        XCTAssertThrowsError(try InstallMover.copy(source, to: older, isRunning: { _ in asked += 1; return asked > 1 },
                                                   trash: { _ in XCTFail("An open Aere is never trashed") })) {
            XCTAssertEqual($0 as? InstallMover.Failure, .inUse)
        }
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: older.deletingLastPathComponent().path).sorted(), ["Aere Browser.app", "Slack.app"])
        var trashed: [URL] = []
        try InstallMover.copy(source, to: older, trash: { trashed.append($0); try fileManager.removeItem(at: $0) })
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["Aere Browser.app"])
    }

    func testHandOverScriptTakesItsPathsAsArguments() {
        let script = InstallMover.handOverScript
        XCTAssertTrue(script.contains("\"$1\"") && script.contains("\"$2\"") && script.contains("\"$3\""))
        XCTAssertTrue(script.contains(InstallMover.installedArgument))
        XCTAssertFalse(script.contains("/Volumes"), "No path is written into the script")
    }
}

/// Refuses to put the new app in its place.
private nonisolated final class RefusingFileManager: FileManager, @unchecked Sendable {
    override func moveItem(at source: URL, to destination: URL) throws {
        if source.lastPathComponent.contains("aere-moving") { throw CocoaError(.fileWriteUnknown) }
        try super.moveItem(at: source, to: destination)
    }
}
