//
//  WebContentServices.swift
//  Aere Browser
//
//  (M6) What Aere adds to every web view beyond the page itself — main tabs, split panes, Peek and Little
//  Arc alike, because all of them get their configuration from WebKitTabEngine.makeConfiguration, which
//  calls `configure(_:for:)` here:
//    • content blocking: the profile's compiled rule list (built-in + custom + per-site exceptions), unless
//      blocking is off for the tab's Space;
//    • Boosts: the profile's per-origin CSS (document start) and JS (document end) as user scripts in the
//      `aere-boosts` content world. A Boost change rebuilds the user scripts of the profile's open web views
//      (`removeAllUserScripts()`, then Aere's own page script and the Boosts again) and updates open pages of
//      that origin live;
//    • (M9) EasyList & EasyPrivacy when switched on: FilterListManager downloads and converts them; their shards
//      are compiled here once, shared by every profile, and added after the profile's own list. A site with
//      blocking off gets no lists at all (FilterListManager decides per navigation, so a site switch needs no
//      recompile). New shards replace the old ones only once all of them have compiled.
//  One instance per app session, owned by AereAppController.
//

import AppKit
import Foundation
import WebKit

@MainActor
final class WebContentServices: WebContentConfigurator {
    let engine: WebKitTabEngine
    private(set) weak var workspace: Workspace?
    let blocker: ContentBlocker
    /// Web extensions (controllers per profile, contexts, popups, permission prompts).
    let extensions: ExtensionManager
    /// (M9) EasyList & EasyPrivacy (opt-in).
    let filterLists: FilterListManager
    /// (Privacy round 2026-12-10) Per-site HTTPS upgrade / link cleaning / cookie banner / auto-play / dark answers.
    let privacySettings: PrivacySiteSettings
    /// (Privacy round 2026-12-10) Cookie-banner rejection: handler script, answers, per-tab result.
    let cookieBanners = CookieBannerManager()

    /// The compiled list per persistent profile; `sharedList` (built-in + custom, no site exceptions) serves
    /// incognito and any profile without its own list yet.
    private var profileLists: [UUID: WKContentRuleList] = [:]
    private var sharedList: WKContentRuleList?
    /// Why the custom rules aren't in effect (invalid JSON, or WebKit rejected them), nil when they are.
    private(set) var customRulesError: String?
    /// True while rule lists are being prepared / compiled.
    private(set) var isRebuildingBlocking = false
    private var rebuildQueued = false
    private var afterRebuild: [() -> Void] = []
    /// Called after every rebuild (the content-blocking card refreshes its banner).
    var onBlockingRebuilt: (() -> Void)?

    /// (M9) The compiled filter-list shards, shared by every profile and incognito.
    private var sharedFilterLists: [WKContentRuleList] = []
    /// (Page speed) The plan hash of each of `sharedFilterLists` (same order), so site-specific hiding shards can stay off
    /// pages none of their sites can match (`FilterListManager.skippedSiteHidingShards`).
    private var sharedFilterHashes: [String] = []
    /// (Page speed) The site-hiding shards left off each web view (by its content controller) at its last attach, so a
    /// commit on another site than the one decided for (a redirect WebKit didn't ask about) attaches them again.
    private let siteHidingSkips = NSMapTable<WKUserContentController, NSSet>.weakToStrongObjects()
    /// The base list and filter shards `applyBlocking` attached to each controller (other lists, like an agent session's
    /// strict-mode list, are never in it and never removed here).
    private let attachedRuleLists = NSMapTable<WKUserContentController, NSArray>.weakToStrongObjects()
    /// `applyBlocking` calls that changed a controller's lists, and ones that found nothing to change (tests).
    private(set) var ruleListChanges = 0
    private(set) var unchangedRuleListApplies = 0
    /// The FilterListManager plan version that is compiled and active (0 = none).
    private(set) var activeFilterPlanVersion = 0
    /// Why the newest filter lists aren't active (the previous ones stay), nil when they are.
    private(set) var filterListsError: String?
    /// Seconds the last filter-shard compile took (all profiles), and how many shards are active per profile.
    private(set) var lastFilterCompileSeconds: Double = 0
    var activeFilterShardCount: Int { sharedFilterLists.count }

