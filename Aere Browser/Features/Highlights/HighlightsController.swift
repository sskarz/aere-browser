//
//  HighlightsController.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) Highlights, native side: one `AerePageFeature` for every web view. It answers the page
//  script's messages ("aereHighlights" in the "aere" world, `HighlightsScript`), keeps each page's highlights
//  (`highlights`, schema v26, through `AereStore+Reading.swift`; an incognito profile's in memory only, gone with
//  its last window), knows what each tab's page reported (found / not found), and adds the page right-click items.
//
//  Every message is untrusted: main frame only, the address must be the frame's own origin (WebKit's
//  `securityOrigin`, never the message's word), strict shapes, the caps in `HighlightLimits` checked again here,
//  and ids the page names must be ids this page owns. The script is in an isolated world, so a page can't send
//  these messages at all; the checks are for a script bug or a compromised web process.
//

import AppKit
import Foundation
import WebKit

@MainActor
final class HighlightsController: AerePageFeature {
    static let shared = HighlightsController()

    /// What one tab's page reported.
    final class TabState {
        weak var tab: WebKitTab?
        var pageKey: String?
        var found: Set<UUID> = []
        var missing: Set<UUID> = []
        /// The page has a non-empty selection outside a form field (the "Highlight" menu item).
        var hasSelection = false
        /// The highlight under the last right-click (Edit / Remove Highlight).
        var contextID: UUID?
        /// Scroll to this highlight once it is found (a jump from the Highlights card), for a short while only.
        var pendingScroll: UUID? { didSet { pendingScrollAt = pendingScroll == nil ? nil : Date() } }
        var pendingScrollAt: Date?
        /// Follows the tab's address between commits (a pushState changes it without a commit).
        var addressLoop: ObservationLoop?
        var lastSeenKey: String?

        init(tab: WebKitTab) { self.tab = tab }
    }

    private struct PageID: Hashable {
        var profileID: UUID
        var pageKey: String
    }

    private let router = HighlightsRouter()
    private let installedControllers = NSHashTable<WKUserContentController>.weakObjects()
    /// Loaded pages (persistent profiles) and every incognito highlight (incognito profiles have no store).
    private var pages: [PageID: [HighlightRecord]] = [:]
    private var loading: [PageID: Task<[HighlightRecord], Never>] = [:]
    /// Being read while sync changed them in the store: read once more.
    private var staleReads: Set<PageID> = []
    private(set) var tabStates: [UUID: TabState] = [:]
    /// Counts the changes to any highlight (observers also hear about every page that loads).
    private(set) var revision = 0
    private var observers: [UUID: () -> Void] = [:]

    /// Refusals shown to the user (tests read the last one).
    private(set) var lastNotice: String?
    /// Messages that failed a check (tests).
    private(set) var rejectedMessages = 0

    /// Tests: the store to use instead of the persistent workspace's (nil = the workspace's).
    var storeOverride: AereStore?

    init() { router.controller = self }

    // MARK: AerePageFeature

    func install(in controller: WKUserContentController, for tab: WebKitTab) {
        guard !installedControllers.contains(controller) else { return }
        installedControllers.add(controller)
        controller.addScriptMessageHandler(router, contentWorld: AerePageScript.world, name: HighlightsScript.handlerName)
    }

