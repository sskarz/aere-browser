@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

// (Overnight perf round 2026-12-08, area "core") Probes and guards for the core paths: launch, tab lifecycle,
// idle wakeups, store, content blocking. Long probes run only with TEST_RUNNER_AERE_PERF_LONG=1.
// See docs/features/overnight-perf-core.md for the before / after numbers.

// MARK: - Runtime stream (launch, tab lifecycle, idle, memory, favicons, downloads)

/// Counts main run loop wakeups (`afterWaiting`) and timer passes (`beforeTimers`) while installed.
@MainActor
final class CoreRuntimeRunLoopCounter {
    private(set) var wakeups = 0
    private(set) var timerPasses = 0
    /// Main-thread time between waking and going back to sleep (ms).
    private(set) var busyMs = 0.0
    private var awakeSince: UInt64?
    private var observer: CFRunLoopObserver?

    func start() {
        awakeSince = DispatchTime.now().uptimeNanoseconds
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeTimers.rawValue
            | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                switch activity {
                case .afterWaiting:
                    self.wakeups += 1
                    self.awakeSince = now
                case .beforeWaiting:
                    if let since = self.awakeSince { self.busyMs += Double(now - since) / 1e6 }
                    self.awakeSince = nil
                default:
                    self.timerPasses += 1
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }
}

/// Counts `workspaceDidChange` (and how long the fan-out took) without being a window.
@MainActor
final class CoreRuntimeCountingObserver: WorkspaceObserver {
    var changes = 0
    var currentSpaceID: UUID
    var selectedItemID: UUID? { nil }
    var displayedItemIDs: [UUID] { [] }
    var neighbourWarmIDs: Set<UUID> { [] }
    var previewedItemIDs: Set<UUID> { [] }
    init(spaceID: UUID) { currentSpaceID = spaceID }
    func workspaceDidChange(_ workspace: Workspace) { changes += 1 }
    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}
}

extension PerfAndDeadCodeE2ETests {
    private var coreRuntimeIsLong: Bool { ProcessInfo.processInfo.environment["AERE_PERF_LONG"] == "1" }

    /// phys_footprint of the test host in MB.
    private func coreRuntimeFootprintMB() -> Double {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : 0
    }

