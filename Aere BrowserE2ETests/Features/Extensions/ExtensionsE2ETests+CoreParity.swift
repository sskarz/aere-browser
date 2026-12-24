@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension ExtensionsE2ETests {
    // MARK: Helpers

    private func coreParity_writeExtension(in scratch: URL, files: [String: String]) throws -> URL {
        let folder = scratch.appendingPathComponent("ext-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, content) in files {
            let fileURL = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return folder
    }

    private func coreParity_loadBackground(of id: UUID) async throws -> WKWebExtensionContext {
        let context = try XCTUnwrap(try extensionManager.context(for: id))
        let loaded: Bool = await withCheckedContinuation { continuation in
            context.loadBackgroundContent { error in continuation.resume(returning: error == nil) }
        }
        XCTAssertTrue(loaded, "Background service worker loaded")
        return context
    }

    private func coreParity_closeExtraWindows(keeping primary: BrowserWindowController) {
        for controller in AereAppController.shared.browserControllers where controller !== primary {
            controller.window?.close()
        }
    }

    private func coreParity_evalAsync(_ body: String, in webView: WKWebView) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    // MARK: Tests

    func testCoreParity_OptionsPageAndExtensionURLTabs() async throws {
        let scratch = try makeScratchDirectory("core-parity-options")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let primaryWindow = try mainWindow(of: browser)
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Options Parity",
          "version": "1.0",
          "permissions": ["tabs", "storage"],
          "options_ui": { "page": "options.html", "open_in_tab": true },
          "action": { "default_title": "Options Parity" },
          "background": { "service_worker": "background.js" }
        }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        api.action.onClicked.addListener(async () => {
          await api.runtime.openOptionsPage();
        });
        """
        let optionsHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Parity Options</title></head>
        <body><div id="status">pending</div><script src="options.js"></script></body></html>
        """
        let optionsJS = """
        const api = globalThis.browser || globalThis.chrome;
        (async () => {
          try {
            await api.storage.local.set({ parityKey: 'from-options' });
            const stored = await api.storage.local.get('parityKey');
            const tabs = await api.tabs.query({ active: true, currentWindow: true });
            document.getElementById('status').textContent =
              'ok:' + stored.parityKey + ':' + (tabs.length > 0 ? tabs[0].url : 'none');
          } catch (err) {
            document.getElementById('status').textContent = 'error:' + err.message;
          }
        })();
        """
        let pageHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Extension Page</title></head>
        <body><div id="page-status">pending</div><script src="page.js"></script></body></html>
        """
        let pageJS = """
        const api = globalThis.browser || globalThis.chrome;
        (async () => {
          try {
            const stored = await api.storage.local.get('parityKey');
            document.getElementById('page-status').textContent =
              'id=' + api.runtime.id + ';val=' + stored.parityKey;
          } catch (err) {
            document.getElementById('page-status').textContent = 'error:' + err.message;
          }
        })();
        """

        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "background.js": background,
            "options.html": optionsHTML,
            "options.js": optionsJS,
            "page.html": pageHTML,
            "page.js": pageJS,
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Options Parity", in: browser)
        let context = try await coreParity_loadBackground(of: record.id)
        let manager = try extensionManager

        let optionsURL = try XCTUnwrap(context.optionsPageURL, "Context resolves optionsPageURL")
        XCTAssertNotNil(manager.extensionWebViewConfiguration(for: optionsURL, profile: browser.currentProfile!.tabProfile))
        XCTAssertNil(manager.extensionWebViewConfiguration(for: URL(string: "webkit-extension://unknown-host/options.html")!,
                                                         profile: browser.currentProfile!.tabProfile))
        XCTAssertNil(manager.extensionWebViewConfiguration(for: URL(string: "https://example.com/")!,
                                                         profile: browser.currentProfile!.tabProfile))

        // Trigger chrome.runtime.openOptionsPage() via action.onClicked.
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(record.id.uuidString)", in: primaryWindow))
        let optionsOpened = await waitUntil(timeout: 10) {
            browser.extensionTabs.contains { $0.state.url?.absoluteString == optionsURL.absoluteString }
        }
        XCTAssertTrue(optionsOpened, "openOptionsPage() opened an options tab")
        let optionsTab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == optionsURL.absoluteString })
        XCTAssertTrue(browser.selectedTab === optionsTab, "Options tab becomes active")

        var optionsStatus: String?
        let optionsRendered = await waitUntilAsync(timeout: 10) {
            guard let wv = optionsTab.webView else { return false }
            optionsStatus = try? await self.driver.evaluateJavaScript("document.getElementById('status')?.textContent", in: wv) as? String
            return optionsStatus?.hasPrefix("ok:from-options:") == true
        }
        XCTAssertTrue(optionsRendered, "Options page ran chrome.storage and chrome.tabs APIs (got: \(optionsStatus ?? "nil"))")

        // Open a chrome.runtime.getURL("page.html") tab via chrome.tabs.create from the options tab.
        let optionsWV = try XCTUnwrap(optionsTab.webView)
        let pageURLString = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const url = api.runtime.getURL('page.html');
        await api.tabs.create({ url, active: true });
        return url;
        """, in: optionsWV) as? String
        let expectedPageURL = try XCTUnwrap(pageURLString)
        let pageOpened = await waitUntil(timeout: 10) {
            browser.extensionTabs.contains { $0.state.url?.absoluteString == expectedPageURL }
        }
        XCTAssertTrue(pageOpened, "tabs.create with chrome.runtime.getURL opened extension tab")
        let pageTab = try XCTUnwrap(browser.extensionTabs.first { $0.state.url?.absoluteString == expectedPageURL })

        var pageStatus: String?
        let pageRendered = await waitUntilAsync(timeout: 10) {
            guard let wv = pageTab.webView else { return false }
            pageStatus = try? await self.driver.evaluateJavaScript("document.getElementById('page-status')?.textContent", in: wv) as? String
            return pageStatus?.contains("val=from-options") == true
        }
        XCTAssertTrue(pageRendered, "Extension page read storage written by options page (got: \(pageStatus ?? "nil"))")
    }

    func testCoreParity_WindowsCreateAndFocus() async throws {
        let scratch = try makeScratchDirectory("core-parity-windows")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Windows Parity",
          "version": "1.0",
          "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "options_ui": { "page": "control.html", "open_in_tab": true },
          "background": { "service_worker": "background.js" }
        }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        api.windows.onCreated.addListener(async (win) => {
          await api.storage.local?.set?.({ lastCreatedId: win.id }).catch(() => {});
        });
        """
        let controlHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Control</title></head><body>Control</body></html>
        """

        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "background.js": background,
            "control.html": controlHTML,
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Windows Parity", in: browser)
        let context = try await coreParity_loadBackground(of: record.id)

        let controlURL = try XCTUnwrap(context.optionsPageURL)
        let controlTab = browser.openTab(url: controlURL)
        let controlLoaded = await waitForLoad(of: controlTab, title: "Control")
        XCTAssertTrue(controlLoaded)
        let controlWV = try webView(of: controlTab)

        let targetURL = fixtureURL("/page-a").absoluteString
        let initialCount = AereAppController.shared.browserControllers.count

        // Create a new normal window with explicit dimensions and URL.
        let createInfo = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const created = await api.windows.create({ url: '\(targetURL)', width: 720, height: 520, focused: true });
        const all = await api.windows.getAll({ populate: true });
        return { createdId: created.id, count: all.length, tabCount: created.tabs ? created.tabs.length : 0 };
        """, in: controlWV) as? [String: Any]
        XCTAssertEqual(AereAppController.shared.browserControllers.count, initialCount + 1, "windows.create opened a real BrowserWindowController")
        XCTAssertGreaterThanOrEqual(createInfo?["count"] as? Int ?? 0, 2, "windows.getAll sees both windows")
        XCTAssertGreaterThanOrEqual(createInfo?["tabCount"] as? Int ?? 0, 1)

        let newBrowser = try XCTUnwrap(AereAppController.shared.browserControllers.first { $0 !== browser })
        let newNSWindow = try XCTUnwrap(newBrowser.window)
        XCTAssertEqual(newNSWindow.frame.width, 720, accuracy: 2)
        XCTAssertEqual(newNSWindow.frame.height, 520, accuracy: 2)

        let loadedNewTab = await waitUntil(timeout: 10) {
            newBrowser.extensionTabs.contains { $0.state.url?.absoluteString == targetURL && $0.state.title == "Page A" }
        }
        XCTAssertTrue(loadedNewTab, "Created window loaded the requested URL")

        // Focus existing window via chrome.windows.update(..., { focused: true }).
        let createdWinID = try XCTUnwrap(createInfo?["createdId"] as? Int)
        let focusResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const updated = await api.windows.update(\(createdWinID), { focused: true });
        return updated.id;
        """, in: controlWV) as? Int
        XCTAssertEqual(focusResult, createdWinID)

        // Private window access: denied without private permission, allowed when allowed in private windows.
        let privateDenied = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          await api.windows.create({ url: '\(targetURL)', incognito: true });
          return 'allowed';
        } catch (err) {
          return 'denied:' + err.message;
        }
        """, in: controlWV) as? String
        XCTAssertTrue(privateDenied?.hasPrefix("denied:") == true, "Private window denied without private access: \(privateDenied ?? "nil")")

        // Allow in private windows and open from a private context.
        try workspace.extensions.setAllowsPrivate(record.id, true)
        let manager = try extensionManager
        let incognitoControl = AereAppController.shared.openIncognitoWindow()
        _ = incognitoControl.openTab(url: fixtureURL("/page-a"))
        let privateReady = await waitUntil(timeout: 10) {
            manager.isIdle && manager.isLoadedPrivately(record.id)
        }
        XCTAssertTrue(privateReady)
        let privateContext = try XCTUnwrap(manager.privateContexts[record.id])
        let privateControlTab = incognitoControl.openTab(url: try XCTUnwrap(privateContext.optionsPageURL))
        let privateControlLoaded = await waitForLoad(of: privateControlTab, title: "Control")
        XCTAssertTrue(privateControlLoaded)
        let privateWV = try webView(of: privateControlTab)

        let privateWinResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const win = await api.windows.create({ url: '\(targetURL)', incognito: true });
        return { id: win.id, incognito: win.incognito };
        """, in: privateWV) as? [String: Any]
        XCTAssertEqual(privateWinResult?["incognito"] as? Bool, true)
        let incognitoWindows = AereAppController.shared.browserControllers.filter(\.isIncognito)
        XCTAssertEqual(incognitoWindows.count, 2, "windows.create({ incognito: true }) opened an incognito window")
    }

    func testCoreParity_CommandsAndContextMenus() async throws {
        let scratch = try makeScratchDirectory("core-parity-commands-menus")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let primaryWindow = try mainWindow(of: browser)
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Commands Menus Parity",
          "version": "1.0",
          "permissions": ["contextMenus", "tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "action": { "default_title": "idle" },
          "commands": {
            "ping-cmd": {
              "suggested_key": { "default": "Alt+Shift+Y", "mac": "Alt+Shift+Y" },
              "description": "Ping command"
            }
          },
          "background": { "service_worker": "background.js" }
        }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        let events = [];
        async function record(entry) {
          events.push(entry);
          await api.action.setTitle({ title: 'events:' + events.join('|') });
        }
        (async () => {
          try {
            await api.contextMenus.removeAll();
            api.contextMenus.create({ id: 'aere-parity-menu', title: 'Parity Menu Item', contexts: ['all'] });
          } catch (err) {
            await record('menuerr:' + err.message);
          }
        })();
        api.contextMenus.onClicked.addListener((info, tab) => {
          record('menu:' + info.menuItemId + ':' + (tab?.url || ''));
        });
        api.commands.onCommand.addListener((command) => {
          record('cmd:' + command);
        });
        """

        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "background.js": background,
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Commands Menus Parity", in: browser)
        let context = try await coreParity_loadBackground(of: record.id)
        let manager = try extensionManager

        let tab = browser.openTab(url: fixtureURL("/page-a"))
        let tabLoaded = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(tabLoaded)
        let wkTab = try XCTUnwrap(tab as? WebKitTab)

        // 1. Context menu items appear via extensionMenuItems(for:) & decorateContextMenu, and fire onClicked.
        let menuItemsReady = await waitUntil(timeout: 10) {
            manager.extensionMenuItems(for: wkTab).contains { $0.title == "Parity Menu Item" }
        }
        XCTAssertTrue(menuItemsReady, "extensionMenuItems(for:) returns the registered context menu item (errors: \(context.errors))")

        let menu = NSMenu()
        wkTab.decorateContextMenu(menu)
        menu.update()
        let menuIdx = try XCTUnwrap(menu.items.firstIndex { $0.title == "Parity Menu Item" })
        menu.performActionForItem(at: menuIdx)

        let menuFired = await waitUntil(timeout: 10) {
            let tip = (self.driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)",
                                              in: primaryWindow) as? ExtensionToolbarButton)?.toolTip ?? ""
            return tip.contains("menu:aere-parity-menu:") && tip.contains("/page-a")
        }
        XCTAssertTrue(menuFired, "Invoking the menu item fires chrome.contextMenus.onClicked")

        // 2. Commands dispatch via performCommand(for:in:).
        let command = try XCTUnwrap(context.commands.first { $0.id == "ping-cmd" })
        let key = command.activationKey ?? "y"
        let modifiers = command.modifierFlags
        let keyEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: primaryWindow.windowNumber,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: 16
        ))
        let unmatchedEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: primaryWindow.windowNumber,
            context: nil,
            characters: "z",
            charactersIgnoringModifiers: "z",
            isARepeat: false,
            keyCode: 6
        ))
        XCTAssertFalse(manager.performCommand(for: unmatchedEvent, in: browser))
        XCTAssertTrue(manager.performCommand(for: keyEvent, in: browser))

        let cmdFired = await waitUntil(timeout: 10) {
            let tip = (self.driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)",
                                              in: primaryWindow) as? ExtensionToolbarButton)?.toolTip ?? ""
            return tip.contains("cmd:ping-cmd")
        }
        XCTAssertTrue(cmdFired, "performCommand(for:in:) triggers chrome.commands.onCommand")

        // Also verify BrowserWindow.sendEvent routes through keyDownInterceptor -> contentServices.extensions (ExtensionManager.performCommand).
        primaryWindow.sendEvent(keyEvent)
        let windowCmdFired = await waitUntil(timeout: 10) {
            let tip = (self.driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)",
                                              in: primaryWindow) as? ExtensionToolbarButton)?.toolTip ?? ""
            return tip.components(separatedBy: "cmd:ping-cmd").count - 1 >= 2
        }
        XCTAssertTrue(windowCmdFired, "NSWindow.sendEvent routes extension command shortcut through keyDownInterceptor")
    }

    func testCoreParity_TabMethods() async throws {
        let scratch = try makeScratchDirectory("core-parity-tabs")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let workspace = try self.workspace
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Tabs Parity",
          "version": "1.0",
          "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "options_ui": { "page": "runner.html", "open_in_tab": true }
        }
        """
        let runnerHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Tabs Runner</title></head><body>Runner</body></html>
        """

        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "runner.html": runnerHTML,
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Tabs Parity", in: browser)
        let context = try XCTUnwrap(try extensionManager.context(for: record.id))

        let targetTab = browser.openTab(url: fixtureURL("/page-a"))
        let pageALoaded = await waitForLoad(of: targetTab, title: "Page A")
        XCTAssertTrue(pageALoaded)
        let wkTarget = try XCTUnwrap(targetTab as? WebKitTab)

        // pendingURL is nil when idle.
        XCTAssertNil(wkTarget.pendingURL(for: context))
        XCTAssertEqual(wkTarget.isPlayingAudio(for: context), wkTarget.state.isPlayingAudio)

        // Load /page-b so back/forward history exists; verify pendingURL while loading.
        wkTarget.load(fixtureURL("/page-b"))
        XCTAssertNotNil(wkTarget.pendingURL(for: context), "pendingURL is non-nil while loading")
        let pageBLoaded = await waitForLoad(of: targetTab, title: "Page B")
        XCTAssertTrue(pageBLoaded)
        XCTAssertNil(wkTarget.pendingURL(for: context), "pendingURL clears after load finishes")

        // Open the extension runner tab to drive chrome.tabs.* APIs.
        let runnerTab = browser.openTab(url: try XCTUnwrap(context.optionsPageURL))
        let runnerLoaded = await waitForLoad(of: runnerTab, title: "Tabs Runner")
        XCTAssertTrue(runnerLoaded)
        let runnerWV = try webView(of: runnerTab)

        let pageBURL = fixtureURL("/page-b").absoluteString
        let targetInfo = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const tabs = await api.tabs.query({ currentWindow: true });
        const found = tabs.find(t => t.url === '\(pageBURL)');
        return found ? found.id : null;
        """, in: runnerWV)
        let targetTabID = try XCTUnwrap(targetInfo as? Int, "Found target tab via chrome.tabs.query")

        // goBack / goForward
        _ = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.tabs.goBack(\(targetTabID));
        """, in: runnerWV)
        let wentBack = await waitForLoad(of: targetTab, title: "Page A")
        XCTAssertTrue(wentBack, "tabs.goBack navigated back to Page A")

        _ = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.tabs.goForward(\(targetTabID));
        """, in: runnerWV)
        let wentForward = await waitForLoad(of: targetTab, title: "Page B")
        XCTAssertTrue(wentForward, "tabs.goForward navigated forward to Page B")

        // pin / unpin
        let pinnedResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const updated = await api.tabs.update(\(targetTabID), { pinned: true });
        return updated.pinned;
        """, in: runnerWV) as? Bool
        XCTAssertEqual(pinnedResult, true)
        XCTAssertTrue(wkTarget.isPinned(for: context))
        XCTAssertEqual(workspace.items[wkTarget.id]?.section, .pinned)

        let unpinnedResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const updated = await api.tabs.update(\(targetTabID), { pinned: false });
        return updated.pinned;
        """, in: runnerWV) as? Bool
        XCTAssertEqual(unpinnedResult, false)
        XCTAssertFalse(wkTarget.isPinned(for: context))
        XCTAssertEqual(workspace.items[wkTarget.id]?.section, .today)

        // mute / unmute
        let mutedResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const updated = await api.tabs.update(\(targetTabID), { muted: true });
        return updated.mutedInfo?.muted;
        """, in: runnerWV) as? Bool
        XCTAssertEqual(mutedResult, true)
        XCTAssertTrue(wkTarget.isMuted(for: context))
        XCTAssertTrue(wkTarget.state.isAudioMuted)

        let unmutedResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const updated = await api.tabs.update(\(targetTabID), { muted: false });
        return updated.mutedInfo?.muted;
        """, in: runnerWV) as? Bool
        XCTAssertEqual(unmutedResult, false)
        XCTAssertFalse(wkTarget.isMuted(for: context))
        XCTAssertFalse(wkTarget.state.isAudioMuted)

        // zoomFactor
        let zoomResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.tabs.setZoom(\(targetTabID), 1.5);
        return await api.tabs.getZoom(\(targetTabID));
        """, in: runnerWV) as? Double
        XCTAssertEqual(try XCTUnwrap(zoomResult), 1.5, accuracy: 0.01)
        XCTAssertEqual(wkTarget.zoomFactor(for: context), 1.5, accuracy: 0.01)

        // duplicate & remove (close)
        let tabsBeforeDup = browser.extensionTabs.count
        let dupID = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const dup = await api.tabs.duplicate(\(targetTabID));
        return dup.id;
        """, in: runnerWV) as? Int
        let duplicatedTabID = try XCTUnwrap(dupID)
        XCTAssertEqual(browser.extensionTabs.count, tabsBeforeDup + 1, "tabs.duplicate added a tab")
        let dupTab = try XCTUnwrap(browser.extensionTabs.first { $0 !== wkTarget && $0.state.url == wkTarget.state.url })

        _ = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.tabs.remove(\(duplicatedTabID));
        """, in: runnerWV)
        let dupClosed = await waitUntil(timeout: 5) { dupTab.isClosed }
        XCTAssertTrue(dupClosed, "tabs.remove closed the duplicated tab")
    }

    func testCoreParity_AdversarialCrossProfileAndPrivateIsolation() async throws {
        let scratch = try makeScratchDirectory("core-parity-isolation")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let workspace = try self.workspace
        let manager = try extensionManager
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Isolation Parity",
          "version": "1.0",
          "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "options_ui": { "page": "options.html", "open_in_tab": true },
          "background": { "service_worker": "background.js" }
        }
        """
        let optionsHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Isolation Options</title></head>
        <body>Isolation</body></html>
        """
        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "options.html": optionsHTML,
            "background.js": "const api = globalThis.browser || globalThis.chrome;",
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Isolation Parity", in: browser)
        let contextA = try await coreParity_loadBackground(of: record.id)
        let optionsURL = try XCTUnwrap(contextA.optionsPageURL)
        let profileA = try XCTUnwrap(browser.currentProfile?.tabProfile)
        let controllerA = try XCTUnwrap(manager.controller(for: profileA))

        // Create Profile B + Space + window on Profile B, plus an incognito window.
        let profileBRecord = try workspace.createProfile(name: "Work")
        let spaceB = try workspace.createSpace(name: "Office", theme: .blue, profileID: profileBRecord.id)
        let profileB = profileBRecord.tabProfile
        let windowB = try XCTUnwrap(AereAppController.shared.openBrowserWindow(urls: []))
        windowB.switchToSpace(spaceB.id)
        let foreignTab = try XCTUnwrap(windowB.openTab(url: fixtureURL("/page-a")) as? WebKitTab)
        let foreignLoaded = await waitForLoad(of: foreignTab, title: "Page A")
        XCTAssertTrue(foreignLoaded)

        let incognitoWindow = AereAppController.shared.openIncognitoWindow()
        let incognitoTab = try XCTUnwrap(incognitoWindow.openTab(url: fixtureURL("/page-b")) as? WebKitTab)
        let incognitoLoaded = await waitForLoad(of: incognitoTab, title: "Page B")
        XCTAssertTrue(incognitoLoaded)
        let incognitoProfile = incognitoTab.profile

        // 1. extensionWebViewConfiguration isolation: Profile A only, never Profile B or non-allowed incognito or disabled.
        XCTAssertNotNil(manager.extensionWebViewConfiguration(for: optionsURL, profile: profileA))
        XCTAssertNil(manager.extensionWebViewConfiguration(for: optionsURL, profile: profileB))
        XCTAssertNil(manager.extensionWebViewConfiguration(for: optionsURL, profile: incognitoProfile))

        workspace.extensions.setEnabled(record.id, false)
        try await waitForExtensionsIdle()
        XCTAssertNil(manager.extensionWebViewConfiguration(for: optionsURL, profile: profileA),
                     "Disabled extension must return nil WebView configuration")

        workspace.extensions.setEnabled(record.id, true)
        try await waitForExtensionsIdle()
        let reloadedContextA = try XCTUnwrap(manager.context(for: record.id))
        let reloadedOptionsURL = try XCTUnwrap(reloadedContextA.optionsPageURL)
        XCTAssertNotNil(manager.extensionWebViewConfiguration(for: reloadedOptionsURL, profile: profileA))

        // 2. Window & tab boundary checks (openNewTabUsing / openNewWindowUsing / duplicate).
        XCTAssertTrue(manager.isWindow(browser, accessibleTo: controllerA))
        XCTAssertFalse(manager.isWindow(windowB, accessibleTo: controllerA),
                       "Profile B window must not be accessible to Profile A extension controller")
        XCTAssertFalse(manager.isWindow(incognitoWindow, accessibleTo: controllerA),
                       "Incognito window must not be accessible to persistent extension controller")
        XCTAssertFalse(manager.isTab(foreignTab, adoptableIntoProfile: profileA.id),
                       "Profile B tab must not be adoptable into Profile A window")
        XCTAssertFalse(manager.isTab(incognitoTab, adoptableIntoProfile: profileA.id),
                       "Incognito tab must not be adoptable into Profile A window")
        XCTAssertFalse(manager.isWindow(windowB, accessibleToProfile: profileA))
        XCTAssertFalse(manager.isWindow(incognitoWindow, accessibleToProfile: profileA))

        // Open options tab in Profile A to drive chrome.tabs / chrome.windows APIs.
        let optionsTab = browser.openTab(url: reloadedOptionsURL)
        let optionsLoaded = await waitForLoad(of: optionsTab, title: "Isolation Options")
        XCTAssertTrue(optionsLoaded)
        let optionsWV = try webView(of: optionsTab)

        // Attempt cross-profile tab adoption via chrome.windows.create({ tabId }) if WebKit assigns an id,
        // and verify Profile B's tab cannot be seen or stolen by Profile A.
        let visibleTabURLsInA = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const tabs = await api.tabs.query({});
        return tabs.map(t => t.url);
        """, in: optionsWV) as? [String] ?? []
        XCTAssertFalse(visibleTabURLsInA.contains(fixtureURL("/page-a").absoluteString),
                       "Profile A extension must not see Profile B's /page-a tab")
        XCTAssertFalse(visibleTabURLsInA.contains(fixtureURL("/page-b").absoluteString),
                       "Profile A extension must not see Incognito's /page-b tab")

        // 3. chrome.windows.create({ incognito: true }) rejected when allowsPrivate == false.
        let incognitoBefore = AereAppController.shared.browserControllers.filter(\.isIncognito).count
        let deniedResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          await api.windows.create({ url: '\(fixtureURL("/page-a").absoluteString)', incognito: true });
          return 'allowed';
        } catch (err) {
          return 'denied:' + err.message;
        }
        """, in: optionsWV) as? String
        XCTAssertTrue(deniedResult?.hasPrefix("denied:") == true, "Expected rejection when allowsPrivate == false, got: \(deniedResult ?? "nil")")
        XCTAssertEqual(AereAppController.shared.browserControllers.filter(\.isIncognito).count, incognitoBefore)

        // 4. Enable allowsPrivate: private WebView config now resolves, and windows.create({ incognito: true }) succeeds.
        workspace.extensions.setAllowsPrivate(record.id, true)
        let privateLoaded = await waitUntil(timeout: 10) {
            manager.isIdle && manager.isLoadedPrivately(record.id)
        }
        XCTAssertTrue(privateLoaded)
        let privateContext = try XCTUnwrap(manager.privateContexts[record.id])
        let privateOptionsURL = try XCTUnwrap(privateContext.optionsPageURL)
        XCTAssertNotNil(manager.extensionWebViewConfiguration(for: privateOptionsURL, profile: incognitoProfile))

        let privateController = try XCTUnwrap(manager.privateController)
        XCTAssertTrue(manager.isWindow(incognitoWindow, accessibleTo: privateController))
        XCTAssertFalse(manager.isWindow(browser, accessibleTo: privateController),
                       "Persistent window must not be accessible to private extension controller")
        XCTAssertFalse(manager.isWindow(windowB, accessibleTo: privateController),
                       "Profile B window must not be accessible to private extension controller")

        // From persistent context (which intentionally keeps hasAccessToPrivateData == false),
        // windows.create({ incognito: true }) still rejects cleanly without leaking an incognito window.
        let incognitoBeforePersistentAttempt = AereAppController.shared.browserControllers.filter(\.isIncognito).count
        let persistentAllowsPrivate = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        try {
          const win = await api.windows.create({ url: '\(fixtureURL("/page-a").absoluteString)', incognito: true });
          return 'ok:' + Boolean(win && win.incognito);
        } catch (err) {
          return 'err:' + err.message;
        }
        """, in: optionsWV) as? String
        XCTAssertTrue(persistentAllowsPrivate?.hasPrefix("err:") == true,
                      "Persistent context without private data access must reject incognito window creation (got: \(persistentAllowsPrivate ?? "nil"))")
        XCTAssertEqual(AereAppController.shared.browserControllers.filter(\.isIncognito).count, incognitoBeforePersistentAttempt)

        // From private context (hasAccessToPrivateData == true and allowsPrivate == true), windows.create({ incognito: true }) succeeds.
        let privateOptionsTab = incognitoWindow.openTab(url: privateOptionsURL)
        let privateOptionsLoaded = await waitForLoad(of: privateOptionsTab, title: "Isolation Options")
        XCTAssertTrue(privateOptionsLoaded)
        let privateOptionsWV = try webView(of: privateOptionsTab)
        let privateCreateResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const win = await api.windows.create({ url: '\(fixtureURL("/page-a").absoluteString)', incognito: true });
        return { id: win.id, incognito: win.incognito };
        """, in: privateOptionsWV) as? [String: Any]
        XCTAssertEqual(privateCreateResult?["incognito"] as? Bool, true)
        // Confirm foreign tab remained in Profile B untouched.
        XCTAssertEqual(workspace.items[foreignTab.id]?.profileID, profileBRecord.id)
        XCTAssertEqual(workspace.items[foreignTab.id]?.spaceID, spaceB.id)
    }

    func testCoreParity_AdversarialBoundsInputsAndTabEdgeCases() async throws {
        let scratch = try makeScratchDirectory("core-parity-bounds")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let workspace = try self.workspace
        let manager = try extensionManager
        defer { coreParity_closeExtraWindows(keeping: browser) }

        // 1. Extension with NO options_page / options_ui.
        let noOptManifest = """
        {
          "manifest_version": 3,
          "name": "No Options Ext",
          "version": "1.0",
          "permissions": ["tabs"],
          "action": { "default_title": "idle" },
          "background": { "service_worker": "background.js" }
        }
        """
        let noOptBG = """
        const api = globalThis.browser || globalThis.chrome;
        api.action.onClicked.addListener(async () => {
          try {
            await api.runtime.openOptionsPage();
            await api.action.setTitle({ title: 'unexpected-ok' });
          } catch (err) {
            await api.action.setTitle({ title: 'no-options-err:' + err.message });
          }
        });
        """
        let noOptFolder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": noOptManifest,
            "background.js": noOptBG,
        ])
        let noOptRecord = try await installAndAllow(try dittoZip(noOptFolder), named: "No Options Ext", in: browser)
        let noOptContext = try await coreParity_loadBackground(of: noOptRecord.id)
        XCTAssertNil(noOptContext.optionsPageURL)

        let tabsBeforeNoOpt = browser.extensionTabs.count
        let primaryWindow = try mainWindow(of: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionAction.\(noOptRecord.id.uuidString)", in: primaryWindow))
        let openOptionsFailedCleanly = await waitUntil(timeout: 10) {
            let tip = (self.driver.findView(identifier: "aere.extensionAction.\(noOptRecord.id.uuidString)",
                                              in: primaryWindow) as? ExtensionToolbarButton)?.toolTip ?? ""
            return tip.hasPrefix("no-options-err:")
        }
        XCTAssertTrue(openOptionsFailedCleanly, "openOptionsPage() without options_page fails cleanly")
        XCTAssertEqual(browser.extensionTabs.count, tabsBeforeNoOpt, "No blank tab opened when extension has no options page")

        // 2. Hostile window frames & clamping.
        let testScreen = primaryWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = testScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fallback = NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 900, height: 640)
        let minSize = NSSize(width: 560, height: 420)

        let extremeFrame = ExtensionManager.clampedWindowFrame(
            CGRect(x: -99999, y: -99999, width: 99999, height: 1),
            fallback: fallback,
            minSize: minSize,
            screen: testScreen
        )
        XCTAssertGreaterThanOrEqual(extremeFrame.minX, visible.minX - 1)
        XCTAssertGreaterThanOrEqual(extremeFrame.minY, visible.minY - 1)
        XCTAssertLessThanOrEqual(extremeFrame.width, visible.width + 1)
        XCTAssertGreaterThanOrEqual(extremeFrame.height, minSize.height)

        let nanFrame = ExtensionManager.clampedWindowFrame(
            CGRect(x: CGFloat.nan, y: CGFloat.infinity, width: -CGFloat.infinity, height: CGFloat.nan),
            fallback: fallback,
            minSize: minSize,
            screen: testScreen
        )
        XCTAssertTrue(nanFrame.origin.x.isFinite && nanFrame.origin.y.isFinite)
        XCTAssertTrue(nanFrame.size.width.isFinite && nanFrame.size.height.isFinite)
        XCTAssertGreaterThanOrEqual(nanFrame.size.width, minSize.width)
        XCTAssertGreaterThanOrEqual(nanFrame.size.height, minSize.height)

        // Install a runner extension for windows.create and tabs edge-case checks.
        let manifest = """
        {
          "manifest_version": 3,
          "name": "Bounds Runner",
          "version": "1.0",
          "permissions": ["tabs"],
          "host_permissions": ["http://127.0.0.1/*"],
          "options_ui": { "page": "runner.html", "open_in_tab": true }
        }
        """
        let runnerFolder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "runner.html": "<!doctype html><html><head><meta charset='utf-8'><title>Bounds Runner</title></head><body>ok</body></html>",
        ])
        let runnerRecord = try await installAndAllow(try dittoZip(runnerFolder), named: "Bounds Runner", in: browser)
        let runnerContext = try XCTUnwrap(manager.context(for: runnerRecord.id))
        let runnerTab = browser.openTab(url: try XCTUnwrap(runnerContext.optionsPageURL))
        let runnerLoaded = await waitForLoad(of: runnerTab, title: "Bounds Runner")
        XCTAssertTrue(runnerLoaded)
        let runnerWV = try webView(of: runnerTab)

        // Real JS windows.create with extreme bounds -> window stays on-screen and >= minSize.
        _ = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.windows.create({ url: '\(fixtureURL("/page-a").absoluteString)', left: -99999, top: -99999, width: 99999, height: 1 });
        """, in: runnerWV)
        let createdWin = try XCTUnwrap(AereAppController.shared.browserControllers.first { $0 !== browser })
        let createdNSWin = try XCTUnwrap(createdWin.window)
        let createdScreenVisible = (createdNSWin.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertGreaterThanOrEqual(createdNSWin.frame.height, createdNSWin.minSize.height)
        XCTAssertLessThanOrEqual(createdNSWin.frame.width, createdScreenVisible.width + 2)
        XCTAssertGreaterThanOrEqual(createdNSWin.frame.minX, createdScreenVisible.minX - 2)
        XCTAssertGreaterThanOrEqual(createdNSWin.frame.minY, createdScreenVisible.minY - 2)

        // 3. setZoomFactor edge cases: NaN, Infinity, -1, 0, extreme positive.
        let targetTab = browser.openTab(url: fixtureURL("/page-a"))
        let targetLoaded = await waitForLoad(of: targetTab, title: "Page A")
        XCTAssertTrue(targetLoaded)
        let wkTarget = try XCTUnwrap(targetTab as? WebKitTab)

        func setZoomDirect(_ value: Double) async -> (Double, (any Error)?) {
            await withCheckedContinuation { cont in
                wkTarget.setZoomFactor(value, for: runnerContext) { err in
                    cont.resume(returning: (wkTarget.pageZoom, err))
                }
            }
        }
        let (_, okSet) = await setZoomDirect(1.25)
        XCTAssertNil(okSet)
        XCTAssertEqual(wkTarget.pageZoom, 1.25, accuracy: 0.001)

        for badZoom in [Double.nan, Double.infinity, -Double.infinity, -0.5] {
            let (zoomAfter, err) = await setZoomDirect(badZoom)
            XCTAssertNotNil(err, "Bad zoom \(badZoom) must return an error")
            XCTAssertEqual(zoomAfter, 1.25, accuracy: 0.001, "Bad zoom \(badZoom) must not mutate pageZoom")
        }

        let (resetZoom, resetErr) = await setZoomDirect(0)
        XCTAssertNil(resetErr)
        XCTAssertEqual(resetZoom, 1.0, accuracy: 0.001, "Zoom 0 resets to 1.0")

        let (maxZoom, maxErr) = await setZoomDirect(500.0)
        XCTAssertNil(maxErr)
        XCTAssertEqual(maxZoom, 5.0, accuracy: 0.001)

        let (minZoom, minErr) = await setZoomDirect(0.01)
        XCTAssertNil(minErr)
        XCTAssertEqual(minZoom, 0.25, accuracy: 0.001)

        // JS chrome.tabs.setZoom(id, 0) resets zoom cleanly.
        let pageAURL = fixtureURL("/page-a").absoluteString
        let rawTabID = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const tabs = await api.tabs.query({ currentWindow: true });
        return tabs.find(t => t.url === '\(pageAURL)')?.id ?? null;
        """, in: runnerWV) as? Int
        let targetTabID = try XCTUnwrap(rawTabID)
        let jsResetZoom = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        await api.tabs.setZoom(\(targetTabID), 0);
        return await api.tabs.getZoom(\(targetTabID));
        """, in: runnerWV) as? Double
        XCTAssertEqual(try XCTUnwrap(jsResetZoom), 1.0, accuracy: 0.01)

        // 4. duplicate with out-of-range index (9999 and negative), and setPinned edge cases.
        let dupHighResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const dup = await api.tabs.duplicate(\(targetTabID), { index: 9999 });
        return dup.id;
        """, in: runnerWV) as? Int
        XCTAssertNotNil(dupHighResult)

        // Direct setPinned on already-pinned tab & rapid toggle & Favorite tab.
        func setPinnedDirect(_ pinned: Bool, on tab: WebKitTab) async -> (any Error)? {
            await withCheckedContinuation { cont in
                tab.setPinned(pinned, for: runnerContext) { err in cont.resume(returning: err) }
            }
        }
        let pinErr1 = await setPinnedDirect(true, on: wkTarget)
        XCTAssertNil(pinErr1)
        XCTAssertTrue(wkTarget.isPinned(for: runnerContext))
        let pinErr2 = await setPinnedDirect(true, on: wkTarget)
        XCTAssertNil(pinErr2)
        XCTAssertTrue(wkTarget.isPinned(for: runnerContext))
        let unpinErr1 = await setPinnedDirect(false, on: wkTarget)
        XCTAssertNil(unpinErr1)
        let pinErr3 = await setPinnedDirect(true, on: wkTarget)
        XCTAssertNil(pinErr3)
        let unpinErr2 = await setPinnedDirect(false, on: wkTarget)
        XCTAssertNil(unpinErr2)
        XCTAssertFalse(wkTarget.isPinned(for: runnerContext))

        // Favorite tab must NOT become pinned and must NOT emit a spurious pinned property change.
        workspace.addToFavorites(wkTarget.id)
        // `sentEvents` holds every tab's events: the duplicate from step 4 has to be done loading.
        let settled = await waitUntil(timeout: 8) { browser.extensionTabs.allSatisfy { !$0.state.isLoading } }
        XCTAssertTrue(settled, "every tab is done loading")
        try await Task.sleep(for: .milliseconds(50))
        let eventsBeforeFavPin = manager.sentEvents.count
        let favPinErr = await setPinnedDirect(true, on: wkTarget)
        XCTAssertNil(favPinErr)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(wkTarget.isPinned(for: runnerContext))
        XCTAssertEqual(workspace.items[wkTarget.id]?.section, .favorite)
        let newEventsAfterFavPin = manager.sentEvents.dropFirst(eventsBeforeFavPin)
        XCTAssertFalse(newEventsAfterFavPin.contains("tabProperties"),
                       "Failed pin on a Favorite tab must not emit tabProperties")

        // 5. Closing the last tab in a secondary window + closing/duplicating an already-closed tab.
        let soloProfile = try workspace.createProfile(name: "SoloProfile")
        let soloSpace = try workspace.createSpace(name: "SoloSpace", theme: .paper, profileID: soloProfile.id)
        let soloWindow = try XCTUnwrap(AereAppController.shared.openBrowserWindow(urls: []))
        soloWindow.switchToSpace(soloSpace.id)
        let soloTab = try XCTUnwrap(soloWindow.openTab(url: fixtureURL("/page-b")) as? WebKitTab)
        let soloLoaded = await waitForLoad(of: soloTab, title: "Page B")
        XCTAssertTrue(soloLoaded)
        XCTAssertEqual(soloWindow.extensionTabs.count, 1)

        await withCheckedContinuation { cont in
            soloTab.close(for: runnerContext) { _ in cont.resume() }
        }
        XCTAssertTrue(soloTab.isClosed, "Last tab in window closed cleanly")
        XCTAssertEqual(soloWindow.extensionTabs.count, 0)
        await withCheckedContinuation { cont in
            soloTab.close(for: runnerContext) { _ in cont.resume() }
        }
        XCTAssertTrue(soloTab.isClosed, "Double close on already-closed tab is a safe no-op")

        // Negative index on duplicate works cleanly via Workspace clamping.
        let dupNegResult = try await coreParity_evalAsync("""
        const api = globalThis.browser || globalThis.chrome;
        const dup = await api.tabs.duplicate(\(targetTabID), { index: -50 });
        return dup.id;
        """, in: runnerWV) as? Int
        XCTAssertNotNil(dupNegResult)
    }

    func testCoreParity_AdversarialCommandsIncognitoAndWebViewSwap() async throws {
        let scratch = try makeScratchDirectory("core-parity-cmd-swap")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let browser = try self.browser
        let primaryWindow = try mainWindow(of: browser)
        let workspace = try self.workspace
        let manager = try extensionManager
        defer { coreParity_closeExtraWindows(keeping: browser) }

        let manifest = """
        {
          "manifest_version": 3,
          "name": "Cmd Swap Parity",
          "version": "1.0",
          "permissions": ["tabs", "storage"],
          "host_permissions": ["http://127.0.0.1/*"],
          "options_ui": { "page": "options.html", "open_in_tab": true },
          "action": { "default_title": "idle" },
          "commands": {
            "ping-cmd": {
              "suggested_key": { "default": "Alt+Shift+Y", "mac": "Alt+Shift+Y" },
              "description": "Ping command"
            }
          },
          "background": { "service_worker": "background.js" }
        }
        """
        let background = """
        const api = globalThis.browser || globalThis.chrome;
        let count = 0;
        api.commands.onCommand.addListener(async (cmd) => {
          count += 1;
          await api.action.setTitle({ title: 'cmd:' + cmd + ':' + count });
        });
        """
        let optionsHTML = """
        <!doctype html><html><head><meta charset="utf-8"><title>Swap Options</title></head>
        <body><div id="swap-status">pending</div><script src="options.js"></script></body></html>
        """
        let optionsJS = """
        const api = globalThis.browser || globalThis.chrome;
        (async () => {
          try {
            await api.storage.local.set({ swapKey: 'swapped-ok' });
            const val = await api.storage.local.get('swapKey');
            document.getElementById('swap-status').textContent = 'ok:' + val.swapKey;
          } catch (err) {
            document.getElementById('swap-status').textContent = 'err:' + err.message;
          }
        })();
        """

        let folder = try coreParity_writeExtension(in: scratch, files: [
            "manifest.json": manifest,
            "background.js": background,
            "options.html": optionsHTML,
            "options.js": optionsJS,
        ])
        let record = try await installAndAllow(try dittoZip(folder), named: "Cmd Swap Parity", in: browser)
        let context = try await coreParity_loadBackground(of: record.id)

        // 1. performCommand edge cases: non-keyDown, empty profile, incognito isolation.
        let command = try XCTUnwrap(context.commands.first { $0.id == "ping-cmd" })
        let key = command.activationKey ?? "y"
        let modifiers = command.modifierFlags

        let keyUpEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: primaryWindow.windowNumber,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: 16
        ))
        XCTAssertFalse(manager.performCommand(for: keyUpEvent, in: browser),
                       "Non-keyDown events must not trigger extension commands")

        let keyDownEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: primaryWindow.windowNumber,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: 16
        ))

        // Incognito window when allowsPrivate == false must NOT fire persistent-only extension command.
        let incognitoWindow = AereAppController.shared.openIncognitoWindow()
        _ = incognitoWindow.openTab(url: fixtureURL("/page-a"))
        XCTAssertFalse(manager.performCommand(for: keyDownEvent, in: incognitoWindow),
                       "Persistent-only extension command must not fire in incognito")
        try await Task.sleep(for: .milliseconds(100))
        let tipAfterIncognito = (driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)",
                                                 in: primaryWindow) as? ExtensionToolbarButton)?.toolTip ?? ""
        XCTAssertEqual(tipAfterIncognito, "idle", "Persistent command listener must not have fired from incognito")

        // Empty profile window must return false.
        let profileB = try workspace.createProfile(name: "EmptyWork")
        let spaceB = try workspace.createSpace(name: "EmptyOffice", theme: .green, profileID: profileB.id)
        let emptyWin = try XCTUnwrap(AereAppController.shared.openBrowserWindow(urls: []))
        emptyWin.switchToSpace(spaceB.id)
        XCTAssertFalse(manager.performCommand(for: keyDownEvent, in: emptyWin),
                       "Profile with no extensions must return false for performCommand")

        // Enabling allowsPrivate lets commands fire in incognito; disabling revokes it immediately.
        workspace.extensions.setAllowsPrivate(record.id, true)
        let privateReady = await waitUntil(timeout: 10) {
            manager.isIdle && manager.isLoadedPrivately(record.id)
        }
        XCTAssertTrue(privateReady)
        let privContext = try XCTUnwrap(manager.privateContexts[record.id])
        let privURL = try XCTUnwrap(privContext.baseURL)
        let privBgLoaded: Bool = await withCheckedContinuation { cont in
            privContext.loadBackgroundContent { err in cont.resume(returning: err == nil) }
        }
        XCTAssertTrue(privBgLoaded)
        XCTAssertTrue(manager.performCommand(for: keyDownEvent, in: incognitoWindow),
                      "Private-allowed extension command fires in incognito")
        workspace.extensions.setAllowsPrivate(record.id, false)
        XCTAssertFalse(manager.performCommand(for: keyDownEvent, in: incognitoWindow),
                       "Disabling allowsPrivate immediately stops incognito command dispatch")
        XCTAssertNil(manager.extensionWebViewConfiguration(for: privURL, profile: incognitoWindow.currentProfile!.tabProfile),
                     "Disabling allowsPrivate revokes private WebView configuration")

        // 2. Navigate an existing normal http://127.0.0.1 tab -> webkit-extension://<id>/options.html -> http://127.0.0.1.
        let swapTab = browser.openTab(url: fixtureURL("/page-a"))
        let loadedA = await waitForLoad(of: swapTab, title: "Page A")
        XCTAssertTrue(loadedA)
        let wkSwapTab = try XCTUnwrap(swapTab as? WebKitTab)

        let optionsURL = try XCTUnwrap(context.optionsPageURL)
        wkSwapTab.load(optionsURL)
        let loadedOpt = await waitForLoad(of: swapTab, title: "Swap Options")
        XCTAssertTrue(loadedOpt, "Existing normal tab navigated into webkit-extension:// options page")

        var swapStatus: String?
        let optionsAPIOK = await waitUntilAsync(timeout: 10) {
            guard let wv = wkSwapTab.webView else { return false }
            swapStatus = try? await self.driver.evaluateJavaScript("document.getElementById('swap-status')?.textContent", in: wv) as? String
            return swapStatus == "ok:swapped-ok"
        }
        XCTAssertTrue(optionsAPIOK, "Swapped extension WebView ran extension APIs (got: \(swapStatus ?? "nil"))")

        // Navigate the same tab back to normal http://127.0.0.1/page-b.
        wkSwapTab.load(fixtureURL("/page-b"))
        let loadedB = await waitForLoad(of: swapTab, title: "Page B")
        XCTAssertTrue(loadedB, "Existing extension tab navigated back to normal HTTP page")
        let webHasExtStorage = try await driver.evaluateJavaScript(
            "Boolean(globalThis.chrome?.storage || globalThis.browser?.storage)",
            in: try webView(of: swapTab)
        ) as? Bool
        XCTAssertEqual(webHasExtStorage, false, "Normal HTTP page after WebView swap must not retain extension storage API")
    }
}
