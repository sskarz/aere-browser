//
//  WebKitTab+Basics.swift
//  Aere Browser
//
//  (Basics, 2026-12-29) What people expect of any browser and WebKit leaves to the app: the Save button on an open PDF,
//  a site's question for the location on macOS 26, the right-click menu's search and picture address, ⌘-click on a link in a
//  frame, and a file dropped on a page. The keys, mouse buttons and menus are in BrowserWindow and BrowserCommands.
//

import AppKit
import WebKit

extension WebKitTab {
    // MARK: Save on an open PDF

    /// (WebKit private, the owner's yes 2026-12-29) WebKit's own PDF controls have a Save button that hands the file to the app.
    /// Without this method the button does nothing.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func aereWebView(_ webView: WKWebView, saveDataToFile data: Data, suggestedFilename: String?, mimeType: String?,
                     originatingURL url: URL?) {
        let save: @MainActor (Bool) -> Void = { [weak self, weak webView] allowed in
            guard allowed, let self, !self.isClosed, let downloads = self.engine?.downloads else { return }
            let page = self.state.currentItemURL
            downloads.save(data, suggestedFilename: suggestedFilename ?? url?.lastPathComponent ?? "", mimeType: mimeType,
                           sourceURL: url ?? page, profile: self.profile, pageURL: page, pageTitle: self.webView?.title,
                           over: webView?.shownWindow)
        }
        // (M18) A tab an agent drives asks, as for its other downloads.
        guard AgentNavigationHooks.applies(to: self) else { return save(true) }
        AgentNavigationHooks.resolve(AgentNavigationRequest(kind: .download, url: url ?? state.currentItemURL,
                                                            pageURL: state.currentItemURL, isMainFrame: false, sourceFrame: nil,
                                                            targetFrame: nil, navigationType: nil, httpMethod: nil,
                                                            userInitiated: false), in: self, completion: save)
    }

    // MARK: Location on macOS 26

    /// (WebKit private, the owner's yes 2026-12-29) The public question came with macOS 27, and WebKit asks that one where it is
    /// there. On macOS 26, without this one, every site was refused before anybody was asked.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func aereWebView(_ webView: WKWebView, requestGeolocationPermissionForOrigin origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        handlePermissionRequest([.location], origin: Self.originString(origin), displayHost: origin.host) { granted in
            decisionHandler(granted ? .grant : .deny)
        }
    }

    // MARK: The right-click menu

    /// WebKit's names for its menu items: strings it puts on them, no calls. An item it renames stays as it is.
    enum WebKitMenuItem {
        static let search = "WKMenuItemIdentifierSearchWeb"
        static let copyImage = "WKMenuItemIdentifierCopyImage"
        /// "… in New Window", which opens a tab here.
        static let opens: Set<String> = ["WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierOpenImageInNewWindow",
                                         "WKMenuItemIdentifierOpenMediaInNewWindow", "WKMenuItemIdentifierOpenFrameInNewWindow"]
    }

    func decorateWebKitItems(of menu: NSMenu) {
        for item in menu.items where WebKitMenuItem.opens.contains(item.identifier?.rawValue ?? "") {
            item.title = item.title.replacingOccurrences(of: "New Window", with: "New Tab")
        }
        if let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == WebKitMenuItem.copyImage }),
           let image = contextImageURL, menu.item(withIdentifier: "aere.menu.copyImageAddress") == nil {
            menu.insertItem(ClosureMenuItem(title: "Copy Image Address", identifier: "aere.menu.copyImageAddress") {
                URLCopier.copy(image)
            }, at: index + 1)
        }
        // WebKit's own search asks macOS, which opens the Mac's default browser and its search engine.
        if let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == WebKitMenuItem.search }),
           profile.guest == nil, let text = selectedText(),
           let url = AddressResolver.searchURL(for: text, template: AereSettings.shared.searchTemplate) {
            let title = "Search with \(AereSettings.shared.searchEngine.displayName)"
            menu.removeItem(at: index)
            menu.insertItem(ClosureMenuItem(title: title, identifier: "aere.menu.searchSelection") { [weak self] in
                self?.openByPerson(url)
            }, at: index)
        }
    }

    /// What is selected on the page, in whichever frame: one line of at most `maxSearchLength` characters, nil for nothing.
    /// AppKit's way to ask a view for its selection (the Services menu's), on a pasteboard of our own.
    private func selectedText() -> String? {
        let selector = #selector(NSServicesMenuRequestor.writeSelection(to:types:))
        guard let webView, webView.responds(to: selector) else { return nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // WebKit knows plain text by its old name only.
        let plain = NSPasteboard.PasteboardType("NSStringPboardType")
        typealias Write = @convention(c) (AnyObject, Selector, NSPasteboard, NSArray) -> Bool
        guard unsafeBitCast(webView.method(for: selector), to: Write.self)(webView, selector, board, [plain.rawValue]) else { return nil }
        return Self.searchText(board.string(forType: plain) ?? board.string(forType: .string))
    }

    nonisolated static let maxSearchLength = 1000

    nonisolated static func searchText(_ selection: String?) -> String? {
        let words = (selection ?? "").prefix(20_000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(maxSearchLength))
    }

    /// A new tab in front that the person opened from this page. In a tab an agent drives it is still the person's own.
    private func openByPerson(_ url: URL) {
        guard !isClosed, let engine, let host else { return }
        let newTab = engine.makeTab(url: url, profile: profile, spaceID: spaceID)
        (newTab as? WebKitTab)?.openerID = id
        host.tab(self, didOpen: newTab, inBackground: false)
    }

    // MARK: Links in frames

    /// ⌘-click, the middle button and ⇧-click open a link of a frame as they open one of the page itself: only a press WebKit
    /// saw (a page can make up a click with ⌘), and not the "localhost" of another Mac, whose address only the main frame follows.
    func mayLeaveItsFrame(_ action: WKNavigationAction, in webView: WKWebView) -> Bool {
        guard let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              action.navigationType == .linkActivated, PopupBlocker.isUserInitiated(action, in: webView) else { return false }
        return RemotePages.shared.address(of: url, on: webView.url) == nil
    }

    // MARK: A file dropped on the page

    /// Notes the files of a drop on the page. A page that takes files (an upload box) gets them; where none does, WebKit goes to
    /// the file itself, in place of the page, right after the drop.
    func filesWereDropped(_ files: [URL]) {
        droppedFiles = files.isEmpty ? nil : (files, ProcessInfo.processInfo.systemUptime)
    }

    /// WebKit is about to leave the page for a file that was just dropped: the files Aere can show open in tabs of their own, and
    /// the page stays. True: handled.
    func takesDroppedFile(_ url: URL) -> Bool {
        guard let dropped = droppedFiles, ProcessInfo.processInfo.systemUptime - dropped.at < 5,
              dropped.urls.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) else { return false }
        droppedFiles = nil
        // An agent's page can't be led to the person's files, and another Mac's chat shows none of them.
        guard !isAgentControlled, profile.guest == nil else { return false }
        let showable = dropped.urls.filter(LocalFiles.canShow)
        guard !showable.isEmpty else { return false }
        for file in showable { openByPerson(file) }
        return true
    }
}