    /// CPU time the calling (main) thread has used, in ms.
    private func coreRuntimeMainThreadCPUms() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }

    private func coreRuntimeMs(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private func coreRuntimeMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    private func coreRuntimeRegisterPage() {
        fixtureServer.registerRoute("/core-runtime/page") { request in
            let i = request.query.split(separator: "&").first { $0.hasPrefix("i=") }.map { String($0.dropFirst(2)) } ?? "0"
            return .html("<!doctype html><html lang=en><head><meta charset=utf-8><title>Core \(i)</title><link rel=icon href=/core-runtime/icon.png></head><body><h1>Page \(i)</h1><p>Static text.</p></body></html>")
        }
    }

    /// Seeds `count` unloaded Today tabs (as a restored session has them) in the current Space, one batch.
    @discardableResult
    private func coreRuntimeSeed(_ count: Int, host secondary: Bool = false) throws -> [SidebarItem] {
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = try browser.currentSpace
        return workspace.performBatch {
            (0..<count).map { k in
                workspace.openTab(url: fixtureURL("/core-runtime/page?i=\(k)", secondary: secondary && k % 2 == 1),
                                  in: space, load: false)
            }
        }
    }

    /// (Runtime a) The simulated launch with a saved session of 1 / 100 tabs: the whole `startTestSession` (store open,
    /// Workspace, engine, content services, window restore, first layout + display) and its pieces, medians of 3.
    func testCoreRuntimeLaunchCost() async throws {
        coreRuntimeRegisterPage()
        for count in [1, 100] {
            let storageID = UUID()
            relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            try coreRuntimeSeed(count)
            let workspace = try XCTUnwrap(AereAppController.shared.workspace)
            let first = try XCTUnwrap(workspace.todayItems(in: try browser.currentSpace).first)
            try browser.selectTab(id: first.id)
            _ = await waitUntil(timeout: 10) { (try? self.browser.selectedTab?.state.isLoading) == false }
            var totals: [Double] = [], firstCommits: [Double] = [], footprints: [Double] = []
            for _ in 0..<3 {
                teardownSession(removeStorage: false)
                let before = coreRuntimeFootprintMB()
                let start = DispatchTime.now().uptimeNanoseconds
                startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storageID.uuidString)"])
                totals.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                let committed = await waitUntil(timeout: 10) {
                    guard let tab = try? self.browser.selectedTab else { return false }
                    return tab.state.url != nil && !tab.state.isLoading && !tab.state.title.isEmpty
                }
                XCTAssertTrue(committed)
                firstCommits.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                footprints.append(coreRuntimeFootprintMB() - before)
                XCTAssertEqual(AereAppController.shared.workspace?.todayItems(in: try browser.currentSpace).count, count)
            }
            // Pieces, measured on their own once the session is up: the store open + snapshot read (a copy of this
            // session's database), the Workspace built from it, and an unloaded handle per tab (what the sidebar asks for).
            let options = AereAppController.shared.launchOptions
            var storeMs: [Double] = [], workspaceMs: [Double] = [], handlesMs: [Double] = []
            for _ in 0..<3 {
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("core-runtime-\(UUID().uuidString).sqlite")
                for suffix in ["", "-wal"] where FileManager.default.fileExists(atPath: options.databaseURL.path + suffix) {
                    try FileManager.default.copyItem(atPath: options.databaseURL.path + suffix, toPath: copy.path + suffix)
                }
                defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy.path + suffix) } }
                var opened: AereStore.RecoveredOpen?
                storeMs.append(coreRuntimeMs { opened = AereStore.openRecoveringWaiting(at: copy) })
                let engine = AereAppController.makeEngine(for: options)
                var made: Workspace?
                workspaceMs.append(coreRuntimeMs {
                    made = Workspace(store: nil, snapshot: opened!.snapshot, engine: engine, hibernationThreshold: 1800, archiveThreshold: 0)
                })
                let madeWorkspace = try XCTUnwrap(made)
                handlesMs.append(coreRuntimeMs {
                    for space in madeWorkspace.spaces { for item in madeWorkspace.visibleTabItems(in: space) { madeWorkspace.tab(for: item) } }
                })
                madeWorkspace.shutdown()
                engine.notifications?.shutDown()
                opened?.store?.close()
            }
            print(String(format: "PERF-METRIC core-runtime-launch-parts: tabs=%d storeOpenMs=%.2f workspaceInitMs=%.2f unloadedHandlesMs=%.2f",
                         count, coreRuntimeMedian(storeMs), coreRuntimeMedian(workspaceMs), coreRuntimeMedian(handlesMs)))
            var engineMs: [Double] = [], servicesMs: [Double] = []
            for _ in 0..<3 {
                var engine: WebKitTabEngine?
                engineMs.append(coreRuntimeMs { engine = AereAppController.makeEngine(for: options) })
                engine?.notifications?.shutDown()
                var services: WebContentServices?
                servicesMs.append(coreRuntimeMs {
                    services = WebContentServices(engine: engine!, workspace: nil, storageRoot: options.isolatedStorageRoot
                        .appendingPathComponent("probe-\(UUID().uuidString)", isDirectory: true), isTesting: true)
                })
                services?.shutDown()
            }
            print(String(format: "PERF-METRIC core-runtime-launch: tabs=%d startSessionMs=%.1f firstCommitMs=%.1f footprintDeltaMB=%.1f makeEngineMs=%.2f contentServicesInitMs=%.2f",
                         count, coreRuntimeMedian(totals), coreRuntimeMedian(firstCommits), coreRuntimeMedian(footprints),
                         coreRuntimeMedian(engineMs), coreRuntimeMedian(servicesMs)))
        }
    }

    /// (Runtime c, d) With N unloaded tabs: native memory per unloaded tab, select (wake) / hibernate / notify cost,
    /// configuration building, sidebar-model queries. Medians.
    func testCoreRuntimeTabLifecycleCost() async throws {
        coreRuntimeRegisterPage()
        for count in [30, 100] {
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let workspace = try XCTUnwrap(AereAppController.shared.workspace)
            let space = try browser.currentSpace
            let footprintBefore = coreRuntimeFootprintMB()
            let items = try coreRuntimeSeed(count)
            _ = await waitUntil(timeout: 2) { false }
            let footprintAfter = coreRuntimeFootprintMB()
            let engine = AereAppController.shared.engine

            // Select a tab (wakes it: configuration + web view + sidebar + selection), then hibernate it again.
            var selectMs: [Double] = [], hibernateMs: [Double] = [], configMs: [Double] = []
            for k in 0..<12 {
                let item = items[(k * 7) % items.count]
                selectMs.append(try coreRuntimeMs { try browser.selectTab(id: item.id) })
                let tab = try XCTUnwrap(item.tab as? WebKitTab)
                _ = await waitUntil(timeout: 10) { !tab.state.isLoading && !tab.state.title.isEmpty }
                configMs.append(coreRuntimeMs { _ = engine.makeConfiguration(for: tab) })
            }
            // Hibernate background loaded tabs (not the selected one).
            let selectedID = try browser.selectedTabID
            for item in items where item.id != selectedID {
                guard let tab = item.tab as? WebKitTab, tab.isLoaded else { continue }
                hibernateMs.append(coreRuntimeMs { tab.hibernate() })
            }
            let counter = CoreRuntimeCountingObserver(spaceID: space.id)
            workspace.addObserver(counter)
            var notifyMs: [Double] = [], childrenMs: [Double] = [], openTabsMs: [Double] = [], selectedIDsMs: [Double] = []
            for _ in 0..<15 {
                notifyMs.append(coreRuntimeMs { workspace.notify() })
                childrenMs.append(coreRuntimeMs { _ = workspace.visibleTabItems(in: space) })
                openTabsMs.append(coreRuntimeMs { _ = engine.openTabs })
                selectedIDsMs.append(coreRuntimeMs { _ = workspace.selectedItemIDs })
            }
            workspace.removeObserver(counter)
            // The parts of a select: waking one hibernated tab alone, and making unloaded handles (a restored session
            // makes one per sidebar row).
            var wakeMs: [Double] = []
            for item in items.prefix(12) where item.id != selectedID {
                guard let tab = item.tab as? WebKitTab else { continue }
                if tab.isLoaded { tab.hibernate() }
                wakeMs.append(coreRuntimeMs { tab.wake() })
                tab.hibernate()
            }
            // A web view alone: with the tab's own configuration, and with a bare one on the same data store.
            let sample = try XCTUnwrap(items.last?.tab as? WebKitTab)
            var ownViewMs: [Double] = [], bareViewMs: [Double] = []
            for _ in 0..<5 {
                let own = engine.makeConfiguration(for: sample)
                ownViewMs.append(coreRuntimeMs { _ = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: own) })
                let bare = WKWebViewConfiguration()
                bare.websiteDataStore = own.websiteDataStore
                bareViewMs.append(coreRuntimeMs { _ = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: bare) })
            }
            // The first navigation of a new web view (WebKit creates the page then): own vs bare configuration, a load and
            // a restored back/forward list; and the observers a tab adds.
            var ownLoadMs: [Double] = [], bareLoadMs: [Double] = [], restoreMs: [Double] = [], kvoMs: [Double] = []
            var occlusionMs: [Double] = [], audioMs: [Double] = []
            let restoreData = try XCTUnwrap((try browser.selectedTab as? WebKitTab)?.captureInteractionState())
            var keep: [WKWebView] = []
            for k in 0..<5 {
                let url = fixtureURL("/core-runtime/page?i=view\(k)")
                let own = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: engine.makeConfiguration(for: sample))
                ownLoadMs.append(coreRuntimeMs { own.load(URLRequest(url: url)) })
                let bare = WKWebViewConfiguration()
                bare.websiteDataStore = own.configuration.websiteDataStore
                let bareView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: bare)
                bareLoadMs.append(coreRuntimeMs { bareView.load(URLRequest(url: url)) })
                let restored = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: engine.makeConfiguration(for: sample))
                restoreMs.append(coreRuntimeMs { restored.interactionState = restoreData })
                let observed = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: engine.makeConfiguration(for: sample))
                var observations: [NSKeyValueObservation] = []
                kvoMs.append(coreRuntimeMs {
                    observations = [observed.observe(\.url, options: [.new]) { _, _ in }, observed.observe(\.title, options: [.new]) { _, _ in },
                                    observed.observe(\.isLoading, options: [.new]) { _, _ in }, observed.observe(\.estimatedProgress, options: [.new]) { _, _ in },
                                    observed.observe(\.canGoBack, options: [.new]) { _, _ in }, observed.observe(\.canGoForward, options: [.new]) { _, _ in },
                                    observed.observe(\.hasOnlySecureContent, options: [.new]) { _, _ in }]
                    _ = observed.backForwardList.currentItem
                })
                occlusionMs.append(coreRuntimeMs { WebKitTab.ignoreWindowOcclusion(observed) })
                var audio: PlayingAudioObserver?
                audioMs.append(coreRuntimeMs { audio = PlayingAudioObserver(webView: observed) { _ in } })
                audio?.invalidate()
                observations.removeAll()
                keep += [own, bareView, restored, observed]
            }
            _ = await waitUntil(timeout: 2) { false }
            // A second navigation of a web view whose page exists, and a first one on a pool with a prewarmed process.
            var secondLoadMs: [Double] = [], prewarmedFirstLoadMs: [Double] = []
            for (k, view) in keep.enumerated() where k % 4 == 0 {
                secondLoadMs.append(coreRuntimeMs { view.load(URLRequest(url: fixtureURL("/core-runtime/page?i=second\(k)"))) })
            }
            for k in 0..<3 {
                let pool = WKProcessPool()
                let selector = NSSelectorFromString("_warmInitialProcess")
                guard pool.responds(to: selector) else { break }
                pool.perform(selector)
                _ = await waitUntil(timeout: 1) { false }
                let configuration = engine.makeConfiguration(for: sample)
                configuration.processPool = pool
                let view = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
                prewarmedFirstLoadMs.append(coreRuntimeMs { view.load(URLRequest(url: fixtureURL("/core-runtime/page?i=warm\(k)"))) })
                keep.append(view)
            }
            print(String(format: "PERF-METRIC core-runtime-webview-nav: tabs=%d secondLoadMs=%.2f prewarmedPoolFirstLoadMs=%.2f",
                         count, coreRuntimeMedian(secondLoadMs), coreRuntimeMedian(prewarmedFirstLoadMs)))
            _ = await waitUntil(timeout: 1) { false }
            keep.forEach { $0.stopLoading() }
            keep.removeAll()
            print(String(format: "PERF-METRIC core-runtime-webview: tabs=%d ownConfigurationViewMs=%.2f bareConfigurationViewMs=%.2f ownFirstLoadMs=%.2f bareFirstLoadMs=%.2f restoreInteractionStateMs=%.2f kvoMs=%.2f occlusionMs=%.2f audioObserverMs=%.2f",
                         count, coreRuntimeMedian(ownViewMs), coreRuntimeMedian(bareViewMs), coreRuntimeMedian(ownLoadMs),
                         coreRuntimeMedian(bareLoadMs), coreRuntimeMedian(restoreMs), coreRuntimeMedian(kvoMs),
                         coreRuntimeMedian(occlusionMs), coreRuntimeMedian(audioMs)))
            let profile = try XCTUnwrap(workspace.profile(space.profileID)).tabProfile
            var handlesMs: [Double] = []
            for round in 0..<3 {
                var made: [BrowserTabHandle] = []
                handlesMs.append(coreRuntimeMs {
                    for k in 0..<count {
                        made.append(engine.makeTab(id: UUID(), profile: profile, spaceID: space.id,
                                                   url: fixtureURL("/core-runtime/page?i=\(k)&r=\(round)", secondary: k % 2 == 1),
                                                   title: "Core \(k)", interactionState: nil, load: false))
                    }
                })
                made.forEach { $0.close() }
            }
            // Native memory of unloaded tabs: a second batch of `count` once the first one settled.
            _ = await waitUntil(timeout: 1.5) { false }
            let memoryBefore = coreRuntimeFootprintMB()
            try coreRuntimeSeed(count)
            _ = await waitUntil(timeout: 1.5) { false }
            let memoryAfter = coreRuntimeFootprintMB()
            print(String(format: "PERF-METRIC core-runtime-lifecycle-parts: tabs=%d wakeMs=%.2f makeUnloadedHandlesMs=%.2f perHandleUs=%.1f marginalUnloadedTabKB=%.1f",
                         count, coreRuntimeMedian(wakeMs), coreRuntimeMedian(handlesMs),
                         coreRuntimeMedian(handlesMs) * 1000 / Double(count), (memoryAfter - memoryBefore) * 1024 / Double(count)))
            print(String(format: "PERF-METRIC core-runtime-lifecycle: tabs=%d unloadedTabKB=%.1f selectMs=%.2f makeConfigurationMs=%.2f hibernateMs=%.2f notifyMs=%.2f visibleTabItemsMs=%.3f openTabsMs=%.3f selectedItemIDsMs=%.3f",
                         count, (footprintAfter - footprintBefore) * 1024 / Double(count), coreRuntimeMedian(selectMs),
                         coreRuntimeMedian(configMs), coreRuntimeMedian(hibernateMs), coreRuntimeMedian(notifyMs),
                         coreRuntimeMedian(childrenMs), coreRuntimeMedian(openTabsMs), coreRuntimeMedian(selectedIDsMs)))
        }
    }

    /// (Runtime e) A restored session of tabs on many sites whose icons are on disk: making the unloaded handles (each
    /// asks the icon store), then the icons arriving from disk: main-thread time, run loop wakeups, until every tab has
    /// its icon. Medians of 3.
    func testCoreRuntimeFaviconsFromDisk() async throws {
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = try browser.currentSpace
        let profile = try XCTUnwrap(workspace.profile(space.profileID)).tabProfile
        let engine = AereAppController.shared.engine
        let favicons = engine.favicons
        let folder = try XCTUnwrap(favicons.folder(for: profile.id))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func png(_ side: Int, _ k: Int) throws -> Data {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0))
            for x in 0..<side { for y in 0..<side { rep.setColor(NSColor(red: CGFloat(k % 10) / 10, green: CGFloat(x) / CGFloat(side), blue: CGFloat(y) / CGFloat(side), alpha: 1), atX: x, y: y) } }
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let sites = 100
        var createMs: [Double] = [], arriveMs: [Double] = [], busy: [Double] = [], wakeups: [Double] = []
        for round in 0..<3 {
            var urls: [URL] = []
            for k in 0..<sites {
                let origin = "https://site\(k)-r\(round).example"
                let digest = FaviconStore.fileStem(for: origin)
                try png(32, k).write(to: folder.appendingPathComponent("\(digest)-32.png"))
                try png(64, k).write(to: folder.appendingPathComponent("\(digest)-64.png"))
                urls.append(try XCTUnwrap(URL(string: origin + "/page")))
            }
            let counter = CoreRuntimeRunLoopCounter()
            counter.start()
            let cpuBefore = coreRuntimeMainThreadCPUms()
            var tabs: [BrowserTabHandle] = []
            let start = DispatchTime.now().uptimeNanoseconds
            createMs.append(coreRuntimeMs {
                for (k, url) in urls.enumerated() {
                    tabs.append(engine.makeTab(id: UUID(), profile: profile, spaceID: space.id, url: url, title: "Site \(k)",
                                               interactionState: nil, load: false))
                }
            })
            let arrived = await waitUntil(timeout: 10, pollIntervalMilliseconds: 5) { tabs.allSatisfy { $0.state.favicon != nil } }
            XCTAssertTrue(arrived, "Every restored tab gets its icon from disk")
            arriveMs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            counter.stop()
            busy.append(coreRuntimeMainThreadCPUms() - cpuBefore)
            wakeups.append(Double(counter.wakeups))
            tabs.forEach { $0.close() }
        }
        print(String(format: "PERF-METRIC core-runtime-favicons: sites=%d makeHandlesMs=%.2f allIconsMs=%.1f mainThreadCpuMs=%.1f mainWakeups=%.0f",
                     sites, coreRuntimeMedian(createMs), coreRuntimeMedian(arriveMs), coreRuntimeMedian(busy), coreRuntimeMedian(wakeups)))
    }

    /// (Runtime f) One fast 48 MB download from the fixture: main-thread CPU and run loop wakeups from start to finish
    /// (the progress observation hops to the main actor). Medians of 3.
    func testCoreRuntimeDownloadProgressCost() async throws {
        let body = Data(repeating: 0x61, count: 48 * 1024 * 1024)
        fixtureServer.registerRoute("/core-runtime/big.bin") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                         headers: ["Content-Disposition": "attachment; filename=\"core-runtime-big.bin\""], body: body)
        }
        let engine = AereAppController.shared.engine
        var cpu: [Double] = [], wakeups: [Double] = [], seconds: [Double] = [], updates: [Double] = []
        for round in 0..<3 {
            let counter = CoreRuntimeRunLoopCounter()
            counter.start()
            let cpuBefore = coreRuntimeMainThreadCPUms()
            let start = DispatchTime.now().uptimeNanoseconds
            try browser.openTab(url: fixtureURL("/core-runtime/big.bin?r=\(round)"))
            var item: DownloadItem?
            var seen = Set<Double>()
            let finished = await waitUntil(timeout: 60, pollIntervalMilliseconds: 5) {
                item = engine.downloads.items.last { $0.sourceURL?.query == "r=\(round)" }
                if let progress = item?.progress { seen.insert(progress) }
                return item?.status == .finished
            }
            XCTAssertTrue(finished, "The download finishes")
            seconds.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            cpu.append(coreRuntimeMainThreadCPUms() - cpuBefore)
            counter.stop()
            wakeups.append(Double(counter.wakeups))
            updates.append(Double(seen.count))
            if let destination = item?.destination { try? FileManager.default.removeItem(at: destination) }
        }
        print(String(format: "PERF-METRIC core-runtime-download: MB=48 seconds=%.2f mainThreadCpuMs=%.1f mainWakeups=%.0f progressValuesSeen=%.0f",
                     coreRuntimeMedian(seconds), coreRuntimeMedian(cpu), coreRuntimeMedian(wakeups), coreRuntimeMedian(updates)))
    }

    /// (Runtime b) Idle with 1 / 100 unloaded tabs (a restored session; the real app's budget and glance rules on) and,
    /// long only, 30 tabs each shown once: main run loop wakeups and timer passes, the app process's own wakeups / CPU,
    /// over a quiet window.
    func testCoreRuntimeIdleMainThread() async throws {
        coreRuntimeRegisterPage()
        let seconds = 10.0
        var cases: [(String, Int)] = [("unloaded", 1), ("unloaded", 100)]
        if coreRuntimeIsLong { cases.append(("visited", 30)) }
        for (kind, count) in cases {
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light", "--background-tab-budget=10",
                                                           "--glance-hibernate-seconds=120"])
            if kind == "unloaded" {
                let items = try coreRuntimeSeed(count)
                try browser.selectTab(id: try XCTUnwrap(items.first).id)
            } else {
                for k in 0..<count {
                    _ = try browser.openTab(url: fixtureURL("/core-runtime/page?i=\(k)"))
                    try await Task.sleep(for: .milliseconds(400))
                }
            }
            _ = await waitUntil(timeout: 15) { (try? self.browser.selectedTab?.state.isLoading) == false }
            try await Task.sleep(for: .seconds(kind == "visited" ? 6 : 3))
            let counter = CoreRuntimeRunLoopCounter()
            counter.start()
            let before = Self.sampleTotals()
            let start = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .seconds(seconds))
            let after = Self.sampleTotals()
            counter.stop()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            // Which timers the main run loop holds (interval and callout), to tell the app's from the test host's.
            let description = (CFCopyDescription(CFRunLoopGetMain()) as String?) ?? ""
            let timers = description.components(separatedBy: "\n").filter { $0.contains("CFRunLoopTimer") }.map { line -> String in
                let interval = line.range(of: "interval = ").map { String(line[$0.upperBound...].prefix { $0 != "," }) } ?? "?"
                let callout = line.range(of: "callout = ").map { String(line[$0.upperBound...].prefix { $0 != " " && $0 != "," }) } ?? "?"
                return "\(interval)s:\(callout)"
            }
            print("PERF-METRIC core-runtime-idle-timers: kind=\(kind) tabs=\(count) count=\(timers.count) \(Set(timers).sorted().joined(separator: " "))")
            // The same window in a nested run loop (no XCTest async wait polling the main run loop).
            let nested = CoreRuntimeRunLoopCounter()
            nested.start()
            let nestedStart = DispatchTime.now().uptimeNanoseconds
            RunLoop.main.run(until: Date().addingTimeInterval(5))
            nested.stop()
            let nestedSeconds = Double(DispatchTime.now().uptimeNanoseconds - nestedStart) / 1e9
            print(String(format: "PERF-METRIC core-runtime-idle-nested: kind=%@ tabs=%d seconds=%.1f mainWakeupsPerSec=%.2f timerPassesPerSec=%.2f",
                         kind, count, nestedSeconds, Double(nested.wakeups) / nestedSeconds, Double(nested.timerPasses) / nestedSeconds))
            let window = Self.window(from: before, to: after, seconds: elapsed)
            let app = window.byKind["app"]
            print(String(format: "PERF-METRIC core-runtime-idle: kind=%@ tabs=%d seconds=%.1f mainWakeupsPerSec=%.2f timerPassesPerSec=%.2f appCpuPercent=%.3f appWakeupsPerSec=%.1f",
                         kind, count, elapsed, Double(counter.wakeups) / elapsed, Double(counter.timerPasses) / elapsed,
                         app?.cpuPercent ?? -1, app?.wakeups ?? -1))
        }
    }
}

