//
//  Handoff.swift
//  Aere Browser
//
//  (2026-12-10) Handoff: the page shown in the key browser window becomes the Mac's current activity, so the same page
//  opens from a nearby iPhone. (2026-12-26) The kind of activity is Aere's own, with the address as its webpageURL: an
//  iPhone with Aere Browser opens it there, any other device in its own browser. A page handed to this Mac, by Aere
//  Browser or as an ordinary web page, opens like any other link from outside (`HandoffPolicy.page(from:)`).
//
//  Which page: the Peek page while a Peek is open in the key window, else the selected tab (in a Split View the
//  focused pane). Nothing is published when the key window is an incognito window, shows an Easel, a Note, the
//  start page or no tab, when no browser window is key (the app is in the background), when Settings turns Handoff
//  off, or when the address isn't a public web page: only http / https, never file / data / about / blob, never
//  localhost, `.local` / `.test` style names, loopback or private-network addresses (`HandoffPolicy`, built on
//  `LinkSafety`'s host rules). A user name and password in the address are dropped (`URLCopier.shareable`).
//
//  Updates are debounced (`HandoffController.debounce`), so a burst of redirects or a fast ⌃Tab cycle publishes
//  once, and an identical page + title is never published twice. The sink is the system activity in the app and a
//  recorder under the XCTest host / `--ui-testing` (no activity ever becomes current under tests).
//

import AppKit
import Foundation

/// What is published and where.
@MainActor
protocol HandoffSink: AnyObject {
    func publish(url: URL, title: String)
    func clear()
}

/// The system: one `NSUserActivity` reused for every page (its address and title are updated, as Safari does).
@MainActor
final class SystemHandoffSink: NSObject, HandoffSink, NSUserActivityDelegate {
    private var activity: NSUserActivity?

    func publish(url: URL, title: String) {
        let activity = self.activity ?? NSUserActivity(activityType: HandoffPolicy.activityType)
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.webpageURL = url
        activity.title = title
        if self.activity == nil {
            self.activity = activity
            activity.delegate = self
            activity.becomeCurrent()
        } else {
            activity.needsSave = true
        }
    }

    /// The page was opened on another device.
    nonisolated func userActivityWasContinued(_ userActivity: NSUserActivity) {
        Task { @MainActor in AereMoveLog.note(.handoff) }
    }

    func clear() {
        guard let activity else { return }
        activity.resignCurrent()
        activity.invalidate()
        self.activity = nil
    }
}

/// Tests: records what would have been published; never creates an `NSUserActivity`.
@MainActor
final class RecordingHandoffSink: HandoffSink {
    enum Event: Equatable {
        case publish(URL, String)
        case clear
    }

    private(set) var events: [Event] = []
    /// The page that would be current now (nil after a clear, or before anything was published).
    private(set) var current: (url: URL, title: String)?

    var publishedURLs: [URL] {
        events.compactMap { if case .publish(let url, _) = $0 { url } else { nil } }
    }

    func publish(url: URL, title: String) {
        events.append(.publish(url, title))
        current = (url, title)
    }

    func clear() {
        events.append(.clear)
        current = nil
    }

    func reset() {
        events = []
        current = nil
    }
}

enum HandoffPolicy {
    /// The same in Aere Browser for iPhone (`PageHandoff.type`), and in both Info.plists.
    static let activityType = "com.sanskarthapa.aere-browser.page"

    /// The page another device hands to this Mac.
    static func page(from activity: NSUserActivity) -> URL? {
        guard [activityType, NSUserActivityTypeBrowsingWeb].contains(activity.activityType), let url = activity.webpageURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Tests only: lets loopback / `.localhost` fixture pages count as public (a no-op outside the XCTest host).
    nonisolated(unsafe) static var allowsLoopbackForTests = false {
        didSet { if !LinkSafety.isXCTestProcess { allowsLoopbackForTests = false } }
    }

    /// (QA #1112) A page chooses its own title: one line, no control / bidi characters, at most 120 characters (the
    /// title goes to other devices as-is).
    static func cleanedTitle(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        let line = String(scalars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return line.count > 120 ? String(line.prefix(120)) : line
    }

    /// The address to hand off for `url`, or nil when it must not leave this Mac.
    static func shareableURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        if !allowsLoopbackForTests, LinkSafety.refusal(forHost: host) != nil { return nil }
        return URLCopier.shareable(url)
    }
}

extension AereSettings {
    static let handoffKey = "aere.handoff.enabled"