    init(engine: WebKitTabEngine, workspace: Workspace?, storageRoot: URL, isTesting: Bool,
         filterListSources: [FilterListManager.Source] = [],
         filterListUpdateInterval: TimeInterval = FilterListManager.defaultUpdateInterval) {
        self.engine = engine
        self.workspace = workspace
        privacySettings = PrivacySiteSettings(store: workspace?.store)
        blocker = ContentBlocker(directory: storageRoot.appendingPathComponent("ContentRules", isDirectory: true))
        extensions = ExtensionManager(engine: engine, workspace: workspace,
                                      root: storageRoot.appendingPathComponent("Extensions", isDirectory: true),
                                      isTesting: isTesting)
        filterLists = FilterListManager(sources: filterListSources, updateInterval: filterListUpdateInterval,
                                        directory: storageRoot.appendingPathComponent("FilterLists", isDirectory: true))
        engine.contentConfigurator = self
        workspace?.contentBlocking.onChange = { [weak self] in self?.rebuildBlocking() }
        workspace?.boosts.onChange = { [weak self] change in self?.boostDidChange(change) }
        filterLists.onPlanChanged = { [weak self] in self?.rebuildBlocking() }
        filterLists.onStatusChanged = { [weak self] in self?.onBlockingRebuilt?() }
        filterLists.onSiteHidingDomainsChanged = { [weak self] in self?.applyBlockingToOpenTabs() }
        workspace?.contentBlocking.onFilterListsChange = { [weak self] on in self?.filterLists.setEnabled(on) }
        rebuildBlocking()
        if workspace?.contentBlocking.filterListsEnabled == true { filterLists.setEnabled(true) }
    }

    // MARK: WebContentConfigurator

    /// Session teardown: unload extensions so their web views go before the data stores are removed.
    func shutDown() {
        // (M15b QA) No rule list is compiled into a folder the teardown is about to delete (#348).
        blocker.shutDown()
        extensions.shutDown()
        filterLists.shutDown()
    }

    func configure(_ configuration: WKWebViewConfiguration, for tab: WebKitTab) {
        configuration.webExtensionController = extensions.controller(for: tab.profile)
        applyBlocking(to: configuration.userContentController, for: tab, topURL: tab.state.url)
        addBoostScripts(to: configuration.userContentController, profileID: tab.profile.id)
        addDynamicUserScripts(to: configuration.userContentController, for: tab, url: tab.state.url)
        cookieBanners.install(in: configuration.userContentController)
        for feature in AerePageFeatures.all { feature.install(in: configuration.userContentController, for: tab) }
        extensions.installExtensionScriptHandlers(in: configuration.userContentController, for: tab)
    }

    func tabDidChangeSpace(_ tab: WebKitTab) {
        guard let webView = tab.webView else { return }
        applyBlocking(to: webView.configuration.userContentController, for: tab, topURL: webView.url ?? tab.state.url)
    }

    func cleanedNavigationURL(for url: URL, in tab: WebKitTab) -> URL? {
        guard isBlockingEnabled(for: tab) else { return nil }
        return filterLists.cleanedNavigationURL(for: url, in: tab)
    }

    func tab(_ tab: WebKitTab, contentRuleListBlocked url: URL) {
        filterLists.blockedCounter.record(tab: tab, url: url)
    }

