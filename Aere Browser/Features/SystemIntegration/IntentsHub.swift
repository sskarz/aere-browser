//
//  IntentsHub.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) App Intents / Focus filter / Spotlight: the one object the system-integration hooks drive
//  (`SystemServices+Intents.swift`), and the `IntentActions` every intent's `perform()` calls. Intents act on the
//  persistent workspace's windows only: an incognito window is never a target, never listed and never indexed (its
//  workspace is a different object, so nothing here can even see it).
//

import AppKit
import Foundation

/// Why an intent could not do what it was asked. The text is what Shortcuts shows.
nonisolated enum AereIntentError: Error, CustomLocalizedStringResourceConvertible, Equatable {
    case notReady
    case spaceNotFound
    case tabNotFound
    case unsupportedURL
    case privateWindow
    case aiOff
    case noPage

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Aere Browser is still starting. Try again in a moment."
        case .spaceNotFound: "That Space no longer exists."
        case .tabNotFound: "That tab is no longer open."
        case .unsupportedURL: "Only web addresses (http or https) can be opened."
        case .privateWindow: "This isn't available in a private window."
        case .aiOff: "Turn on on-device AI and Summarise Page in Aere Browser's Settings first."
        case .noPage: "There's no page to summarise in the front window."
        }
    }
}

@MainActor
final class SystemIntegration {
    static let shared = SystemIntegration()

    /// The session's persistent workspace (nil until a session opened one).
    private(set) weak var workspace: Workspace?
    private(set) var spotlight: SpotlightIndexer?
    let focus = FocusFilterController()

    /// The window an intent calls the front one (tests replace it: the window ordering of a test host says nothing; #1202).
    static var frontWindowProvider: () -> BrowserWindowController? = { AereAppController.shared.currentBrowser }

    private init() {}

    /// Idempotent per workspace: a second call for the same workspace changes nothing; a new workspace (a relaunch, a
    /// new test session) starts fresh.
    func workspaceDidOpen(_ app: AereAppController) {
        guard let opened = app.workspace, opened !== workspace else { return }
        let waiting = focus.pending
        let waitingResult = pendingSpotlightIdentifier
        shutDown()
        workspace = opened
        let sink: SpotlightIndexSink = app.launchOptions.isUITesting ? RecordingSpotlightSink() : CoreSpotlightSink()
        spotlight = SpotlightIndexer(workspace: opened, sink: sink)
        // (#1211) The app calls this before the launch's windows exist (they are restored right after, in the same
        // turn): what waited for the workspace runs on the next turn, so a waiting Focus filter adopts those windows
        // and a Spotlight result opens in one of them. Something newer arriving meanwhile wins.
        focus.hold(waiting)
        pendingSpotlightIdentifier = waitingResult
        guard waiting != nil || waitingResult != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.workspace === opened else { return }
            if let waiting, self.focus.pending == waiting { self.focus.restorePending(waiting) }
            if let waitingResult, self.pendingSpotlightIdentifier == waitingResult {
                self.pendingSpotlightIdentifier = nil
                _ = self.spotlight?.open(identifier: waitingResult)
            }
        }
    }

    /// (#1211) A Spotlight result handed to the app before its workspace opened (Aere launched by the click).
    private(set) var pendingSpotlightIdentifier: String?

    /// Opens a Spotlight result now, or once the workspace exists. Returns false only when it can't be one of ours.
    func openSpotlightResult(_ identifier: String) -> Bool {
        if SpotlightItem.parse(identifier) != nil { AereMoveLog.note(.spotlight) }
        if let spotlight { return spotlight.open(identifier: identifier) }
        guard SpotlightItem.parse(identifier) != nil else { return false }
        pendingSpotlightIdentifier = identifier
        return true
    }

    /// The session ends. A Focus filter (or Spotlight result) still waiting for a workspace keeps waiting: the system's
    /// Focus doesn't end with Aere's session (#1211).
    func shutDown() {
        let waiting = focus.pending
        spotlight?.stop()
        spotlight = nil
        focus.reset()
        focus.hold(waiting)
        workspace = nil
        Self.frontWindowProvider = { AereAppController.shared.currentBrowser }
    }

    // MARK: Windows

    /// The window in front, private or not.
    var frontWindow: BrowserWindowController? { Self.frontWindowProvider() }

    /// The window an intent acts on: the front one, else the last persistent one. Never an incognito window.
    var targetWindow: BrowserWindowController? {
        if let current = Self.frontWindowProvider(), !current.isIncognito { return current }
        return AereAppController.shared.openBrowserControllers.last { !$0.isIncognito }
    }

    /// `targetWindow`, or a new window when none is open (a Shortcut run while Aere has no window).
    func windowOrNew() throws -> BrowserWindowController {
        if let window = targetWindow { return window }
        guard let opened = AereAppController.shared.openBrowserWindow() else { throw AereIntentError.notReady }
        focus.adoptNewWindows()   // (#1207)
        return opened
    }

    /// Brings `controller` forward (never under the non-intrusive test host).
    func reveal(_ controller: BrowserWindowController) {
        guard !AereAppController.shared.launchOptions.isNonIntrusiveTesting else { return }
        NSApp.activate()
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// The profile intents list things from: the front window's, else the default Space's.
    var currentProfileID: UUID? {
        targetWindow?.currentSpace.profileID ?? workspace?.defaultSpace.profileID
    }
}