// MARK: Runtime stream, QA: adversarial favicon disk batches (#1006, #1007)

extension PerfAndDeadCodeE2ETests {
    private func coreFavPNG(_ side: Int, _ k: Int) -> Data {
        IconBytes.png(side: side, color: NSColor(srgbRed: CGFloat(k % 10) / 10, green: 0.4, blue: 0.7, alpha: 1))
    }

    /// Writes an origin's two icon files for a profile (optionally damaged).
    private func coreFavWrite(_ store: FaviconStore, _ profile: UUID, _ origin: String, k: Int,
                              large: Data? = nil, small: Data? = nil) throws {
        let folder = try XCTUnwrap(store.folder(for: profile))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = FaviconStore.fileStem(for: origin)
        try (small ?? coreFavPNG(32, k)).write(to: folder.appendingPathComponent("\(stem)-32.png"))
        try (large ?? coreFavPNG(64, k)).write(to: folder.appendingPathComponent("\(stem)-64.png"))
    }

    private func coreFavTab(_ engine: WebKitTabEngine, _ profile: TabProfile, _ url: String) throws -> BrowserTabHandle {
        engine.makeTab(id: UUID(), profile: profile, spaceID: nil, url: try XCTUnwrap(URL(string: url)), title: "t",
                       interactionState: nil, load: false)
    }

    private func coreFavIdle(_ ms: Int = 400) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

    /// Real-path edge cases of the batched disk lookup: duplicate keys and two profiles in one batch, corrupt /
    /// truncated / bomb files, files deleted before the read, removal while a batch or a fetch is in flight, incognito,
    /// a tab that navigated away before the batch landed, and a miss followed by a real fetch.
    func testCoreRuntimeFaviconBatchAdversarial() async throws {
        let engine = AereAppController.shared.engine
        let store = engine.favicons
        func profile(incognito: Bool = false) -> TabProfile {
            TabProfile(id: UUID(), dataStoreID: nil, isIncognito: incognito)
        }
        var made: [UUID] = []
        defer { made.forEach { store.removeAll(for: $0) } }
        func widths(_ image: NSImage?) -> [Int] { (image?.representations ?? []).map(\.pixelsWide).sorted() }

        // 1. The same key asked twice and two profiles in one batch: one read per key, every tab gets its icon.
        let p1 = profile(), p2 = profile()
        made += [p1.id, p2.id]
        var tabs: [BrowserTabHandle] = []
        let hitsBefore = store.diskHits
        for (n, p) in [p1, p2].enumerated() {
            for k in 0..<3 {
                let origin = "https://batch\(k).example"
                try coreFavWrite(store, p.id, origin, k: k + n)
                tabs.append(try coreFavTab(engine, p, origin + "/a"))
                tabs.append(try coreFavTab(engine, p, origin + "/b"))
            }
        }
        let arrived = await waitUntil(timeout: 10, pollIntervalMilliseconds: 5) { tabs.allSatisfy { $0.state.favicon != nil } }
        XCTAssertTrue(arrived, "Every tab of both profiles gets its icon from the one batch")
        XCTAssertEqual(store.diskHits - hitsBefore, 6, "One disk hit per profile + origin, not per tab")
        XCTAssertEqual(widths(tabs[0].state.favicon), [32, 64])
        XCTAssertNotEqual(tabs[0].state.favicon === tabs[6].state.favicon, true, "Different profiles keep their own icons")
        tabs.forEach { $0.close() }

        // 2. Corrupt, truncated, empty and bomb files are a miss; a real fetch then replaces them.
        let p3 = profile()
        made.append(p3.id)
        let good = coreFavPNG(128, 3)
        fixtureServer.registerRoute("/core-fav/good.png") { _ in .init(contentType: "image/png", body: good) }
        let pageURL = fixtureURL("/core-fav/page")
        let origin = try XCTUnwrap(Workspace.origin(of: pageURL))
        let bomb = IconBytes.pngClaiming(width: 100_000, height: 100_000)
        for (name, large, small) in [("truncated", coreFavPNG(64, 1).prefix(40), coreFavPNG(32, 1)),
                                     ("empty", Data(), Data()),
                                     ("garbage", Data(repeating: 0x41, count: 900), Data(repeating: 0x42, count: 300)),
                                     ("bomb", bomb, bomb)] as [(String, Data, Data)] {
            try coreFavWrite(store, p3.id, origin, k: 1, large: large, small: small)
            let before = store.diskHits
            let broken = try coreFavTab(engine, p3, pageURL.absoluteString)
            await coreFavIdle()
            XCTAssertNil(broken.state.favicon, "\(name) file: no icon")
            XCTAssertEqual(store.diskHits, before, "\(name) file: not a disk hit")
            broken.close()
        }
        let tab3 = try coreFavTab(engine, p3, pageURL.absoluteString)
        store.pageReportedIcons([DeclaredIcon(href: fixtureURL("/core-fav/good.png").absoluteString, rel: "icon", sizes: "128x128", type: "")],
                                pageURL: pageURL, profile: p3)
        let fetched = await waitUntil(timeout: 10) { tab3.state.favicon != nil }
        XCTAssertTrue(fetched, "A damaged file does not block the fetch (#1007)")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/core-fav/good.png"), 1)
        let sibling = try coreFavTab(engine, p3, pageURL.absoluteString)
        XCTAssertNotNil(sibling.state.favicon, "Later handles get it from memory at once")
        sibling.close(); tab3.close()
        let stem = FaviconStore.fileStem(for: origin)
        let written = try Data(contentsOf: try XCTUnwrap(store.folder(for: p3.id)).appendingPathComponent("\(stem)-64.png"))
        XCTAssertNotNil(NSBitmapImageRep(data: written), "The damaged file was replaced by a valid one")

        // 3. A disk miss, then a page reporting icons: fetch, show, remember.
        let p4 = profile()
        made.append(p4.id)
        let missTab = try coreFavTab(engine, p4, pageURL.absoluteString)
        await coreFavIdle(200)
        XCTAssertNil(missTab.state.favicon)
        store.pageReportedIcons([DeclaredIcon(href: fixtureURL("/core-fav/good.png").absoluteString, rel: "icon", sizes: "", type: "")],
                                pageURL: pageURL, profile: p4)
        let afterMiss = await waitUntil(timeout: 10) { missTab.state.favicon != nil }
        XCTAssertTrue(afterMiss, "The fetch after a remembered miss shows the icon")
        let again = try coreFavTab(engine, p4, pageURL.absoluteString)
        XCTAssertNotNil(again.state.favicon)
        again.close(); missTab.close()

        // 4. Profile removal while a batch is in flight: nothing arrives, nothing is left on disk.
        let p5 = profile()
        made.append(p5.id)
        var doomed: [BrowserTabHandle] = []
        for k in 0..<4 {
            let o = "https://doomed\(k).example"
            try coreFavWrite(store, p5.id, o, k: k)
            doomed.append(try coreFavTab(engine, p5, o + "/"))
        }
        store.removeAll(for: p5.id)
        await coreFavIdle(600)
        XCTAssertTrue(doomed.allSatisfy { $0.state.favicon == nil }, "A removed profile's batch never shows icons (#1006)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.folder(for: p5.id)).path))
        doomed.forEach { $0.close() }

        // ... and while a fetch is in flight: its late write is removed again.
        let p6 = profile()
        made.append(p6.id)
        let slow = coreFavPNG(128, 5)
        fixtureServer.registerRoute("/core-fav/slow.png") { _ in .init(contentType: "image/png", body: slow, delay: 0.7) }
        let slowTab = try coreFavTab(engine, p6, fixtureURL("/core-fav/slowpage").absoluteString)
        store.pageReportedIcons([DeclaredIcon(href: fixtureURL("/core-fav/slow.png").absoluteString, rel: "icon", sizes: "", type: "")],
                                pageURL: fixtureURL("/core-fav/slowpage"), profile: p6)
        store.removeAll(for: p6.id)
        let requested = await waitUntil(timeout: 10) { self.fixtureServer.requestCount(matchingPath: "/core-fav/slow.png") >= 1 }
        XCTAssertTrue(requested)
        await coreFavIdle(1500)
        XCTAssertNil(slowTab.state.favicon, "A fetch that finishes after removal shows nothing (#1006)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.folder(for: p6.id)).path),
                       "...and leaves no files of the removed profile")
        slowTab.close()

        // 5. Incognito never reads the disk.
        let p7 = profile(incognito: true)
        made.append(p7.id)
        try coreFavWrite(store, p7.id, "https://private.example", k: 2)
        let beforeIncognito = store.diskHits
        let secret = try coreFavTab(engine, p7, "https://private.example/")
        await coreFavIdle()
        XCTAssertNil(secret.state.favicon)
        XCTAssertEqual(store.diskHits, beforeIncognito)
        secret.close()

        // 6. A tab that navigated to another origin before the batch landed gets nothing from the old origin.
        let p8 = profile()
        made.append(p8.id)
        try coreFavWrite(store, p8.id, "https://nav-a.example", k: 4)
        let mover = try coreFavTab(engine, p8, "https://nav-a.example/")
        mover.state.url = URL(string: "https://nav-b.example/")
        await coreFavIdle()
        XCTAssertNil(mover.state.favicon, "The icon of the origin it left is not shown")
        mover.close()

        // 7. Files deleted between the handle and the read: a miss, no crash.
        let p9 = profile()
        made.append(p9.id)
        try coreFavWrite(store, p9.id, "https://vanish.example", k: 6)
        let vanish = try coreFavTab(engine, p9, "https://vanish.example/")
        try FileManager.default.removeItem(at: try XCTUnwrap(store.folder(for: p9.id)))
        await coreFavIdle()
        XCTAssertNil(vanish.state.favicon)
        vanish.close()
    }
}


// MARK: - Size stream (store, content blocking, dead code)

extension PerfAndDeadCodeE2ETests {
    /// (#1010) Store audit probe: the hot paths through a real on-disk `AereStore` on its own queue. Prints
    /// `CORE-SIZE-METRIC` lines (median of 3 fresh stores) and checks the results are right, not only fast.
    func testCoreSizeStoreHotPaths() async throws {
        var visits: [Double] = [], searches: [Double] = [], saves: [Double] = [], deletes: [Double] = []
        for round in 0..<3 {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aere-core-size-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let (store, snapshot) = try await AereStore.open(at: dir.appendingPathComponent("aere.sqlite"))
            let profile = try XCTUnwrap(snapshot.profiles.first).id
            let space = snapshot.spaces.first?.id

            var t = Date()
            for i in 0..<3000 {
                let url = try XCTUnwrap(URL(string: "https://site\(i % 40).example.com/page/\(i)"))
                store.recordVisit(profileID: profile, url: url, title: "Page number \(i) about topic\(i % 25)")
            }
            store.flush()
            visits.append(Date().timeIntervalSince(t) * 1000)
            let count = await store.historyCount(profileID: profile)
            XCTAssertEqual(count, 3000, "round \(round)")

            t = Date()
            for i in 0..<200 {
                let hits = await store.searchHistory(profileID: profile, text: "topic\(i % 25) pag")
                XCTAssertFalse(hits.isEmpty)
            }
            searches.append(Date().timeIntervalSince(t) * 1000)

            let now = Date()
            let items = (0..<2000).map { i in
                SidebarItemRecord(id: UUID(), profileID: profile, spaceID: space, section: .today, kind: .tab, parentID: nil,
                                  sortOrder: i, url: "https://example.com/\(i)", title: "Tab \(i)", interactionState: nil,
                                  isExpanded: false, lastActiveAt: now, createdAt: now)
            }
            t = Date()
            store.saveItems(items)
            store.flush()
            saves.append(Date().timeIntervalSince(t) * 1000)

            t = Date()
            let removed = await store.deleteHistory(profileID: profile, host: "site7.example.com")
            deletes.append(Date().timeIntervalSince(t) * 1000)
            XCTAssertEqual(removed, 75)
            store.close()
        }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        print(String(format: "CORE-SIZE-METRIC store: 3000 recordVisit %.0f ms, 200 FTS searches %.0f ms, saveItems(2000) %.0f ms, deleteHistory(host) %.0f ms",
                     median(visits), median(searches), median(saves), median(deletes)))
    }

