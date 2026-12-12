@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Shared web-extension fixtures for the M7 suites (the M6 smoke class keeps its own private copies).
extension AereE2ETestCase {
    /// A fresh scratch folder under the temporary directory; the caller deletes it.
    func makeScratchDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-\(label)-\(UUID().uuidString)",
                                                                                isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The MV3 manifest of the test extensions: `tabs`, an action popup and a content script on the fixture hosts.
    func testExtensionManifest(name: String) -> String {
        """
        {
          "manifest_version": 3,
          "name": "\(name)",
          "version": "1.0",
          "permissions": ["tabs"],
          "action": { "default_popup": "popup.html", "default_title": "\(name)" },
          "content_scripts": [{
            "matches": ["http://127.0.0.1/*", "http://localhost/*"],
            "js": ["content.js"],
            "run_at": "document_end"
          }]
        }
        """
    }

    /// The test extensions' popup script: writes the active tab's title (from `tabs.query`) into `#tab-title`.
    static let testExtensionPopupJS = """
    const api = globalThis.browser || globalThis.chrome;
    api.tabs.query({ active: true, currentWindow: true }).then((tabs) => {
      document.getElementById('tab-title').textContent = tabs.length ? String(tabs[0].title) : 'none';
    }).catch((error) => {
      document.getElementById('tab-title').textContent = 'error: ' + error.message;
    });
    """

    /// The MV3 manifest/scripts used by `writeTestExtension`: a content script that sets `data-<key>` on <html>
    /// and an action popup that writes the active tab's title into `#tab-title`.
    func testExtensionFiles(name: String, key: String, popupBody: String? = nil) -> [String: String] {
        let manifest = testExtensionManifest(name: name)
        let content = """
        document.documentElement.dataset.\(key) = 'yes';
        """
        let popup = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body style="font: 14px sans-serif; margin: 12px">\(popupBody ?? "<h3>\(name)</h3>")<div id="tab-title">pending</div>
        <script src="popup.js"></script></body></html>
        """
        let popupJS = Self.testExtensionPopupJS
        return ["manifest.json": manifest, "content.js": content, "popup.html": popup, "popup.js": popupJS]
    }

    func writeTestExtension(in scratch: URL, name: String, key: String, popupBody: String? = nil,
                            extraFiles: [String: Data] = [:]) throws -> URL {
        let folder = scratch.appendingPathComponent("\(key)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (file, text) in testExtensionFiles(name: name, key: key, popupBody: popupBody) {
            try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        for (file, data) in extraFiles { try data.write(to: folder.appendingPathComponent(file)) }
        return folder
    }

    /// `ditto -c -k <folder> <folder>.zip` (contents at the archive's root).
    func dittoZip(_ folder: URL) throws -> URL {
        let archive = folder.appendingPathExtension("zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return archive
    }

    var extensionManager: ExtensionManager {
        get throws { try XCTUnwrap(AereAppController.shared.contentServices?.extensions) }
    }

    /// Opens the Extensions card and presses Load with `source` as the picked file.
    func installExtension(_ source: URL, in browser: BrowserWindowController) throws {
        let manager = try extensionManager
        manager.sourceResponder = { source }
        let window = try mainWindow(of: browser)
        if driver.findView(identifier: "aere.extensionsManager", in: window) == nil {
            try runCommand("extensions", in: browser)
        }
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionsManager", in: window), "The Extensions card opens")
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionLoadButton", in: window))
    }

    func answerExtensionPermission(allow: Bool, in window: NSWindow) async {
        let shown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(shown, "The permission card appears")
        XCTAssertTrue(driver.pressElement(identifier: allow ? "aere.extensionPermissionAllow" : "aere.extensionPermissionDeny",
                                          in: window))
    }

    func waitForExtensionsIdle() async throws {
        let manager = try extensionManager
        let idle = await waitUntil(timeout: 10) { manager.isIdle }
        XCTAssertTrue(idle, "Installs and loads finish")
    }

    func extensionRecord(named name: String) throws -> ExtensionRecord {
        try XCTUnwrap(AereAppController.shared.workspace?.extensions.records.first { $0.name == name }, "No extension \(name)")
    }

    /// Installs (allowing permissions) and returns the record.
    @discardableResult
    func installAndAllow(_ source: URL, named name: String, in browser: BrowserWindowController) async throws -> ExtensionRecord {
        let window = try mainWindow(of: browser)
        try installExtension(source, in: browser)
        await answerExtensionPermission(allow: true, in: window)
        try await waitForExtensionsIdle()
        browser.dismissOverlay()
        return try extensionRecord(named: name)
    }

    /// Presses the toolbar button and waits for the popup card to host a web view.
    func openExtensionPopup(_ id: UUID, in window: NSWindow) async throws -> ExtensionPopupCard {
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(id.uuidString)", in: window))
        let shown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.extensionPopup", in: window) != nil }
        XCTAssertTrue(shown, "The popup card opens")
        return try XCTUnwrap(driver.findView(identifier: "aere.extensionPopup", in: window) as? ExtensionPopupCard)
    }
}

extension AereE2ETestCase {
    /// Like `saveSnapshot(window:_:)`, but with each visible web view's pixels taken by `takeSnapshot` (an
    /// in-process `cacheDisplay` doesn't reliably capture WebKit's remote layers: a page can come out blank). Each
    /// web view gets an image view stacked right above it while the window is captured, so overlays drawn above
    /// the page stay on top. Lesson #63.
    func saveComposedSnapshot(window: NSWindow, _ name: String) async {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        var webViews: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView {
                if !web.isHiddenOrHasHiddenAncestor, web.bounds.width > 1, web.bounds.height > 1 { webViews.append(web) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(content)
        var stand: [NSView] = []
        for web in webViews {
            guard let superview = web.superview, let image = await snapshotImage(of: web) else { continue }
            let imageView = NSImageView(frame: web.frame)
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            superview.addSubview(imageView, positioned: .above, relativeTo: web)
            stand.append(imageView)
        }
        saveSnapshot(window: window, name)
        stand.forEach { $0.removeFromSuperview() }
    }

    /// `takeSnapshot`, giving up after `timeout`: a page blocked in a JavaScript dialog never paints, and the
    /// async API would then wait forever.
    func snapshotImage(of web: WKWebView, timeout: TimeInterval = 1.5) async -> NSImage? {
        await withCheckedContinuation { continuation in
            var finished = false
            web.takeSnapshot(with: WKSnapshotConfiguration()) { image, _ in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: image)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                MainActor.assumeIsolated {
                    guard !finished else { return }
                    finished = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