// MARK: - What an intent does

/// The work of each intent, on the main actor (`perform()` is nonisolated). Tests call these through the intents.
@MainActor
enum IntentActions {
    private static var hub: SystemIntegration { .shared }
    static let noteTextLimit = 100_000

    @discardableResult
    static func openSpace(_ id: UUID) throws -> BrowserWindowController {
        guard hub.workspace?.space(id) != nil else { throw AereIntentError.spaceNotFound }
        let window = try hub.windowOrNew()
        window.switchToSpace(id)
        hub.reveal(window)
        return window
    }

    /// A new Today tab for `url` in `spaceID` (the front window's Space when nil). http(s) only.
    @discardableResult
    static func openURL(_ url: URL, in spaceID: UUID?) throws -> UUID {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { throw AereIntentError.unsupportedURL }
        let window = try hub.windowOrNew()
        if let spaceID {
            guard hub.workspace?.space(spaceID) != nil else { throw AereIntentError.spaceNotFound }
            if window.currentSpaceID != spaceID { window.switchToSpace(spaceID) }
        }
        let tab = window.openTab(url: url)
        hub.reveal(window)
        return tab.id
    }

    /// New Tab: the Command Bar in "new tab" mode (as ⌘T), in `spaceID` when given.
    static func newTab(in spaceID: UUID?) throws {
        let window = try hub.windowOrNew()
        if let spaceID {
            guard hub.workspace?.space(spaceID) != nil else { throw AereIntentError.spaceNotFound }
            if window.currentSpaceID != spaceID { window.switchToSpace(spaceID) }
        }
        hub.reveal(window)
        window.showCommandBar(.newTab)
    }

    /// Summarise Page for the front window's page; only with on-device AI and the Summarise switch on.
    static func summariseCurrentPage() throws {
        if let front = hub.frontWindow, front.isIncognito { throw AereIntentError.privateWindow }
        guard AereSettings.shared.aiFeatureEnabled(.summarise) else { throw AereIntentError.aiOff }
        let window = try hub.windowOrNew()
        guard let tab = window.tabForAI, tab.isLoaded, tab.state.url != nil else { throw AereIntentError.noPage }
        hub.reveal(window)
        window.summarisePage()
    }

    /// Create Note: a new note at the top of Today in the front window's Space, with `text` when given.
    @discardableResult
    static func createNote(text: String?) throws -> UUID {
        if let front = hub.frontWindow, front.isIncognito { throw AereIntentError.privateWindow }
        let window = try hub.windowOrNew()
        // (#1209) A Shortcut can hand over a whole file's text; a note takes the first 100,000 characters (not a stall).
        let trimmed = String((text ?? "").prefix(IntentActions.noteTextLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            guard let id = window.newNote() else { throw AereIntentError.privateWindow }
            hub.reveal(window)
            return id
        }
        guard let item = window.workspace.newNote(in: window.currentSpace) else { throw AereIntentError.privateWindow }
        // The text goes in before the editor exists, so the editor opens on it.
        window.workspace.updateNote(item.id, document: NoteDocument.fromPlainText(trimmed))
        window.showTabsSide(forOwnTab: item.id)
        window.selectTab(id: item.id)
        window.noteEditor(for: item.id).focusText()
        hub.reveal(window)
        return item.id
    }

    /// Selects an open tab (any Space of its profile) in the front window.
    @discardableResult
    static func showTab(_ id: UUID) throws -> BrowserWindowController {
        guard let workspace = hub.workspace, let item = workspace.items[id], item.kind == .tab,
              let spaceID = item.spaceID ?? workspace.spaces.first(where: { $0.profileID == item.profileID })?.id
        else { throw AereIntentError.tabNotFound }
        let window = try hub.windowOrNew()
        if window.currentSpaceID != spaceID { window.switchToSpace(spaceID) }
        window.showTabsSide(forOwnTab: id)
        window.selectTab(id: id)
        hub.reveal(window)
        return window
    }
}