    func tabDidCommitMainFrame(_ tab: WebKitTab) {
        // (Page speed) The page committed on a site whose hiding shards were left off when the navigation was decided
        // (a server redirect WebKit didn't put through the policy callback): attach them now.
        if let webView = tab.webView {
            let controller = webView.configuration.userContentController
            if let applied = siteHidingSkips.object(forKey: controller) as? Set<String>,
               !applied.isEmpty,
               filterLists.skippedSiteHidingShards(sharedFilterHashes, topURL: webView.url) != applied {
                applyBlocking(to: controller, for: tab, topURL: webView.url)
            }
        }
        filterLists.blockedCounter.pageDidCommit(tab: tab)
        cookieBanners.pageDidCommit(tab: tab)
        for feature in AerePageFeatures.all { feature.pageDidCommit(tab: tab) }
    }

    func tab(_ tab: WebKitTab, willNavigateTo url: URL) {
        guard let controller = tab.webView?.configuration.userContentController else { return }
        applyBlocking(to: controller, for: tab, topURL: url)
        rebuildUserScripts(of: tab, targetURL: url)
    }

    func extensionWebViewConfiguration(for url: URL, profile: TabProfile) -> WKWebViewConfiguration? {
        extensions.extensionWebViewConfiguration(for: url, profile: profile)
    }

    func extensionPageIsWebAccessible(_ url: URL, fromPage pageURL: URL?, profile: TabProfile) -> Bool {
        extensions.extensionPageIsWebAccessible(url, fromPage: pageURL, profile: profile)
    }

    func extensionMenuItems(for tab: WebKitTab) -> [NSMenuItem] {
        extensions.extensionMenuItems(for: tab)
    }

    func installExtensionScriptHandlers(in controller: WKUserContentController, for tab: WebKitTab) {
        extensions.installExtensionScriptHandlers(in: controller, for: tab)
    }

    private func addDynamicUserScripts(to controller: WKUserContentController, for tab: WebKitTab, url: URL?) {
        if isBlockingEnabled(for: tab) {
            for script in filterLists.userScripts(for: tab, url: url) { controller.addUserScript(script) }
        }
        for script in extensions.extensionUserScripts(for: tab) { controller.addUserScript(script) }
        controller.addUserScript(CookieBannerManager.userScript())
        for feature in AerePageFeatures.all {
            for script in feature.userScripts(for: tab, url: url) { controller.addUserScript(script) }
            // (M18) The agent console capture: page world, agent-controlled tabs only (owner-approved exception).
            if tab.isAgentControlled {
                for script in feature.agentPageWorldScripts(for: tab) {
                    controller.addUserScript(WKUserScript(source: script.source, injectionTime: .atDocumentStart,
                                                          forMainFrameOnly: script.forMainFrameOnly, in: .page))
                }
            }
        }
    }

    // MARK: Boosts

