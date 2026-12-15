//
//  BrowserWindowController.swift
//  Aere Browser
//
//  One browser window: a view onto the Workspace. It shows one Space at a time (its Favorites, Pinned tree
//  and Today tabs), owns which item is selected, the Command Bar and the overlay cards (Space editor,
//  profiles, archive drawer), and wires the AppKit views to Workspace operations. Tabs belong to the
//  Workspace, not the window: closing a window leaves its tabs in the sidebar for next time.
//

import AppKit
import SwiftUI
import WebKit

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, WorkspaceObserver {
    let workspace: Workspace
    let rootView = BrowserRootView()
    /// (M18 Phase 5) This window's Agent pane (made on first use; nothing runs until it is opened and a chat starts).
    private var agentPaneStorage: AgentPaneController?
    var agentPaneController: AgentPaneController {
        if let existing = agentPaneStorage { return existing }
        let made = AgentPaneController(browser: self)
        agentPaneStorage = made
        return made
    }
    var hasAgentPaneController: Bool { agentPaneStorage != nil }
    /// (2026-12-12) The agent chat opened as a tab: its sidebar row's id (never a workspace item, never saved).
    let agentChatRowID = UUID()
    /// The chat's row is in the sidebar.
    private(set) var agentChatTabOpen = false
    /// The chat fills the page card (its row is the selection) over `agentChatFrontOver`, the item selected under it.
    private var agentChatIsFront = false
    private var agentChatFrontOver: UUID?
    /// The chat row's title as last drawn (the sidebar reloads only when it changes).
    private var agentChatShownTitle: String?
    /// (Review) Set as the window starts closing: an ended chat's agent tabs are not closed through it.
    private(set) var isClosingWindow = false
    /// (Ask auto-submit) The running "Ask <provider>" send, if any (`AskAutoSubmit.swift`); one per window.
    var askSubmitter: AskAutoSubmitter?
    /// (Project Spaces, step 2) Watches threads and inboxes for the project section (BrowserWindowController+Projects).
    var projectObserver: NSObjectProtocol?
    /// (Flip side) A thread's chat with its "Pages it opened" column, filling the page card on a project's Agents side
    /// (BrowserWindowController+ProjectSides).
    var projectDeskStorage: ProjectDeskView?
    /// (Flip side) The Tabs side's "Agent tabs" folder: its row's id (never a workspace item) and whether it is open.
    let agentTabsFolderRowID = UUID()
    /// The project Spaces whose "Agent tabs" folder is open in this window (each Space keeps its own).
    var agentTabsFolderOpenIn: Set<UUID> = []
    var agentTabsFolderExpanded: Bool {
        get { agentTabsFolderOpenIn.contains(currentSpaceID) }
        set { if newValue { agentTabsFolderOpenIn.insert(currentSpaceID) } else { agentTabsFolderOpenIn.remove(currentSpaceID) } }
    }
    /// True while the page card shows the agent chat (selecting anything else, by any path, ends it).
    var isShowingAgentChat: Bool { agentChatTabOpen && agentChatIsFront && agentChatFrontOver == selectedItemID }
    let commandBar = CommandBarController()
    /// (M16d) ⇧-hover link previews and the link menu's "Preview Link".
    private(set) lazy var linkPreviews = LinkPreviewController(browser: self)
    let isTesting: Bool

    private(set) var currentSpaceID: UUID
    private(set) var selectedItemID: UUID?
    /// (Easel canvas round) What this window closed, newest last: ⇧⌘T reopens the latest of any kind.
    private(set) var closedItems = ClosedItemsStack()
    /// The addresses of the closed Today tabs (tests; the stack holds Easels too).
    var recentlyClosedURLs: [URL] { closedItems.tabURLs }
    private var titleBinding: ObservationLoop?
    /// The open Peek card, if any.
    private(set) var peek: PeekSession? { didSet { HandoffController.shared.selectionChanged(in: self) } }
    /// (Beta 26 review) Times a Peek from a pinned tab handed a sign-in back to that tab (tests).
    private(set) var pinnedTabSignInReturns = 0
    /// Find in page (⌘F); its bar is shown in the root view while open.
    let findSession = FindSession()
    /// (M16c) Summarise Page and Ask on Page: the open cards, the summary cache and the counters tests read
    /// (Features/AI/SummaryCommands.swift, AskCommands.swift).
    let pageAI = PageAIWindowState()
    /// Reader / Site Settings buttons follow the selected tab.
    private var pageToolsBinding: ObservationLoop?
    /// (2026-12-10) Keeps the sidebar's update card in step with `AereUpdateCenter`.
    var updateCardBinding: ObservationLoop?
    /// (2026-12-10) Keeps the sidebar's Downloads button in step with this window's downloads.
    private var downloadActivityBinding: ObservationLoop?
    /// Finished downloads already shown in the Downloads card (no "new file" dot for them).
    private(set) var seenDownloadIDs: Set<UUID> = []
    /// (Download activity) The listed downloads running at the last refresh, and whether one of them finished during
    /// the current run (the button lands only then).
    private var runningDownloadIDs: Set<UUID> = []
    /// Listed downloads that finished during the current run, in order (2026-12-11: the tag names them).
    private var downloadRunFinishedIDs: [UUID] = []
    /// (2026-12-11) Every download this window has looked at (a new one is announced once), and whether the first
    /// refresh has run (downloads already there when the window opened are not announced).
    private var announcedDownloadIDs: Set<UUID> = []
    private var downloadAnnouncementsPrimed = false
    /// The collapsed sidebar is held out for a check the user asked for.
    var updateCardHoldsSidebar = false
    private var boundTab: ObjectIdentifier?

    /// (M16b) Tidy Tabs state of this window.
    let tidy = TidyTabsWindowState()
    /// (AI extras) Tidy Tab Titles state of this window (Features/AIExtras/TidyTitlesCommands.swift).
    let titles = TidyTitlesWindowState()
    /// (Apps 2026-12-10) Private window lock (Features/PrivateLock/).
    let privateLock = PrivateLockWindowState()

    var engine: TabEngine { workspace.engine }
    var isIncognito: Bool { workspace.isIncognito }
    var currentSpace: Space { workspace.space(currentSpaceID) ?? workspace.defaultSpace }
    var currentProfile: Profile? { workspace.profile(currentSpace.profileID) }
    /// The current Space's Today tabs, top first.
    var tabs: [BrowserTabHandle] { workspace.todayItems(in: currentSpace).compactMap { workspace.tab(for: $0) } }
    /// Every tab reachable in the sidebar, in order: favorites, pinned (expanded folders), Today.
    var visibleTabs: [BrowserTabHandle] { workspace.visibleTabItems(in: currentSpace).compactMap { workspace.tab(for: $0) } }
    var selectedTabID: UUID? { selectedItemID }
    var selectedTab: BrowserTabHandle? {
        selectedItemID.flatMap { workspace.items[$0] }.flatMap { workspace.tab(for: $0) }
    }
    var space: SpaceTheme { currentSpace.theme }
    /// (Space colour) What the open colour picker is previewing on this window, until Done / Cancel.
    private(set) var spaceColorPreview: (spaceID: UUID, theme: SpaceTheme, color: SpaceColor?)?
    /// (M15a) The next sidebar reload crossfades to the Space's look (an applied colour; Space switches always do).
    var fadesNextSpaceLook = false
    var isSidebarCollapsed: Bool { rootView.isSidebarCollapsed }
    /// (M9) This window's id in the saved window set (a restored window keeps its id).
    var windowRecordID = UUID()
    /// (M12b) A print job, PDF export or Save Page As of this window is running (a second one is refused).
    var isSavingPage = false
    /// (M12b) What the last Print / Export as PDF / Save Page As came to, and how many have finished.
    var lastPageOutput: PageOutputOutcome?
    var pageOutputCount = 0
    /// (M14 Capture) The region picker, the result card and what the last capture came to (CaptureCommands.swift).
    let capture = CaptureState()
    /// (M14 Library) Timings and test hooks of the Library card (LibraryCommands.swift).
    let library = LibraryWindowState()
    /// (M12d) The open translate card's controller (nil when closed).
    var translateCardSession: TranslateCardSession?
    /// (M12d) Translate Page requests refused because there was no page to translate.
    var refusedTranslationRequests = 0
    /// (M13a) Two-finger swipes over the sidebar between Spaces (SpaceSwipe.swift).
    let spaceSwipe = SpaceSwipeTracker()
    /// (Ink Nudge) Two-finger back / forward swipes over the page card (Features/HistorySwipe/).
    let historySwipe = HistorySwipeController()
    /// The slide between two Spaces (a swipe following the fingers, or a click / command), SpaceSlide.swift.
    lazy var spaceSlide = SpaceSlideController(window: self)
    /// (#660) The pending neighbour warming (SpaceWarming.swift), tabs woken ahead of a switch, live page previews shown.
    var neighbourWarmWork: DispatchWorkItem?
    var warmWakeCount = 0
    var pagePreviewCount = 0
    /// (M13a) Requests refused because they didn't apply (Back to Pinned URL on a tab that isn't pinned, …).
    var refusedLayoutRequests = 0
    /// (2026-12-10) The window's selection history and the ⌃Tab switcher over it (BrowserShell/TabSwitcher.swift).
    let recentTabs = RecentTabsList()
    let tabSwitcher = TabSwitcherController()
    /// (M14) Live Folder commands an incognito window turned down.
    var refusedLiveFolderRequests = 0
    /// (2026-12-10) Developer mode (pill face, quick actions; Features/DevMode/).
    let devMode = DevModeWindowState()
    /// (2026-12-10) Favorite hover previews and unread badges (Features/Sidebar/FavoritePreview.swift).
    let favoritePreviews = FavoritePreviewController()

    /// (M9) The window as it should be restored (nil for incognito windows, which are never saved).
    func windowRecord() -> WindowRecord? {
        guard !isIncognito, let window, workspace.space(currentSpaceID) != nil else { return nil }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        // A full-screen window is saved with its windowed frame where AppKit still knows it.
        let frame = isFullScreen ? (restoredWindowedFrame ?? window.frame) : window.frame
        return WindowRecord(id: windowRecordID, spaceID: currentSpaceID, frame: frame, selectedItemID: selectedItemID,
                            isSidebarCollapsed: isSidebarCollapsed, isFullScreen: isFullScreen)
    }

    /// The frame before entering full screen (for `windowRecord`).
    private var restoredWindowedFrame: CGRect?

    /// (M9) Puts a restored window back: selection (if it is still in the Space) and the sidebar.
    /// `wakesSelection: false` (M17): the restored selection is shown but its page isn't loaded yet — the app is
    /// opening links into this window first; `wakeSelection()` loads it later if it is still selected then.
    func applyRestored(_ record: WindowRecord, wakesSelection: Bool = true) {
        windowRecordID = record.id
        if let id = record.selectedItemID, let item = workspace.items[id], item.isSelectable,
           workspace.isItem(item, visibleIn: currentSpace) {
            if wakesSelection {
                selectTab(id: id)
            } else if selectedItemID != id {
                selectedItemID = id
                workspace.setSelectedItem(id, in: currentSpace)
                reloadSidebar()
                refreshSelection()
            }
        }
        if record.isSidebarCollapsed != isSidebarCollapsed { rootView.setSidebarCollapsed(record.isSidebarCollapsed, animated: false) }
    }
    var browserWindow: BrowserWindow { window as! BrowserWindow }

    /// Loads the selected tab's page if it isn't loaded (after a restore that deferred it).
    func wakeSelection() {
        selectedTab?.wake()
    }

    init(workspace: Workspace, options: AereLaunchOptions, spaceID: UUID? = nil,
         contentRect: NSRect = NSRect(x: 0, y: 0, width: 1240, height: 800), wakesSelection: Bool = true) {
        self.workspace = workspace
        self.isTesting = options.isXCTestHost
        let initialSpace = spaceID.flatMap(workspace.space(_:)) ?? workspace.defaultSpace
        currentSpaceID = initialSpace.id
        let window = BrowserWindow(contentRect: contentRect,
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = "Aere"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 560, height: 420)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.backgroundColor = AereTheme.Swatch.paper.nsColor
        if options.isXCTestHost {
            // Occluded test windows crawl through AppKit's open/close/resize animations.
            window.animationBehavior = .none
        }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.contentView = rootView
        super.init(window: window)
        window.delegate = self
        window.shortcutHandler = self
        window.mouseDownObserver = { [weak self] event in self?.noteMouseDown(event) }
        window.escapeHandler = { [weak self] in
            guard let self, !self.privateLock.isLocked else { return false }
            return self.handleEscape()
        }
        tabSwitcher.owner = self
        window.tabSwitcherFlagsHandler = { [weak self] flags in self?.tabSwitcher.flagsChanged(flags) }
        window.tabSwitcherKeyHandler = { [weak self] event in self?.tabSwitcher.handleKey(event) ?? false }
        window.undoManagerProvider = { [weak self] responder in self?.tidyUndoManager(forResponder: responder) }
        window.keyDownInterceptor = { [weak self] event in
            guard let self, !self.privateLock.isLocked else { return false }
            return self.handleSuggestionKey(event, in: PasswordSuggestionsLayer.visible(in: self.window))
                || self.handleSuggestionKey(event, in: AddressSuggestionsLayer.visible(in: self.window))
                || (AereAppController.shared.contentServices?.extensions.performCommand(for: event, in: self) ?? false)
        }
        autoPictureInPicture.hostWindowProvider = { [weak self] in self?.window }
        // (2026-12-14) The miniplayer's "back to the tab" also brings this window forward: from another app or another
        // macOS Space the panel used to go and leave the person where they were, the tab shown in a window out of sight.
        autoPictureInPicture.onJumpToTab = { [weak self] id in
            self?.bringWindowForward()
            self?.jumpToTab(id: id)
        }
        autoPictureInPicture.onRestoreTabView = { [weak self] _ in self?.refreshSelection() }
        autoPictureInPicture.miniplayer.onDidLetGo = { [weak self] in self?.updateMediaControls() }
        startFollowingScreenPresence()
        window.pointerEventInterceptor = { [weak self] event in
            guard let self, !self.privateLock.isLocked else { return false }
            return self.handlePointerEvent(event)
        }
        rootView.sidebar.extensionsToolbar.onAction = { [weak self] id in
            guard let self else { return }
            AereAppController.shared.contentServices?.extensions.performAction(id, in: self)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(extensionsDidChange(_:)),
                                               name: ExtensionManager.didChangeNotification, object: nil)

        commandBar.isTesting = isTesting
        commandBar.entriesProvider = { [weak self] in self?.commandBarEntries() ?? [] }
        commandBar.faviconProvider = { [weak self] url in
            guard let self, let profile = self.currentProfile?.tabProfile else { return nil }
            return self.workspace.engine.favicon(for: url, profile: profile)
        }
        commandBar.spaceIconProvider = { [weak self] id in self?.workspace.space(id)?.icon }
        commandBar.spaceLookProvider = { [weak self] id in
            self?.workspace.space(id).map { SpaceIcon.Look(color: $0.color, theme: $0.theme) }
        }
        commandBar.spacesProvider = { [weak self] in
            guard let self else { return [] }
            return self.workspace.visibleSpaces.filter { $0.id != self.currentSpaceID }.map { ($0.id, $0.name) }
        }
        commandBar.projectsProvider = { [weak self] in
            guard let self, !self.isIncognito, AereSettings.shared.agentsEnabled else { return [] }
            return AereProjects.list(profileID: self.currentSpace.profileID).map { ($0.id, $0.name, $0.icon) }
        }
        // (Agent experience PR C) The profile's artifacts by title or id.
        commandBar.artifactRowsProvider = { [weak self] text in
            guard let self, !self.isIncognito else { return [] }
            return ArtifactCommandRows.rows(for: text, in: AereArtifacts.list(profileID: self.currentSpace.profileID)) { id in
                AereProjects.project(id).map { ($0.name, $0.icon) }
            }
        }
        if let store = workspace.store, !workspace.isIncognito {
            commandBar.historyProvider = { [weak self] text in
                guard let profileID = self?.currentSpace.profileID else { return [] }
                return await store.searchHistory(profileID: profileID, text: text, limit: HistorySuggestions.fetchLimit)
            }
            commandBar.meaningProvider = { [weak self] text in
                // (QA) With AI or History search off the index is not even built (touching `historyIndex` builds it).
                guard let self, AereSettings.shared.aiFeatureEnabled(.historySearch) else { return [] }
                return await self.workspace.historyIndex?.search(profileID: self.currentSpace.profileID, text: text, limit: 3) ?? []
            }
            commandBar.noteProvider = { [weak self] text in await self?.searchNotes(text) ?? [] }
        }
        if !workspace.isIncognito {
            // (AI extras) "Which tab had the flight booking": answers about this profile's own tabs and History.
            let answers = TabsHistoryAnswerEngine(
                isIncognito: workspace.isIncognito, store: workspace.store,
                entries: { [weak self] in self?.commandBarEntries() ?? [] },
                currentSpaceName: { [weak self] in self?.currentSpace.name ?? "" },
                profileID: { [weak self] in self?.currentSpace.profileID ?? UUID() },
                historyIndex: { [weak self] in
                    guard let self, self.workspace.store != nil else { return nil }
                    return self.workspace.historyIndex
                },
                sharedEmbedder: { [weak self] in
                    guard let self, self.workspace.historyIndexIsBuilt else { return nil }
                    return self.workspace.historyIndex?.embedder
                })
            commandBar.answerProvider = { text in await answers.answers(for: text) }
            commandBar.answersEnabled = { AereSettings.shared.aiFeatureEnabled(.askTabsHistory) }
        }
        commandBar.commandsProvider = { [weak self] in self?.availableCommands ?? [] }
        commandBar.agentsAvailableProvider = { [weak self] in self?.isIncognito == false && AereSettings.shared.agentsEnabled }
        // (Apps 2026-12-10) Search suggestions never leave an incognito window.
        commandBar.webSuggestionsAllowed = { [weak self] in self?.isIncognito == false }
        // (Decisions 2026-12-13) Names like `jira.acme` this profile opened before open first (never in a private window).
        if !workspace.isIncognito {
            commandBar.openedNameProvider = { [weak self] text in
                guard let self else { return nil }
                return OpenedNameAddresses.address(for: text, profileID: self.currentSpace.profileID)
            }
        }
        // (Apps 2026-12-10) Private windows lock when the Mac locks or sleeps.
        if workspace.isIncognito { PrivateLockController.shared.register(self) }
        commandBar.onCommit = { [weak self] suggestion, mode in self?.commit(suggestion, mode: mode) }
        commandBar.onDismiss = { [weak self] in self?.focusSelectedContent() }

        // Built only when the card first shows no tab (a restored window that opens on a tab never makes it).
        let isIncognito = workspace.isIncognito
        let onNewTab: () -> Void = { [weak self] in self?.showCommandBar(.newTab) }
        rootView.container.setStartPage {
            let startPage = NSHostingView(rootView: AnyView(StartPageView(isIncognito: isIncognito, onNewTab: onNewTab)))
            startPage.sizingOptions = []
            // (ui-fixes) The window's content reaches under the hidden title bar, so the hosting view reported a top
            // safe area and SwiftUI kept the paper out of it (a pale strip). The card is the page: fill all of it.
            startPage.safeAreaRegions = []
            return startPage
        }
        rootView.container.onReloadAfterCrash = { tab in tab.recoverFromCrash() }
        rootView.container.onRetryNavigation = { tab in tab.reload() }
        let split = rootView.container.splitView
        split.onFocusPane = { [weak self] index in self?.focusPane(index) }
        split.onClosePane = { [weak self] index in self?.closePane(index) }
        split.onSwap = { [weak self] in self?.swapFocusedPane() }
        split.onUnsplit = { [weak self] in self?.unsplitCurrent() }
        split.onFractionsChanged = { [weak self] fractions in
            guard let self, let group = self.currentSplitGroup else { return }
            self.workspace.setSplitFractions(group.id, fractions)
        }

        let sidebar = rootView.sidebar
        sidebar.onSelectTab = { [weak self] id in self?.selectTab(id: id) }
        sidebar.onCloseTab = { [weak self] id in self?.requestCloseTab(id: id) }
        sidebar.onGoHome = { [weak self] id in self?.backToPinnedURL(id) }
        sidebar.onToggleMute = { [weak self] id in self?.toggleMute(id) }
        sidebar.onNewTab = { [weak self] in self?.showCommandBar(.newTab) }
        sidebar.onActivateAddress = { [weak self] in self?.showCommandBar(.currentTab) }
        sidebar.onSelectSpace = { [weak self] id in self?.switchToSpace(id, animated: true) }
        sidebar.onNewSpace = { [weak self] in self?.showNewMenu() }
        sidebar.onToggleFolder = { [weak self] id in
            guard let self else { return }
            if id == self.agentTabsFolderRowID { self.toggleAgentTabsFolder() } else { self.toggleFolder(id) }
        }
        sidebar.onNewFolder = { [weak self] in self?.newFolderNamingIt() }
        sidebar.onNewEasel = { [weak self] in self?.newEasel() }
        sidebar.onTidyTabs = { [weak self] in self?.tidyToday() }
        sidebar.onCancelTidy = { [weak self] in self?.cancelTidy() }
        observeTidySettings()
        beginTidyTitles()
        sidebar.menuProvider = { [weak self] target in self?.menu(for: target) }
        sidebar.onShowLibrary = { [weak self] in self?.showLibraryFromFooter() }
        sidebar.onToggleAgentPane = { [weak self] in _ = self?.toggleAgentPane() }
        installProjectSection()  // (Project Spaces, step 2) BrowserWindowController+Projects.swift
        rootView.downloadTag.onOpen = { [weak self] in self?.showDownloads() }
        // (Decisions 2026-12-13) The tag's Pause / Resume / Try Again.
        rootView.downloadTag.onAction = { [weak self] action, id in
            guard let self, let item = self.engine.downloads.items.first(where: { $0.id == id }) else { return }
            switch action {
            case .pause: self.engine.downloads.pause(item)
            case .resume: self.engine.downloads.resume(item)
            case .retry: self.engine.downloads.retry(item)
            }
        }
        downloadActivityBinding = ObservationLoop { [weak self] in self?.refreshDownloadActivity() }
        sidebar.onReader = { [weak self] in self?.showReader() }
        sidebar.onSiteSettings = { [weak self] in self?.showSiteSettings() }
        sidebar.onTranslate = { [weak self] in self?.showTranslateCard() }
        // (M9) Drag and drop. (M15a) Also from other windows, into the page card and out of the app.
        sidebar.canDrop = { [weak self] id, target in
            guard let self else { return false }
            return self.workspace.canDrop(id, on: target, in: self.currentSpace,
                                          foreign: self.rootView.sidebar.dragState?.isForeign == true)
        }
        sidebar.onDrop = { [weak self] id, target in self?.handleSidebarDrop(id, on: target) ?? false }
        sidebar.onDropSharedSpaceFile = { [weak self] url in self?.openSharedSpace(file: url) ?? false }
        // (Project Spaces, Front door) A folder dragged in from Finder: a new project, or (on a Space's dot) that Space
        // becomes one.
        sidebar.onDropProjectFolder = { [weak self] url, spaceID in self?.dropProjectFolder(url, on: spaceID) ?? false }
        sidebar.acceptsProjectFolders = { [weak self] in
            guard let self else { return false }
            return !self.isIncognito && AereSettings.shared.agentsEnabled
        }
        sidebar.projectSpaceName = { [weak self] folder, dotSpaceID in
            guard let self else { return nil }
            let profile = dotSpaceID.flatMap { self.workspace.space($0)?.profileID } ?? self.currentSpace.profileID
            return AereProjects.project(with: folder, profileID: profile)?.name
        }
        setUpSplitDragAndDrop()
        findSession.bar.onClose = { [weak self] in self?.closeFind() }
        setUpPageAI()
        setUpDevMode()
        setUpFavoritePreviews()
        setUpUpdateCard()
        let media = sidebar.mediaControls
        media.onSelect = { [weak self] in self?.jumpToMediaTab() }
        media.onPlayPause = { [weak self] in self?.mediaTab?.callInAereWorld("return window.__aereMedia.toggle();") }
        media.onMute = { [weak self] in
            guard let self, let tab = self.mediaTab else { return }
            let muted = tab.state.media?.isMuted ?? false
            // (M13a QA, #201) A tab muted from its row shows muted here, so this button unmutes it (both mutes).
            if tab.state.isAudioMuted {
                tab.setAudioMuted(false)
                if muted { tab.callInAereWorld("return window.__aereMedia.setMuted(false);") }
                self.updateMediaControls()
                return
            }
            tab.callInAereWorld("return window.__aereMedia.setMuted(\(!muted));")
        }
        // (Media controls 2026-12-13) Skips, the timeline and previous / next track act on the card's tab.
        media.onSkip = { [weak self] delta in
            guard let tab = self?.mediaTab else { return }
            MediaTransport.skip(tab, by: delta)
        }
        media.onSeek = { [weak self] seconds in
            guard let tab = self?.mediaTab else { return }
            MediaTransport.seek(tab, to: seconds)
        }
        media.onChangeTrack = { [weak self] next in
            guard let tab = self?.mediaTab else { return }
            MediaTransport.changeTrack(tab, next: next)
        }
        media.onPiP = { [weak self] in self?.enterPictureInPicture() }
        media.onExitPiP = { [weak self] in self?.exitPictureInPicture() }

        let header = rootView.header
        header.sidebarToggle.target = self
        header.sidebarToggle.action = #selector(toggleSidebarAction)
        header.backButton.target = self
        header.backButton.action = #selector(backAction)
        header.forwardButton.target = self
        header.forwardButton.action = #selector(forwardAction)
        header.reloadStopButton.target = self
        header.reloadStopButton.action = #selector(reloadStopAction)

        workspace.addObserver(self)
        setUpSidebarLayout()
        if let saved = initialSpace.selectedItemID, let item = workspace.items[saved],
           workspace.isItem(item, visibleIn: initialSpace), item.isSelectable {
            selectedItemID = saved
            // Session restore: only the selected tab loads; the rest stay unloaded until selected. (M17) Not even
            // that one while the app opens links first (`wakesSelection: false`).
            if wakesSelection { workspace.tab(for: item)?.wake() }
        }
        workspace.setLastSpace(currentSpaceID)
        reloadSidebar()
        refreshSelection()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Tabs

    /// Opens `url` in a new Today tab (at the top, Arc-style) and selects it unless `inBackground`.
    @discardableResult
    func openTab(url: URL?, inBackground: Bool = false) -> BrowserTabHandle {
        let item = workspace.openTab(url: url, in: currentSpace)
        let tab = workspace.tab(for: item)!
        if !inBackground {
            showTabsSide(forOwnTab: item.id)  // (Flip side) a new tab of the person's own shows with the other tabs
            selectTab(id: item.id)
        }
        return tab
    }

    /// Selects a tab item of this Space (Today, pinned or favorite), waking it if it is unloaded — or (M6) an
    /// Easel, whose canvas then fills the page card.
    func selectTab(id: UUID) {
        if id == agentChatRowID {
            if agentChatTabOpen { showAgentChatTab() }
            return
        }
        guard let item = workspace.items[id], item.isSelectable, workspace.isItem(item, visibleIn: currentSpace) else {
            return
        }
        agentChatIsFront = false
        if selectedItemID != id { noteLeavingSelection() }
        // (M16b QA, #711) A tab selected inside a collapsed Today folder (⌃Tab, a closed neighbour, ⌘1…9) opens the folder:
        // the selected row is never hidden.
        if item.section == .today, let parentID = item.parentID, let folder = workspace.items[parentID], folder.kind == .folder,
           !folder.isExpanded {
            workspace.setFolderExpanded(parentID, true)
        }
        selectedItemID = id
        // (Flip side) An agent's tab selected on the Tabs side opens the "Agent tabs" folder it sits in.
        if projectSide == .tabs, ProjectSpaces.chat(owningTab: id) != nil {
            agentTabsFolderExpanded = true
        }
        workspace.noteActivity(id)
        workspace.setSelectedItem(id, in: currentSpace)
        workspace.tab(for: item)?.wake()
        reloadSidebar()
        refreshSelection()
        focusSelectedContent()
    }

    /// (M12e) Selects a tab of this window's workspace wherever it is: switches to its Space first (a favorite: the
    /// current Space if it is on the tab's profile, else the profile's first Space). False if it can't be shown.
    @discardableResult
    func reveal(itemID: UUID) -> Bool {
        guard let item = workspace.items[itemID], item.isSelectable else { return false }
        if !workspace.isItem(item, visibleIn: currentSpace) {
            guard let target = item.spaceID ?? workspace.spaces.first(where: { $0.profileID == item.profileID })?.id else {
                return false
            }
            switchToSpace(target)
        }
        selectTab(id: itemID)
        return selectedItemID == itemID
    }

    /// Closes whatever is selected or named: a tab or an Easel. Today tabs go away (⇧⌘T reopens them); pinned tabs
    /// and favorites only unload. If it was selected, selection moves to its opener, else its Today neighbour. An
    /// Easel closes the same way in its section, except that a Today Easel is archived (the drawing is never lost).
    /// Everything that can come back is pushed on `closedItems`.
    func closeTab(id: UUID) {
        // (2026-12-12) The agent chat's row: its × closes the chat (it reopens where it left off next time).
        // (Project Spaces, step 1) Like the pane's ×: chats that were talked in go on (and rest when idle).
        if id == agentChatRowID {
            agentPaneController.putAway(animated: false)
            return
        }
        // (M16b QA) Closing a Today folder row deletes the folder, with everything in it (as Delete Folder does).
        if let folder = workspace.items[id], folder.kind == .folder, folder.section == .today {
            deleteFolder(id)
            return
        }
        guard let item = workspace.items[id], item.kind == .tab || item.kind == .easel || item.kind == .note else { return }
        if item.kind == .easel {
            easelCanvases[id]?.flushViewState()
            easelCanvases[id] = nil
        }
        if item.kind == .note { releaseNoteEditor(id) }  // (M14) pending edits are saved before the note is archived
        // A tab in a folder remembers its spot so ⇧⌘T puts it back there.
        let spot = workspace.closedTabSpot(of: item)
        // (2026-12-12) Not an agent's tab: ⇧⌘T would reopen its page with the person's cookies.
        let reopenable = item.kind == .tab && item.section == .today && item.dataProfileID == nil
        let closed = reopenable ? closedTabPage(of: item) : nil
        if selectedItemID == id {
            selectedItemID = fallbackSelection(closing: item)
            workspace.setSelectedItem(selectedItemID, in: currentSpace)
        }
        workspace.closeItem(id)
        if let closed {
            closedItems.push(.tab(url: closed.url, spot: spot, history: closed.history), profileID: item.profileID)
        }
        if item.kind != .tab {
            // A Today Easel is in the archive now (restored with its drawing); a pinned one is only freed (its row
            // stays), so reopening it selects it again. (M14) The same for a note: a Today note is archived with its
            // text, a pinned one is only unloaded.
            let isEasel = item.kind == .easel
            if workspace.items[id] == nil {
                closedItems.push(isEasel ? .archivedEasel(id: id) : .archivedNote(id: id), profileID: item.profileID)
            } else if item.section != .today, !isIncognito {
                closedItems.push(isEasel ? .pinnedEasel(id: id) : .pinnedNote(id: id), profileID: item.profileID)
            }
        }
        if let selectedItemID {
            workspace.noteActivity(selectedItemID)
            selectedTab?.wake()
        }
        reloadSidebar()
        refreshSelection()
    }

    /// (Pages 2026-12-13) The person closes a tab (⌘W, the row's ×, Close Tab): a page with a `beforeunload` handler
    /// is asked first ("Leave this page?"); Stay keeps the tab. Everything else closes at once, as `closeTab(id:)`.
    func requestCloseTab(id: UUID) {
        guard let tab = workspace.items[id]?.tab as? WebKitTab, workspace.items[id]?.kind == .tab else {
            return closeTab(id: id)
        }
        tab.requestClose(reveal: { [weak self] in _ = self?.reveal(itemID: id) }) { [weak self, weak tab] allowed in
            guard allowed, let self, let tab, !tab.isClosed, self.workspace.items[id]?.tab === tab else { return }
            self.closeTab(id: id)
        }
    }

    /// (Pages 2026-12-13) Live tabs whose pages unload when this window closes: all of its workspace's when no other
    /// window shows that workspace (a private window's always), else none (the other window keeps them loaded).
    func tabsUnloadedByClosing() -> [WebKitTab] {
        let others = AereAppController.shared.browserControllers.contains { $0 !== self && $0.workspace === workspace }
        guard !others else { return [] }
        return LeavePageGate.tabsThatMayAsk(workspace.items.values.compactMap { $0.tab as? WebKitTab })
    }

    /// (Pages 2026-12-13) Set once every page agreed: the window closes without asking again.
    private var leavingPagesConfirmed = false
    private(set) var isAskingToLeavePages = false

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if leavingPagesConfirmed { return true }
        let tabs = tabsUnloadedByClosing()
        guard !tabs.isEmpty else { return true }
        guard !isAskingToLeavePages else { return false }
        isAskingToLeavePages = true
        let entries = tabs.map { tab in (tab: tab, reveal: { [weak self] in _ = self?.reveal(itemID: tab.id) }) }
        LeavePageGate.ask(entries) { [weak self, weak sender] allowed in
            guard let self else { return }
            self.isAskingToLeavePages = false
            guard allowed, let sender, sender.isVisible || sender.isMiniaturized else { return }
            self.leavingPagesConfirmed = true
            sender.close()
        }
        return false
    }

    /// (Playtest 2026-12-12) Archive Tab (the row menu): the tab goes to the archive, and if it was selected the selection
    /// moves as Close Tab's does (its opener, else its Today neighbour) and is saved.
    func archiveTab(id: UUID) {
        guard let item = workspace.items[id], item.section == .today, item.kind == .tab else { return }
        if selectedItemID == id {
            selectedItemID = fallbackSelection(closing: item)
            workspace.setSelectedItem(selectedItemID, in: currentSpace)
        }
        workspace.archive(id)
        if let selectedItemID {
            workspace.noteActivity(selectedItemID)
            selectedTab?.wake()
        }
        reloadSidebar()
        refreshSelection()
    }

    /// (Playtest 2026-12-12) What ⇧⌘T brings back for a closed tab: the page it shows with its back / forward list (read
    /// before the web view goes), as Duplicate Tab takes it. The list holds committed pages only, so while a navigation
    /// is still pending (or nothing has committed) the history is dropped and the address it was going to loads plainly:
    /// restoring the list alone would show the old page under the new address, or a blank page.
    private func closedTabPage(of item: SidebarItem) -> (url: URL, history: Data?)? {
        guard let tab = item.tab else { return item.url.map { ($0, item.interactionState) } }
        if !tab.state.isLoading, let shown = Workspace.pageOnScreenURL(of: tab) {
            return (shown, tab.captureInteractionState())
        }
        return (tab.state.url ?? item.url).map { ($0, nil) }
    }

    /// Delete Folder: the folder goes with everything in it (Today tabs close; pinned tabs, Easels and notes go to the
    /// archive, which keeps them for 30 days). A notice says what went, with Undo; ⇧⌘T ("Reopen Closed Item") brings it back too.
    func deleteFolder(_ id: UUID) {
        guard let folder = workspace.items[id], folder.kind == .folder else { return }
        let inside = workspace.itemsInside(folder: id)
        // (Review) Open Easels and notes inside save what they have first (as closing one does), in every window on this
        // workspace: another window's editor may hold edits not yet written.
        let windows = AereAppController.shared.browserControllers.filter { $0.workspace === workspace }
        for window in windows.contains(where: { $0 === self }) ? windows : windows + [self] {
            window.flushEditors(of: inside)
        }
        // (Review) The selection inside the folder moves to a neighbour that stays, and is saved, as closing a tab does.
        let gone = Set(inside.map(\.id)).union([id])
        if let selected = selectedItemID, gone.contains(selected) {
            let today = workspace.todayItems(in: currentSpace)
            let index = today.firstIndex { gone.contains($0.id) } ?? 0
            let remaining = today.filter { !gone.contains($0.id) }
            selectedItemID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
            workspace.setSelectedItem(selectedItemID, in: currentSpace)
        }
        let profileID = folder.profileID
        guard let deleted = workspace.deleteFolder(id) else { return }
        closedItems.push(.folder(deleted), profileID: profileID)
        updatePageMenu()
        showFolderDeletedNotice(deleted)
        if let selectedItemID {
            workspace.noteActivity(selectedItemID)
            selectedTab?.wake()
        }
        reloadSidebar()
        refreshSelection()
    }

    /// Saves and lets go of this window's Easel canvases and note editors for `items` (before they are deleted).
    func flushEditors(of items: [SidebarItem]) {
        for item in items {
            if item.kind == .easel {
                easelCanvases[item.id]?.flushViewState()
                easelCanvases[item.id] = nil
            }
            if item.kind == .note { releaseNoteEditor(item.id) }
        }
    }

    var folderDeletedNotice: FolderDeletedNoticeView? { rootView.subviews.compactMap { $0 as? FolderDeletedNoticeView }.first }
    /// How long the "Deleted …" notice stays (tests shorten it).
    var folderDeletedNoticeSeconds: TimeInterval = 8

    private func showFolderDeletedNotice(_ deleted: DeletedFolder) {
        folderDeletedNotice?.removeFromSuperview()
        let notice = FolderDeletedNoticeView()
        notice.present(FolderDeletedNoticeView.message(for: deleted), seconds: folderDeletedNoticeSeconds, in: rootView,
                       anchor: rootView.container.convert(rootView.container.cardRect, to: rootView))
        notice.onUndo = { [weak self, weak notice] in
            notice?.removeFromSuperview()
            guard let self else { return }
            Task { await self.undoDeleteFolder(deleted) }
        }
    }

    /// The notice's Undo: the folder comes back where it was, with everything that was in it.
    func undoDeleteFolder(_ deleted: DeletedFolder) async {
        guard await workspace.restoreFolder(deleted) != nil else { return }
        reloadSidebar()
    }

    /// The idle clocks (hibernation, archive) start when you leave a tab, not when you entered it: a tab read
    /// for an hour mustn't hibernate the moment you switch away.
    private func noteLeavingSelection() {
        if let selectedItemID {
            workspace.noteActivity(selectedItemID)
            noteEditors[selectedItemID]?.flush()  // (M14) typing is saved when the note stops being the selection
        }
    }

    /// (M15a) Another window took this tab (a sidebar drag between windows): select its neighbour here.
    func releaseSelection(of itemID: UUID) {
        guard selectedItemID == itemID, let item = workspace.items[itemID] else { return }
        let next = fallbackSelection(closing: item).flatMap { $0 == itemID ? nil : $0 }
        selectedItemID = next.flatMap { workspace.items[$0] }.flatMap { workspace.isItem($0, visibleIn: currentSpace) ? $0.id : nil }
            ?? workspace.todayItems(in: currentSpace).first { $0.id != itemID }?.id
        workspace.setSelectedItem(selectedItemID, in: currentSpace)
        selectedTab?.wake()
        reloadSidebar()
        refreshSelection()
    }

    private func fallbackSelection(closing item: SidebarItem) -> UUID? {
        // Closing a pane of a Split View focuses the pane that takes its place.
        if let group = workspace.splitGroup(containing: item.id), group.spaceID == currentSpaceID,
           let index = group.itemIDs.firstIndex(of: item.id) {
            let others = group.itemIDs.filter { $0 != item.id }
            if !others.isEmpty { return others[min(index, others.count - 1)] }
        }
        let today = workspace.todayItems(in: currentSpace)
        if let openerID = item.tab?.openerID, openerID != item.id, let opener = workspace.items[openerID],
           workspace.isItem(opener, visibleIn: currentSpace) {
            return openerID
        }
        guard let index = today.firstIndex(where: { $0 === item }) else { return today.first?.id }
        let remaining = today.filter { $0 !== item }
        return remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }

    /// ⇧⌘T: brings back the most recently closed item of any kind (a tab, an Easel), in the order they were closed.
    /// An entry that can't come back any more (an archived Easel restored from the drawer, cleared or expired; a
    /// deleted Easel) is skipped for the next one. Entries are taken at once and run one after another, so quick
    /// repeats keep their order even though an Easel comes back from the archive asynchronously.
    func reopenClosedTab() {
        commandBar.dismiss()
        let profileID = currentSpace.profileID
        guard let entry = closedItems.pop(profileID: profileID) else { return }
        updatePageMenu()
        let previous = reopenChain
        reopenChain = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            var next: ClosedItem? = entry
            while let current = next {
                if await self.reopen(current, profileID: profileID) { break }
                next = self.closedItems.pop(profileID: profileID)
            }
            self.updatePageMenu()
        }
    }

    private var reopenChain: Task<Void, Never>?

    /// Waits for the reopens started so far (tests).
    func waitForReopens() async { await reopenChain?.value }

    /// Brings one closed item back; false when it can't (the caller tries the next entry). The case to extend for a
    /// new kind of item (see `ClosedItem`).
    private func reopen(_ item: ClosedItem, profileID: UUID) async -> Bool {
        switch item {
        case .tab(let url, let spot, let history):
            // (Playtest review) The Space in front may have changed since the entry was taken: its back / forward list
            // only comes along into the profile it was closed in (as the archive's restore does).
            let history = currentSpace.profileID == profileID ? history : nil
            let item = workspace.reopenTab(url: url, at: spot, in: currentSpace, interactionState: history)
            selectTab(id: item.id)
            return true
        case .archivedEasel(let id):
            return await restoreClosed(id) { await self.workspace.restoreArchived(id, into: $0) }
        case .archivedNote(let id):
            return await restoreClosed(id) { await self.workspace.restoreArchivedNote(id, into: $0) }
        case .folder(let deleted):
            folderDeletedNotice?.removeFromSuperview()
            return await workspace.restoreFolder(deleted) != nil
        case .pinnedEasel(let id), .pinnedNote(let id):
            let kind: SidebarItemKind
            if case .pinnedEasel = item { kind = .easel } else { kind = .note }
            guard let shown = workspace.items[id], shown.kind == kind, workspace.isItem(shown, visibleIn: currentSpace) else {
                return false
            }
            selectTab(id: id)
            return true
        }
    }

    /// An archived Easel or note back into the current Space (selected if the window is still on it).
    private func restoreClosed(_ id: UUID, _ restore: (Space) async -> SidebarItem?) async -> Bool {
        guard !isIncognito, workspace.items[id] == nil else { return false }
        let space = currentSpace
        guard let restored = await restore(space) else { return false }
        if currentSpaceID == space.id { selectTab(id: restored.id) }
        return true
    }

    /// Keys and commands about the page that were ignored because an Easel is selected (tests read it).
    var ignoredPageRequests = 0
    /// (Separate profiles) New Profile requests an incognito window refused.
    var refusedProfileRequests = 0

    /// An Easel or a note is selected and no Peek is open: there is no page for page commands to act on. The one
    /// rule behind the disabled menu items (`PageMenuModel`), the quiet shortcuts and the commands not offered.
    var hasNoPageSelected: Bool {
        privateLock.isLocked || isShowingAgentChat || ((selectedEaselID != nil || selectedNoteID != nil) && peek == nil)
    }

    /// Detaches the window from its tabs (they stay in the Workspace).
    func deselectAll() {
        noteLeavingSelection()
        flushNoteEdits()
        selectedItemID = nil
        rootView.container.show(tab: nil)
        rootView.header.bind(to: nil)
        rootView.sidebar.addressPill.bind(to: nil)
        titleBinding?.cancel()
        titleBinding = nil
    }

    // MARK: Split View

    /// The Split View of the selected tab, when it belongs to this window's Space.
    var currentSplitGroup: SplitGroup? {
        guard let id = selectedItemID, let group = workspace.splitGroup(containing: id),
              group.spaceID == currentSpaceID else { return nil }
        return group
    }

    var displayedItemIDs: [UUID] {
        if let group = currentSplitGroup { return group.itemIDs }
        return selectedItemID.map { [$0] } ?? []
    }

    /// Adds a tab to the selected tab's Split View (creating one). The added tab becomes the focused pane.
    @discardableResult
    func addToSplit(_ itemID: UUID) -> Bool {
        guard let anchor = selectedItemID else { return false }
        do {
            try workspace.addToSplit(itemID, joining: anchor, in: currentSpace)
        } catch {
            AereSound.beep()
            return false
        }
        selectTab(id: itemID)
        return true
    }

    /// A tab dropped on the middle of pane `paneIndex` takes that pane's place (layout and sizes kept) and is
    /// focused; the replaced tab goes back to being a normal tab in the sidebar, still loaded.
    @discardableResult
    func replaceSplitPane(_ paneIndex: Int, with itemID: UUID) -> Bool {
        guard let group = currentSplitGroup, group.itemIDs.indices.contains(paneIndex) else { return false }
        let replaced = group.itemIDs[paneIndex]
        let previous = selectedItemID
        if previous != itemID { noteLeavingSelection() }
        // Selection moves first, so the workspace's notification shows the new panes straight away. Selecting
        // afterwards would leave one refresh with the old selection: a replaced focused pane shown full-card, and
        // the other panes briefly leaving the window (auto picture in picture would pop their videos out).
        selectedItemID = itemID
        do {
            try workspace.replaceInSplit(replaced, with: itemID, in: currentSpace)
        } catch {
            selectedItemID = previous
            AereSound.beep()
            return false
        }
        // Its idle clocks (hibernation, archive) start now that it left the screen.
        workspace.noteActivity(replaced)
        selectTab(id: itemID)
        return true
    }

    func focusPane(_ index: Int) {
        guard let group = currentSplitGroup, group.itemIDs.indices.contains(index) else { return }
        if group.itemIDs[index] != selectedItemID { selectTab(id: group.itemIDs[index]) }
    }

    /// Closes the tab in pane `index` (Today tabs close; pinned ones unload). A split left with one tab
    /// collapses to it.
    /// (M10) A pinned (or favorite) tab isn't removed by closing, only unloaded, so its pane used to stay in the
    /// split, empty: the pane's × looked dead. It now leaves the split first (`docs/bugs-and-lessons.md` #98).
    func closePane(_ index: Int) {
        guard let group = currentSplitGroup, group.itemIDs.indices.contains(index) else { return }
        let id = group.itemIDs[index]
        if let item = workspace.items[id], item.section != .today {
            if selectedItemID == id {
                selectedItemID = fallbackSelection(closing: item)
                workspace.setSelectedItem(selectedItemID, in: currentSpace)
            }
            workspace.removeFromSplit(id)
        }
        closeTab(id: id)
    }

    /// Swaps the focused pane with the next one (the last pane swaps with the one before it).
    func swapFocusedPane() {
        guard let group = currentSplitGroup, let id = selectedItemID, let index = group.itemIDs.firstIndex(of: id),
              group.itemIDs.count > 1 else { return }
        let other = index + 1 < group.itemIDs.count ? index + 1 : index - 1
        workspace.swapPanes(group.id, index, other)
    }

    /// Dissolves the Split View; the focused tab stays selected, full-card.
    func unsplitCurrent() {
        guard let group = currentSplitGroup else { return }
        workspace.unsplit(group.id)
        focusSelectedContent()
    }

    /// Takes the focused tab out of its Split View (⌃⇧−).
    func removeFocusedFromSplit() {
        guard currentSplitGroup != nil, let id = selectedItemID else { return }
        workspace.removeFromSplit(id)
    }

    /// Focus follows a click into another pane's page.
    private func noteMouseDown(_ event: NSEvent) {
        // (M16d) A click anywhere but the preview card closes it.
        linkPreviews.mouseDown(at: event.locationInWindow)
        // (#510) A Space slide still settling lands first, so the click hits (and acts on) the final layout.
        if spaceSlide.mode == .settling { spaceSlide.finishNow() }
        // (M12c, M12f) A click anywhere but the password / address suggestion card closes it.
        PasswordSuggestionsLayer.visible(in: window)?.dismissUnlessHit(by: event)
        AddressSuggestionsLayer.visible(in: window)?.dismissUnlessHit(by: event)
        guard rootView.overlay == nil, rootView.container.isShowingSplit,
              let index = rootView.container.splitView.paneIndex(atWindowPoint: event.locationInWindow) else { return }
        // (M13a QA, #206) Only a click that lands in the pane: the floating sidebar and header lie over
        // the panes, and a click on Back there must not first move the focus to the pane underneath.
        let point = rootView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard rootView.hitTest(point)?.isDescendant(of: rootView.container.splitView) == true else { return }
        if index != rootView.container.splitView.focusedIndex { focusPane(index) }
    }

    // MARK: Peek

    /// Opens `url` in a Peek card on the current Space's profile (replacing any open Peek).
    @discardableResult
    func showPeek(_ url: URL, from itemID: UUID? = nil) -> Bool {
        guard let profile = currentProfile else { return false }
        commandBar.dismiss()
        // (M14 Capture QA) A region picker over the page under the Peek would veil and capture a page the Peek hides.
        cancelCapture()
        let tab = engine.makeTab(url: url, profile: profile.tabProfile, spaceID: currentSpaceID)
        let session = PeekSession(tab: tab, sourceItemID: itemID ?? selectedItemID)
        tab.host = session
        session.onRequestClose = { [weak self] in self?.dismissOverlay() }
        session.card.onClose = { [weak self] in self?.dismissOverlay() }
        session.card.onExpand = { [weak self] in self?.expandPeek() }
        session.card.onSummarise = { [weak self] in self?.summarisePage() }
        session.card.onDismissed = { [weak self, weak session] in
            guard let session else { return }
            session.finish()
            if self?.peek === session {
                self?.peek = nil
                self?.updatePageMenu()
                self?.cancelCaptureIfTargetChanged()  // (M14 Capture QA) a picker over the closed Peek's page
            }
        }
        presentCard(session.card, .centered, identifier: "aere.peekBackdrop")
        peek = session
        updatePageAIControls()
        updatePageMenu()  // (QA) a Peek is a page: the page items are enabled while it is open, even over an Easel
        if let content = tab.contentView { window?.makeFirstResponder(content) }
        return true
    }

    /// "Expand to Tab": the Peek's live web view becomes a Today tab right after the page it came from.
    func expandPeek() {
        guard let session = peek else { return }
        let tab = session.releaseTab()
        peek = nil
        updatePageMenu()
        rootView.dismissOverlay()
        let opener = session.sourceItemID.flatMap { id in workspace.items[id]?.section == .today ? id : nil }
        if let item = workspace.adoptTab(tab, in: currentSpace, after: opener) {
            selectTab(id: item.id)
        } else {
            tab.close()
        }
    }

    /// Esc closes the topmost transient surface (Peek or another overlay card, then the find bar).
    private func handleEscape() -> Bool {
        // (2026-12-14) Naming a folder in its row: Esc belongs to the name box (it keeps the old name), not to the find
        // bar or a card that happens to be open.
        if let editor = window?.firstResponder as? NSTextView,
           (editor.delegate as? NSTextField)?.identifier?.rawValue == FolderRowView.renameFieldIdentifier {
            return false
        }
        // (Agent experience PR D) Commenting on an artifact: Esc is the note's or comment mode's, never Stop for the chat beside it.
        if ArtifactCommentsController.takesEscape(in: window) { return false }
        // (Ink Nudge) A back / forward swipe in progress ends without going anywhere.
        if historySwipe.abort() { return true }
        // (M18 Phase 5) A running Agent-pane turn stops when the pane has the focus or asks a permission question.
        if hasAgentPaneController, agentPaneController.handleEscape() { return true }
        // (M16d) A link preview card closes first.
        if linkPreviews.dismissOnEscape() { return true }
        if askCopyCardTakesEscape, dismissAskCopyCard() { return true }
        // (M16b) Esc stops a Tidy Tabs run.
        if tidy.isRunning {
            cancelTidy()
            return true
        }
        // (M14 Capture) The region picker, then its result card, close before anything else.
        if cancelCapture() { return true }
        if dismissCaptureCard() { return true }
        // (M12c) Password suggestions under a page field close first (the page keeps its focus).
        if let layer = PasswordSuggestionsLayer.visible(in: window) {
            layer.dismiss()
            return true
        }
        if let layer = AddressSuggestionsLayer.visible(in: window) {
            layer.dismiss()
            return true
        }
        // (M12f) Esc in the address editor goes back to the list (a second Esc closes the card).
        if let card = rootView.overlay?.card as? AddressesCard, card.isEditing {
            card.cancelEditing()
            return true
        }
        // (M16c) A Summary inside a Peek card closes before the Peek does.
        if isSummaryInPeek {
            dismissSummaryCard()
            return true
        }
        if rootView.overlay != nil {
            dismissOverlay()
            return true
        }
        if isFindBarVisible {
            closeFind()
            return true
        }
        // (Agent experience PR A) On a project's page: its rename, New thread card and search first, then a thread
        // goes back to the coordinator.
        if projectPageEscape() { return true }
        return false
    }

    // MARK: Page tools (M5)

    var isFindBarVisible: Bool { rootView.findBar != nil }

    /// ⌘F: opens the find bar on the focused tab (or focuses it again, text selected).
    func showFind() {
        guard let tab = selectedTab as? WebKitTab, tab.isLoaded else { return AereSound.beep() }
        rootView.showFindBar(findSession.bar)
        findSession.retarget(tab)
        let field = findSession.bar.inputBox.field
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func closeFind() {
        guard isFindBarVisible else { return }
        findSession.end()
        endAskSession()
        findSession.bar.setAskMode(false)
        rootView.hideFindBar()
        focusSelectedContent()
    }

    /// ⌘+ (+1), ⌘− (−1), ⌘0 (0): steps the page zoom, remembered for the page's origin in this profile.
    func zoom(_ direction: Int) {
        guard let tab = selectedTab, let url = tab.state.url, Workspace.origin(of: url) != nil,
              let profileID = workspace.items[tab.id]?.profileID else { return AereSound.beep() }
        let steps = Workspace.zoomSteps
        let current = tab.pageZoom
        let next: Double
        switch direction {
        case 0: next = 1
        case 1...: next = steps.first { $0 > current + 0.001 } ?? steps.last!
        default: next = steps.last { $0 < current - 0.001 } ?? steps.first!
        }
        workspace.setPageZoom(next, for: url, profileID: profileID)
        rootView.zoomIndicator.show(zoom: next)
    }

    /// ⇧⌘R: the page's article in a Reader card (only when the page looks like one).
    func showReader() {
        guard let tab = selectedTab as? WebKitTab, tab.state.isReaderAvailable else { return AereSound.beep() }
        tab.extractReaderContent { [weak self] content in
            guard let self, let content, self.selectedTab === tab else { return }
            self.commandBar.dismiss()
            let card = ReaderCard(content: content)
            card.onClose = { [weak self] in self?.dismissOverlay() }
            self.presentCard(card, .centered)
        }
    }

    /// (2026-12-14) Downloads (the + card, the Command Bar, the download tag): the Library drawer on Downloads.
    func showDownloads() {
        showLibrary(section: .downloads)
    }

    /// (2026-12-10) What the sidebar's Downloads button shows: running downloads (overall progress), else finished
    /// ones not yet seen in the card. Reads the items' status and progress, so the binding re-runs as they change.
    func refreshDownloadActivity() {
        let all = engine.downloads.items
        let listed = all.filter { listsDownload($0) }
        let activity = DownloadActivity.summarize(listed, seenIDs: seenDownloadIDs)
        // (2026-12-11) Downloads new to this window: the listed ones are announced (flight + tag). Those of another
        // profile are only remembered, so a later switch to that profile's Space announces nothing.
        let fresh = all.filter { !announcedDownloadIDs.contains($0.id) }
        announcedDownloadIDs.formUnion(fresh.map(\.id))
        let started = downloadAnnouncementsPrimed
            ? fresh.filter { listsDownload($0) && ($0.status == .inProgress || $0.status == .finished) } : []
        // (Play-test 2026-12-13) A download that failed before any refresh saw it running is reported too.
        let failedAtOnce = downloadAnnouncementsPrimed ? fresh.filter { listsDownload($0) && $0.status.isFailure } : []
        downloadAnnouncementsPrimed = true
        // A landing = the run ends and something in it finished; a cancel, a failure or a Space switch to another
        // profile (its downloads are no longer listed) ends the run without one. A file so small it finished before
        // a refresh saw it running counts too.
        let running = Set(listed.filter { $0.status == .inProgress }.map(\.id))
        for item in listed where item.status == .finished && !downloadRunFinishedIDs.contains(item.id)
            && (runningDownloadIDs.contains(item.id) || started.contains { $0 === item }) {
            downloadRunFinishedIDs.append(item.id)
        }
        let finishedInRun = downloadRunFinishedIDs
        // (Play-test 2026-12-13) Downloads that were running at the last refresh and failed since.
        let failedNow = listed.filter { runningDownloadIDs.contains($0.id) && $0.status.isFailure }.map(\.id)
            + failedAtOnce.map(\.id)
        let landed = running.isEmpty && !finishedInRun.isEmpty
        if running.isEmpty { downloadRunFinishedIDs = [] }
        runningDownloadIDs = running
        rootView.sidebar.libraryButton.show(activity, landed: landed)
        noticeDownloads(listed: listed, started: started, landed: landed ? finishedInRun : [], failed: failedNow)
    }

    /// Finished downloads listed in an open Downloads card count as seen.
    func markDownloadsSeen(_ ids: [UUID]) {
        let fresh = Set(ids).subtracting(seenDownloadIDs)
        guard !fresh.isEmpty else { return }
        seenDownloadIDs.formUnion(fresh)
        refreshDownloadActivity()
    }

    /// Which downloads this window lists. (Separate profiles) A normal window lists those of the profile of the Space
    /// in front only (a download with no known profile is listed everywhere); an incognito window lists its own.
    func listsDownload(_ item: DownloadItem) -> Bool {
        if workspace.isIncognito { return item.profile.map { workspace.profile($0.id) != nil } ?? false }
        guard !item.isPrivate else { return false }
        return item.profile.map { $0.id == currentSpace.profileID } ?? true
    }

    /// Zoom and remembered permissions for the selected page's origin, with reset / revoke.
    func showSiteSettings() {
        // (Security audit 2026-12-12, EN-3) The site the pill names (the page on screen), never a pending navigation's
        // address the page started: the card must change the settings of the site it shows.
        guard let tab = selectedTab, let pageURL = tab.state.shownURL, let origin = Workspace.origin(of: pageURL),
              let profileID = workspace.items[tab.id]?.profileID else { return AereSound.beep() }
        commandBar.dismiss()
        let card = SitePermissionsCard(host: tab.state.displayHost)
        let refresh: (SitePermissionsCard) -> Void = { [weak self] card in
            guard let self else { return }
            let settings = self.workspace.siteSettings(profileID: profileID, origin: origin)
            var rows: [SitePermissionsCard.Row] = []
            if let zoom = settings.zoom, abs(zoom - 1) > 0.001 {
                rows.append(.init(key: "zoom", label: "Zoom", value: "\(Int((zoom * 100).rounded())) %", actionTitle: "Reset",
                                  actionIdentifier: "aere.sitePermissionReset.zoom"))
            }
            for permission in SitePermission.allCases where permission != .notifications {
                guard let decision = settings.permissions[permission] else { continue }
                rows.append(.init(key: permission.rawValue, label: permission.label, value: decision ? "Allowed" : "Blocked",
                                  actionTitle: "Revoke", actionIdentifier: "aere.sitePermissionRevoke.\(permission.rawValue)"))
            }
            // (M12e) Notifications: always listed for a site that can use them (not in incognito, which denies them),
            // with its answer, a button that flips it and Reset (back to asking) once there is one.
            if !self.isIncognito, NotificationPolicy.isSecure(origin: origin) {
                let decision = settings.permissions[.notifications]
                let value = decision.map { $0 ? "Allowed" : "Blocked" }
                    ?? (AereSettings.shared.allowsNotificationRequests ? "Ask" : "Blocked (Settings)")
                rows.append(.init(key: SitePermission.notifications.rawValue, label: SitePermission.notifications.label,
                                  value: value, actionTitle: decision == true ? "Block" : "Allow",
                                  actionIdentifier: "aere.sitePermissionChange.notifications",
                                  secondaryTitle: decision == nil ? nil : "Reset",
                                  secondaryIdentifier: decision == nil ? nil : "aere.sitePermissionRevoke.notifications"))
            }
            // (Round 2 2026-12-10) Pop-up Windows: Block and Notify / Block / Allow for this site.
            if let row = PopupSitePolicy.siteSettingsRow(profile: tab.profile, url: pageURL) { rows.append(row) }
            card.setRows(rows)
        }
        if !isIncognito {
            // (Play-test 2026-12-13) What applies: a Space with blocking off blocks nothing, whatever the site's answer.
            // The tab's own Space, as the blocker reads it (a favorite has none: blocking applies to it).
            let spaceOn = workspace.contentBlocking.isEnabled(inSpace: tab.spaceID)
            card.setBlocking(isOn: workspace.isContentBlockingEnabled(origin: origin, profileID: profileID),
                             offInSpace: !spaceOn)
            card.onToggleBlocking = { [weak self, weak tab] isOn in
                guard let self else { return }
                self.workspace.setContentBlocking(isOn, origin: origin, profileID: profileID)
                // Reload once the recompiled list is in place, like Safari does.
                AereAppController.shared.contentServices?.whenBlockingSettled { tab?.reload() }
            }
        }
        if !isIncognito, let host = pageURL.host(), !host.isEmpty {
            card.setForgetAvailable(true)
            card.onForget = { [weak self] in
                guard let self else { return }
                self.dismissOverlay()
                self.isForgettingSite = true
                Task { [weak self] in
                    await self?.workspace.forgetSite(host: host, profileID: profileID)
                    self?.isForgettingSite = false
                }
            }
        }
        card.onAction = { [weak self, weak card] key in
            guard let self, let card else { return }
            // (Round 2 2026-12-10) The Pop-up Windows row's buttons.
            if PopupSitePolicy.handleSiteSettingsAction(key, profile: tab.profile, url: pageURL) { refresh(card); return }
            if key == "zoom" {
                self.workspace.setPageZoom(1, for: pageURL, profileID: profileID)
            } else if key == SitePermission.notifications.rawValue {
                // (M12e) Allow ↔ Block (from "Ask", Allow).
                let decision = self.workspace.permissionDecision(.notifications, origin: origin, profileID: profileID)
                self.workspace.setPermissionDecision(decision != true, for: .notifications, origin: origin, profileID: profileID)
            } else if key == SitePermission.notifications.rawValue + ".reset" {
                self.workspace.setPermissionDecision(nil, for: .notifications, origin: origin, profileID: profileID)
            } else if let permission = SitePermission(rawValue: key) {
                self.workspace.setPermissionDecision(nil, for: permission, origin: origin, profileID: profileID)
            }
            refresh(card)
        }
        refresh(card)
        presentCard(card, besides: rootView.sidebar.sitePermissionsButton)
    }

    /// (M7) The database couldn't be opened normally at launch: say what happened (and that nothing is lost
    /// silently).
    func showStoreIssue(_ issue: AereStore.OpenIssue) {
        let card = StoreIssueCard(issue: issue)
        card.onDone = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    /// ⌥⌘I: Web Inspector for the focused tab.
    func toggleInspector() {
        guard let tab = selectedTab as? WebKitTab, tab.showWebInspector() else { return AereSound.beep() }
    }

    // MARK: Spaces

    /// Switches to a Space. `animated` (a click on a Space dot, the Command Bar) slides the sidebar to it and blends
    /// the window's colour (`SpaceSlideController`); the switch itself then happens when the slide lands. Anything
    /// else switches at once (and ends a slide or swipe in progress without switching to its Space).
    func switchToSpace(_ id: UUID, animated: Bool = false) {
        guard workspace.space(id) != nil else { return }
        favoritePreviews.dismiss()
        // (M13a QA, #204) A swipe in progress was measured from the old Space: it ends here without switching.
        spaceSwipe.cancelIfTracking()
        if animated {
            // An earlier slide lands first (its Space becomes the current one), then this one starts from there.
            spaceSlide.finishNow()
            if id != currentSpaceID {
                commandBar.dismiss()
                rootView.dismissOverlay()
                if spaceSlide.start(to: id) { return }
            }
        } else {
            spaceSlide.abort()
        }
        performSwitch(to: id)
    }

    /// The switch itself: the model, the selection, the sidebar and the page card (no animation).
    func performSwitch(to id: UUID) {
        guard let space = workspace.space(id) else { return }
        // (2026-12-12) Another Space shows its own selection, not the agent chat (its row stays).
        agentChatIsFront = false
        // (Flip side) A thread shown on a project's Agents side stays with that side.
        if hasAgentPaneController, id != currentSpaceID { agentPaneController.leaveDesk() }
        rootView.sidebar.clearPress()
        commandBar.dismiss()
        rootView.dismissOverlay()
        noteLeavingSelection()
        currentSpaceID = id
        workspace.setLastSpace(id)
        if let saved = space.selectedItemID, let item = workspace.items[saved], item.isSelectable,
           workspace.isItem(item, visibleIn: space) {
            selectedItemID = saved
        } else {
            selectedItemID = workspace.todayItems(in: space).first?.id
        }
        if let selectedItemID {
            workspace.noteActivity(selectedItemID)
            selectedTab?.wake()
        }
        reloadSidebar()
        refreshSelection()
        scheduleNeighbourWarming()
        if hasAgentPaneController { agentPaneController.projectContextChanged() }  // (Project Spaces) "Work in" follows
    }

    private func toggleFolder(_ id: UUID) {
        guard let folder = workspace.items[id], folder.kind == .folder else { return }
        workspace.setFolderExpanded(id, !folder.isExpanded)
    }

    @discardableResult
    func newFolder(containing itemID: UUID? = nil, parentID: UUID? = nil) -> SidebarItem {
        workspace.newFolder(in: currentSpace, parentID: parentID, containing: itemID)
    }

    /// (2026-12-14) A folder the person made (the New Folder button, New Folder with Tab / Inside / in Today): it opens
    /// straight into naming it, the default name selected; nothing typed keeps the default. Folders Aere makes itself
    /// (Tidy Tabs, Live Folders, imports) keep their names and don't ask.
    @discardableResult
    func newFolderNamingIt(containing itemID: UUID? = nil, parentID: UUID? = nil) -> SidebarItem {
        let folder = newFolder(containing: itemID, parentID: parentID)
        beginRenamingFolder(folder.id)
        return folder
    }

    /// Names a folder in place in its sidebar row. Its parents open so the row is shown, the sidebar comes out if it
    /// was hidden, and the row scrolls into view. A name that can't be used (too long) leaves the folder as it was.
    func beginRenamingFolder(_ id: UUID) {
        guard let folder = workspace.items[id], folder.kind == .folder else { return }
        var parentID = folder.parentID
        while let pid = parentID, let parent = workspace.items[pid] {
            if !parent.isExpanded { workspace.setFolderExpanded(pid, true) }
            parentID = parent.parentID
        }
        // A hidden sidebar slides in over the page (as for a card opened from it) and stays until the name is in.
        let floats = rootView.floatsSidebar
        if floats { rootView.floating.holdForOverlay() }
        reloadSidebar()
        rootView.sidebar.layoutSubtreeIfNeeded()
        let sidebar = rootView.sidebar
        guard let row = (sidebar.pinnedRows + sidebar.todayRows).lazy.compactMap({ $0 as? FolderRowView })
            .first(where: { $0.itemID == id }) else {
            if floats { rootView.floating.overlayDidDismiss() }
            return
        }
        row.scrollToVisible(row.bounds)
        let original = folder.title
        row.beginInlineRename { [weak self] typed in
            guard let self else { return }
            if floats { self.rootView.floating.overlayDidDismiss() }
            // Untouched (or Esc): nothing to do, and a rename made meanwhile some other way is kept.
            guard let typed, self.workspace.items[id] != nil else { return }
            let cleaned = Workspace.cleanedName(typed)
            guard !cleaned.isEmpty, cleaned != Workspace.cleanedName(original),
                  cleaned != self.workspace.items[id]?.title else { return }
            do { try self.workspace.renameFolder(id, to: cleaned) } catch { NSSound.beep() }
        }
    }

    // MARK: WorkspaceObserver

    func workspaceDidChange(_ workspace: Workspace) {
        // (#480) A Space deleted under a swipe or slide ends it (before the sidebar is rebuilt).
        spaceSlide.workspaceChanged()
        if workspace.space(currentSpaceID) == nil, let fallback = workspace.visibleSpaces.first {
            // (M7) The Space (or its whole profile) was deleted under this window: whatever was open over it —
            // a Peek of that profile's pages, an extension popup, the Command Bar, the find bar — goes with it.
            commandBar.dismiss()
            rootView.dismissOverlay()
            if isFindBarVisible { closeFind() }
            currentSpaceID = fallback.id
            selectedItemID = fallback.selectedItemID
        }
        // (M7) Canvases of Easels that no longer exist (deleted with their Space or profile).
        for id in easelCanvases.keys where workspace.items[id] == nil { easelCanvases[id] = nil }
        // (M14) Editors of notes that no longer exist (deleted with their Space or profile, or archived).
        for id in noteEditors.keys where workspace.items[id] == nil { noteEditors[id] = nil }
        // (M15b) A renamed Easel's canvas takes the new name.
        for (id, canvas) in easelCanvases { if let title = workspace.items[id]?.title { canvas.setTitle(title) } }
        if let id = selectedItemID {
            let valid = workspace.items[id].map { $0.isSelectable && workspace.isItem($0, visibleIn: currentSpace) } ?? false
            if !valid {
                selectedItemID = workspace.todayItems(in: currentSpace).first?.id
                selectedTab?.wake()
            }
        }
        recentTabs.prune(in: workspace)
        tabSwitcher.workspaceChanged()
        syncTidyTitles()  // (AI extras) saved short titles reach new handles; the automatic mode wires new tabs
        reloadSidebar()
        refreshSelection()
        updateMediaControls()
        scheduleNeighbourWarming()
        libraryWorkspaceDidChange()  // (M14 QA) an open Library follows items created, renamed, archived or deleted elsewhere
    }

    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {
        selectTab(id: itemID)
    }

    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {
        closeTab(id: itemID)
    }

    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {
        showPeek(url, from: itemID)
    }

    func workspace(_ workspace: Workspace, peekPinnedLink url: URL, from itemID: UUID) -> Bool {
        guard showPeek(url, from: itemID), let session = peek else { return false }
        // (Beta 26 review) A sign-in that ends back on the pinned tab's site finishes in the pinned tab.
        let item = workspace.items[itemID]
        session.returnSites = PeekSession.signInReturnSites(link: url, pinnedPages: [item?.url, item?.tab?.state.url])
        session.onReturnToSource = { [weak self, weak session] url in
            guard let self, let session, self.peek === session else { return false }
            return self.returnPeekToPinnedTab(session, url: url)
        }
        return true
    }

    /// (Beta 26 review) The Peek closes, its pinned tab is selected and loads `url` (nil: its own page again, as a GET:
    /// a reload could ask to resend a form). False when the pinned tab is gone (the Peek stays).
    @discardableResult
    func returnPeekToPinnedTab(_ session: PeekSession, url: URL?) -> Bool {
        guard let id = session.sourceItemID, let item = workspace.items[id], item.kind == .tab,
              let target = url ?? item.tab?.state.url ?? item.url else { return false }
        dismissOverlay()
        selectTab(id: id)
        guard let tab = workspace.items[id]?.tab else { return false }
        tab.load(target)
        pinnedTabSignInReturns += 1
        return true
    }

    func workspace(_ workspace: Workspace, linkHover url: URL?, modifiers: NSEvent.ModifierFlags, from itemID: UUID) {
        linkPreviews.linkHover(url, flags: modifiers, tabID: itemID)
    }

    func workspace(_ workspace: Workspace, previewLink url: URL, from itemID: UUID) {
        linkPreviews.previewFromMenu(url, tabID: itemID)
    }

    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {
        if workspace.items[itemID]?.tab?.state.media?.isPlaying == true {
            mediaRecency.removeAll { $0 == itemID }
            mediaRecency.append(itemID)
        }
        updateMediaControls()
    }

    // MARK: Media mini-player (M5)

    /// Tabs that played media, most recent last.
    private var mediaRecency: [UUID] = []
    /// The tab the mini-player controls.
    private(set) var mediaItemID: UUID?
    /// Results of the last PiP request (tests / diagnostics): "ok", "no-video", "error:<name>".
    private(set) var lastPictureInPictureResult: String?
    /// (M13b) Pops a playing video into PiP when its tab stops being shown here, and back when it is shown again.
    let autoPictureInPicture = AutoPictureInPicture()
    /// (2026-12-11, #1600) The window is off screen (another macOS Space or minimized): its playing video
    /// is in the miniplayer as if its tab had been switched away from. BrowserWindowController+ScreenPresence.swift.
    var isAwayFromScreen = false
    /// The card let go of its page while away (a video popped out); only then is it re-shown on return.
    var cardLetGoWhileAway = false
    var screenPresenceObservers: [NSObjectProtocol] = []

    var mediaTab: WebKitTab? { mediaItemID.flatMap { workspace.items[$0]?.tab as? WebKitTab } }

    /// Shows the mini-player for the most recent tab with media that this window isn't displaying (playing tabs
    /// first). Hidden when there is none.
    func updateMediaControls() {
        let displayed = Set(displayedItemIDs)
        mediaRecency.removeAll { workspace.items[$0]?.tab?.state.media == nil }
        let candidates = workspace.items.values.filter { item in
            !displayed.contains(item.id) && item.tab?.state.media != nil
        }
        let playing = candidates.filter { $0.tab?.state.media?.isPlaying == true }
        let ranked = (playing.isEmpty ? candidates : playing).sorted {
            (mediaRecency.firstIndex(of: $0.id) ?? -1) > (mediaRecency.firstIndex(of: $1.id) ?? -1)
        }
        let controls = rootView.sidebar.mediaControls
        guard let item = ranked.first, let tab = item.tab, let media = tab.state.media,
              media.isPlaying || mediaRecency.contains(item.id) || media.isInPictureInPicture else {
            mediaItemID = nil
            if !controls.isHidden {
                controls.isHidden = true
                rootView.sidebar.needsLayout = true
            }
            return
        }
        mediaItemID = item.id
        // (M13a QA, #201) The row's mute (WebKit's page mute) silences the tab too: show it as muted.
        var shown = media
        if tab.state.isAudioMuted { shown.isMuted = true }
        let heightBefore = controls.preferredHeight
        controls.apply(title: tab.state.displayTitle, media: shown,
                       pictureInPictureIsOurs: (tab as? WebKitTab).map {
                           // Also just after ours ended, while the page's flag hasn't caught up (#965).
                           autoPictureInPicture.miniplayer.ownsPictureInPicture(of: $0)
                               || autoPictureInPicture.miniplayer.pictureInPictureIsOurs(of: $0)
                       } ?? false,
                       inMiniplayer: autoPictureInPicture.miniplayer.activeOrPendingItemID == item.id)
        if controls.isHidden {
            controls.isHidden = false
            rootView.sidebar.needsLayout = true
        } else if controls.preferredHeight != heightBefore {
            rootView.sidebar.needsLayout = true
        }
    }

    /// The mini-player's title: go to the tab (switching Space if it lives in another one).
    func jumpToMediaTab() {
        guard let id = mediaItemID else { return }
        jumpToTab(id: id)
    }

    /// Navigates to any tab item in this workspace, switching Spaces if needed.
    func jumpToTab(id: UUID) {
        guard let item = workspace.items[id] else { return }
        if !workspace.isItem(item, visibleIn: currentSpace), let spaceID = item.spaceID, workspace.space(spaceID) != nil {
            switchToSpace(spaceID)
        }
        showTabsSide(forOwnTab: id)
        selectTab(id: id)
    }

    /// (Tests) How many times `bringWindowForward()` ran.
    private(set) var windowBroughtForwardCount = 0

    /// (2026-12-14) Shows this window to the person wherever they are: un-minimizes it, activates Aere and orders the
    /// window front, which switches to the macOS Space it is on. Under the test host nothing comes forward (a test
    /// window never takes over the owner's screen); the call is only counted.
    func bringWindowForward() {
        guard let window else { return }
        windowBroughtForwardCount += 1
        guard !isTesting else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Brings this browser window forward when an extension requests window focus (`chrome.windows.update`).
    func focusWindowForExtension() {
        guard let window else { return }
        if !isTesting {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
    }

    /// Hosted extension side-panel popover/panel (used by `chrome.sidePanel` shims).
    private var extensionSidePanel: NSPanel?
    private(set) var activeExtensionSidePanelID: UUID?

    func presentExtensionSidePanel(webView: WKWebView, title: String, extensionID: UUID) {
        dismissExtensionSidePanel()
        let width: CGFloat = 360
        let hostFrame = window?.frame ?? NSRect(x: 120, y: 120, width: 1100, height: 760)
        let panelFrame = NSRect(x: hostFrame.maxX - width - 12, y: hostFrame.minY + 12,
                                width: width, height: max(320, hostFrame.height - 64))
        let panel = NSPanel(contentRect: panelFrame,
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = title.isEmpty ? "Extension Panel" : title
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.identifier = NSUserInterfaceItemIdentifier("aere.extensionSidePanel")
        webView.frame = NSRect(origin: .zero, size: panelFrame.size)
        webView.autoresizingMask = [.width, .height]
        panel.contentView = webView
        extensionSidePanel = panel
        activeExtensionSidePanelID = extensionID
        if isTesting {
            panel.orderBack(nil)
        } else if let window {
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        } else {
            panel.orderFront(nil)
        }
    }

    func dismissExtensionSidePanel() {
        if let panel = extensionSidePanel {
            if let parent = panel.parent { parent.removeChildWindow(panel) }
            panel.orderOut(nil)
        }
        extensionSidePanel = nil
        activeExtensionSidePanelID = nil
    }

    /// (2026-12-14) The media card's Picture in Picture button: the video goes into Aere's own miniplayer (WebKit's
    /// native picture in picture only when `AutoPictureInPicture.useNativePiP` is set), never Apple's window by default.
    func enterPictureInPicture() {
        guard let id = mediaItemID else { return }
        lastPictureInPictureResult = nil
        autoPictureInPicture.enterManual(itemID: id, workspace: workspace) { [weak self] result in
            self?.lastPictureInPictureResult = result
            self?.updateMediaControls()  // the card's button follows the miniplayer (Close Miniplayer)
        }
        updateMediaControls()
    }

    func exitPictureInPicture() {
        guard let id = mediaItemID else { return }
        autoPictureInPicture.exitManual(itemID: id, workspace: workspace)
        updateMediaControls()
    }

    // MARK: Sidebar

    @objc private func extensionsDidChange(_ notification: Notification) {
        refreshExtensionsToolbar()
    }

    /// (M6) The toolbar shows the enabled, loaded extensions of the current Space's profile; (M9) in an incognito
    /// window, only those allowed in private windows.
    func refreshExtensionsToolbar() {
        let toolbar = rootView.sidebar.extensionsToolbar
        let before = toolbar.preferredHeight
        let manager = AereAppController.shared.contentServices?.extensions
        let records = isIncognito ? (manager?.loadedPrivateRecords() ?? [])
            : (manager?.loadedRecords(for: currentSpace.profileID) ?? [])
        let tab = selectedTab as? WebKitTab
        let list = records.map { record in
            manager?.toolbarEntry(for: record.id, name: record.name, tab: tab, inPrivate: isIncognito)
                ?? ExtensionToolbarEntry(id: record.id, name: record.name)
        }
        toolbar.setExtensions(list)
        if toolbar.preferredHeight != before { rootView.sidebar.needsLayout = true }
    }

    func reloadSidebar() {
        if rootView.sidebar.dragState == nil || rootView.sidebar.press?.view?.superview == nil {
            rootView.sidebar.clearPress()
        }
        refreshExtensionsToolbar()
        // (M15b) New, moved tabs → tabs.onCreated / onMoved.
        AereAppController.shared.contentServices?.extensions.syncTabs(of: self)
        let space = currentSpace
        var content = sidebarContent(for: space)
        content.profileName = currentProfile?.name ?? ""
        content.selectedID = isShowingAgentChat ? agentChatRowID : selectedItemID
        content.splitIDs = Set(currentSplitGroup?.itemIDs ?? [])
        rootView.sidebar.apply(content)
        favoritePreviews.sidebarDidReload(favorites: Set(content.favorites.map(\.id)))
        refreshTidyButton()
        let preview = spaceColorPreview?.spaceID == space.id ? spaceColorPreview : nil
        rootView.showSpaceLook(spaceID: space.id, theme: preview?.theme ?? space.theme,
                               color: preview.map(\.color) ?? space.color, fades: fadesNextSpaceLook)
        fadesNextSpaceLook = false
        rootView.bezel.setAccessibilityLabel(space.name)
        // (Claim cost) The neighbours' sidebar previews follow what the sidebar shows.
        spaceSlide.schedulePreviewPreparation()
    }

    /// What the sidebar shows for `space`: rows, favorites, Space dots. (The selection and Split View ids are the
    /// caller's; the next Space's preview during a swipe passes its own.)
    func sidebarContent(for space: Space) -> SidebarContent {
        var content = SidebarContent()
        content.favorites = workspace.favorites(for: space.profileID).compactMap { workspace.tab(for: $0) }
        content.pinned = workspace.pinnedTree(in: space).compactMap { entry in
            switch entry.item.kind {
            case .folder:
                return .init(id: entry.item.id, kind: .folder(name: entry.item.title, isExpanded: entry.item.isExpanded),
                             depth: entry.depth, live: workspace.liveFolders.status(for: entry.item.id))
            case .tab:
                return workspace.tab(for: entry.item).map {
                    .init(id: entry.item.id, kind: .tab($0), depth: entry.depth, homeURL: entry.item.url,
                          liveUnread: workspace.liveFolders.isUnread(entry.item.id))
                }
            case .easel:
                return .init(id: entry.item.id, kind: .easel(name: entry.item.title), depth: entry.depth)
            case .note:
                return .init(id: entry.item.id, kind: .note(name: entry.item.title), depth: entry.depth)
            }
        }
        // (2026-12-12) The agent chat opened as a tab sits at the top of Today in every Space of this window.
        // (Flip side) Not a thread shown on a project's Agents side (the "desk"): its thread's row stands for it.
        if agentChatTabOpen, hasAgentPaneController, !agentPaneController.isDesk {
            content.today.append(.init(id: agentChatRowID, kind: .agentChat(name: agentPaneController.tabTitle), depth: 0))
        }
        // (Project Spaces, step 2) A project's agent tabs sit with their thread, not in Today. (Flip side) On the Tabs
        // side they are tucked into one "Agent tabs" folder at the top of Today.
        content.project = ProjectSpaces.sectionModel(for: space, in: self)
        let threadTabs = content.project == nil ? [] : ProjectSpaces.threadTabIDs(for: space, in: self)
        if content.project?.side == .tabs { content.today += agentTabsFolderRows(for: space) }
        content.today += workspace.todayTree(in: space).compactMap { entry in
            let item = entry.item
            if item.kind == .tab, item.dataProfileID != nil, threadTabs.contains(item.id) { return nil }
            switch item.kind {
            case .easel: return .init(id: item.id, kind: .easel(name: item.title), depth: entry.depth)
            case .note: return .init(id: item.id, kind: .note(name: item.title), depth: entry.depth)
            case .tab: return workspace.tab(for: item).map { .init(id: item.id, kind: .tab($0), depth: entry.depth) }
            case .folder:
                // (Tidy Tabs) A Today folder: the same row as a pinned one.
                return .init(id: item.id, kind: .folder(name: item.title, isExpanded: item.isExpanded), depth: 0)
            }
        }
        // (Split staples) Each split's tabs sit together in one card (presentation only: the stored order is kept).
        let splits = workspace.splitGroups.filter { $0.spaceID == space.id }.map { (id: $0.id, itemIDs: $0.itemIDs) }
        content.applySplitStaples(splits) { [workspace] in workspace.items[$0]?.parentID }
        // (2026-12-13) The footer's profile pill is gone: with several profiles, a Space outside the first one wears
        // its profile's initial.
        let profiles = workspace.visibleProfiles
        let initial: (Space) -> String? = { space in
            guard profiles.count > 1, space.profileID != profiles.first?.id,
                  let name = profiles.first(where: { $0.id == space.profileID })?.name,
                  let letter = name.trimmingCharacters(in: .whitespaces).first else { return nil }
            return String(letter).uppercased()
        }
        content.spaces = workspace.visibleSpaces.map { space in
            if let preview = spaceColorPreview, preview.spaceID == space.id {
                return .init(id: space.id, name: space.name, theme: preview.theme, color: preview.color, icon: space.icon,
                             profileInitial: initial(space))
            }
            return .init(id: space.id, name: space.name, theme: space.theme, color: space.color, icon: space.icon,
                         profileInitial: initial(space))
        }
        content.currentSpaceID = space.id
        content.profileName = workspace.profile(space.profileID)?.name ?? ""
        content.isIncognito = isIncognito
        return content
    }

    func refreshSelection() {
        defer { updatePageMenu() }
        refreshDownloadActivity()  // (2026-12-10) the listed downloads follow the profile in front
        recentTabs.noteSelected(selectedItemID)
        HandoffController.shared.selectionChanged(in: self)
        linkPreviews.selectionDidChange()
        workspace.reconcileHistoryDwells()
        cancelCaptureIfTargetChanged()
        updateNotesMenu()
        let showsChat = isShowingAgentChat
        let selected = showsChat ? nil : selectedTab
        favoritePreviews.selectionChanged(to: selected)
        // (#1600) Away from the screen with a playing video: the card lets go of the page so the miniplayer can take
        // it; it is shown again when the window comes back.
        let poppingWhileAway = itemsPoppingOutWhileAway
        if !poppingWhileAway.isEmpty {
            cardLetGoWhileAway = true
            rootView.container.suppressNextTabBlend = true
            rootView.container.show(tab: nil)
            rootView.container.suppressNextTabBlend = false
        } else if showsChat, let chat = agentPaneController.view {
            // (2026-12-12) The agent chat as a tab fills the card like an Easel (over a split too). (Flip side) On a
            // project's Agents side, with the pages its agent opened in a column beside it.
            if showsProjectDesk {
                let desk = projectDesk
                desk.host(chat)
                desk.apply(tabs: projectDeskTabs())
                rootView.container.show(easel: desk)
            } else {
                rootView.container.show(easel: chat)
            }
        } else if let group = currentSplitGroup, let selectedItemID {
            let tabs = group.itemIDs.compactMap { workspace.items[$0] }.compactMap { workspace.tab(for: $0) }
            tabs.forEach { $0.wake() }
            rootView.container.showSplit(.init(tabs: tabs, fractions: group.fractions,
                                               focusedIndex: group.itemIDs.firstIndex(of: selectedItemID) ?? 0,
                                               kind: group.layout, gridFractions: group.gridFractions))
        } else if let easel = selectedEaselID {
            rootView.container.show(easel: easelCanvas(for: easel))
        } else if let note = selectedNoteID {
            // (M14) A note fills the card as an Easel's canvas does.
            let editor = noteEditor(for: note)
            editor.reloadIfStale(workspace.noteDocument(note))
            rootView.container.show(easel: editor)
        } else {
            rootView.container.show(tab: selected)
        }
        if isFindBarVisible { findSession.retarget(selected as? WebKitTab) }
        // (2026-12-12) The agent monitor hides while the person looks at that agent's page, and comes back after.
        AgentMonitorController.shared.selectionDidChange()
        updateMediaControls()
        autoPictureInPicture.update(displayed: isAwayFromScreen ? [] : Set(displayedItemIDs), workspace: workspace,
                                    enabled: AereSettings.shared.autoPictureInPicture)
        // (2026-12-14) A pop-out that just started shows on the card (Close Miniplayer) at once.
        if autoPictureInPicture.miniplayer.activeOrPendingItemID != nil { updateMediaControls() }
        let identity = selected.map(ObjectIdentifier.init)
        guard identity != boundTab else { return }
        boundTab = identity
        // (M15b) Extension actions (icon, badge, title) can differ per tab; extensions hear tabs.onActivated.
        refreshExtensionsToolbar()
        AereAppController.shared.contentServices?.extensions.syncTabs(of: self)
        rootView.header.bind(to: selected)
        rootView.sidebar.addressPill.bind(to: selected)
        pageToolsBinding?.cancel()
        pageToolsBinding = ObservationLoop { [weak self, weak selected] in
            guard let self else { return }
            let state = selected?.state
            self.rootView.sidebar.setReaderAvailable(state?.isReaderAvailable ?? false)
            self.rootView.sidebar.sitePermissionsButton.isEnabled = Workspace.origin(of: state?.url) != nil
            // (M12d) Reads the tab's language and translation state, so the button follows both.
            self.updateTranslateButton(for: selected)
            self.updatePageAIControls()
            self.updateSharedSpaceOffer(for: selected)
            // (2026-12-10) Reads the address, so a navigation re-evaluates developer mode.
            self.updateDevMode()
        }
        titleBinding?.cancel()
        if let selected {
            titleBinding = ObservationLoop { [weak self] in
                let title = selected.state.displayTitle
                guard self?.privateLock.isLocked != true else { return }  // (Apps 2026-12-10) a locked window names no page
                self?.window?.title = title
            }
        } else {
            titleBinding = nil
            if !privateLock.isLocked { window?.title = isIncognito ? "Aere — Private" : "Aere" }
        }
    }

    func focusSelectedContent() {
        if isShowingAgentChat {
            agentPaneController.focusComposer()
            return
        }
        if let note = selectedNoteID, let window {
            let editor = noteEditor(for: note)
            if editor.window === window { window.makeFirstResponder(editor.textView) }
            return
        }
        guard let window, let content = selectedTab?.contentView, content.window === window else { return }
        window.makeFirstResponder(content)
    }

    // MARK: Command Bar

    enum CommandBarIntent { case newTab, currentTab, splitPane }

    func showCommandBar(_ intent: CommandBarIntent) {
        guard let window, !privateLock.isLocked else { return }
        flushNoteEdits()  // (M14) the bar's note search sees what was just typed
        // (#480) A swipe the fingers still hold ends here (landing it would close the bar again), as an overlay does.
        spaceSwipe.cancelIfTracking()
        spaceSlide.finishNow()
        rootView.dismissOverlay()
        let anchor = rootView.container.convert(rootView.container.cardRect, to: nil)
        switch intent {
        case .newTab:
            commandBar.show(mode: .newTab, prefill: nil, over: window, anchor: anchor)
        case .splitPane:
            if selectedTab != nil, (currentSplitGroup?.itemIDs.count ?? 1) < SplitGroup.maxPanes {
                commandBar.show(mode: .splitPane, prefill: nil, over: window, anchor: anchor)
            } else {
                AereSound.beep()
            }
        case .currentTab:
            if let selectedTab {
                commandBar.show(mode: .currentTab, prefill: selectedTab.state.shownURL?.absoluteString, over: window,
                                anchor: anchor)
            } else {
                commandBar.show(mode: .newTab, prefill: nil, over: window, anchor: anchor)
            }
        }
    }

    private func commandBarEntries() -> [CommandBarSuggestion.Entry] {
        let space = currentSpace
        func entry(_ item: SidebarItem, _ kind: CommandBarSuggestion.Entry.Kind) -> CommandBarSuggestion.Entry {
            CommandBarSuggestion.Entry(id: item.id, kind: kind, title: item.displayTitle,
                                       url: item.tab?.state.url ?? item.url)
        }
        let current = workspace.todayItems(in: space).filter { $0.kind == .tab }.map { entry($0, .tab) }
            + workspace.pinnedTree(in: space, visibleOnly: false).map(\.item).filter { $0.kind == .tab }.map { entry($0, .pinned) }
            + workspace.favorites(for: space.profileID).map { entry($0, .favorite) }
        // Tabs of the other Spaces come after this Space's (they switch Space first). Not for a split pane: a
        // split only holds tabs of one Space.
        guard commandBar.mode != .splitPane else { return current }
        var others: [CommandBarSuggestion.Entry] = []
        // (Separate profiles) Only Spaces of this profile: another profile's tabs are not suggested here.
        for other in workspace.spaces where other.id != space.id && other.profileID == space.profileID {
            let items = workspace.todayItems(in: other).filter { $0.kind == .tab }.map { ($0, CommandBarSuggestion.Entry.Kind.tab) }
                + workspace.pinnedTree(in: other, visibleOnly: false).map(\.item).filter { $0.kind == .tab }.map { ($0, .pinned) }
            for (item, kind) in items {
                var tagged = entry(item, kind)
                tagged.spaceName = other.name
                others.append(tagged)
            }
        }
        return current + others
    }

    func commit(_ suggestion: CommandBarSuggestion, mode: CommandBarController.Mode) {
        // (Decisions 2026-12-13) Choosing "Open jira.acme" remembers the name for this profile (never in a private window).
        if suggestion.kind == .address, case .open(let url) = suggestion.action, !isIncognito {
            OpenedNameAddresses.noteOpened(url, profileID: currentSpace.profileID)
        }
        switch suggestion.action {
        case .switchTab(let id) where mode == .splitPane:
            addToSplit(id)
        case .open(let url) where mode == .splitPane:
            let item = workspace.openTab(url: url, in: currentSpace, after: selectedItemID)
            if !addToSplit(item.id) { selectTab(id: item.id) }
            focusSelectedContent()
        case .open(let url) where ArtifactAddress.isAere(url):
            openAereAddress(url)  // (Agent experience PR C) an artifact's own tab, never this tab's page
        case .switchTab(let id):
            jumpToTab(id: id)
        case .switchSpace(let id):
            switchToSpace(id, animated: true)
        case .openProject(let id):
            openProjectPage(id)
        case .deleteProject(let id):
            deleteProject(id)
        case .command(let command):
            run(command)
        case .siteSearch:
            break  // (M13b) Handled inside the Command Bar (it enters "Search <site>" mode).
        case .askAI(let destination):
            askAI(destination)
        case .openArtifact(let id, let beside):
            if beside { openArtifact(id) } else { openArtifactTab(id) }  // (Agent experience PR C)
        case .startThread(let kind, let task):
            startAgentThread(kind, task: task)  // (Project Spaces, step 2) "@codex fix the tests"
        case .startThreadInNewProject(let kind, let task):
            newProject { [weak self] _ in self?.startAgentThread(kind, task: task) }  // (Front door)
        case .open(let url):
            if mode == .currentTab, let selectedTab {
                // (M18) The user chose this address for an agent-controlled tab: Agents/Sessions grants read on it.
                if let tab = selectedTab as? WebKitTab, tab.isAgentControlled { AgentNavigationHooks.userTypedAddress?(tab, url) }
                selectedTab.load(url)
            } else {
                openTab(url: url)
            }
            focusSelectedContent()
        }
    }

    // MARK: App commands (M6)

    /// Commands the Command Bar offers in this window (incognito windows have no persistent settings).
    var availableCommands: [AppCommand] {
        // (M12b) Incognito windows offer only the page commands (they save files but record nothing). (M13a) And
        // the window commands (mute, pinned URL, layout), which record no browsing.
        let all = isIncognito ? AppCommand.pageCommands + AppCommand.windowCommands + AppCommand.pageToolCommands
            + [.checkForUpdates, .showLibrary, .showDownloads]
            : AppCommand.allCases.filter { $0 != .makeLiveFolder || discoveredFeedURL != nil }
        // (Easel canvas round) An Easel or a Note has no page: the commands about the page in front aren't offered.
        let offered = (hasNoPageSelected ? all.filter { !AppCommand.selectedPageCommands.contains($0) } : all)
            .filter { $0 != .lockPrivateWindows && ($0 != .previewUpdateCard || AereBuildIdentity.current.isDev) }
            .filter { !AppCommand.pageToolCommands.contains($0) || pageToolIsAvailable($0) }
        // (Apps 2026-12-10) "Lock Private Windows" only while a private window is open and unlocked.
        return PrivateLockController.shared.hasUnlockedPrivateWindows ? offered + [.lockPrivateWindows] : offered
    }

    /// (2026-12-13) Reader, Find, Zoom and Web Inspector need a web page in front (not the start page, an Easel, a note or
    /// the agent chat); Reader also needs the page to have an article. Web Inspector has no setting of its own: every page
    /// is inspectable (`WebKitTab` sets `isInspectable`), so it follows the page.
    func pageToolIsAvailable(_ command: AppCommand) -> Bool {
        guard !hasNoPageSelected, let tab = selectedTab as? WebKitTab, !tab.isClosed else { return false }
        return command != .reader || tab.state.isReaderAvailable
    }

    func run(_ command: AppCommand) {
        // (Apps 2026-12-10) A locked private window runs nothing but the lock itself.
        if privateLock.isLocked, command != .lockPrivateWindows { return }
        // (2026-12-13) The page tools run exactly what their keys run.
        if let shortcut = command.pageToolShortcut {
            commandBar.dismiss()
            if pageToolIsAvailable(command) { _ = perform(shortcut) } else { ignoredPageRequests += 1 }
            return
        }
        if hasNoPageSelected, AppCommand.selectedPageCommands.contains(command) {
            commandBar.dismiss()
            ignoredPageRequests += 1
            return
        }
        switch command {
        case .airTraffic: showAirTrafficControl()
        case .contentBlocking: showContentBlocking()
        case .boosts: showBoosts()
        case .extensions: showExtensions()
        case .newEasel: newEasel()
        case .newNote: newNote()
        case .tidyTabs: tidyToday()
        case .tidyTabTitles: tidyTitles()
        case .clipToEasel: clipToEasel()
        case .importBrowserData: AereAppController.shared.presentOnboarding(replay: true, startAt: .importData)
        case .replayOnboarding: AereAppController.shared.presentOnboarding(replay: true)
        case .spaceColor: showSpaceColorPicker(for: currentSpace.id)
        case .showHistory: showHistory()
        case .showLibrary: showLibrary()
        case .newProfile: showNewProfile()
        case .showDownloads: showDownloads()
        case .showArchivedTabs: showArchiveDrawer()
        case .switchProfile: showProfileSwitcher()
        case .shareSpace: showShareSpace(spaceID: currentSpace.id)
        case .openSharedSpace: openSharedSpace()
        case .clearBrowsingData: showClearBrowsingData()
        case .printPage: printPage()
        case .exportPDF: exportPDF()
        case .savePageAs: savePageAs()
        case .passwords: showPasswords()
        case .addresses: showAddresses()
        case .translatePage: toggleTranslation()
        case .duplicateTab:
            commandBar.dismiss()
            duplicateSelectedTab()
        case .agentPane:  // (M18 Phase 5)
            commandBar.dismiss()
            _ = toggleAgentPane()
        case .newProject:  // (Project Spaces, Front door; Agents redesign PR 3: the New project sheet)
            commandBar.dismiss()
            newProject()
        case .lockPrivateWindows:  // (Apps 2026-12-10)
            commandBar.dismiss()
            PrivateLockController.shared.lockAll(trigger: .command)
        case .newPrivateWindow:  // (Decisions 2026-12-13)
            commandBar.dismiss()
            AereAppController.shared.openIncognitoWindow()
        case .darkAppearance:
            commandBar.dismiss()
            _ = ForceDark.toggle(in: self)
        case .developerMode:
            commandBar.dismiss()
            toggleDeveloperModeForSite()
        // (Apps 2026-12-10) web apps
        case .addToDock: addToDock()
        case .manageWebApps: showWebApps()
        // (Round 2 2026-12-10) security and reading
        case .privacyReport: PrivacyReport.perform(in: self)
        case .importPasswords: PasswordImport.perform(in: self)
        case .checkPasswords: showPasswords(startingCheck: true)
        case .listenToPage:
            commandBar.dismiss()
            ListenToPage.perform(in: self)
        case .addToReadingList: ReadingList.perform(in: self)
        case .showHighlights: Self.showHighlights(in: self)
        case .highlightSelection:
            commandBar.dismiss()
            Self.highlightSelection(in: self)
        case .backToPinnedURL, .muteTab, .sidebarSide, .resetSidebarWidth: runWindowCommand(command)
        case .splitSideBySide, .splitStacked, .splitGrid: runSplitCommand(command)
        case .copyURL: copyURL()
        case .summarisePage: summarisePage()
        case .captureRegion: captureRegion()
        case .captureWholePage: captureWholePage()
        case .captureToClipboard: captureRegion(to: .clipboard)
        case .captureToEasel: captureRegion(to: .easel)
        case .checkForUpdates: AereAppController.shared.updater.checkForUpdates()
        case .previewUpdateCard: if AereBuildIdentity.current.isDev { AereUpdateCenter.shared.startPreview() }
        case .newLiveFolder, .makeLiveFolder, .refreshLiveFolders, .markLiveFoldersRead: runLiveFolderCommand(command)
        case .newGitHubLiveFolder: Self.showNewGitHubLiveFolder(in: self)
        case .reader, .findOnPage, .zoomIn, .zoomOut, .actualSize, .webInspector: break  // run above
        }
    }

    // MARK: Easels (M6)

    /// Canvases of the Easels this window has shown (kept, so switching away and back is instant).
    var easelCanvases: [UUID: EaselCanvasView] = [:]
    /// (M14) Editors of the notes this window has shown (kept like the canvases; see Features/Notes/NoteCommands.swift).
    var noteEditors: [UUID: NoteEditorView] = [:]
    /// (M14) New Note requests this window refused (incognito).
    var refusedNoteRequests = 0

    /// The selected item, if it is an Easel.
    var selectedEaselID: UUID? {
        guard let id = selectedItemID, workspace.items[id]?.kind == .easel else { return nil }
        return id
    }

    /// (M15b QA) Another window (or a web clip) changed the Easel: this window's canvas shows the saved document and
    /// history (#349).
    func workspace(_ workspace: Workspace, easelDidChange id: UUID) {
        easelCanvases[id]?.adopt(document: workspace.easelDocument(id), undo: workspace.easelUndo(id))
        easelCanvases[id]?.setDamageNotice(workspace.easelDamageMessage(id))
    }

    func easelCanvas(for id: UUID) -> EaselCanvasView {
        if let canvas = easelCanvases[id] { return canvas }
        let canvas = EaselCanvasView(easelID: id, title: workspace.items[id]?.title ?? "Sketchbook",
                                     document: workspace.easelDocument(id), undo: workspace.easelUndo(id),
                                     imageURL: { [weak self] name in self?.workspace.easelImageURL(easelID: id, fileName: name) },
                                     imageStore: workspace.easelImages)
        canvas.onChange = { [weak self] document, undo in self?.workspace.updateEasel(id, document: document, undo: undo) }
        canvas.onOpenClip = { [weak self] url in self?.openOrFocus(url) }
        canvas.setDamageNotice(workspace.easelDamageMessage(id))
        easelCanvases[id] = canvas
        return canvas
    }

    /// A new Easel in the current Space, selected.
    @discardableResult
    func newEasel() -> UUID? {
        guard !isIncognito else {
            AereSound.beep()
            return nil
        }
        commandBar.dismiss()
        let item = workspace.newEasel(in: currentSpace)
        selectTab(id: item.id)
        return item.id
    }

    func deleteEasel(_ id: UUID) {
        if selectedItemID == id {
            selectedItemID = workspace.todayItems(in: currentSpace).first?.id
            workspace.setSelectedItem(selectedItemID, in: currentSpace)
        }
        easelCanvases[id] = nil
        workspace.deleteEasel(id)
        selectedTab?.wake()
        reloadSidebar()
        refreshSelection()
    }

    /// A pinned note's "Delete Note": its text is gone for good.
    func deleteNote(_ id: UUID) {
        guard workspace.items[id]?.kind == .note else { return }
        noteEditors[id] = nil
        if selectedItemID == id {
            selectedItemID = workspace.todayItems(in: currentSpace).first { $0.id != id }?.id
            workspace.setSelectedItem(selectedItemID, in: currentSpace)
        }
        workspace.deleteNote(id)
        selectedTab?.wake()
        reloadSidebar()
        refreshSelection()
    }

    /// Where a clip goes: the Space's most recently used Easel (a new one if none), a new Easel, or a chosen one.
    enum EaselClipTarget: Equatable { case lastUsed, newEasel, easel(UUID) }

    /// Clips a page to an Easel: its title, address and a small snapshot. The page stays selected.
    /// (2026-12-09) `itemID`: a tab other than the selected one (its row's or page's right-click menu); an unloaded tab is
    /// clipped from its saved address and title, without a picture.
    func clipToEasel(itemID: UUID? = nil, into target: EaselClipTarget = .lastUsed, completion: ((UUID) -> Void)? = nil) {
        let item = itemID.flatMap { workspace.items[$0] }
        let tab = itemID == nil ? selectedTab as? WebKitTab : item?.tab as? WebKitTab
        guard !isIncognito, item == nil || item?.kind == .tab, let url = tab?.state.url ?? item?.url,
              Workspace.origin(of: url) != nil else { return AereSound.beep() }
        commandBar.dismiss()
        let easel: SidebarItem
        switch target {
        case .easel(let id):
            guard let chosen = workspace.items[id], chosen.kind == .easel else { return AereSound.beep() }
            easel = chosen
        case .newEasel:
            easel = workspace.newEasel(in: currentSpace)
        case .lastUsed:
            easel = workspace.lastUsedEasel(in: currentSpace) ?? workspace.newEasel(in: currentSpace)
        }
        let easelID = easel.id
        let title = tab?.state.displayTitle ?? item?.title ?? url.host() ?? url.absoluteString
        let place: (Data?) -> Void = { [weak self] image in
            guard let self, self.workspace.items[easelID] != nil else { return }
            var document = self.easelCanvases[easelID]?.document ?? self.workspace.easelDocument(easelID)
            // Clips fill a grid to the right of the notes, three to a row.
            let n = document.clips.count
            let size = EaselClipCardView.size
            // (M15b) The picture goes to a file of the Easel; the document keeps its name.
            let clipID = UUID()
            let file = image.flatMap { self.workspace.storeEaselImage($0, easelID: easelID, clipID: clipID) }
            document.clips.append(.init(id: clipID, x: 260 + Double(n % 3) * Double(size.width + 20),
                                        y: 24 + Double(n / 3) * Double(size.height + 20), url: url.absoluteString,
                                        title: title, imageFile: file))
            if let canvas = self.easelCanvases[easelID] {
                canvas.setDocument(document)
            } else {
                self.workspace.updateEasel(easelID, document: document)
            }
            self.workspace.noteActivity(easelID)
            completion?(easelID)
        }
        if let tab, tab.webView != nil {
            tab.snapshot(width: 320) { place($0) }
        } else {
            place(nil)
        }
    }

    /// (2026-12-09) "Add to Easel ▸" for a page (sidebar row or page right-click): New Easel, then this Space's
    /// Easels, most recently used first. Ids `<prefix>.new` and `<prefix>.<Easel title>`.
    func addToEaselSubmenu(itemID: UUID?, prefix: String = "aere.menu.addToEasel") -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        submenu.addAction("New Sketchbook", "\(prefix).new") { [weak self] in self?.clipToEasel(itemID: itemID, into: .newEasel) }
        let easels = workspace.items.values.filter { $0.kind == .easel && $0.spaceID == currentSpaceID }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
        if !easels.isEmpty { submenu.addItem(.separator()) }
        for easel in easels.prefix(12) {
            let id = easel.id
            submenu.addAction(easel.title, "\(prefix).\(easel.title)") { [weak self] in
                self?.clipToEasel(itemID: itemID, into: .easel(id))
            }
        }
        return submenu
    }

    /// (2026-12-09) What Aere adds to a page's own right-click menu (WebKit's menu): Add Page to Easel ▸ and Boost
    /// This Site…, the actions that left the address pill. Only for an http(s) page of this window, never incognito.
    func decoratePageMenu(_ menu: NSMenu, for tab: WebKitTab) {
        guard !isIncognito, workspace.items[tab.id]?.kind == .tab, Workspace.origin(of: tab.state.url) != nil,
              menu.item(withIdentifier: "aere.menu.pageAddToEasel") == nil else { return }
        menu.addItem(.separator())
        menu.addSubmenu("Add Page to Sketchbook", "aere.menu.pageAddToEasel",
                        addToEaselSubmenu(itemID: tab.id, prefix: "aere.menu.pageAddToEasel"))
        menu.addAction("Touch Up This Site…", "aere.menu.boostSite") { [weak self] in
            guard let self else { return }
            if self.selectedItemID != tab.id { self.selectTab(id: tab.id) }
            self.showBoosts()
        }
        addWebAppPageMenuItem(to: menu, for: tab)  // (Apps 2026-12-10) web apps
    }

    /// A clip card was clicked: select a tab of this Space already showing `url`, else open it.
    func openOrFocus(_ url: URL) {
        let match = workspace.visibleTabItems(in: currentSpace).first { item in
            (item.tab?.state.url ?? item.url)?.absoluteString == url.absoluteString
        }
        if let match {
            selectTab(id: match.id)
        } else {
            openTab(url: url)
        }
    }

    /// (M6) The extension list of the current profile, with Load / toggle / remove.
    func showExtensions() {
        guard !isIncognito, let manager = AereAppController.shared.contentServices?.extensions else {
            return AereSound.beep()
        }
        commandBar.dismiss()
        let card = ExtensionsManagerCard(manager: manager, profileID: currentSpace.profileID)
        card.onLoad = { [weak self, weak manager] in
            guard let self else { return }
            manager?.chooseAndInstall(in: self)
        }
        // (M15b) "Add from Chrome Web Store".
        card.onStoreInstall = { [weak self, weak manager] text in
            guard let self else { return }
            manager?.installFromStore(text, profileID: self.currentSpace.profileID, presenter: self)
        }
        presentCard(card, .centered)
    }

    /// (2026-12-09) An extension toolbar button's context menu (Zen's: Manage, Disable, Remove). Ids
    /// `aere.menu.manageExtensions`, `aere.menu.disableExtension`, `aere.menu.removeExtension`.
    func extensionMenu(for id: UUID) -> NSMenu? {
        // Records live in the persistent workspace (an incognito window shows the ones allowed in private windows).
        guard let registry = AereAppController.shared.workspace?.extensions, let record = registry.record(id) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let header = NSMenuItem(title: record.name, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        menu.addAction("Manage Extensions…", "aere.menu.manageExtensions") { [weak self] in self?.showExtensions() }
        if !isIncognito {
            menu.addAction("Disable Extension", "aere.menu.disableExtension") {
                registry.setEnabled(id, false)
            }
            menu.addItem(.separator())
            menu.addAction("Remove Extension…", "aere.menu.removeExtension") { [weak self] in
                self?.confirmRemoveExtension(id)
            }
        }
        return menu
    }

    /// (2026-12-09) Asks before removing (the extension's data goes with it); `aere.extensionRemoveCard`.
    func confirmRemoveExtension(_ id: UUID) {
        guard !isIncognito, let registry = AereAppController.shared.workspace?.extensions, let record = registry.record(id) else {
            return AereSound.beep()
        }
        commandBar.dismiss()
        let card = ExtensionRemoveCard(name: record.name)
        card.onRemove = { [weak self] in
            registry.remove(id)
            self?.dismissOverlay()
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    /// (M6) "Allow <extension>?" — `completion` gets true / false, or nil if the card went away unanswered.
    func showExtensionPermissions(name: String, permissions: [String], patterns: [String], offersPrivate: Bool = false,
                                  guarded: Bool = false, completion: @escaping (Bool?, Bool) -> Void) {
        commandBar.dismiss()
        let card = ExtensionPermissionCard(name: name, permissions: permissions, patterns: patterns,
                                           offersPrivate: offersPrivate)
        if guarded { card.guardsPresses(for: 0.5) }
        card.onAnswer = { [weak card] answer in completion(answer, card?.allowsPrivate ?? false) }
        presentCard(card, .centered)
    }

    /// (M15b QA) One site-access question waiting for (or showing) its card; identical questions share it.
    final class SiteAccessRequest {
        let name: String
        let sites: [String]
        let isPrivate: Bool
        let isStale: () -> Bool
        var completions: [(ExtensionManager.SiteAccessAnswer?) -> Void]

        init(name: String, sites: [String], isPrivate: Bool, isStale: @escaping () -> Bool,
             completion: @escaping (ExtensionManager.SiteAccessAnswer?) -> Void) {
            self.name = name
            self.sites = sites
            self.isPrivate = isPrivate
            self.isStale = isStale
            completions = [completion]
        }

        func finish(_ answer: ExtensionManager.SiteAccessAnswer?) {
            let callbacks = completions
            completions = []
            callbacks.forEach { $0(answer) }
        }
    }

    /// (M15b QA) The question on screen, and the ones waiting behind it (one card at a time, never a storm).
    private(set) var currentSiteAccess: SiteAccessRequest?
    private(set) var queuedSiteAccess: [SiteAccessRequest] = []
    /// Between an answer and the next card (the popup that asked comes back first).
    private var siteAccessInTransition = false
    static let maxQueuedSiteAccess = 8
    /// Questions refused because the queue was full (tests).
    private(set) var overflowedSiteAccess = 0
    /// What the site-access queue did, in order (tests).
    private(set) var siteAccessLog: [String] = []
    /// (M15b QA) Set as the window closes: it lists no tabs to extensions from then on. WebKit's `didCloseWindow`
    /// fires `tabs.onRemoved` for every tab the window lists, but Aere's tabs belong to the Workspace and live on
    /// (in another window on the same Space, or unshown) (#351).
    var extensionWindowIsClosing = false

    /// (M15b) "Allow <extension> on <site>?" — `completion` gets the answer, or nil if the card went away unanswered.
    /// (M15b QA) Questions arriving while one is on screen wait in a queue (an identical one joins it; more than
    /// `maxQueuedSiteAccess` are refused); a question whose tab closed meanwhile is refused without a card; waving
    /// a card away refuses the waiting ones too, so the queue never fights the user for the window (#344).
    func showExtensionSiteAccess(name: String, sites: [String], isPrivate: Bool = false, isStale: @escaping () -> Bool = { false },
                                 completion: @escaping (ExtensionManager.SiteAccessAnswer?) -> Void) {
        let request = SiteAccessRequest(name: name, sites: sites, isPrivate: isPrivate, isStale: isStale, completion: completion)
        siteAccessLog.append("ask \(sites)")
        guard currentSiteAccess != nil || siteAccessInTransition else {
            presentSiteAccess(request)
            return
        }
        if let same = ([currentSiteAccess].compactMap { $0 } + queuedSiteAccess).first(where: {
            $0.name == name && $0.sites == sites && $0.isPrivate == isPrivate
        }) {
            same.completions.append(completion)
        } else if queuedSiteAccess.count >= Self.maxQueuedSiteAccess {
            overflowedSiteAccess += 1
            completion(nil)
        } else {
            queuedSiteAccess.append(request)
        }
    }

    private func presentSiteAccess(_ request: SiteAccessRequest) {
        guard !request.isStale() else {
            request.finish(nil)
            showNextSiteAccess()
            return
        }
        commandBar.dismiss()
        currentSiteAccess = request
        let card = ExtensionSiteAccessCard(name: request.name, sites: request.sites, isPrivate: request.isPrivate)
        // A popup that asked stays alive behind the question and comes back once it's answered (an outside click
        // closes both).
        let shownPopup = rootView.overlay?.card as? ExtensionPopupCard
        shownPopup?.keepsPopupOnDismiss = true
        card.onAnswer = { [weak self] answer in
            guard let self else {
                request.finish(answer)
                return
            }
            let popup = shownPopup ?? popupBehindSiteAccess
            popupBehindSiteAccess = nil
            currentSiteAccess = nil
            siteAccessInTransition = true
            siteAccessLog.append("answer \(answer.map { "\($0)" } ?? "none") \(request.sites)")
            request.finish(answer)
            guard answer != nil else {
                // Waved away: the waiting questions are refused too.
                siteAccessInTransition = false
                let waiting = queuedSiteAccess
                queuedSiteAccess = []
                waiting.forEach { $0.finish(nil) }
                popup?.keepsPopupOnDismiss = false
                popup?.action.closePopup()
                return
            }
            popup?.keepsPopupOnDismiss = false
            // After the site card has left the window: the popup first, then the next question (over the popup).
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let popup {
                    if rootView.overlay == nil, popup.popupWebView != nil {
                        presentExtensionPopup(popup)
                    } else {
                        popup.action.closePopup()
                    }
                }
                showNextSiteAccess()
            }
        }
        presentCard(card, .centered)
    }

    private func showNextSiteAccess() {
        siteAccessInTransition = false
        guard !queuedSiteAccess.isEmpty else { return }
        presentSiteAccess(queuedSiteAccess.removeFirst())
    }

    /// (M6) The extension's popup, hosted in an in-window card under its toolbar button.
    /// (M15b QA) WebKit runs the popup's script before it asks for the popup to be shown, so the script's site
    /// question can already be on screen: the popup waits behind it instead of replacing it (replacing it counted
    /// as waving the question away: refused, and the site put on cooldown, #352).
    func showExtensionPopup(action: WKWebExtension.Action, recordID: UUID, name: String) {
        commandBar.dismiss()
        let card = ExtensionPopupCard(action: action, recordID: recordID, name: name)
        if currentSiteAccess != nil, rootView.overlay?.card is ExtensionSiteAccessCard {
            card.keepsPopupOnDismiss = true
            popupBehindSiteAccess?.action.closePopup()
            popupBehindSiteAccess = card
            siteAccessLog.append("popup waits")
            return
        }
        presentExtensionPopup(card)
    }

    /// (M15b QA) A popup that asked to be shown while a site question was on screen (#352).
    private var popupBehindSiteAccess: ExtensionPopupCard?

    private func presentExtensionPopup(_ card: ExtensionPopupCard) {
        let recordID = card.recordID
        let button = rootView.sidebar.extensionsToolbar.buttons.first {
            $0.identifier?.rawValue == "aere.extensionAction.\(recordID.uuidString)"
        }
        let placement: OverlayView.Placement = button.map { .anchored(anchor(for: $0)) } ?? .centered
        presentCard(card, placement)
    }

    /// The Boost editor for the selected page's origin.
    func showBoosts() {
        guard !isIncognito, let tab = selectedTab as? WebKitTab, let origin = Workspace.origin(of: tab.state.url),
              let profileID = workspace.items[tab.id]?.profileID,
              let services = AereAppController.shared.contentServices else { return AereSound.beep() }
        commandBar.dismiss()
        let library: BoostLibrary = workspace.boosts
        let card = BoostsCard(origin: origin, boost: library.boost(origin: origin, profileID: profileID))
        card.onSave = { [weak self] css, js, enabled in
            library.save(origin: origin, profileID: profileID, css: css, js: js, isEnabled: enabled)
            self?.dismissOverlay()
        }
        card.onToggle = { enabled in
            if let boost = library.boost(origin: origin, profileID: profileID) { library.setEnabled(boost.id, enabled) }
        }
        card.onDelete = { [weak self] in
            if let boost = library.boost(origin: origin, profileID: profileID) { library.delete(boost.id) }
            self?.dismissOverlay()
        }
        card.onZap = { [weak self, weak tab] in
            self?.dismissOverlay()
            guard let tab else { return }
            services.pickElement(in: tab) { selector in
                guard let selector else { return }
                library.addZapRule(selector, origin: origin, profileID: profileID)
            }
        }
        presentCard(card, besides: rootView.sidebar.sitePermissionsButton)
    }

    /// Content blocking for the current Space, and the custom rules.
    func showContentBlocking() {
        guard !isIncognito, let services = AereAppController.shared.contentServices else { return }
        commandBar.dismiss()
        let card = ContentBlockingCard(settings: workspace.contentBlocking, services: services, space: currentSpace)
        presentCard(card, .centered)
    }

    /// The Air Traffic Control editor (rules for links from other apps).
    func showAirTrafficControl() {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let card = AirTrafficCard(atc: workspace.airTraffic) { [weak self] in
            self?.workspace.visibleSpaces.map { (id: $0.id, name: $0.name) } ?? []
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    // MARK: Context menus

    /// The context menu for a sidebar row, tile, folder or Space dot. Items carry `aere.menu.*` identifiers.
    func menu(for target: SidebarMenuTarget) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch target {
        case .extensionAction(let id):
            return extensionMenu(for: id)
        case .space(let id):
            guard let space = workspace.space(id), !isIncognito else { return nil }
            menu.addAction("Edit Space…", "aere.menu.editSpace") { [weak self] in self?.showSpaceEditor(editing: space.id) }
            menu.addAction("Change Icon…", "aere.menu.editSpaceIcon") { [weak self] in self?.showSpaceEditor(editing: space.id) }
            menu.addAction("Edit Theme Colour…", "aere.menu.editSpaceColor") { [weak self] in
                self?.showSpaceColorPicker(for: space.id)
            }
            menu.addAction("Share Space…", "aere.menu.shareSpace") { [weak self] in self?.showShareSpace(spaceID: space.id) }
            if workspace.visibleSpaces.count > 1 {
                menu.addAction("Delete Space", "aere.menu.deleteSpace") { [weak self] in
                    self?.confirmDeleteSpace(space.id)
                }
            }
        case .item(let id):
            guard let item = workspace.items[id] else { return nil }
            if item.kind == .easel {
                menu.addAction("Rename Sketchbook…", "aere.menu.renameEasel") { [weak self] in self?.showRenameEasel(id) }
                // Pinned or not, as a tab: the same ids, so the same tests and habits work.
                if item.section == .today {
                    menu.addAction("Pin Sketchbook", "aere.menu.pin") { [weak self] in self?.workspace.pin(id) }
                    if workspace.store != nil, !isIncognito {
                        menu.addAction("Archive Sketchbook", "aere.menu.archive") { [weak self] in
                            self?.closeTab(id: id)
                        }
                    }
                } else {
                    menu.addAction("Unpin Sketchbook", "aere.menu.unpin") { [weak self] in
                        guard let self else { return }
                        self.workspace.unpin(id, to: self.currentSpace)
                    }
                }
                menu.addItem(.separator())
                menu.addAction(item.section == .today ? "Close Sketchbook" : "Unload Sketchbook", "aere.menu.close") { [weak self] in
                    self?.closeTab(id: id)
                }
                menu.addAction("Delete Sketchbook", "aere.menu.deleteEasel") { [weak self] in self?.deleteEasel(id) }
                return menu
            }
            if item.kind == .note { return noteMenu(for: item, menu: menu) }
            if item.kind == .folder {
                // (Tidy Tabs) A Today folder: rename or delete (its tabs move up into Today); no nesting, no feed.
                let isPinned = item.section != .today
                if isPinned { addLiveFolderMenuItems(to: menu, folderID: id) }
                menu.addAction("Rename Folder…", "aere.menu.renameFolder") { [weak self] in self?.showRenameFolder(id) }
                if !isIncognito, !workspace.liveFolders.isLiveFolder(id) {
                    menu.addAction("Share Folder…", "aere.menu.shareFolder") { [weak self] in self?.showShareFolder(folderID: id) }
                }
                if isPinned, !workspace.liveFolders.isLiveFolder(id) {
                    menu.addAction("New Folder Inside", "aere.menu.newSubfolder") { [weak self] in
                        self?.newFolderNamingIt(parentID: id)
                    }
                }
                menu.addItem(.separator())
                if !workspace.liveFolders.isLiveFolder(id) {
                    menu.addAction("Remove Folder, Keep Tabs", "aere.menu.ungroupFolder") { [weak self] in
                        self?.workspace.ungroupFolder(id)
                    }
                }
                menu.addAction("Delete Folder", "aere.menu.deleteFolder") { [weak self] in self?.deleteFolder(id) }
                return menu
            }
            if let group = workspace.splitGroup(containing: id), group.spaceID == currentSpaceID {
                menu.addAction("Remove from Split View", "aere.menu.removeFromSplit") { [weak self] in
                    self?.workspace.removeFromSplit(id)
                }
                if !isIncognito {
                    menu.addAction("Share Split View…", "aere.menu.shareSplit") { [weak self] in self?.showShareSplit(groupID: group.id) }
                }
                menu.addItem(.separator())
            } else if let selectedItemID, selectedItemID != id, workspace.items[selectedItemID]?.kind == .tab {
                let full = (currentSplitGroup?.itemIDs.count ?? 1) >= SplitGroup.maxPanes
                menu.addAction("Add to Split View", "aere.menu.addToSplit") { [weak self] in _ = self?.addToSplit(id) }
                menu.item(withIdentifier: "aere.menu.addToSplit")?.isEnabled = !full
                menu.addItem(.separator())
            }
            addTabSoundAndHomeItems(to: menu, for: item)
            addTidyTitleMenuItems(to: menu, for: item)
            if item.kind == .tab {
                menu.addAction("Duplicate Tab", "aere.menu.duplicateTab") { [weak self] in self?.duplicateTab(id: id) }
                // (Playtest 2026-12-12) The same copy as ⇧⌘C (Edit ▸ Copy URL), for this row's tab.
                menu.addAction("Copy URL", "aere.menu.copyURL") { [weak self] in self?.copyURL(ofItem: id) }
                addWebAppMenuItem(to: menu, for: item)  // (Apps 2026-12-10) web apps
            }
            // (2026-12-09) Clip to Easel moved here (and to the page's menu) from the address pill.
            if item.kind == .tab, !isIncognito, Workspace.origin(of: item.tab?.state.url ?? item.url) != nil {
                menu.addSubmenu("Add to Sketchbook", "aere.menu.addToEasel", addToEaselSubmenu(itemID: id))
            }
            switch item.section {
            case .today, .pinned:
                let isToday = item.section == .today
                if isToday {
                    menu.addAction("Pin Tab", "aere.menu.pin") { [weak self] in self?.workspace.pin(id) }
                } else {
                    menu.addAction("Unpin Tab", "aere.menu.unpin") { [weak self] in
                        guard let self else { return }
                        self.workspace.unpin(id, to: self.currentSpace)
                    }
                }
                menu.addAction("Add to Favorites", "aere.menu.addToFavorites") { [weak self] in
                    self?.workspace.addToFavorites(id)
                }
                menu.addAction("New Folder with Tab", "aere.menu.newFolder") { [weak self] in
                    self?.newFolderNamingIt(containing: id)
                }
                if isToday {
                    // (Tidy Tabs) Folders in Today: a new one around this tab, and a list to move it between them.
                    menu.addAction("New Folder in Today with Tab", "aere.menu.newTodayFolder") { [weak self] in
                        guard let self else { return }
                        let folder = self.workspace.newTodayFolder(in: self.currentSpace, containing: id)
                        self.beginRenamingFolder(folder.id)
                    }
                }
                let folders = isToday ? workspace.todayFolders(in: currentSpace).filter { $0.id != item.parentID }
                    : workspace.pinnedTree(in: currentSpace, visibleOnly: false).map(\.item)
                        .filter { $0.kind == .folder && $0.id != item.parentID }
                if !folders.isEmpty || item.parentID != nil {
                    let prefix = isToday ? "aere.menu.moveToTodayFolder" : "aere.menu.moveToFolder"
                    let section = item.section
                    let move: (UUID?, Int?) -> Void = { [weak self] parentID, index in
                        guard let self else { return }
                        self.workspace.move(id, to: section, parentID: parentID, index: index, in: self.currentSpace)
                    }
                    let submenu = NSMenu()
                    if item.parentID != nil {
                        // A Today tab goes back to the top of Today.
                        submenu.addAction("Top Level", "\(prefix).top") { move(nil, isToday ? 0 : nil) }
                    }
                    for folder in folders {
                        submenu.addAction(folder.title, "\(prefix).\(folder.title)") { move(folder.id, nil) }
                    }
                    menu.addSubmenu("Move to Folder", prefix, submenu)
                }
            case .favorite:
                menu.addAction("Remove from Favorites", "aere.menu.removeFromFavorites") { [weak self] in
                    guard let self else { return }
                    self.workspace.removeFromFavorites(id, to: self.currentSpace)
                }
            }
            let others = workspace.visibleSpaces.filter { $0.id != currentSpaceID }
            if item.section != .favorite, !others.isEmpty {
                let submenu = NSMenu()
                for space in others {
                    submenu.addAction(space.name, "aere.menu.moveToSpace.\(space.name)") { [weak self] in
                        // (2026-12-14, owner's ask) The window follows the tab to its new Space, the tab selected.
                        guard let self else { return }
                        self.workspace.moveToSpace(id, spaceID: space.id)
                        if self.workspace.items[id]?.spaceID == space.id { self.jumpToTab(id: id) }
                    }
                }
                menu.addSubmenu("Move to Space", "aere.menu.moveToSpace", submenu)
            }
            if item.section == .today, workspace.store != nil, !isIncognito {
                menu.addAction("Archive Tab", "aere.menu.archive") { [weak self] in self?.archiveTab(id: id) }
            }
            menu.addItem(.separator())
            menu.addAction(item.section == .today ? "Close Tab" : "Unload Tab", "aere.menu.close") { [weak self] in
                self?.requestCloseTab(id: id)
            }
        }
        return menu
    }

    // MARK: Overlays

    /// Where an overlay card anchored to `view` opens. (M13a) A collapsed sidebar slides in first (and
    /// stays while the card is up), so the card opens beside the control it belongs to.
    func anchor(for view: NSView) -> NSRect {
        if rootView.floatsSidebar, view.isDescendant(of: rootView.sidebar) || view.isDescendant(of: rootView.header) {
            rootView.floating.holdForOverlay()
            rootView.layoutSubtreeIfNeeded()
        }
        return rootView.convert(view.bounds, from: view)
    }

    /// Shows `card` over the window; a click outside closes it (`dismissOverlay`).
    func presentCard(_ card: OverlayCardView, _ placement: OverlayView.Placement, identifier: String = "aere.overlay") {
        rootView.presentOverlay(card, placement: placement, identifier: identifier) { [weak self] in self?.dismissOverlay() }
    }

    /// The same, opening beside `view` (`anchor(for:)`).
    func presentCard(_ card: OverlayCardView, besides view: NSView) {
        presentCard(card, .anchored(anchor(for: view)))
    }

    func dismissOverlay() {
        rootView.dismissOverlay()
        focusSelectedContent()
    }

    /// New Space (editing nil) or Edit Space.
    func showSpaceEditor(editing spaceID: UUID?) {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let editing = spaceID.flatMap(workspace.space(_:))
        let profiles = workspace.visibleProfiles.map { (id: $0.id, name: $0.name) }
        let card = SpaceEditorCard(title: editing == nil ? "New Space" : "Edit Space",
                                   name: editing?.name ?? workspace.uniqueSpaceName(),
                                   theme: editing?.theme ?? SpaceTheme.allCases.first { theme in
                                       !workspace.spaces.contains { $0.theme == theme }
                                   } ?? .paper,
                                   hasCustomColour: editing?.color != nil, icon: editing?.icon,
                                   profileID: editing?.profileID ?? currentSpace.profileID, profiles: profiles,
                                   canDelete: editing != nil && workspace.visibleSpaces.count > 1)
        /// Saves the editor's fields; returns the Space (new or edited), or nil after showing the error.
        let commit: (SpaceEditorCard.Result) -> UUID? = { [weak self, weak card] result in
            guard let self else { return nil }
            do {
                if let editing {
                    try self.workspace.updateSpace(editing.id, name: result.name, theme: result.theme,
                                                   profileID: result.profileID, clearsColor: result.choseTheme)
                    self.workspace.updateSpaceIcon(editing.id, icon: result.icon)
                    self.dismissOverlay()
                    return editing.id
                }
                let space = try self.workspace.createSpace(name: result.name, theme: result.theme,
                                                           profileID: result.profileID)
                self.workspace.updateSpaceIcon(space.id, icon: result.icon)
                self.dismissOverlay()
                self.switchToSpace(space.id)
                return space.id
            } catch {
                card?.showError(error.localizedDescription)
                self.rootView.overlay?.needsLayout = true
                return nil
            }
        }
        card.onSave = { result in _ = commit(result) }
        // "Custom…": save, then open the colour picker for that Space.
        card.onCustomColour = { [weak self] result in
            guard let id = commit(result) else { return }
            self?.showSpaceColorPicker(for: id)
        }
        card.onDelete = { [weak self] in
            guard let self, let editing else { return }
            self.dismissOverlay()
            self.confirmDeleteSpace(editing.id)
        }
        presentCard(card, besides: spaceAnchor(spaceID))
    }

    /// (Playtest 2026-12-12) Delete Space: a Space that holds anything (tabs, pinned tabs, folders, notes, Sketchbooks)
    /// is deleted only after `SpaceDeleteCard`'s Delete; an empty one goes at once.
    func confirmDeleteSpace(_ id: UUID) {
        guard !isIncognito, let space = workspace.space(id) else { return }
        guard workspace.items.values.contains(where: { $0.spaceID == id }) else {
            try? workspace.deleteSpace(id)
            return
        }
        commandBar.dismiss()
        let card = SpaceDeleteCard(name: space.name)
        card.onDelete = { [weak self] in
            guard let self else { return }
            try? self.workspace.deleteSpace(id)
            self.dismissOverlay()
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    /// (Space colour) Arc's / Zen's theme colour picker for a Space: changes preview live on this window; a
    /// click outside keeps them, Esc restores the old colour.
    func showSpaceColorPicker(for spaceID: UUID) {
        guard !isIncognito, let space = workspace.space(spaceID) else { return }
        commandBar.dismiss()
        if currentSpaceID != spaceID { switchToSpace(spaceID) }
        let card = SpaceColorPickerCard(spaceName: space.name, theme: space.theme, color: space.color)
        card.onChange = { [weak self, weak card] theme, color in
            self?.spaceColorPreview = (spaceID, theme, color)
            self?.fadesNextSpaceLook = card?.lastChangeFades == true
            self?.reloadSidebar()
        }
        let keep: (SpaceTheme, SpaceColor?) -> Void = { [weak self] theme, color in
            guard let self else { return }
            self.spaceColorPreview = nil
            self.workspace.updateSpaceColor(spaceID, theme: theme, color: color)
            self.dismissOverlay()
            self.reloadSidebar()
        }
        rootView.presentOverlay(card, placement: .anchored(anchor(for: spaceAnchor(spaceID))),
                                identifier: "aere.spaceColorOverlay") { [weak card] in
            guard let card else { return }
            keep(card.theme, card.color)
        }
        card.onCancel = { [weak self] in
            guard let self else { return }
            self.spaceColorPreview = nil
            self.fadesNextSpaceLook = true
            self.dismissOverlay()
            self.reloadSidebar()
        }
        // Replaced by another card or closed by a Space switch: drop the preview.
        card.onClosed = { [weak self] in
            guard let self, self.spaceColorPreview != nil else { return }
            self.spaceColorPreview = nil
            self.reloadSidebar()
        }
    }

    /// The Space's dot in the sidebar (the + for a new Space).
    private func spaceAnchor(_ spaceID: UUID?) -> NSView {
        rootView.sidebar.spaceDots.first { $0.entry.id == spaceID } ?? rootView.sidebar.newSpaceButton
    }

    /// (Separate profiles) The sidebar's +: New Space or New Profile. (Incognito windows have no +.)
    func showNewMenu() {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let card = NewMenuCard()
        card.onNewSpace = { [weak self] in self?.showSpaceEditor(editing: nil) }
        card.onNewProfile = { [weak self] in self?.showNewProfile() }
        card.onOpenShared = { [weak self] in self?.openSharedSpace() }
        card.onNewProject = { [weak self] in
            self?.dismissOverlay()
            self?.newProject()
        }
        card.onShowArchive = { [weak self] in self?.showArchiveDrawer() }
        card.onShowDownloads = { [weak self] in self?.showDownloads() }
        card.onSwitchProfile = { [weak self] in self?.showProfileSwitcher() }
        presentCard(card, besides: rootView.sidebar.newSpaceButton)
    }

    /// (Separate profiles) Names a new profile (+ menu, profile pill, Command Bar "New Profile", Tools menu). It gets
    /// its own first Space and the window switches to it, which switches the window's profile.
    func showNewProfile() {
        guard !isIncognito else {
            refusedProfileRequests += 1
            return
        }
        commandBar.dismiss()
        let card = NewProfileCard()
        card.onCreate = { [weak self, weak card] name in
            guard let self, let card else { return }
            do {
                let made = try self.workspace.createProfileWithSpace(name: name)
                self.dismissOverlay()
                self.switchToSpace(made.space.id)
            } catch {
                card.showError(error.localizedDescription)
                self.rootView.overlay?.needsLayout = true
            }
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        presentCard(card, .centered)
    }

    func showProfileSwitcher() {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let profiles = workspace.visibleProfiles.map { (id: $0.id, name: $0.name) }
        let card = ProfileSwitcherCard(profiles: profiles, currentProfileID: currentSpace.profileID)
        card.onSelectProfile = { [weak self] id in self?.switchToProfile(id) }
        card.onManage = { [weak self] in self?.showProfilesManager() }
        card.onNewProfile = { [weak self] in self?.showNewProfile() }
        card.onIncognito = { [weak self] in
            self?.dismissOverlay()
            AereAppController.shared.openIncognitoWindow()
        }
        // (2026-12-13) The footer's profile pill is gone: the card opens by the +, whose menu offers it.
        presentCard(card, besides: rootView.sidebar.newSpaceButton)
    }

    /// Jumps to the profile's first Space (creating one if it has none).
    func switchToProfile(_ profileID: UUID) {
        dismissOverlay()
        guard let profile = workspace.profile(profileID), profile.id != currentSpace.profileID else { return }
        if let space = workspace.spaces.first(where: { $0.profileID == profileID }) {
            switchToSpace(space.id)
        } else if let space = try? workspace.createSpace(name: workspace.uniqueSpaceName(profile.name), theme: .paper,
                                                         profileID: profileID) {
            switchToSpace(space.id)
        }
    }

    func showProfilesManager() {
        guard !isIncognito else { return }
        commandBar.dismiss()
        let card = ProfilesManagerCard(rows: profileRows())
        /// Runs one change; the list follows it, or the card shows why it failed.
        let change: (Bool, () throws -> Void) -> Void = { [weak self, weak card] clearsName, body in
            guard let self, let card else { return }
            do {
                try body()
                if clearsName { card.nameBox.field.stringValue = "" }
                card.showError(nil)
                card.setRows(self.profileRows())
            } catch {
                card.showError(error.localizedDescription)
            }
            self.rootView.overlay?.needsLayout = true
        }
        card.onCreate = { [weak self] name in
            change(true) { if let self { _ = try self.workspace.createProfileWithSpace(name: name) } }
        }
        card.onRename = { [weak self] id, name in change(true) { try self?.workspace.renameProfile(id, to: name) } }
        card.onDelete = { [weak self] id in change(false) { try self?.workspace.deleteProfile(id) } }
        card.onIncognito = { [weak self] in
            self?.dismissOverlay()
            AereAppController.shared.openIncognitoWindow()
        }
        presentCard(card, .centered)
    }

    private func profileRows() -> [ProfilesManagerCard.Row] {
        let profiles = workspace.visibleProfiles
        return profiles.map { profile in
            ProfilesManagerCard.Row(id: profile.id, name: profile.name,
                                    spaceCount: workspace.spaces.filter { $0.profileID == profile.id }.count,
                                    canDelete: profiles.count > 1)
        }
    }

    /// (2026-12-14) Archived Tabs (the + card, the Command Bar): the Library drawer on History's "Tabs put away".
    func showArchiveDrawer() {
        guard !isIncognito else { return }
        showLibrary(section: .history, filter: .away)
    }

    // MARK: History (M12a)

    /// True while "Clear Browsing Data" is removing data (tests wait for it).
    private(set) var isClearingBrowsingData = false
    /// True while "Forget This Site" is removing the site's history and data (tests wait for it).
    private(set) var isForgettingSite = false
    /// How many History / Clear cards incognito windows refused (they keep no history).
    private(set) var refusedHistoryRequests = 0

    /// ⌘Y, History ▸ Show All History, "Show History": the current profile's history, grouped by day, with
    /// search, open and delete. Incognito windows keep no history: nothing opens.
    func showHistory() {
        guard !isIncognito else {
            refusedHistoryRequests += 1
            AereSound.beep()
            return
        }
        commandBar.dismiss()
        let profileID = currentSpace.profileID
        let card = HistoryCard()
        card.onSearch = { [weak self, weak card] text in
            guard let self, let card else { return }
            self.loadHistory(into: card, profileID: profileID, text: text)
        }
        card.onOpen = { [weak self] hit in
            guard let self else { return }
            self.dismissOverlay()
            _ = self.openTab(url: hit.url)
            self.focusSelectedContent()
        }
        card.onDelete = { [weak self, weak card] hit in
            guard let self else { return }
            card?.remove(hit)
            Task { await self.workspace.deleteHistory(profileID: profileID, urls: [hit.url]) }
        }
        card.onClear = { [weak self] in self?.showClearBrowsingData(returnToHistory: true) }
        let meaningAvailable = !workspace.isIncognito && AereSettings.shared.aiFeatureEnabled(.historySearch) && workspace.historyIndex != nil
        card.setMeaningAvailable(meaningAvailable)
        card.onAssetsRequest = { [weak self, weak card] in
            guard let index = self?.workspace.historyIndex else { return }
            Task { @MainActor in
                _ = await index.requestAssets()
                card?.showAssetsNotice(index.embedderStatus == .assetsMissing)
                card?.requestSearch()
            }
        }
        presentCard(card, .centered, identifier: "aere.historyOverlay")
        card.requestSearch()
    }

    private func loadHistory(into card: HistoryCard, profileID: UUID, text: String) {
        let generation = card.generation
        if card.byMeaning, let index = workspace.historyIndex, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            Task { [weak self, weak card] in
                guard self != nil else { return }
                let missing = index.embedderStatus == .assetsMissing
                card?.showAssetsNotice(missing)
                let entries = missing ? [] : await index.search(profileID: profileID, text: text, limit: HistoryCard.maxRows)
                card?.show(entries, for: text, generation: generation)
            }
            return
        }
        card.showAssetsNotice(false)
        Task { [weak self, weak card] in
            guard let self else { return }
            let entries = await self.workspace.historyEntries(profileID: profileID, text: text, limit: HistoryCard.maxRows)
            card?.show(entries, for: text, generation: generation)
        }
    }

    /// History ▸ Clear History…, "Clear Browsing Data", the History card's "Clear History…": pick a range and
    /// what to remove (history, cookies and site data, cached files) for the current profile.
    func showClearBrowsingData(returnToHistory: Bool = false) {
        guard !isIncognito else {
            refusedHistoryRequests += 1
            AereSound.beep()
            return
        }
        commandBar.dismiss()
        let profileID = currentSpace.profileID
        let card = ClearBrowsingDataCard()
        let leave: () -> Void = { [weak self] in
            guard let self else { return }
            if returnToHistory { self.showHistory() } else { self.dismissOverlay() }
        }
        card.onClear = { [weak self, weak card] range, history, siteData, cache in
            guard let self, let card else { return }
            self.isClearingBrowsingData = true
            card.setBusy(true)
            let since = range.since()
            let agentActivity = card.clearsAgentActivity
            Task { [weak self, weak card] in
                guard let self else { return }
                if history || siteData || cache {
                    await self.workspace.clearBrowsingData(profileID: profileID, since: since, history: history,
                                                           siteData: siteData, cache: cache)
                }
                // (M18) "Agent activity log" ticked: the agents' audit rows in the range go too.
                if agentActivity { await AgentDataHooks.clear(since: since) }
                self.isClearingBrowsingData = false
                // Still showing this card (not replaced or closed meanwhile): go back / close.
                if let card, self.rootView.overlay?.card === card { leave() }
            }
        }
        rootView.presentOverlay(card, placement: .centered, identifier: "aere.clearDataOverlay") {
            [weak card] in
            // A click outside while clearing leaves the card up until it is done.
            guard let card, !card.isBusy else { return }
            leave()
        }
    }

    // MARK: Passwords (M12c)

    /// How many Passwords cards incognito windows refused (they never save or fill).
    private(set) var refusedPasswordRequests = 0

    /// ↓ / ↑ move through the password (or address) suggestions under a page field, Return fills the highlighted
    /// one. Other keys (and Return with nothing highlighted) go to the page.
    private func handleSuggestionKey<Kind>(_ event: NSEvent, in layer: SuggestionsLayer<Kind>?) -> Bool {
        guard let layer, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 125: layer.moveHighlight(1)
        case 126: layer.moveHighlight(-1)
        case 36, 76: return layer.chooseHighlighted()
        default: return false
        }
        return true
    }

    /// Tools ▸ Passwords…, "Passwords" in the Command Bar: the current profile's saved logins (search, copy
    /// user name, copy password after "confirm it's you", delete) and its "never saved" sites. Incognito windows
    /// never save or fill: nothing opens.
    func showPasswords(startingCheck: Bool = false) {
        guard !isIncognito, let manager = AereAppController.shared.passwords else {
            refusedPasswordRequests += 1
            AereSound.beep()
            return
        }
        commandBar.dismiss()
        let profileID = currentSpace.profileID
        let card = PasswordsCard()
        let reload: () -> Void = { [weak card, weak manager] in
            guard let manager else { return }
            Task { @MainActor [weak card] in
                let logins = await manager.logins(profileID: profileID)
                card?.show(logins: logins, exceptions: manager.exceptions(profileID: profileID))
            }
        }
        card.onCopyUsername = { [weak card, weak manager] login in
            manager?.copyUsername(login)
            card?.setStatus("Copied the user name for \(login.host).")
        }
        card.onCopyPassword = { [weak card, weak manager] login in
            guard let card, let manager, !card.isAuthenticating else { return }
            Task { @MainActor [weak card] in
                guard let card else { return }
                if !card.isUnlocked {
                    card.isAuthenticating = true
                    card.setStatus("Confirm it's you to copy the password…")
                    let allowed = await manager.authenticate(reason: "copy the password for \(login.host)")
                    card.isAuthenticating = false
                    guard allowed else {
                        card.setStatus("Couldn't confirm it's you, so nothing was copied.", isProblem: true)
                        return
                    }
                    card.unlockedUntil = Date().addingTimeInterval(PasswordsCard.unlockDuration)
                }
                if await manager.copyPassword(login, profileID: profileID) {
                    card.setStatus("Copied the password for \(login.host). It leaves the clipboard in a minute.")
                } else {
                    card.setStatus("That password isn't saved any more.", isProblem: true)
                    reload()
                }
            }
        }
        card.onDelete = { [weak card, weak manager] login in
            guard let manager else { return }
            Task { @MainActor in
                await manager.delete(login, profileID: profileID)
                card?.setStatus("Deleted the password for \(login.host).")
                reload()
            }
        }
        card.onRemoveException = { [weak card, weak manager] record in
            manager?.removeException(profileID: profileID, origin: record.origin)
            card?.setStatus("Aere will offer to save passwords for \(record.host) again.")
            reload()
        }
        presentCard(card, .centered, identifier: "aere.passwordsOverlay")
        // (Round 2) Command Bar "Check Passwords": the same as pressing the card's Check button.
        if startingCheck { card.checkClicked() }
        reload()
    }

    // MARK: Addresses (M12f)

    /// How many Addresses cards incognito windows refused (they never save or fill addresses).
    private(set) var refusedAddressRequests = 0

    /// Tools ▸ Addresses…, "Addresses" in the Command Bar: the current profile's saved addresses (add, edit,
    /// delete). Incognito windows never save or fill addresses: nothing opens.
    func showAddresses() {
        guard !isIncognito, let manager = AereAppController.shared.addresses else {
            refusedAddressRequests += 1
            AereSound.beep()
            return
        }
        commandBar.dismiss()
        let profileID = currentSpace.profileID
        let card = AddressesCard(profileID: profileID)
        let reload: () -> Void = { [weak card, weak manager] in
            guard let manager else { return }
            card?.show(addresses: manager.addresses(profileID: profileID))
        }
        card.onSave = { [weak manager] address in
            let saved = manager?.save(address)
            reload()
            return saved
        }
        card.onDelete = { [weak card, weak manager] address in
            manager?.delete(id: address.id, profileID: profileID)
            card?.setStatus("Deleted \(address.title).")
            reload()
        }
        presentCard(card, .centered, identifier: "aere.addressesOverlay")
        reload()
    }

    func restoreArchived(_ id: UUID) {
        let space = currentSpace
        Task { [weak self] in
            guard let self else { return }
            let item = await self.workspace.restoreArchived(id, into: space)
            self.dismissOverlay()
            if let item, self.currentSpaceID == space.id { self.selectTab(id: item.id) }
        }
    }

    /// (M15b) Renames an Easel: its row, its canvas title (in every window) and the stored record.
    func showRenameEasel(_ id: UUID) {
        guard let easel = workspace.items[id], easel.kind == .easel else { return }
        commandBar.dismiss()
        let anchorView = (rootView.sidebar.pinnedRows + rootView.sidebar.todayRows).first { ($0 as? EaselRowView)?.itemID == id } ?? rootView.sidebar
        showRename("Rename Sketchbook", name: easel.title, besides: anchorView) { [weak self] in
            try self?.workspace.renameEasel(id, to: $0)
        }
    }

    func showRenameFolder(_ id: UUID) {
        guard let folder = workspace.items[id], folder.kind == .folder else { return }
        let anchorView = rootView.sidebar.pinnedRows.first { ($0 as? FolderRowView)?.itemID == id } ?? rootView.sidebar
        showRename("Rename Folder", name: folder.title, besides: anchorView) { [weak self] in
            try self?.workspace.renameFolder(id, to: $0)
        }
    }

    /// A rename card beside `view`: closes once `rename` takes the name, else shows why it didn't.
    private func showRename(_ title: String, name: String, besides view: NSView, rename: @escaping (String) throws -> Void) {
        let card = RenameCard(title: title, name: name)
        card.onSave = { [weak self, weak card] name in
            guard let self else { return }
            do {
                try rename(name)
                self.dismissOverlay()
            } catch {
                card?.showError(error.localizedDescription)
                self.rootView.overlay?.needsLayout = true
            }
        }
        presentCard(card, besides: view)
    }

    // MARK: Chrome actions

    func toggleSidebar() {
        // The root view decides whether it really animates (Reduce Motion, window on screen, the test host).
        rootView.setSidebarCollapsed(!rootView.isSidebarCollapsed, animated: true)
    }

    @objc private func toggleSidebarAction() { toggleSidebar() }
    @objc private func backAction() { selectedTab?.goBack() }
    @objc private func forwardAction() { selectedTab?.goForward() }

    @objc private func reloadStopAction() {
        guard let tab = selectedTab else { return }
        if tab.state.isLoading { tab.stopLoading() } else { tab.reload() }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        isClosingWindow = true
        ArtifactCommentsController.keepNotes(in: window)
        // (Agent experience PR C) An artifact deleted here less than 8 s ago goes for good with the window.
        if let window { ArtifactDeletion.finishAll(in: window) }
        // (Agent experience PR B) A project or thread deleted here is deleted for good when its window closes.
        if let window { ProjectDeletion.finishAll(in: window) }
        // (M18 Phase 5) The Agent pane's chat ends with its window (process, key, session; a watched page goes back).
        if hasAgentPaneController { agentPaneController.windowWillClose() }
        let submitter = askSubmitter
        askSubmitter = nil  // first, so its onFinish doesn't show a card in a closing window
        submitter?.cancel()
        if let projectObserver { NotificationCenter.default.removeObserver(projectObserver) }
        projectObserver = nil
        downloadActivityBinding?.cancel()
        downloadActivityBinding = nil
        // (M15b) Extensions hear windows.onRemoved.
        AereAppController.shared.contentServices?.extensions.browserWindowWillClose(self)
        PrivateLockController.shared.windowWillClose(self)  // (Apps 2026-12-10)
        dismissExtensionSidePanel()
        stopFollowingScreenPresence()
        autoPictureInPicture.tearDownAll()
        favoritePreviews.tearDown()
        if isIncognito {
            DevMode.forgetSession(profileID: currentSpace.profileID)
            PrivacyHousekeeping.profileRemoved(currentSpace.profileID)  // (2026-12-10) its answers and http fallbacks
            CertificateExceptions.forget(profileID: currentSpace.profileID)  // (Pages 2026-12-13) "Visit anyway" too
        }
        commandBar.dismiss()
        endPageAI()
        rootView.dismissOverlay()
        endTidy()
        endTidyTitles()
        // (M15a QA, #309) A Space-look fade still running ends with the window (its timer would outlive it).
        rootView.colorTransition.finish()
        // (#470) A slide between Spaces still running ends with the window (display link, overlays, preview).
        spaceSlide.abort()
        historySwipe.abort()  // (Ink Nudge) no badge, nudge or snapshot left behind
        spaceSlide.discardPrepared()
        neighbourWarmWork?.cancel()
        neighbourWarmWork = nil
        // (#466) A sidebar change still moving ends with the window (display link, safety timer, covers).
        rootView.finishTransition()
        // (Easel canvas round) Where each Easel was scrolled to and its zoom are saved with the window.
        for canvas in easelCanvases.values { canvas.flushViewState() }
        flushNoteEdits()
        workspace.saveSession()
        workspace.removeObserver(self)
        HandoffController.shared.windowClosed(self)
        deselectAll()
        AereAppController.shared.browserWindowWillClose(self)
    }

    func windowDidBecomeMain(_ notification: Notification) {
        AereAppController.shared.noteActiveBrowser(self)
        AereAppController.shared.contentServices?.extensions.browserWindowDidFocus(self)
        updateTranslationMenu()
        updatePageMenu()
        updateNotesMenu()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        HandoffController.shared.windowBecameKey(self)
    }

    func windowDidResignKey(_ notification: Notification) {
        HandoffController.shared.windowResignedKey(self)
        tabSwitcher.cancel()
        rootView.sidebar.clearPress()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        restoredWindowedFrame = window?.frame
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        restoredWindowedFrame = nil
    }
}

// MARK: - Shortcuts

extension BrowserWindowController: BrowserShortcutHandling {
    func perform(_ shortcut: BrowserShortcut) -> Bool {
        // (#510) A Space slide still settling lands first: a key never acts on the Space that is leaving.
        if spaceSlide.mode == .settling { spaceSlide.finishNow() }
        if privateLock.isLocked { return performWhileLocked(shortcut) }  // (Apps 2026-12-10)
        // (Easel canvas round) An Easel has no page: a key about the page does nothing, quietly (no beep, no notice).
        // (2026-12-12) ⌘W over the agent chat tab closes the chat, never the page hidden under it.
        if case .closeTab = shortcut, isShowingAgentChat, rootView.overlay == nil {
            closeTab(id: agentChatRowID)
            return true
        }
        // (Review) ⌘J means something only in a project Space; elsewhere the key goes on to the page or the field.
        if case .flipProjectSide = shortcut, projectSide == nil { return false }
        // (Agent experience PR A) ⌥⌘P and ⌥⌘F mean something only on a project's page.
        if shortcut == .toggleProjectPanel || shortcut == .searchThreads, !showsProjectPage { return false }
        // (Agent experience PR A) ⌘[ in a project's thread: back to its coordinator.
        if case .back = shortcut, projectPageBack() { return true }
        if hasNoPageSelected, shortcut.actsOnSelectedPage {
            ignoredPageRequests += 1
            return true
        }
        switch shortcut {
        case .newNote: newNote()
        case .tidyTabs: tidyToday()
        case .newTab: showCommandBar(.newTab)
        case .openLocation: showCommandBar(.currentTab)
        case .closeTab:
            if rootView.overlay != nil {
                dismissOverlay()
            } else if let selectedItemID {
                requestCloseTab(id: selectedItemID)
            } else {
                window?.performClose(nil)
            }
        case .reopenClosedTab: reopenClosedTab()
        case .newIncognitoWindow: AereAppController.shared.openIncognitoWindow()
        case .newLittleArc:
            // (#361) From an incognito window the Little Arc is private (this window's workspace).
            AereAppController.shared.openLittleArc(url: nil, spaceID: isIncognito ? nil : currentSpaceID,
                                                   privateWorkspace: isIncognito ? workspace : nil)
        case .find: showFind()
        case .findNext, .findPrevious:
            if isFindBarVisible, !findSession.text.isEmpty {
                findSession.step(backwards: shortcut == .findPrevious)
            } else {
                showFind()
            }
        case .toggleInspector: toggleInspector()
        case .zoomIn, .zoomOut, .zoomReset:
            // (Easel canvas round) With an Easel in front the zoom keys zoom the canvas, else the page.
            let direction = shortcut == .zoomIn ? 1 : (shortcut == .zoomOut ? -1 : 0)
            if hasNoPageSelected, let easelID = selectedEaselID {
                easelCanvas(for: easelID).zoomStep(direction)
            } else if selectedNoteID != nil, peek == nil {
                break  // a note has no page to zoom
            } else {
                zoom(direction)
            }
        case .reader: showReader()
        case .showHistory: showHistory()
        case .showLibrary: showLibrary()
        case .print: printPage()
        case .savePageAs: savePageAs()
        case .copyURL: copyURL()
        case .summarisePage: summarisePage()
        case .captureRegion: captureRegion()
        case .newWindow: AereAppController.shared.openBrowserWindow()
        case .closeWindow: window?.performClose(nil)
        case .addSplitPane: showCommandBar(.splitPane)
        case .removeSplitPane: removeFocusedFromSplit()
        case .toggleSidebar: toggleSidebar()
        case .reload: selectedTab?.reload()
        case .stop:
            // (M18) ⌘. on an agent-controlled tab stops the agent first (Agents/Sessions answers).
            if !AgentInputHooks.stop(selectedTab) { selectedTab?.stopLoading() }
        case .back: selectedTab?.goBack()
        case .forward: selectedTab?.goForward()
        case .recentTabs: tabSwitcher.begin(step: 1)
        case .recentTabsBackward: tabSwitcher.begin(step: -1)
        case .duplicateTab: duplicateSelectedTab()
        case .toggleAgentPane: _ = toggleAgentPane()
        case .flipProjectSide: flipProjectSide()
        case .toggleProjectPanel: toggleProjectPanel()
        case .searchThreads: focusThreadSearch()
        case .nextTab, .previousTab:
            let order = workspace.visibleTabItems(in: currentSpace)
            guard !order.isEmpty else { return true }
            let current = order.firstIndex { $0.id == selectedItemID } ?? -1
            let step = shortcut == .nextTab ? 1 : -1
            let next = order[(current + step + order.count) % order.count].id
            showTabsSide(forOwnTab: next)
            selectTab(id: next)
        case .selectTab(let number):
            let order = workspace.visibleTabItems(in: currentSpace)
            guard !order.isEmpty else { return true }
            // ⌘9 is always the last tab, like Safari.
            let index = number == 9 ? order.count - 1 : number - 1
            if order.indices.contains(index) {
                showTabsSide(forOwnTab: order[index].id)
                selectTab(id: order[index].id)
            }
        case .selectSpace(let number):
            // (2026-12-13) ⌃1–⌃8: the Nth Space of the sidebar's Space dots; ⌃9 is always the last Space (like ⌘9).
            // The same path as a click on a dot (the slide, the live page preview, Reduce Motion). A number past the
            // last Space, or the Space already shown, does nothing (no beep: the key is still taken).
            let spaces = workspace.visibleSpaces
            let index = number == 9 ? spaces.count - 1 : number - 1
            guard spaces.indices.contains(index), spaces[index].id != currentSpaceID else { return true }
            switchToSpace(spaces[index].id, animated: true)
        }
        return true
    }
}

// MARK: - Menu helpers

/// An NSMenuItem that runs a closure (keeps context menus declarative).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, identifier: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

extension NSMenu {
    @discardableResult
    func addAction(_ title: String, _ identifier: String, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, identifier: identifier, handler: handler)
        addItem(item)
        return item
    }

    func addSubmenu(_ title: String, _ identifier: String, _ submenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(identifier)
        item.submenu = submenu
        addItem(item)
    }

    /// The item with `identifier`, searching submenus.
    func item(withIdentifier identifier: String) -> NSMenuItem? {
        for item in items {
            if item.identifier?.rawValue == identifier { return item }
            if let found = item.submenu?.item(withIdentifier: identifier) { return found }
        }
        return nil
    }
}

// MARK: - Agent pane (M18 Phase 5)

extension BrowserWindowController {
    /// ⇧⌘A, View ▸ Agent Pane, the Command Bar's "Agent Pane", the sidebar footer's Agent button: shows or hides this window's Agent pane. A private
    /// window refuses (page notice). Returns whether the pane is open afterwards.
    @discardableResult
    func toggleAgentPane() -> Bool {
        agentPaneController.toggle()
        return agentPaneController.isOpen
    }

    /// Opens the pane (no-op when open). False in a private window.
    @discardableResult
    func openAgentPane(animated: Bool = true) -> Bool {
        agentPaneController.open(animated: animated)
    }

    var isAgentPaneOpen: Bool { hasAgentPaneController && agentPaneController.isOpen }

    // MARK: The agent chat as a tab (2026-12-12)

    /// Adds the chat's row (if needed) and shows the chat in the page card over the current selection.
    func showAgentChatTab() {
        agentChatTabOpen = true
        agentChatIsFront = true
        agentChatFrontOver = selectedItemID
        reloadSidebar()
        refreshSelection()
        agentPaneController.focusComposer()
    }

    /// The page under the chat comes back; the chat's row stays.
    func leaveAgentChatTab() {
        guard agentChatIsFront else { return }
        agentChatIsFront = false
        reloadSidebar()
        refreshSelection()
        focusSelectedContent()
    }

    /// Takes the chat's row away (the chat went back beside the page, or ended).
    func removeAgentChatTab() {
        guard agentChatTabOpen else { return }
        let wasFront = isShowingAgentChat
        agentChatTabOpen = false
        agentChatIsFront = false
        agentChatShownTitle = nil  // (Review) drawn afresh when the row comes back
        reloadSidebar()
        refreshSelection()
        if wasFront { focusSelectedContent() }
    }

    /// The chat row's title changed (another agent).
    func agentChatTabTitleChanged() {
        let title = agentPaneController.tabTitle
        guard agentChatTabOpen, title != agentChatShownTitle else { return }
        agentChatShownTitle = title
        reloadSidebar()
    }

    /// (2026-12-12) An agent session ended: its pages in this window's sidebar (on the Agent profile's data) close, so
    /// none is left unmarked for the person to sign in on with the agent's data store.
    /// (Review) Closed through the chat's own window when it is open (else another open window showing the workspace,
    /// else the workspace directly), never through a window that is closing; none goes to ⇧⌘T. The window that closed
    /// them says so, as the person may have been looking at one.
    static func closeEndedAgentTabs(_ ids: [UUID], home: BrowserWindowController?) {
        let open = AereAppController.shared.browserControllers.filter { !$0.isClosingWindow }
        let home = home.flatMap { $0.isClosingWindow ? nil : $0 }
        var closedBy: [ObjectIdentifier: (window: BrowserWindowController, count: Int)] = [:]
        let candidates = (home.map { [$0] } ?? []) + open
        for id in ids {
            if let owner = candidates.first(where: { $0.workspace.items[id]?.dataProfileID != nil }) {
                owner.closeTab(id: id)
                closedBy[ObjectIdentifier(owner), default: (owner, 0)].count += 1
            } else if let workspace = AereAppController.shared.browserControllers
                        .first(where: { $0.workspace.items[id]?.dataProfileID != nil })?.workspace {
                workspace.closeItem(id)
            }
        }
        for (window, count) in closedBy.values {
            let tabs = count == 1 ? "1 agent tab" : "\(count) agent tabs"
            window.rootView.pageNotice.show("\(tabs) closed with the chat. Pin a tab to keep it.", kind: .saved)
        }
    }

    /// Whether the toggle can act here, and why not (the View menu item and the Command Bar row show the reason).
    var agentPaneAvailability: (enabled: Bool, reason: String?) {
        if isIncognito { return (false, "Not available in private windows") }
        if !AereSettings.shared.agentsEnabled { return (true, "Agents are off in Settings ▸ Agents") }
        return (true, nil)
    }
}