    /// Settings ▸ General "Allow Handoff with your other devices" (default on).
    var handoffEnabled: Bool {
        defaults.object(forKey: Self.handoffKey) as? Bool ?? true
    }

    func setHandoffEnabled(_ on: Bool) {
        guard on != handoffEnabled else { return }
        defaults.set(on, forKey: Self.handoffKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

@MainActor
final class HandoffController {
    static let shared = HandoffController()

    /// Quiet time before a change is published. Tests may shorten it.
    nonisolated(unsafe) static var debounce: TimeInterval = 0.15

    var sink: HandoffSink
    /// The browser window that is key (nil: none, or the app is in the background).
    private(set) weak var keyController: BrowserWindowController?
    private var work: DispatchWorkItem?
    private var binding: ObservationLoop?
    private var lastPublished: (url: URL, title: String)?
    /// Publishes sent to the sink since launch (tests).
    private(set) var publishCount = 0

    private init() {
        let options = AereLaunchOptions.current
        sink = options.isXCTestHost || options.isUITesting ? RecordingHandoffSink() : SystemHandoffSink()
        NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    var recorder: RecordingHandoffSink? { sink as? RecordingHandoffSink }

    // MARK: Inputs (window delegate and selection changes)

    func windowBecameKey(_ controller: BrowserWindowController) {
        guard keyController !== controller else { return }
        keyController = controller
        rebind()
        schedule()
    }

    func windowResignedKey(_ controller: BrowserWindowController) {
        guard keyController === controller else { return }
        keyController = nil
        rebind()
        schedule()
    }

    func windowClosed(_ controller: BrowserWindowController) {
        windowResignedKey(controller)
    }

    /// The window's selection (tab, Easel, Note, Peek) changed.
    func selectionChanged(in controller: BrowserWindowController) {
        guard keyController === controller else { return }
        rebind()
        schedule()
    }

    // MARK: Publishing

    /// What the key window shows right now, if it may be handed off.
    func currentPage() -> (url: URL, title: String)? {
        guard AereSettings.shared.handoffEnabled, let controller = keyController, !controller.isIncognito,
              let page = controller.handoffPage, let url = HandoffPolicy.shareableURL(page.url) else { return nil }
        return (url, HandoffPolicy.cleanedTitle(page.title))
    }

    /// Re-reads the page's address and title whenever either changes (a committed navigation, a title update).
    private func rebind() {
        binding?.cancel()
        binding = nil
        guard let tab = keyController?.handoffTab else { return }
        binding = ObservationLoop { [weak self, weak tab] in
            guard let tab else { return }
            _ = (tab.state.currentItemURL, tab.state.url, tab.state.title, tab.state.isLoading)
            self?.schedule()
        }
    }

    private func schedule() {
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flush() }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: item)
    }

    /// Sends the current state to the sink now (what the debounce does).
    func flush() {
        work?.cancel()
        work = nil
        guard let page = currentPage() else {
            guard lastPublished != nil else { return }
            lastPublished = nil
            sink.clear()
            return
        }
        if let last = lastPublished, last.url == page.url, last.title == page.title { return }
        lastPublished = page
        publishCount += 1
        sink.publish(url: page.url, title: page.title)
    }

    /// Tests: forget every window and what was sent, and empty the recorder.
    func resetForTests() {
        work?.cancel()
        work = nil
        binding?.cancel()
        binding = nil
        keyController = nil
        lastPublished = nil
        publishCount = 0
        recorder?.reset()
        HandoffPolicy.allowsLoopbackForTests = false
        Self.debounce = 0.15
    }
}

extension BrowserWindowController {
    /// The tab whose page Handoff would publish: the Peek's, else the selected tab (nil with an Easel or Note).
    var handoffTab: BrowserTabHandle? {
        if let peek { return peek.tab }
        guard let selectedItemID, workspace.items[selectedItemID]?.kind == .tab else { return nil }
        return selectedTab
    }

    var handoffPage: (url: URL?, title: String)? {
        guard let tab = handoffTab else { return nil }
        return (Workspace.pageOnScreenURL(of: tab), tab.state.displayTitle)
    }
}