    private func addBoostScripts(to controller: WKUserContentController, profileID: UUID) {
        guard let workspace, workspace.profile(profileID) != nil else { return }
        for boost in workspace.boosts.boosts(for: profileID) where boost.isEnabled {
            if !boost.css.isEmpty {
                controller.addUserScript(WKUserScript(source: BoostScripts.css(origin: boost.origin, css: boost.css),
                                                      injectionTime: .atDocumentStart, forMainFrameOnly: true,
                                                      in: BoostScripts.world))
            }
            if !boost.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                controller.addUserScript(WKUserScript(source: BoostScripts.js(origin: boost.origin, js: boost.js),
                                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                                      in: BoostScripts.world))
            }
        }
    }

    /// Number of user-script rebuilds (tests).
    private(set) var userScriptRebuilds = 0
    /// (Perf 2026-12-15) Rebuilds skipped because the web view already had exactly the scripts it would get (tests).
    private(set) var unchangedUserScriptRebuilds = 0

    /// Rebuilds a web view's user scripts: Aere's page scripts (and the M12e notification shim), then the profile's
    /// Boosts. (Extension content scripts are injected by the extension controller, not as user scripts, so they are
    /// unaffected.)
    func rebuildUserScripts(of tab: WebKitTab) {
        rebuildUserScripts(of: tab, targetURL: tab.webView?.url ?? tab.state.url)
    }

    /// (Perf 2026-12-15) Runs on every main-frame navigation decision (`tab(_:willNavigateTo:)`), fragment jumps and
    /// reloads included. The scripts are built into a scratch controller first (the same calls in the same order) and
    /// the tab's controller is only cleared and refilled when they differ from what it already holds: each add sends
    /// the script's whole source (about 100 KB in all) to every web process using the controller, for nothing when the
    /// list is the same. A script added some other way makes the lists differ, so it is still cleared as before.
    private func rebuildUserScripts(of tab: WebKitTab, targetURL: URL?) {
        guard let controller = tab.webView?.configuration.userContentController else { return }
        let scratch = WKUserContentController()
        engine.addPageScripts(to: scratch, for: tab)
        addBoostScripts(to: scratch, profileID: tab.profile.id)
        addDynamicUserScripts(to: scratch, for: tab, url: targetURL)
        let wanted = scratch.userScripts
        if Self.sameUserScripts(controller.userScripts, wanted) {
            unchangedUserScriptRebuilds += 1
            return
        }
        controller.removeAllUserScripts()
        for script in wanted { controller.addUserScript(script) }
        userScriptRebuilds += 1
    }

    /// Same scripts in the same order: source, injection time and frames. (A script's world can't be read back from a
    /// `WKUserScript`; every feature's scripts live in one fixed world and no two worlds get the same source.)
    static func sameUserScripts(_ current: [WKUserScript], _ wanted: [WKUserScript]) -> Bool {
        guard current.count == wanted.count else { return false }
        for (a, b) in zip(current, wanted) where a !== b {
            guard a.injectionTime == b.injectionTime, a.isForMainFrameOnly == b.isForMainFrameOnly,
                  a.source == b.source else { return false }
        }
        return true
    }

    private func boostDidChange(_ change: BoostLibrary.Change) {
        let record: BoostRecord
        let isLive: Bool
        switch change {
        case .saved(let saved):
            record = saved
            isLive = saved.isEnabled
        case .deleted(let deleted):
            record = deleted
            isLive = false
        }
        for tab in engine.openTabs where tab.profile.id == record.profileID {
            guard let webView = tab.webView else { continue }
            rebuildUserScripts(of: tab)
            guard Workspace.origin(of: webView.url) == record.origin else { continue }
            let world = BoostScripts.world
            if isLive {
                webView.evaluateJavaScript(BoostScripts.css(origin: record.origin, css: record.css) + "\n0", in: nil,
                                           in: world) { _ in }
                if !record.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    webView.evaluateJavaScript(BoostScripts.js(origin: record.origin, js: record.js) + "\n0", in: nil,
                                               in: world) { _ in }
                }
            } else {
                webView.evaluateJavaScript(BoostScripts.removeStyle, in: nil, in: world) { _ in }
            }
        }
    }

    /// Zap: lets the user click an element of `tab`'s page and hands back a CSS selector for it (nil if
    /// cancelled with Esc or the page went away).
    func pickElement(in tab: WebKitTab, completion: @escaping @MainActor (String?) -> Void) {
        guard let webView = tab.webView else { return completion(nil) }
        let accent = AereTheme.Swatch.accent.resolved(dark: false).usingColorSpace(.sRGB) ?? .red
        let color = "rgb(\(Int(accent.redComponent * 255)), \(Int(accent.greenComponent * 255)), \(Int(accent.blueComponent * 255)))"
        webView.callAsyncJavaScript(BoostScripts.zapPicker, arguments: ["outlineColor": color], in: nil,
                                    in: BoostScripts.world) { result in
            MainActor.assumeIsolated { completion((try? result.get()) as? String) }
        }
    }

    // MARK: Content blocking

    /// Ready once the first lists are compiled (a web view made before that gets them when they are).
    var isBlockingReady: Bool { sharedList != nil && !isRebuildingBlocking }

    func isBlockingEnabled(for tab: WebKitTab) -> Bool {
        guard !tab.profile.isIncognito, let workspace else { return true }
        return workspace.contentBlocking.isEnabled(inSpace: tab.spaceID)
    }

    /// (2026-12-13, sites that stopped loading) Changes a controller's rule lists only where they differ from what is
    /// attached. It used to take every list off and put them all back on each main-frame navigation decision (server
    /// redirects included, e.g. claude.ai → /login, x.com → /home), so WebKit's network and web content processes swapped
    /// 140 000+ rules in the middle of a page's own load. Each list is evaluated on its own (an `ignore-previous-rules`
    /// only reaches rules of its own list), so the order they were added in doesn't matter and a diff is safe.
    private func applyBlocking(to controller: WKUserContentController, for tab: WebKitTab, topURL: URL? = nil) {
        // (M18) An agent-controlled tab's strict-mode list is (re-)added on every call, whether or not Aere's own lists
        // change: a new web view (a woken tab) gets it even when it has no blocking lists. Adding it again is a no-op.
        defer { if tab.isAgentControlled { AgentNavigationHooks.contentRuleListsDidReset?(tab, controller) } }
        var wanted: [WKContentRuleList] = []
        var skipped: Set<String>?
        if isBlockingEnabled(for: tab), let list = profileLists[tab.profile.id] ?? sharedList {
            let result = filterLists.blockingLists(for: tab, topURL: topURL ?? tab.webView?.url ?? tab.state.url,
                                                   baseList: list, filterShards: sharedFilterLists,
                                                   filterShardHashes: sharedFilterHashes)
            wanted = result.lists
            skipped = result.skipped
        }
        if let skipped { siteHidingSkips.setObject(skipped as NSSet, forKey: controller) } else {
            siteHidingSkips.removeObject(forKey: controller)
        }
        let attached = (attachedRuleLists.object(forKey: controller) as? [WKContentRuleList]) ?? []
        let wantedIDs = Set(wanted.map(\.identifier))
        let attachedIDs = Set(attached.map(\.identifier))
        guard wantedIDs != attachedIDs || attached.count != wanted.count else {
            unchangedRuleListApplies += 1
            return
        }
        for list in attached where !wantedIDs.contains(list.identifier) { controller.remove(list) }
        for list in wanted where !attachedIDs.contains(list.identifier) { controller.add(list) }
        attachedRuleLists.setObject(wanted as NSArray, forKey: controller)
        ruleListChanges += 1
    }

    /// (M9) The rule that switches the filter lists off on a profile's sites with blocking off (shards are compiled
    /// without it now that blocking is decided per navigation; tests still compile shards with one).
    nonisolated static func filterTrailer(disabledOrigins: [String]) -> String? {
        guard !disabledOrigins.isEmpty else { return nil }
        let patterns = disabledOrigins.map(ContentRuleSource.topURLPattern(for:))
        return "{\"trigger\":{\"url-filter\":\".*\",\"if-top-url\":\(FilterListConverter.json(patterns))},"
            + "\"action\":{\"type\":\"ignore-previous-rules\"}}"
    }

    func applyBlockingToOpenTabs() {
        for tab in engine.openTabs {
            guard let webView = tab.webView else { continue }
            applyBlocking(to: webView.configuration.userContentController, for: tab, topURL: webView.url ?? tab.state.url)
        }
    }

    /// Runs `action` once the current rebuild (if any) has been applied to open web views — e.g. reloading
    /// the page after its site switch changed.
    func whenBlockingSettled(_ action: @escaping () -> Void) {
        if isRebuildingBlocking || rebuildQueued { afterRebuild.append(action) } else { action() }
    }

    /// Re-prepares and (re)compiles every profile's list, then applies them to every open web view. JSON
    /// work runs off the main actor; compilation happens inside WebKit.
    func rebuildBlocking() {
        guard !isRebuildingBlocking else {
            rebuildQueued = true
            return
        }
        isRebuildingBlocking = true
        let custom = workspace?.contentBlocking.customRulesJSON ?? ""
        var inputs: [(profileID: UUID?, origins: [String])] = [(nil, [])]
        for profile in workspace?.persistentProfiles ?? [] {
            inputs.append((profile.id, workspace?.contentBlockingDisabledOrigins(profileID: profile.id) ?? []))
        }
        let filterPlan = filterLists.isEnabled ? filterLists.plan : nil
        let filterVersion = filterLists.planVersion
        Task { [weak self] in
            guard let self else { return }
            var lists: [UUID: WKContentRuleList] = [:]
            var shared: WKContentRuleList?
            var problem: String?
            for input in inputs {
                let origins = input.origins
                let prepared = await Task.detached(priority: .userInitiated) {
                    ContentRuleSource.prepare(custom: custom, disabledOrigins: origins)
                }.value
                // (M15b QA) The session ended while the source was prepared: nothing to compile for (#348).
                if self.blocker.isShutDown {
                    self.isRebuildingBlocking = false
                    return
                }
                if let error = prepared.customError { problem = error }
                var list: WKContentRuleList?
                do {
                    list = try await self.blocker.list(source: prepared.source, hash: prepared.hash)
                } catch {
                    // WebKit refused the custom rules (bad regex, unknown action…): keep the built-in list.
                    problem = "WebKit rejected the custom rules: \(error.localizedDescription)"
                    list = try? await self.blocker.list(source: prepared.fallbackSource,
                                                        hash: FilterListConverter.hash(prepared.fallbackSource))
                }
                if let profileID = input.profileID { lists[profileID] = list } else { shared = list }
            }
            self.profileLists = lists
            self.sharedList = shared
            self.customRulesError = problem
            await self.compileFilterLists(filterPlan, version: filterVersion)
            self.isRebuildingBlocking = false
            if self.rebuildQueued {
                self.rebuildQueued = false
                self.rebuildBlocking()
                return
            }
            self.applyBlockingToOpenTabs()
            self.filterLists.didCompile(planVersion: filterVersion, error: self.filterListsError)
            self.onBlockingRebuilt?()
            let actions = self.afterRebuild
            self.afterRebuild.removeAll()
            actions.forEach { $0() }
        }
    }

    /// (M9) Compiles `plan`'s shards once for all profiles; swaps them in only if all compiled (else the previous
    /// shards stay active and `filterListsError` says why). A nil plan removes them.
    private func compileFilterLists(_ plan: FilterListConverter.ShardPlan?, version: Int) async {
        guard let plan else {
            if activeFilterPlanVersion != 0 || !sharedFilterLists.isEmpty {
                sharedFilterLists.removeAll()
                sharedFilterHashes.removeAll()
                activeFilterPlanVersion = 0
                filterListsError = nil
                Task { await self.blocker.removeFilterShards(keeping: []) }
            }
            return
        }
        // Per-site switches don't touch the shards, so the same plan is never compiled again.
        if activeFilterPlanVersion == version, !sharedFilterLists.isEmpty { return }
        let start = Date()
        var shared: [WKContentRuleList] = []
        var used = Set<String>()
        do {
            for (index, rules) in plan.shards.enumerated() {
                let hash = "f" + plan.hashes[index]
                used.insert(hash)
                shared.append(try await blocker.filterShard(rules: rules, trailer: nil, hash: hash))
            }
        } catch {
            filterListsError = "WebKit couldn't compile the new filter lists; the previous rules stay active."
            return
        }
        sharedFilterLists = shared
        sharedFilterHashes = plan.hashes
        activeFilterPlanVersion = version
        filterListsError = nil
        lastFilterCompileSeconds = Date().timeIntervalSince(start)
        Task { await self.blocker.removeFilterShards(keeping: used) }
    }
}