    private static let userScript = WKUserScript(source: HighlightsScript.source, injectionTime: .atDocumentEnd,
                                                 forMainFrameOnly: true, in: AerePageScript.world)

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] { [Self.userScript] }

    func pageDidCommit(tab: WebKitTab) {
        let state = tabState(for: tab)
        state.found = []
        state.missing = []
        state.hasSelection = false
        state.contextID = nil
        state.pageKey = nil
        state.lastSeenKey = tab.webView?.url.flatMap(HighlightPageKey.key(for:))
        // Warm the page's list so the script's hello is answered from memory.
        if let url = tab.webView?.url, let key = HighlightPageKey.key(for: url) {
            Task { _ = await self.records(profile: tab.profile, pageKey: key) }
        }
        followAddress(of: tab, state: state)
        prune()
        notify()
    }

    // MARK: Tab state

    func tabState(for tab: WebKitTab) -> TabState {
        if let state = tabStates[tab.id], state.tab === tab { return state }
        let state = TabState(tab: tab)
        tabStates[tab.id] = state
        return state
    }

    func state(of tabID: UUID) -> TabState? { tabStates[tabID] }

    /// The address can change with no commit (history.pushState). The page script can't see the page world's
    /// pushState calls, so the tab's address is watched here and the script is asked to check its page.
    private func followAddress(of tab: WebKitTab, state: TabState) {
        guard state.addressLoop == nil else { return }
        state.addressLoop = ObservationLoop { [weak self, weak tab, weak state] in
            guard let tab, let state else { return }
            let key = tab.state.url.flatMap(HighlightPageKey.key(for:))
            guard key != state.lastSeenKey else { return }
            state.lastSeenKey = key
            guard let current = state.pageKey, key != current else { return }
            self?.askToCheck(tab)
        }
    }

    private func askToCheck(_ tab: WebKitTab) {
        tab.callInAereWorld("return window.__aereHL ? window.__aereHL.check() : false;")
    }

    private func prune() {
        if tabStates.count > 32 {
            for (id, state) in tabStates where state.tab == nil || state.tab?.isClosed == true {
                state.addressLoop?.cancel()
                tabStates[id] = nil
            }
        }
        // Incognito highlights live as long as a window of their profile does (checked at every commit, not only
        // with many tabs: a closed private window must not leave its quotes in memory).
        guard !incognitoProfiles.isEmpty else { return }
        let liveProfiles = Set(AereAppController.shared.browserControllers.flatMap { $0.workspace.profiles.map(\.id) })
        for id in incognitoProfiles where !liveProfiles.contains(id) {
            incognitoProfiles.remove(id)
            for page in pages.keys where page.profileID == id { pages[page] = nil }
        }
    }

    private var incognitoProfiles: Set<UUID> = []

    // MARK: Observers (cards follow)

    func addObserver(_ observer: @escaping () -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }

    func removeObserver(_ token: UUID?) { if let token { observers[token] = nil } }
    private func notify() { for observer in observers.values { observer() } }

    // MARK: Records

    private func store(for profile: TabProfile) -> AereStore? {
        guard !profile.isIncognito else { return nil }
        return storeOverride ?? AereAppController.shared.workspace?.store
    }

    /// A page's highlights, oldest first (memory first, then the store).
    func records(profile: TabProfile, pageKey: String) async -> [HighlightRecord] {
        let page = PageID(profileID: profile.id, pageKey: pageKey)
        if let list = pages[page] { return list }
        if profile.isIncognito {
            incognitoProfiles.insert(profile.id)
            pages[page] = []
            return []
        }
        if let task = loading[page] { return await task.value }
        guard let store = store(for: profile) else { return [] }
        let task = Task {
            while true {
                let list = await store.highlights(profileID: profile.id, pageKey: pageKey)
                if staleReads.remove(page) == nil { return list }
            }
        }
        loading[page] = task
        let list = await task.value
        loading[page] = nil
        // A change made while the read was in flight already filled the page.
        if let current = pages[page] { return current }
        pages[page] = list
        return list
    }

    /// A page's highlights if they are loaded (cards).
    func loadedRecords(profileID: UUID, pageKey: String) -> [HighlightRecord] {
        pages[PageID(profileID: profileID, pageKey: pageKey)] ?? []
    }

    func record(_ id: UUID) -> HighlightRecord? {
        for list in pages.values { if let found = list.first(where: { $0.id == id }) { return found } }
        return nil
    }

    private func page(of record: HighlightRecord) -> PageID { PageID(profileID: record.profileID, pageKey: record.pageKey) }

    @discardableResult
    func add(_ record: HighlightRecord, profile: TabProfile) -> Bool {
        let page = page(of: record)
        var list = pages[page] ?? []
        guard list.count < HighlightLimits.maxPerPage else { return false }
        list.append(record)
        pages[page] = list
        if profile.isIncognito { incognitoProfiles.insert(profile.id) }
        store(for: profile)?.saveHighlight(record)
        revision += 1
        pushToTabs(page)
        notify()
        return true
    }

    /// A colour or note change (the edit card).
    func update(_ record: HighlightRecord) {
        let page = page(of: record)
        guard var list = pages[page], let index = list.firstIndex(where: { $0.id == record.id }) else { return }
        var cleaned = record
        cleaned.note = Self.cleanNote(record.note)
        guard list[index] != cleaned else { return }
        let colourChanged = list[index].color != cleaned.color
        list[index] = cleaned
        pages[page] = list
        if !incognitoProfiles.contains(record.profileID) {
            (storeOverride ?? AereAppController.shared.workspace?.store)?.saveHighlight(cleaned)
        }
        revision += 1
        if colourChanged { pushToTabs(page) }
        notify()
    }

    /// The same for a highlight that may be known only from the store (its page isn't loaded). One that was removed meanwhile
    /// stays removed, and a private window's never gets into the store.
    func updateStored(_ record: HighlightRecord) {
        if pages[page(of: record)] != nil { return update(record) }
        guard !incognitoProfiles.contains(record.profileID) else { return }
        (storeOverride ?? AereAppController.shared.workspace?.store)?
            .updateHighlight(id: record.id, color: record.color, note: Self.cleanNote(record.note))
        revision += 1
        notify()
    }

    func remove(_ record: HighlightRecord) {
        let page = page(of: record)
        pages[page]?.removeAll { $0.id == record.id }
        if !incognitoProfiles.contains(record.profileID) {
            (storeOverride ?? AereAppController.shared.workspace?.store)?.deleteHighlight(id: record.id)
        }
        for state in tabStates.values {
            state.found.remove(record.id)
            state.missing.remove(record.id)
            if state.contextID == record.id { state.contextID = nil }
        }
        revision += 1
        pushToTabs(page)
        notify()
    }

    /// Undo of `remove`: the same record, in its old place in the page's list, drawn again where the page is open. One made
    /// in a private window goes back only in memory, as it was.
    func putBack(_ record: HighlightRecord, isPrivate: Bool) {
        guard self.record(record.id) == nil else { return }
        let page = page(of: record)
        if !isPrivate { (storeOverride ?? AereAppController.shared.workspace?.store)?.saveHighlight(record) }
        if isPrivate || pages[page] != nil {
            pages[page] = ((pages[page] ?? []) + [record]).sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            pushToTabs(page)
        }
        revision += 1
        notify()
    }

    /// Removes a highlight that may be known only from the store (its page isn't loaded).
    func removeStored(_ record: HighlightRecord) {
        if pages[page(of: record)] != nil {
            remove(record)
        } else {
            (storeOverride ?? AereAppController.shared.workspace?.store)?.deleteHighlight(id: record.id)
            revision += 1
            notify()
        }
    }

    /// (Sync) Another device's, already in the store: the pages that are open show them.
    func cameFromElsewhere(_ records: [HighlightRecord]) {
        var changed = Set<PageID>()
        for record in records {
            let page = page(of: record)
            // It may have been known under another address.
            for other in pages.keys where other != page && pages[other]?.contains(where: { $0.id == record.id }) == true {
                pages[other]?.removeAll { $0.id == record.id }
                changed.insert(other)
            }
            guard var list = pages[page] else { continue }
            list.removeAll { $0.id == record.id }
            pages[page] = (list + [record]).sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            changed.insert(page)
        }
        staleReads.formUnion(loading.keys)
        revision += 1
        changed.forEach(pushToTabs)
        notify()
    }

    /// (Sync) Removed on another device, already gone from the store.
    func wasRemovedElsewhere(_ id: UUID) {
        let changed = pages.keys.filter { pages[$0]?.contains { $0.id == id } == true }
        for page in changed { pages[page]?.removeAll { $0.id == id } }
        for state in tabStates.values {
            state.found.remove(id)
            state.missing.remove(id)
            if state.contextID == id { state.contextID = nil }
        }
        staleReads.formUnion(loading.keys)
        revision += 1
        changed.forEach(pushToTabs)
        notify()
    }

    /// Notes: one line breaks kept, control characters and bidi overrides dropped, at most `maxNoteLength`.
    static func cleanNote(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            if scalar == "\n" { return true }
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format { return false }
            return true
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(HighlightLimits.maxNoteLength))
    }

    /// Every open tab showing this page (same profile) gets the page's list again (it keeps ranges it has).
    private func pushToTabs(_ page: PageID) {
        let list = (pages[page] ?? []).map(\.scriptValue)
        for state in tabStates.values where state.pageKey == page.pageKey {
            guard let tab = state.tab, !tab.isClosed, tab.profile.id == page.profileID else { continue }
            tab.callInAereWorld("return window.__aereHL ? window.__aereHL.set(key, list) : false;",
                                arguments: ["key": page.pageKey, "list": list])
        }
    }

    // MARK: Messages

    /// The selection popup shows its Ask button only while agents are on, and never in a private window.
    static func offersAgent(_ tab: WebKitTab) -> Bool {
        AereSettings.shared.agentsEnabled && !(window(for: tab)?.isIncognito ?? true)
    }

    /// Answers one message of the page script. `nil` replies are fine for every kind.
    func handle(_ body: [String: Any], webView: AereWebView, frame: WKFrameInfo) async -> Any? {
        guard frame.isMainFrame, let tab = webView.tab, !tab.isClosed, let kind = body["kind"] as? String,
              body.count <= 12 else { return reject() }
        let state = tabState(for: tab)
        switch kind {
        case "hello":
            guard let url = pageURL(body["url"], frame: frame, webView: webView), let key = HighlightPageKey.key(for: url)
            else { return reject() }
            state.pageKey = key
            state.lastSeenKey = tab.state.url.flatMap(HighlightPageKey.key(for:)) ?? key
            state.found = []
            state.missing = []
            followAddress(of: tab, state: state)
            let list = await records(profile: tab.profile, pageKey: key)
            // The page moved on while the list was read.
            guard state.pageKey == key else { return nil }
            var reply: [String: Any] = ["key": key, "highlights": list.map(\.scriptValue), "agent": Self.offersAgent(tab)]
            if let pending = state.pendingScroll, let at = state.pendingScrollAt, Date().timeIntervalSince(at) < 20 {
                if list.contains(where: { $0.id == pending }) { reply["scrollTo"] = pending.uuidString }
            } else {
                state.pendingScroll = nil
            }
            notify()
            return reply
        case "create":
            return create(body, tab: tab, state: state, frame: frame, webView: webView)
        case "refused":
            guard let reason = body["reason"] as? String else { return reject() }
            switch reason {
            case "long": showNotice("A highlight can hold up to 5,000 characters. Select less text.", for: tab)
            case "editable": showNotice("Text in a form field can't be highlighted.", for: tab)
            case "empty": showNotice("Select some text on the page to highlight it.", for: tab)
            case "huge": showNotice("This page is too long to highlight text this far down.", for: tab)
            default: return reject()
            }
            return nil
        case "result":
            guard let key = body["key"] as? String, key == state.pageKey,
                  let found = uuids(body["found"]), let missing = uuids(body["missing"]) else { return reject() }
            let known = Set(loadedRecords(profileID: tab.profile.id, pageKey: key).map(\.id))
            state.found = found.intersection(known)
            state.missing = missing.intersection(known).subtracting(state.found)
            if let pending = state.pendingScroll, state.found.contains(pending) { state.pendingScroll = nil }
            notify()
            return nil
        case "selection":
            guard let has = body["has"] as? Bool else { return reject() }
            state.hasSelection = has
            return ["agent": Self.offersAgent(tab)]
        case "agent":
            // (2026-12-12) The selection popup's Ask button: the selected text goes to this window's Agent pane.
            guard Self.offersAgent(tab), let text = body["text"] as? String, !text.isEmpty, text.count <= 8_000,
                  let url = pageURL(body["url"], frame: frame, webView: webView),
                  let address = AgentPaneContext.cleaned(url, dropQuery: false),
                  let window = Self.window(for: tab) else { return nil }
            let title = (body["title"] as? String).map { AgentPaneContext.line($0) } ?? ""
            window.agentPaneController.attachSelection(text, url: address, title: title)
            return nil
        case "context":
            guard let has = body["has"] as? Bool else { return reject() }
            state.hasSelection = has
            state.contextID = knownID(body["id"], state: state, tab: tab)
            return nil
        case "click":
            guard let id = knownID(body["id"], state: state, tab: tab), let record = record(id),
                  let window = Self.window(for: tab) else { return nil }
            window.showHighlightEditor(record)
            return nil
        default:
            return reject()
        }
    }

    private func create(_ body: [String: Any], tab: WebKitTab, state: TabState, frame: WKFrameInfo,
                        webView: AereWebView) -> Any? {
        guard let url = pageURL(body["url"], frame: frame, webView: webView), let key = HighlightPageKey.key(for: url),
              let rawText = body["text"] as? String, let prefix = body["prefix"] as? String,
              let suffix = body["suffix"] as? String else { return reject() }
        let text = HighlightPageKey.folded(rawText)
        guard !text.isEmpty else {
            showNotice("Select some text on the page to highlight it.", for: tab)
            return ["error": "empty"]
        }
        guard text.count <= HighlightLimits.maxTextLength else {
            showNotice("A highlight can hold up to 5,000 characters. Select less text.", for: tab)
            return ["error": "long"]
        }
        guard prefix.count <= HighlightLimits.maxContextLength, suffix.count <= HighlightLimits.maxContextLength else {
            return reject()
        }
        let page = PageID(profileID: tab.profile.id, pageKey: key)
        // The page's list must be loaded before counting (the hello normally did it).
        guard pages[page] != nil || tab.profile.isIncognito else {
            Task { _ = await records(profile: tab.profile, pageKey: key) }
            return ["error": "loading"]
        }
        let colour = HighlightColor.parse(body["color"] as? String)
        // The same words with the same surroundings, made again (a double press, a second menu pick): that one
        // highlight, recoloured, never a twin that "Remove" would leave behind.
        if var twin = (pages[page] ?? []).first(where: { $0.text == text && $0.prefix == prefix && $0.suffix == suffix }) {
            if twin.color != colour {
                twin.color = colour
                update(twin)
            }
            state.pageKey = key
            state.found.insert(twin.id)
            lastCreated = twin.id
            return ["id": twin.id.uuidString, "color": colour.rawValue]
        }
        if (pages[page] ?? []).count >= HighlightLimits.maxPerPage {
            showNotice("This page already has 200 highlights, the most a page can keep.", for: tab)
            return ["error": "limit"]
        }
        let rawTitle = (body["title"] as? String) ?? ""
        let title = String(HighlightPageKey.folded(rawTitle).prefix(HighlightLimits.maxTitleLength))
        let record = HighlightRecord(id: UUID(), profileID: tab.profile.id, pageKey: key, url: url.absoluteString,
                                     pageTitle: title.isEmpty ? String(HighlightPageKey.folded(tab.state.title).prefix(HighlightLimits.maxTitleLength)) : title,
                                     text: text, prefix: prefix,
                                     suffix: suffix, color: colour, note: "",
                                     createdAt: Date())
        state.pageKey = key
        guard add(record, profile: tab.profile) else { return ["error": "limit"] }
        state.found.insert(record.id)
        lastCreated = record.id
        notify()
        return ["id": record.id.uuidString, "color": record.color.rawValue]
    }

    /// The last highlight made (tests).
    private(set) var lastCreated: UUID?

    private func reject() -> Any? {
        rejectedMessages += 1
        return nil
    }

    /// The address the page script names, only if it is the frame's own origin and the web view's.
    private func pageURL(_ value: Any?, frame: WKFrameInfo, webView: WKWebView) -> URL? {
        guard let text = value as? String, text.utf8.count <= HighlightLimits.maxURLLength, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host()?.lowercased()
        else { return nil }
        let origin = frame.securityOrigin
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        let originPort = origin.port != 0 ? origin.port : (origin.protocol == "https" ? 443 : 80)
        guard origin.protocol.lowercased() == scheme, origin.host.lowercased() == host, originPort == port else { return nil }
        if let current = webView.url, current.host()?.lowercased() != host { return nil }
        return url
    }

    private func uuids(_ value: Any?) -> Set<UUID>? {
        guard let list = value as? [Any], list.count <= 2 * HighlightLimits.maxPerPage else { return nil }
        var result: Set<UUID> = []
        for item in list {
            guard let text = item as? String, let id = UUID(uuidString: text) else { return nil }
            result.insert(id)
        }
        return result
    }

    private func knownID(_ value: Any?, state: TabState, tab: WebKitTab) -> UUID? {
        guard let text = value as? String, let id = UUID(uuidString: text), let key = state.pageKey,
              loadedRecords(profileID: tab.profile.id, pageKey: key).contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func showNotice(_ text: String, for tab: WebKitTab) {
        lastNotice = text
        Self.window(for: tab)?.rootView.pageNotice.show(text, kind: .problem)
    }

    // MARK: Windows

    /// The browser window showing (or owning) this tab: its window, a Split pane, a Peek, or the workspace it is in.
    static func window(for tab: WebKitTab) -> BrowserWindowController? {
        let controllers = AereAppController.shared.browserControllers
        if let window = tab.webView?.window, let match = controllers.first(where: { $0.window === window }) { return match }
        if let match = controllers.first(where: { $0.peek?.tab === tab }) { return match }
        return controllers.first { $0.workspace.items[tab.id] != nil }
    }

    // MARK: Actions on a page

    /// Highlights the page's selection (the menu path; the floating button posts the same "create").
    func highlightSelection(in tab: WebKitTab, color: HighlightColor, completion: ((String?) -> Void)? = nil) {
        tab.callInAereWorld("return window.__aereHL ? await window.__aereHL.create(colour) : 'unavailable';",
                            arguments: ["colour": color.rawValue]) { value in completion?(value as? String) }
    }

    /// Scrolls a tab's page to a highlight now, or once it is found.
    func scroll(tab: WebKitTab, to id: UUID) {
        tabState(for: tab).pendingScroll = id
        tab.callInAereWorld("return window.__aereHL ? window.__aereHL.scrollTo(id) : false;",
                            arguments: ["id": id.uuidString]) { [weak self, weak tab] value in
            guard let self, let tab, value as? Bool == true else { return }
            if self.tabStates[tab.id]?.pendingScroll == id { self.tabStates[tab.id]?.pendingScroll = nil }
        }
    }

    // MARK: Page right-click

    /// Adds Highlight ▸ (over a selection), Edit / Remove Highlight (over a highlight) and Show Highlights… (a page
    /// with highlights) to the page's own right-click menu. Chained after the shell's decorator.
    func decoratePageMenu(_ menu: NSMenu, for tab: WebKitTab) {
        guard menu.item(withIdentifier: "aere.menu.showHighlights") == nil, menu.item(withIdentifier: "aere.menu.highlight") == nil,
              let url = tab.webView?.url, HighlightPageKey.key(for: url) != nil else { return }
        let state = tabStates[tab.id]
        // (Lesson #2224) nil in a Paper Plane, a web app's window and Settings' pages: none has a place for a card or a toast.
        let window = Self.window(for: tab)
        var items: [NSMenuItem] = []
        if state?.hasSelection == true {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for color in HighlightColor.allCases {
                submenu.addItem(ClosureMenuItem(title: color.title, identifier: "aere.menu.highlight.\(color.rawValue)") { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.highlightSelection(in: tab, color: color)
                })
            }
            let item = NSMenuItem(title: "Highlight", action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("aere.menu.highlight")
            item.submenu = submenu
            items.append(item)
        }
        if let id = state?.contextID, let record = record(id) {
            // The card opens in a browser window, so elsewhere the menu has no Edit: "Open in" a Space brings the page there.
            if window != nil {
                items.append(ClosureMenuItem(title: "Edit Highlight…", identifier: "aere.menu.editHighlight") { [weak tab] in
                    guard let tab, let window = Self.window(for: tab) else { return }
                    window.showHighlightEditor(record)
                })
            }
            // (No place for the Undo toast either: it asks first, where the menu was.)
            let asks = window == nil
            let pointer = tab.webView?.window?.mouseLocationOutsideOfEventStream
            items.append(ClosureMenuItem(title: asks ? "Remove Highlight…" : "Remove Highlight",
                                         identifier: "aere.menu.removeHighlight") { [weak self, weak tab] in
                guard let self, let current = self.record(id) else { return }
                if let tab, let window = Self.window(for: tab) { return window.removeHighlight(id) }
                guard let web = tab?.webView else { return }
                let quote = current.oneLine
                let spot = pointer.map { web.convert($0, from: nil) }.flatMap { web.bounds.contains($0) ? $0 : nil }
                    ?? NSPoint(x: web.bounds.midX, y: web.bounds.midY)
                ItemDeleteConfirm.ask("Remove the highlight “\(quote.count > 60 ? "\(quote.prefix(60))…" : quote)”"
                                          + (current.note.isEmpty ? "?" : " and its note?") + " It can't be brought back.",
                                      identifier: "aere.highlightRemoveAsk", deleteTitle: "Remove", at: web,
                                      rect: NSRect(x: spot.x - 1, y: spot.y - 1, width: 2, height: 2)) { [weak self] in
                    guard let self, let now = self.record(id) else { return }
                    self.remove(now)
                }
            })
        }
        if window != nil, let state, !(state.found.isEmpty && state.missing.isEmpty) {
            items.append(ClosureMenuItem(title: "Show Highlights…", identifier: "aere.menu.showHighlights") { [weak tab] in
                guard let tab, let window = Self.window(for: tab) else { return }
                window.showHighlights(for: tab)
            })
        }
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        for item in items { menu.addItem(item) }
    }

    // MARK: Tests

    /// Forgets loaded pages and tab states (a test relaunched the session with a new store).
    func resetForTests() {
        for state in tabStates.values { state.addressLoop?.cancel() }
        tabStates = [:]
        pages = [:]
        loading = [:]
        incognitoProfiles = []
        lastNotice = nil
        lastCreated = nil
        rejectedMessages = 0
        storeOverride = nil
    }
}

/// The "aereHighlights" handler: holds the controller weakly (WKUserContentController keeps handlers strongly).
final class HighlightsRouter: NSObject, WKScriptMessageHandlerWithReply {
    weak var controller: HighlightsController?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let controller, let webView = message.webView as? AereWebView, let body = message.body as? [String: Any] else {
            replyHandler(nil, nil)
            return
        }
        let frame = message.frameInfo
        Task { @MainActor in
            let reply = await controller.handle(body, webView: webView, frame: frame)
            replyHandler(reply, nil)
        }
    }
}

/// The one entry point the app calls at launch (and tests call in setUp): registers the page feature and chains the
/// page right-click items after the shell's. A second call does nothing.
@MainActor
enum HighlightsFeature {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        AerePageFeatures.register(HighlightsController.shared)
        let previous = WebKitTab.pageMenuDecorator
        WebKitTab.pageMenuDecorator = { tab, menu in
            previous?(tab, menu)
            HighlightsController.shared.decoratePageMenu(menu, for: tab)
        }
    }
}