    // MARK: QA of the size stream (#1011 and up)

    /// Reference copy of the path-regex rule as it was inline before the size pass (git 398667e): a rule with a valid
    /// pattern applies only when the pattern matches path + "?" + query; a broken pattern leaves the rule applying.
    private static func oldPathApplies(_ pattern: String?, _ url: URL) -> Bool {
        let pathAndQuery = url.path + (url.query.map { "?" + $0 } ?? "")
        if let pathRegex = pattern,
           let regex = try? NSRegularExpression(pattern: pathRegex),
           regex.firstMatch(in: pathAndQuery, range: NSRange(pathAndQuery.startIndex..., in: pathAndQuery)) == nil {
            return false
        }
        return true
    }

    /// (#1011) `ScriptletCatalog.pathMatches` (shared with `ExtendedCssEngine`) equals the old inline test over many
    /// patterns (none, path only, query only, both, anchors, invalid, empty, unicode) and URLs (no path, empty query,
    /// percent-encoded, fragments, ports, credentials), and both engines' `matchingRules` keep exception handling.
    func testCoreSizeQAPathMatchesParityWithOldInlineCode() throws {
        let patterns: [String?] = [nil, "", "^/ads/", "/ads", "\\?id=\\d+", "^/a/b\\?x=1&y=2$", "^$", "^/$", "(", "[", "*abc", "(?<n", "\\", "^/caf\u{e9}",
                                   "%20", "^/a%20b", "a b", "^/\\?", ".*", "^/(foo|bar)/\\?q", "\\p{L}+", "(?i)^/ADS", "^/ads/$|\\?utm"]
        let urls = ["https://example.com", "https://example.com/", "https://example.com/?", "https://example.com/ads/banner.js",
                    "https://example.com/ads/x?id=42", "https://example.com/p?id=abc", "https://example.com/a/b?x=1&y=2",
                    "https://example.com/a%20b/c", "https://example.com/caf%C3%A9", "https://example.com/caf\u{e9}",
                    "https://example.com/foo/?q=1", "https://example.com/ADS/z", "https://example.com/x#/ads/", "https://example.com:8443/ads/",
                    "https://user:pw@example.com/ads/?utm=1", "https://example.com/a?b?c", "https://example.com/%00/x", "http://[::1]/ads/",
                    "https://example.com/" + String(repeating: "a", count: 5000) + "?q=" + String(repeating: "b", count: 5000)]
        var compared = 0
        for pattern in patterns {
            for string in urls {
                guard let url = URL(string: string) else { continue }
                XCTAssertEqual(ScriptletCatalog.pathMatches(pattern, in: url), Self.oldPathApplies(pattern, url), "pattern \(pattern ?? "nil") url \(string.prefix(60))")
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 300)

        // A broken pattern keeps applying; a valid non-matching one removes the rule; exceptions use the same test.
        let url = try XCTUnwrap(URL(string: "https://example.com/ok?x=1"))
        func scriptlet(_ path: String?, exception: Bool = false, name: String = "set-constant") -> ScriptletRule {
            ScriptletRule(name: name, args: ["a", "1"], isException: exception, permittedDomains: [], restrictedDomains: [], pathRegex: path)
        }
        let rules = [scriptlet("("), scriptlet("^/nope"), scriptlet("^/ok\\?x=1$"), scriptlet(nil)]
        XCTAssertEqual(ScriptletCatalog.matchingRules(from: rules, for: url), [rules[0], rules[2], rules[3]])
        let withException = [scriptlet("^/ok"), scriptlet("^/nope", exception: true), scriptlet("^/ok", exception: true, name: "other")]
        XCTAssertEqual(ScriptletCatalog.matchingRules(from: withException, for: url).count, 1, "an exception whose path doesn't match doesn't cancel")
        XCTAssertTrue(ScriptletCatalog.matchingRules(from: rules, for: try XCTUnwrap(URL(string: "about:blank"))).isEmpty, "no host: no rules")

        func css(_ path: String?, selector: String = ".ad", exception: Bool = false) -> ExtendedCssRule {
            ExtendedCssRule(rawContent: "example.com##\(selector)", selector: selector, style: nil, isException: exception, isExtended: false,
                            permittedDomains: [], restrictedDomains: [], pathRegex: path)
        }
        let cssRules = [css("["), css("^/nope", selector: ".b"), css("^/ok\\?x=1$", selector: ".c"), css(nil, selector: ".d"), css("^/ok", selector: ".c", exception: true)]
        let selectors = ExtendedCssEngine.matchingRules(from: cssRules, for: url, disableGeneric: false, disableSpecific: false).map(\.selector)
        XCTAssertEqual(selectors, [".ad", ".d"], "invalid pattern applies, non-match drops, matching exception removes its selector")
    }

    /// Opens a store, records visits, closes it, lets `edit` rewrite the file with raw SQL, and reopens it.
    private func storeWithHostileRows(_ edit: (OpaquePointer) throws -> Void, vectors: Bool = false) async throws -> (AereStore, UUID, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aere-core-size-qa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("aere.sqlite")
        let (store, snapshot) = try await AereStore.open(at: file)
        let profile = try XCTUnwrap(snapshot.profiles.first).id
        for i in 0..<6 {
            let url = try XCTUnwrap(URL(string: "https://good\(i).example.com/zebra\(i)"))
            store.recordVisit(profileID: profile, url: url, title: "zebra page \(i)")
            if vectors {
                var v = [Float](repeating: 0, count: 4); v[0] = 1
                store.upsertPageVector(profileID: profile, url: url, model: "m", titleHash: 1, hasText: true,
                                       vector: VectorMath.encode(v))
            }
        }
        store.flush()
        store.close()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        try edit(try XCTUnwrap(db))
        let (reopened, _) = try await AereStore.open(at: file)
        return (reopened, profile, dir)
    }

    private func sql(_ db: OpaquePointer, _ statement: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, statement, nil, nil, &err) == SQLITE_OK else {
            let message = err.map { String(cString: $0) } ?? "?"
            sqlite3_free(err)
            throw NSError(domain: "sql", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    /// (#1012) A stored URL that no longer parses (hand-edited file, older format) is skipped by `HistoryHit(row:)` in all
    /// three readers, the others keep coming, nothing crashes, and limits still count only returned rows' neighbours.
    func testCoreSizeQAHistoryHitSkipsUnparseableStoredURLs() async throws {
        let (store, profile, dir) = try await storeWithHostileRows({ db in
            try self.sql(db, "UPDATE history SET url = 'http://[bad zebra' WHERE url LIKE '%good0%'")
            try self.sql(db, "UPDATE history SET url = '' WHERE url LIKE '%good1%'")
            try self.sql(db, "UPDATE history SET url = 'https://exa mple.com/ zebra' WHERE url LIKE '%good2%'")
        }, vectors: false)
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let search = await store.searchHistory(profileID: profile, text: "zebra", limit: 50)
        let list = await store.historyEntries(profileID: profile, limit: 50)
        let filtered = await store.historyEntries(profileID: profile, text: "zebra", limit: 50)
        let total = await store.historyCount(profileID: profile)
        XCTAssertEqual(total, 6)
        for (name, hits) in [("search", search), ("list", list), ("filtered list", filtered)] {
            XCTAssertTrue(hits.contains { $0.url.host == "good5.example.com" }, "\(name) keeps good rows")
            XCTAssertTrue(hits.contains { $0.url.host == "good3.example.com" }, "\(name) keeps good rows")
            XCTAssertFalse(hits.contains { $0.url.absoluteString.contains("bad") }, "\(name) skips unparseable")
            XCTAssertLessThanOrEqual(hits.count, 6)
            XCTAssertGreaterThanOrEqual(hits.count, 3, "\(name) at least the clearly good rows")
            XCTAssertTrue(hits.allSatisfy { !$0.title.isEmpty && $0.visitCount == 1 })
        }
        XCTAssertEqual(search.map(\.title).sorted().first(where: { $0.hasSuffix("5") }), "zebra page 5")
    }

    /// (Size QA) The meaning lookup's second query goes through the same row mapper: a vector whose history URL went bad is
    /// dropped without disturbing the other scores or their order.
    func testCoreSizeQAMeaningLookupSkipsUnparseableHistoryRows() async throws {
        let (store, profile, dir) = try await storeWithHostileRows({ db in
            try self.sql(db, "UPDATE page_vectors SET url = 'http://[bad' WHERE url LIKE '%good0%'")
            try self.sql(db, "UPDATE history SET url = 'http://[bad' WHERE url LIKE '%good0%'")
        }, vectors: true)
        defer { store.close(); try? FileManager.default.removeItem(at: dir) }
        let hits = await store.nearestPages(profileID: profile, model: "m", query: [1, 0, 0, 0], limit: 10, minScore: 0.5)
        XCTAssertEqual(hits.count, 5)
        XCTAssertTrue(hits.allSatisfy { abs($0.score - 1) < 1e-4 && !$0.hit.url.absoluteString.contains("bad") })
        let none = await store.nearestPages(profileID: profile, model: "m", query: [1, 0, 0, 0], limit: 0, minScore: 0)
        XCTAssertTrue(none.isEmpty)
        let wrongSize = await store.nearestPages(profileID: profile, model: "m", query: [1, 0], limit: 5, minScore: 0)
        XCTAssertTrue(wrongSize.isEmpty, "a vector of another size never matches")
    }

    /// (Size QA) The picker's icon and preset buttons still carry their ids, labels, tooltips, values, sizes, flipped
    /// geometry, first-mouse and hover redraw after sharing `SpaceColorHoverButton`.
    func testCoreSizeQAColourPickerButtonsKeepTheirContract() throws {
        final class Sink: NSObject { @objc func hit(_ sender: Any?) {} }
        let sink = Sink()
        let icon = SpaceColorIconButton(.plus, identifier: "aere.spaceColorAdd", label: "Add colour", target: sink, action: #selector(Sink.hit(_:)))
        XCTAssertEqual(icon.frame.size, NSSize(width: 28, height: 28))
        XCTAssertEqual(icon.identifier?.rawValue, "aere.spaceColorAdd")
        XCTAssertEqual(icon.accessibilityIdentifier(), "aere.spaceColorAdd")
        XCTAssertEqual(icon.accessibilityLabel(), "Add colour")
        XCTAssertEqual(icon.toolTip, "Add colour")
        XCTAssertEqual(icon.accessibilityValue() as? String, "")
        icon.isOn = true
        XCTAssertEqual(icon.accessibilityValue() as? String, "selected")
        icon.isOn = false
        XCTAssertEqual(icon.accessibilityValue() as? String, "")
        XCTAssertTrue(icon.isFlipped)
        XCTAssertFalse(icon.mouseDownCanMoveWindow)
        XCTAssertTrue(icon.acceptsFirstMouse(for: nil))
        XCTAssertFalse(icon.isBordered)
        XCTAssertTrue(icon.target === sink)
        XCTAssertEqual(icon.action, #selector(Sink.hit(_:)))

        let presets = SpaceColor.presets
        XCTAssertFalse(presets.isEmpty)
        for preset in presets {
            let swatch = SpaceColorSwatchButton(preset: preset, target: sink, action: #selector(Sink.hit(_:)))
            XCTAssertEqual(swatch.frame.size, NSSize(width: 30, height: 30))
            XCTAssertEqual(swatch.identifier?.rawValue, "aere.spaceColorPreset.\(preset.key)")
            XCTAssertEqual(swatch.accessibilityLabel(), preset.name)
            XCTAssertEqual(swatch.toolTip, preset.name)
            XCTAssertEqual(swatch.accessibilityValue() as? String, "")
            swatch.isChosen = true
            XCTAssertEqual(swatch.accessibilityValue() as? String, "selected")
            XCTAssertTrue(swatch.isFlipped && swatch.acceptsFirstMouse(for: nil) && !swatch.mouseDownCanMoveWindow)
        }

        // Hover: entering / leaving redraws; repeated tracking-area updates never stack areas (rapid layout passes).
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView?.addSubview(icon)
        for _ in 0..<20 { icon.updateTrackingAreas() }
        XCTAssertEqual(icon.trackingAreas.filter { $0.owner === icon }.count, 1)
        icon.display()
        icon.needsDisplay = false
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        icon.mouseEntered(with: event)
        XCTAssertTrue(icon.needsDisplay, "hover enter redraws")
        icon.display(); icon.needsDisplay = false
        icon.mouseExited(with: event)
        XCTAssertTrue(icon.needsDisplay, "hover exit redraws")
        icon.needsDisplay = false
        icon.isEnabled = false
        XCTAssertTrue(icon.needsDisplay)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            icon.display()
        }
    }

    /// (Size QA) The shared mark runner behind both captures and PDF export marks: a mark set in the document is seen,
    /// another token isn't, and a navigation (new document, fresh world) loses it, so an export would stop.
    func testCoreSizeQAExportMarkRunnerDetectsNavigationAndBadScripts() async throws {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let web = try webView(of: tab)
        let set = await WebKitTab.runCaptureScript("window.__aereExportMark = token; return true;", token: "t1", in: web)
        XCTAssertTrue(set)
        let seen = await WebKitTab.runCaptureScript("return window.__aereExportMark === token;", token: "t1", in: web)
        XCTAssertTrue(seen)
        let other = await WebKitTab.runCaptureScript("return window.__aereExportMark === token;", token: "t2", in: web)
        XCTAssertFalse(other)
        let broken = await WebKitTab.runCaptureScript("throw new Error('x');", token: "t1", in: web)
        XCTAssertFalse(broken, "a script error is false, never a crash or hang")
        let nonBool = await WebKitTab.runCaptureScript("return 5;", token: "t1", in: web)
        XCTAssertFalse(nonBool)
        // Rapid concurrent calls all answer.
        let results = await withTaskGroup(of: Bool.self) { group -> [Bool] in
            for _ in 0..<30 { group.addTask { @MainActor in await WebKitTab.runCaptureScript("return window.__aereExportMark === token;", token: "t1", in: web) } }
            var all: [Bool] = []
            for await r in group { all.append(r) }
            return all
        }
        XCTAssertEqual(results.count, 30)
        XCTAssertTrue(results.allSatisfy { $0 })
        tab.load(fixtureURL("/page-b"))
        let moved = await waitUntil(timeout: 10) { tab.state.url?.path == "/page-b" && !tab.state.isLoading }
        XCTAssertTrue(moved)
        let after = await WebKitTab.runCaptureScript("return window.__aereExportMark === token;", token: "t1", in: web)
        XCTAssertFalse(after, "a new document starts without the mark")
    }
}

// MARK: - Size pass 2 QA

/// (Size pass 2 QA) The refactors of the second size pass must behave like the code they replaced: launch
/// flags, prompts answered once, find / Reader / feed answers on closed tabs, sidebar move rules, the damaged Easel
/// save order (#362), and content blocking with one shared set of filter shards.
extension PerfAndDeadCodeE2ETests {
    // MARK: Launch options

    /// The parse as it was before the pass (every field the pass touched), ported as an oracle.
    private struct OldParse {
        var seed: String, style: String?, search: String?
        var hibernation: Double, archive: Double, retention: Double, liveRefresh: Double, liveTimeout: Double
        var dwell: Double, blocklistInterval: Double
        var blocklist: [URL]?
        var importHome: URL?, installed: Set<String>
        var explicitID: String?
        var nonIntrusive: Bool, reduceMotion: Bool, uiTesting: Bool
        var translation: String?

        static func value(_ prefix: String, _ arguments: [String]) -> String? {
            for argument in arguments where argument.hasPrefix(prefix) {
                let value = String(argument.dropFirst(prefix.count))
                if !value.isEmpty { return value }
            }
            return nil
        }

        init(_ arguments: [String], _ environment: [String: String]) {
            let isHost = true  // the test host: `XCTestConfigurationFilePath` is always present here
            uiTesting = arguments.contains("--ui-testing") || isHost
            nonIntrusive = arguments.contains("--non-intrusive-testing") || uiTesting || isHost
            reduceMotion = arguments.contains("--reduce-motion")
            explicitID = Self.value("--ui-testing-storage-id=", arguments).flatMap { AereLaunchOptions.isValidStorageID($0) ? $0 : nil }
            seed = Self.value("--seed-fixture=", arguments) ?? "empty"
            style = arguments.firstIndex(of: "-AppleInterfaceStyle").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            search = environment["AERE_SEARCH_URL_TEMPLATE"].flatMap { $0.contains("%s") ? $0 : nil }
            func seconds(_ prefix: String, _ fallback: Double) -> Double {
                guard let raw = Self.value(prefix, arguments), let value = TimeInterval(raw), value > 0, value.isFinite else { return fallback }
                return value
            }
            hibernation = seconds("--hibernation-threshold-seconds=", AereLaunchOptions.defaultHibernationThreshold)
            archive = seconds("--archive-threshold-seconds=", AereLaunchOptions.defaultArchiveThreshold)
            retention = seconds("--archive-retention-seconds=", ArchivePolicy.retention)
            liveRefresh = seconds("--live-folder-refresh-seconds=", LiveFolderPolicy.refreshInterval)
            liveTimeout = seconds("--live-folder-timeout-seconds=", LiveFeedLimits.defaultTimeout)
            dwell = seconds("--history-dwell-seconds=", HistoryVectorIndex.defaultDwell)
            blocklistInterval = seconds("--blocklist-update-interval-seconds=", FilterListManager.defaultUpdateInterval)
            blocklist = Self.value("--blocklist-urls=", arguments).map { raw in
                raw.split(separator: ",").compactMap { URL(string: String($0)) }.filter {
                    ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil
                }
            }
            importHome = Self.value("--import-home=", arguments).map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            }
            installed = Set((Self.value("--import-installed-apps=", arguments) ?? "").split(separator: ",").map(String.init))
            translation = TranslationLanguage.normalized(Self.value("--translation-target=", arguments)) ?? "en"
        }
    }

    /// (#1013) Every flag of the launch parse gives what the old parse gave, on argument lists with empty values,
    /// repeats, junk numbers, hostile storage ids and bad URLs.
    func testCoreSize2QALaunchOptionsParseLikeTheOldCode() throws {
        let cases: [([String], [String: String])] = [
            ([], [:]),
            (["--ui-testing", "--reduce-motion", "--non-intrusive-testing"], [:]),
            (["--hibernation-threshold-seconds=5", "--archive-threshold-seconds=0", "--archive-retention-seconds=-3",
              "--live-folder-refresh-seconds=nan", "--live-folder-timeout-seconds=inf", "--history-dwell-seconds=2.5",
              "--blocklist-update-interval-seconds=1e2"], [:]),
            (["--hibernation-threshold-seconds=", "--hibernation-threshold-seconds=9", "--archive-threshold-seconds=x"], [:]),
            (["--seed-fixture=", "--seed-fixture=full", "--seed-fixture=late"], [:]),
            (["--ui-testing-storage-id=../evil"], [:]), (["--ui-testing-storage-id=a/b"], [:]),
            (["--ui-testing-storage-id=a\\b"], [:]), (["--ui-testing-storage-id="], [:]),
            (["--ui-testing-storage-id=ok_id-1"], [:]), (["--ui-testing-storage-id=\(UUID().uuidString)"], [:]),
            (["--ui-testing-storage-id=é"], [:]),
            (["-AppleInterfaceStyle", "Dark"], [:]), (["-AppleInterfaceStyle"], [:]), (["x", "-AppleInterfaceStyle", "--ui-testing"], [:]),
            (["--blocklist-urls=ftp://a/b,http://127.0.0.1:1/x,notaurl,https://h/y,,http://,HTTPS://UP.example/z"], [:]),
            (["--blocklist-urls="], [:]),
            (["--import-installed-apps=a,b,,c,a", "--import-home=~/size2-home"], [:]),
            (["--import-home="], [:]),
            (["--translation-target=fr"], [:]), (["--translation-target=xx!"], [:]), (["--translation-target="], [:]),
            (["--translation-target=zh_TW"], [:]), (["--translation-target=und"], [:]),
            ([], ["AERE_SEARCH_URL_TEMPLATE": "https://s.example/?q=%s"]),
            ([], ["AERE_SEARCH_URL_TEMPLATE": "https://s.example/?q="]),
            ([], ["AERE_FIXTURE_BASE_URL": "http://127.0.0.1:9", "AERE_FIXTURE_SECONDARY_URL": "not a url ::",
                  "AERE_EXTENSION_FIXTURE_DIR": "/tmp/size2-ext"]),
        ]
        for (arguments, environment) in cases {
            let new = AereLaunchOptions.parse(arguments: arguments, environment: environment, createDirectories: false)
            let old = OldParse(arguments, environment)
            let label = "\(arguments) \(environment)"
            XCTAssertEqual(new.isUITesting, old.uiTesting, label)
            XCTAssertEqual(new.isNonIntrusiveTesting, old.nonIntrusive, label)
            XCTAssertEqual(new.reduceMotion, old.reduceMotion, label)
            XCTAssertEqual(new.explicitStorageID, old.explicitID != nil, label)
            if let explicit = old.explicitID { XCTAssertEqual(new.storageID, explicit, label) }
            XCTAssertEqual(new.seedFixture, old.seed, label)
            XCTAssertEqual(new.interfaceStyle, old.style, label)
            XCTAssertEqual(new.searchURLTemplate, old.search, label)
            XCTAssertEqual(new.hibernationThreshold, old.hibernation, label)
            XCTAssertEqual(new.archiveThreshold, old.archive, label)
            XCTAssertEqual(new.archiveRetention, old.retention, label)
            XCTAssertEqual(new.liveFolderRefreshInterval, old.liveRefresh, label)
            XCTAssertEqual(new.liveFolderFetchTimeout, old.liveTimeout, label)
            XCTAssertEqual(new.historyDwellSeconds, old.dwell, label)
            XCTAssertEqual(new.blocklistUpdateInterval, old.blocklistInterval, label)
            XCTAssertEqual(new.blocklistURLs, old.blocklist, label)
            XCTAssertEqual(new.importHome, old.importHome, label)
            XCTAssertEqual(new.importInstalledApps, old.installed, label)
            XCTAssertEqual(new.translationPreferredLanguage, old.translation, label)
            XCTAssertEqual(new.fixtureBaseURL, environment["AERE_FIXTURE_BASE_URL"].flatMap(URL.init(string:)), label)
            XCTAssertEqual(new.fixtureSecondaryURL, environment["AERE_FIXTURE_SECONDARY_URL"].flatMap(URL.init(string:)), label)
            XCTAssertEqual(new.extensionFixtureDir?.path, environment["AERE_EXTENSION_FIXTURE_DIR"], label)
        }
        // A fixed set of plain flags still parses as before.
        let flags = AereLaunchOptions.parse(arguments: ["--show-onboarding", "--skip-onboarding", "--external-links-as-tabs",
                                                        "--onboarding-if-needed", "--onboarding-scene=import",
                                                        "--onboarding-manual-clock"], environment: [:], createDirectories: false)
        XCTAssertTrue(flags.showOnboarding && flags.skipOnboarding && flags.externalLinksAsTabs && flags.onboardingIfNeeded)
        XCTAssertTrue(flags.onboardingManualClock)
        XCTAssertEqual(flags.onboardingStartScene, "import")
    }

    // MARK: Prompts

    private func size2Prompt(_ kind: TabPrompt.Kind, answers: @escaping (Bool) -> Void) -> TabPrompt {
        TabPrompt(kind: kind, title: "t", message: "m") { accepted, _ in answers(accepted) }
    }

    /// (#1009) A permission / notification / form-resubmission prompt waiting when the tab closes, crashes, commits a
    /// new page or loads a new address is answered exactly once with false and is gone; a JS dialog survives a commit.
    func testCoreSize2QAPendingPromptsAreAnsweredOnceAndDialogsSurviveACommit() async throws {
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let web = try XCTUnwrap(tab as? WebKitTab)

        // A real permission request: the decision handler gets `false` once when the next page commits.
        var permission: [Bool] = []
        web.handlePermissionRequest([.camera], origin: fixtureURL("/").absoluteString, displayHost: "localhost") { permission.append($0) }
        XCTAssertEqual(web.state.pendingPrompt?.kind, .permission)
        tab.load(fixtureURL("/page-b"))
        var moved = await waitUntil(timeout: 10) { tab.state.url?.path == "/page-b" && !tab.state.isLoading }
        XCTAssertTrue(moved)
        XCTAssertEqual(permission, [false], "answered once, with no")
        XCTAssertNil(web.state.pendingPrompt)

        // Each kind on the commit-cancel list goes on a commit; a JS dialog doesn't.
        var nextPath = "/page-a"
        for kind in [TabPrompt.Kind.notificationPermission, .formResubmission] {
            var answers: [Bool] = []
            web.state.pendingPrompt = size2Prompt(kind) { answers.append($0) }
            let target = nextPath
            nextPath = target == "/page-a" ? "/page-b" : "/page-a"
            tab.load(fixtureURL(target))
            moved = await waitUntil(timeout: 10) { tab.state.url?.path == target && !tab.state.isLoading && web.state.pendingPrompt == nil }
            XCTAssertTrue(moved, "\(kind)")
            XCTAssertEqual(answers, [false], "\(kind) is answered once, with no")
        }
        var dialog: [Bool] = []
        let alert = size2Prompt(.alert) { dialog.append($0) }
        web.state.pendingPrompt = alert
        tab.load(fixtureURL(nextPath))
        _ = await waitUntil(timeout: 10) { tab.state.url?.path == nextPath && !tab.state.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(web.state.pendingPrompt === alert, "a JS dialog isn't cancelled by a commit (as before)")
        XCTAssertEqual(dialog, [], "…and wasn't answered")
        alert.resolve(accepted: true, answered: true)
        alert.resolve(accepted: false)
        XCTAssertEqual(dialog, [true], "a prompt answers once however often it is resolved")
        web.state.pendingPrompt = nil

        // A new address answers a waiting form-resubmission prompt, and only that kind.
        var resend: [Bool] = []
        web.state.pendingPrompt = size2Prompt(.formResubmission) { resend.append($0) }
        web.load(fixtureURL("/page-c"))
        XCTAssertEqual(resend, [false])
        XCTAssertNil(web.state.pendingPrompt)
        _ = await waitUntil(timeout: 10) { !tab.state.isLoading }
        var other: [Bool] = []
        let permissionPrompt = size2Prompt(.permission) { other.append($0) }
        web.state.pendingPrompt = permissionPrompt
        web.load(fixtureURL("/page-a"))
        XCTAssertTrue(web.state.pendingPrompt === permissionPrompt, "loading an address leaves other kinds to the commit")
        _ = await waitUntil(timeout: 10) { !tab.state.isLoading && web.state.pendingPrompt == nil }
        XCTAssertEqual(other, [false])

        // Crash: the permission question goes with the dead process.
        let crashTab = try await openTabAndWait(fixtureURL("/page-b"))
        let crashWeb = try XCTUnwrap(crashTab as? WebKitTab)
        var crashAnswers: [Bool] = []
        crashWeb.state.pendingPrompt = size2Prompt(.permission) { crashAnswers.append($0) }
        let pid = try XCTUnwrap(try webView(of: crashTab).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { crashTab.state.isCrashed }
        XCTAssertTrue(crashed)
        XCTAssertEqual(crashAnswers, [false])
        XCTAssertNil(crashWeb.state.pendingPrompt)

        // Close: once, and closing twice doesn't answer twice.
        let closeTab = try await openTabAndWait(fixtureURL("/page-b"))
        let closeWeb = try XCTUnwrap(closeTab as? WebKitTab)
        var closeAnswers: [Bool] = []
        closeWeb.handlePermissionRequest([.microphone], origin: fixtureURL("/").absoluteString, displayHost: "localhost") {
            closeAnswers.append($0)
        }
        XCTAssertNotNil(closeWeb.state.pendingPrompt)
        closeWeb.close()
        closeWeb.close()
        XCTAssertEqual(closeAnswers, [false])
        XCTAssertNil(closeWeb.state.pendingPrompt)
        // A second prompt replacing the first answers the first (as before).
        let third = try await openTabAndWait(fixtureURL("/page-b"))
        let thirdWeb = try XCTUnwrap(third as? WebKitTab)
        var firstAnswers: [Bool] = [], secondAnswers: [Bool] = []
        thirdWeb.handlePermissionRequest([.camera], origin: fixtureURL("/").absoluteString, displayHost: "a") { firstAnswers.append($0) }
        thirdWeb.handlePermissionRequest([.location], origin: fixtureURL("/").absoluteString, displayHost: "b") { secondAnswers.append($0) }
        XCTAssertEqual(firstAnswers, [false])
        XCTAssertEqual(secondAnswers, [])
        thirdWeb.close()
        XCTAssertEqual(secondAnswers, [false])
        XCTAssertEqual(firstAnswers, [false])
    }

    // MARK: Find count, Reader, feed

    private func size2RegisterPages() {
        let prose = String(repeating: "The quick brown fox jumps over the lazy dog while the afternoon light moves across the quiet valley floor. ", count: 6)
        fixtureServer.registerRoute("/size2/article") { _ in
            .html("""
            <!doctype html><html><head><title>S2 Article</title>
            <link rel="alternate" type="application/rss+xml" href="/size2/feed.xml"></head>
            <body><article><h1>Heading</h1><p>\(prose)</p><p>\(prose)</p><p>\(prose)</p><p>\(prose)</p></article></body></html>
            """)
        }
        fixtureServer.registerRoute("/size2/feed.xml") { _ in
            .init(contentType: "application/rss+xml", body: Data("<rss version=\"2.0\"><channel><title>f</title></channel></rss>".utf8))
        }
        fixtureServer.registerRoute("/size2/tiny") { _ in .html("<!doctype html><title>S2 Tiny</title><body><p>hi</p></body>") }
    }

    /// (Size pass 2 QA) Find count, Reader availability and extraction, and feed discovery after the move onto `callInAereWorld`:
    /// the same answers on a loaded page, one empty answer on a closed, unloaded or empty-text tab, never two.
    func testCoreSize2QAFindReaderAndFeedAnswerOnceEvenWithoutAPage() async throws {
        size2RegisterPages()
        let tab = try await openTabAndWait(fixtureURL("/size2/article"))
        let web = try XCTUnwrap(tab as? WebKitTab)

        // Loaded page: Reader and the feed show up, extraction has the text.
        let readerOn = await waitUntil(timeout: 10) { web.state.isReaderAvailable }
        XCTAssertTrue(readerOn, "an article is Reader-available")
        let feedFound = await waitUntil(timeout: 10) { web.state.discoveredFeedURL?.path == "/size2/feed.xml" }
        XCTAssertTrue(feedFound)
        var extracted: [ReaderContent?] = []
        web.extractReaderContent { extracted.append($0) }
        let got = await waitUntil(timeout: 10) { !extracted.isEmpty }
        XCTAssertTrue(got)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(extracted.count, 1)
        XCTAssertNotNil(extracted.first ?? nil)

        // Counting: case rules, overlapping needles don't overlap, empty text and a needle with quotes / regex characters.
        _ = try await evaluateJavaScript("document.body.innerText = 'abc ABC abc aaaa \"q\" (x) [y]'; 0", in: webView(of: tab))
        func count(_ text: String, _ caseSensitive: Bool) async -> [Int] {
            var results: [Int] = []
            web.countMatches(of: text, caseSensitive: caseSensitive) { results.append($0) }
            _ = await waitUntil(timeout: 5) { !results.isEmpty }
            try? await Task.sleep(for: .milliseconds(100))
            return results
        }
        let insensitive = await count("abc", false)
        let sensitive = await count("abc", true)
        let overlapping = await count("aa", true)
        let quote = await count("\"q\"", true)
        let regexy = await count("(x)", true)
        let empty = await count("", true)
        XCTAssertEqual(insensitive, [3])
        XCTAssertEqual(sensitive, [2])
        XCTAssertEqual(overlapping, [2], "aaaa holds two non-overlapping aa")
        XCTAssertEqual(quote, [1])
        XCTAssertEqual(regexy, [1])
        XCTAssertEqual(empty, [0])

        // A navigation to a page with no feed and nothing to read resets both.
        tab.load(fixtureURL("/size2/tiny"))
        let reset = await waitUntil(timeout: 10) { !web.state.isReaderAvailable && web.state.discoveredFeedURL == nil && !tab.state.isLoading }
        XCTAssertTrue(reset)

        // A tab that was never loaded (no web view): every call answers once with the empty answer.
        let space = try browser.currentSpace
        let workspace = try self.workspace
        let item = workspace.openTab(url: fixtureURL("/size2/article"), in: space, load: false)
        let unloaded = try XCTUnwrap(workspace.tab(for: item) as? WebKitTab)
        XCTAssertFalse(unloaded.isLoaded)
        var counts: [Int] = [], readers: [ReaderContent?] = [], scripts: [Any?] = []
        unloaded.countMatches(of: "fox", caseSensitive: false) { counts.append($0) }
        unloaded.extractReaderContent { readers.append($0) }
        unloaded.callInAereWorld("return 1;") { scripts.append($0) }
        XCTAssertEqual(counts, [0])
        XCTAssertEqual(readers.count, 1)
        XCTAssertNil(readers.first ?? nil)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertNil(scripts.first ?? nil)

        // A closed tab: same.
        let closing = try await openTabAndWait(fixtureURL("/size2/article"))
        let closingWeb = try XCTUnwrap(closing as? WebKitTab)
        closingWeb.close()
        var closedCounts: [Int] = [], closedReaders: [ReaderContent?] = []
        closingWeb.countMatches(of: "fox", caseSensitive: true) { closedCounts.append($0) }
        closingWeb.extractReaderContent { closedReaders.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(closedCounts, [0])
        XCTAssertEqual(closedReaders.count, 1)
        XCTAssertNil(closedReaders.first ?? nil)

        // Closed while the question is in flight: answered at most once, never crashes.
        let racing = try await openTabAndWait(fixtureURL("/size2/article"))
        let racingWeb = try XCTUnwrap(racing as? WebKitTab)
        var raced: [Int] = []
        for _ in 0..<20 { racingWeb.countMatches(of: "the", caseSensitive: false) { raced.append($0) } }
        racingWeb.close()
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertLessThanOrEqual(raced.count, 20, "no question is answered twice")
        XCTAssertEqual(raced.count, 20, "every question gets its answer, even when the tab closes meanwhile")
    }

    // MARK: Sidebar move rules

    private struct Place: Equatable {
        var section: SidebarSection
        var parent: UUID?
        var space: UUID?
        var order: Int
        init(_ item: SidebarItem) { (section, parent, space, order) = (item.section, item.parentID, item.spaceID, item.sortOrder) }
    }

    /// (Size pass 2 QA) Folder into itself or its own descendants, Easels and Notes into favorites, Today folders nested or sent
    /// to Pinned, a tab into a folder of another section: refused by `move` and `canDrop` alike, nothing changes.
    func testCoreSize2QAMoveAndDropRulesRefuseTheSameThingsAsBefore() async throws {
        let workspace = try workspace
        let space = try browser.currentSpace
        let folder = workspace.newFolder(in: space)
        let child = workspace.newFolder(in: space, parentID: folder.id)
        let grandchild = workspace.newFolder(in: space, parentID: child.id)
        let easel = workspace.newEasel(in: space)
        let note = try XCTUnwrap(workspace.newNote(in: space))
        let todayFolder = workspace.newTodayFolder(in: space)
        let otherToday = workspace.newTodayFolder(in: space)
        let tab = workspace.openTab(url: fixtureURL("/page-a"), in: space, load: false)
        let all = [folder, child, grandchild, easel, note, todayFolder, otherToday, tab]
        func snapshot() -> [UUID: Place] { Dictionary(uniqueKeysWithValues: all.map { ($0.id, Place($0)) }) }

        let refused: [(String, UUID, SidebarSection, UUID?, SidebarDropTarget?)] = [
            ("folder into itself", folder.id, .pinned, folder.id, .intoFolder(folder.id, index: nil)),
            ("folder into its child", folder.id, .pinned, child.id, .intoFolder(child.id, index: nil)),
            ("folder into its grandchild", folder.id, .pinned, grandchild.id, .intoFolder(grandchild.id, index: 0)),
            ("child into its own child", child.id, .pinned, grandchild.id, .intoFolder(grandchild.id, index: nil)),
            ("easel to favorites", easel.id, .favorite, nil, .section(.favorite, index: nil)),
            ("note to favorites", note.id, .favorite, nil, .section(.favorite, index: 0)),
            ("today folder to pinned", todayFolder.id, .pinned, nil, .section(.pinned, index: nil)),
            ("today folder into a today folder", todayFolder.id, .today, otherToday.id, .intoFolder(otherToday.id, index: nil)),
            ("pinned folder to today", folder.id, .today, nil, .section(.today, index: nil)),
            ("pinned folder to favorites", folder.id, .favorite, nil, .section(.favorite, index: nil)),
            ("tab into a today folder as pinned", tab.id, .pinned, todayFolder.id, nil),
        ]
        let before = snapshot()
        for (label, id, section, parent, target) in refused {
            workspace.move(id, to: section, parentID: parent, index: nil, in: space)
            XCTAssertEqual(snapshot(), before, "move refused: \(label)")
            guard let target else { continue }
            XCTAssertFalse(workspace.canDrop(id, on: target, in: space), "canDrop refused: \(label)")
            XCTAssertFalse(workspace.drop(id, on: target, in: space), "drop refused: \(label)")
            XCTAssertEqual(snapshot(), before, "drop changed nothing: \(label)")
        }
        // Controls: what is allowed still is.
        XCTAssertTrue(workspace.canDrop(tab.id, on: .intoFolder(folder.id, index: nil), in: space))
        XCTAssertTrue(workspace.canDrop(tab.id, on: .section(.favorite, index: nil), in: space))
        XCTAssertTrue(workspace.canDrop(easel.id, on: .section(.pinned, index: nil), in: space))
        XCTAssertTrue(workspace.canDrop(grandchild.id, on: .intoFolder(folder.id, index: nil), in: space))
        XCTAssertTrue(workspace.canDrop(tab.id, on: .intoFolder(todayFolder.id, index: nil), in: space), "a today tab into a today folder")
        workspace.move(tab.id, to: .pinned, parentID: folder.id, index: nil, in: space)
        XCTAssertEqual(tab.parentID, folder.id)
        XCTAssertEqual(tab.section, .pinned)
        // A moved tab keeps no stale page: the title/url taken when a Today tab is pinned come from its state (none here).
        XCTAssertEqual(tab.url, fixtureURL("/page-a"))
    }

    // MARK: Closing Easels and Notes archives them

    /// (Size pass 2 QA) Closing a Today Easel or Note archives it (kind recorded), memory lets go of the content, restore brings it
    /// back with its drawing.
    func testCoreSize2QAClosingTodayEaselAndNoteArchivesAndRestores() async throws {
        let workspace = try workspace
        let browser = try browser
        let space = browser.currentSpace
        let easel = workspace.newEasel(in: space)
        let drawing = EaselDocument(clips: [.init(id: UUID(), x: 4, y: 5, url: "https://example.com/", title: "Kept", imageFile: nil)])
        workspace.updateEasel(easel.id, document: drawing)
        let note = try XCTUnwrap(workspace.newNote(in: space))
        workspace.closeItem(easel.id)
        workspace.closeItem(note.id)
        XCTAssertNil(workspace.items[easel.id])
        XCTAssertNil(workspace.items[note.id])
        let store = try XCTUnwrap(AereAppController.shared.store)
        store.flush()
        let archived = await workspace.archivedTabs(for: space.profileID)
        XCTAssertEqual(archived.first { $0.id == easel.id }?.kind, "easel")
        XCTAssertEqual(archived.first { $0.id == note.id }?.kind, "note")
        XCTAssertEqual(workspace.easelDocument(easel.id), EaselDocument(), "memory let go of the drawing")
        let restoredEasel = await workspace.restoreArchived(easel.id, into: space)
        XCTAssertNotNil(restoredEasel)
        XCTAssertEqual(workspace.easelDocument(easel.id), drawing, "the drawing came back")
        let restoredNote = await workspace.restoreArchivedNote(note.id, into: space)
        XCTAssertNotNil(restoredNote)
        // Pinned ones are never archived by closing; a deleted note's memory goes too.
        workspace.deleteNote(note.id)
        XCTAssertNil(workspace.items[note.id])
        XCTAssertEqual(workspace.noteDocument(note.id).isEmpty, true)
    }

    // MARK: Damaged Easel (#362)

    private func size2SQL(_ file: URL, _ sql: String) {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        var error: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, &error), SQLITE_OK, error.map { String(cString: $0) } ?? sql)
        sqlite3_free(error)
        sqlite3_close(db)
    }

    private func size2StoredDocument(_ file: URL) -> Data? {
        var db: OpaquePointer?
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open(file.path, &db) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT document FROM easels LIMIT 1", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    /// (#362, size pass 2 QA) A damaged Easel's first edit with the backup folder unwritable: nothing is saved (the stored bytes stay),
    /// the notice says a copy couldn't be kept, the edit stays on the canvas; once the folder is writable again the next
    /// edit keeps the copy and saves.
    func testCoreSize2QADamagedEaselBackupFailureSavesNothingThenRecovers() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var workspace = try self.workspace
        let file = AereAppController.shared.launchOptions.databaseURL
        let easel = workspace.newEasel(in: try browser.currentSpace)
        let id = easel.id
        let clip = UUID()
        let picture = try XCTUnwrap(workspace.storeEaselImage(IconBytes.png(side: 4, color: .systemBlue), easelID: id, clipID: clip))
        workspace.updateEasel(id, document: EaselDocument(clips: [.init(id: clip, x: 1, y: 1, url: "https://example.com/",
                                                                          title: "Clip", imageFile: picture)]))
        try XCTUnwrap(workspace.easelImages).drain()
        let folder = try XCTUnwrap(workspace.easelImageURL(easelID: id, fileName: picture)).deletingLastPathComponent()
        try XCTUnwrap(AereAppController.shared.store).flush()
        teardownSession(removeStorage: false)

        let damaged = #"{"texts":[{"text":"kept words","x":1,"y":2}],"clips":[{"imageFile":"\#(picture)","title":"Cl"#
        size2SQL(file, "UPDATE easels SET document = CAST('\(damaged)' AS BLOB);")
        let damagedBytes = Data(damaged.utf8)
        XCTAssertEqual(size2StoredDocument(file), damagedBytes)

        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        workspace = try self.workspace
        XCTAssertEqual(workspace.easelDocument(id), EaselDocument())
        XCTAssertTrue(workspace.easelDamageMessage(id)?.contains("couldn't be read") == true)

        // Unwritable folder: the first edit can't keep a copy.
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let first = EaselDocument(texts: [.init(id: UUID(), x: 3, y: 3, text: "first")])
        workspace.updateEasel(id, document: first)
        XCTAssertEqual(workspace.easelDocument(id), first, "the edit stays on the canvas")
        XCTAssertTrue(workspace.easelDamageMessage(id)?.contains("couldn't be kept") == true, workspace.easelDamageMessage(id) ?? "nil")
        try XCTUnwrap(AereAppController.shared.store).flush()
        XCTAssertEqual(size2StoredDocument(file), damagedBytes, "nothing was saved over the damaged bytes")
        let none = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("damaged-") }
        XCTAssertEqual(none, [])

        // Writable again: the next edit keeps the copy (byte for byte) and then saves.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let second = EaselDocument(texts: [.init(id: UUID(), x: 4, y: 4, text: "second")])
        workspace.updateEasel(id, document: second)
        let backups = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("damaged-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(backups.first))), damagedBytes)
        let kept = workspace.easelDamageMessage(id) ?? "nil"
        XCTAssertTrue(kept.contains("was kept"), kept)
        XCTAssertFalse(kept.contains("EaselImages") || kept.contains(".json"), "No folder or file names: \(kept)")
        let store = try XCTUnwrap(AereAppController.shared.store)
        let saved = await waitUntilAsync { await store.storedEasels().first { $0.id == id }?.document == second }
        XCTAssertTrue(saved)
        // The same document again changes nothing (no second backup).
        workspace.updateEasel(id, document: second)
        let again = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("damaged-") }
        XCTAssertEqual(again.count, 1)
    }

    // MARK: Content blocking with shared shards

    private static let size2List = "[Adblock Plus 2.0]\n/size2/ad-img.png\n"

    private func size2RegisterBlockingPages() {
        let png = IconBytes.png(side: 4, color: .systemRed)
        for name in ["ad-img.png", "ok-img.png"] {
            fixtureServer.registerRoute("/size2/\(name)") { _ in .init(contentType: "image/png", body: png) }
        }
        fixtureServer.registerRoute("/size2/list.txt") { _ in
            .init(contentType: "text/plain", body: Data(Self.size2List.utf8))
        }
        fixtureServer.registerRoute("/size2/page") { _ in
            .html("""
            <!doctype html><html><head><title>S2 pending</title></head><body><script>
              const n = new URLSearchParams(location.search).get('n');
              let done = 0; const out = {};
              function finish() { if (++done === 2) document.title = 'S2 n=' + n + ' ad=' + out.ad + ' ok=' + out.ok; }
              for (const name of ['ad', 'ok']) {
                const img = new Image();
                img.onload = () => { out[name] = 'loaded'; finish(); };
                img.onerror = () => { out[name] = 'blocked'; finish(); };
                img.src = '/size2/' + name + '-img.png?x=' + Math.random();
              }
            </script></body></html>
            """)
        }
    }

    private func size2Visit(_ tab: BrowserTabHandle, _ n: Int) async -> String {
        tab.load(fixtureURL("/size2/page?n=\(n)"))
        _ = await waitUntil(timeout: 15) { tab.state.title.hasPrefix("S2 n=\(n) ") }
        return tab.state.title
    }

    /// (#1015) Filter shards are compiled once for every profile: a site switched off in one profile only is allowed
    /// there and still blocked in the other and in incognito, switching it back on blocks again, rapid flips end
    /// consistent, and no shard is ever recompiled by any of it.
    func testCoreSize2QAOneShardSetServesTwoProfilesIncognitoAndRapidSiteSwitches() async throws {
        size2RegisterBlockingPages()
        let url = fixtureURL("/size2/list.txt").absoluteString
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--blocklist-urls=\(url)"])
        let workspace = try workspace
        let browser = try browser
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        workspace.contentBlocking.setFilterListsEnabled(true)
        let ready = await waitUntil(timeout: 30) {
            services.filterLists.plan != nil && services.activeFilterPlanVersion == services.filterLists.planVersion
                && services.filterLists.phase == .ready && services.isBlockingReady
        }
        XCTAssertTrue(ready, "the list compiles")
        let shardCompiles = services.blocker.filterShardCompileCount
        XCTAssertGreaterThan(shardCompiles, 0)

        let (work, workSpace) = try makeWorkSpace(in: browser)
        let homeProfile = browser.currentSpace.profileID
        let homeTab = browser.openTab(url: nil)
        var title = await size2Visit(homeTab, 1)
        XCTAssertEqual(title, "S2 n=1 ad=blocked ok=loaded", "blocked in the first profile")

        browser.switchToSpace(workSpace.id)
        let workTab = browser.openTab(url: nil)
        title = await size2Visit(workTab, 2)
        XCTAssertEqual(title, "S2 n=2 ad=blocked ok=loaded", "blocked in the second profile (same shards)")

        // Off in the Work profile only.
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.setContentBlocking(false, origin: origin, profileID: work.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        title = await size2Visit(workTab, 3)
        XCTAssertEqual(title, "S2 n=3 ad=loaded ok=loaded", "allowed where it is switched off")
        browser.switchToSpace(workspace.spaces.first { $0.profileID == homeProfile }!.id)
        title = await size2Visit(homeTab, 4)
        XCTAssertEqual(title, "S2 n=4 ad=blocked ok=loaded", "still blocked in the other profile")

        // Incognito ignores the per-site switch and uses the same shards.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateTab = incognito.openTab(url: nil)
        title = await size2Visit(privateTab, 5)
        XCTAssertEqual(title, "S2 n=5 ad=blocked ok=loaded", "blocked in incognito")

        // Back on.
        workspace.setContentBlocking(true, origin: origin, profileID: work.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        browser.switchToSpace(workSpace.id)
        title = await size2Visit(workTab, 6)
        XCTAssertEqual(title, "S2 n=6 ad=blocked ok=loaded", "blocked again")

        // Rapid flips: the last one wins, in both profiles' view of it.
        for flip in 0..<25 { workspace.setContentBlocking(flip % 2 == 0, origin: origin, profileID: work.id) }  // ends on true
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        title = await size2Visit(workTab, 7)
        XCTAssertEqual(title, "S2 n=7 ad=blocked ok=loaded")
        for flip in 0..<24 { workspace.setContentBlocking(flip % 2 == 1, origin: origin, profileID: work.id) }  // ends on true, then off
        workspace.setContentBlocking(false, origin: origin, profileID: work.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        title = await size2Visit(workTab, 8)
        XCTAssertEqual(title, "S2 n=8 ad=loaded ok=loaded")
        XCTAssertEqual(services.blocker.filterShardCompileCount, shardCompiles, "no switch recompiled a shard")

        // The whole-Space switch (not per site) still takes every list off, then back.
        workspace.setContentBlocking(true, origin: origin, profileID: work.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        workspace.contentBlocking.setEnabled(false, inSpace: workSpace.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        title = await size2Visit(workTab, 9)
        XCTAssertEqual(title, "S2 n=9 ad=loaded ok=loaded", "Space switch off: nothing blocked")
        workspace.contentBlocking.setEnabled(true, inSpace: workSpace.id)
        _ = await waitUntil(timeout: 10) { services.isBlockingReady }
        title = await size2Visit(workTab, 10)
        XCTAssertEqual(title, "S2 n=10 ad=blocked ok=loaded")
        XCTAssertEqual(services.blocker.filterShardCompileCount, shardCompiles)

        // Master switch: lists off removes every shard, on again compiles once more and blocks.
        workspace.contentBlocking.setFilterListsEnabled(false)
        let removed = await waitUntil(timeout: 20) { services.activeFilterPlanVersion == 0 }
        XCTAssertTrue(removed)
        title = await size2Visit(workTab, 11)
        XCTAssertEqual(title, "S2 n=11 ad=loaded ok=loaded", "no shards, nothing blocked (the built-in list has no such rule)")
        workspace.contentBlocking.setFilterListsEnabled(true)
        let back = await waitUntil(timeout: 30) {
            services.filterLists.plan != nil && services.activeFilterPlanVersion == services.filterLists.planVersion && services.isBlockingReady
        }
        XCTAssertTrue(back)
        title = await size2Visit(workTab, 12)
        XCTAssertEqual(title, "S2 n=12 ad=blocked ok=loaded")
        incognito.window?.close()
    }

    /// (#1008) Shutting the services down while the lists are still being fetched / compiled stops all work: nothing
    /// compiles afterwards, nothing crashes, and a second shutdown (the teardown's) is harmless.
    func testCoreSize2QAShutDownMidCompileStopsAllWork() async throws {
        size2RegisterBlockingPages()
        let url = fixtureURL("/size2/list.txt").absoluteString
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--blocklist-urls=\(url)"])
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let ws: Workspace = try workspace
        let contentBlocking: ContentBlockingSettings = ws.contentBlocking
        contentBlocking.setFilterListsEnabled(true)
        try await Task.sleep(for: .milliseconds(30))
        services.shutDown()
        let afterShutdown = services.blocker.filterShardCompileCount
        let compiles = services.blocker.compileCount
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(services.blocker.filterShardCompileCount, afterShutdown, "no shard compiles after the shutdown")
        XCTAssertEqual(services.blocker.compileCount, compiles, "no list compiles after the shutdown")
        // Switching things on a shut-down service neither compiles nor crashes.
        contentBlocking.setFilterListsEnabled(false)
        contentBlocking.setFilterListsEnabled(true)
        services.shutDown()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(services.blocker.filterShardCompileCount, afterShutdown)
    }
}
