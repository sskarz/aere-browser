//
//  SidebarView.swift
//  Aere Browser
//
//  The vertical sidebar (AppKit): address pill, Favorites grid, Pinned section (tabs and nested folders),
//  Today list with the New Tab row, and a footer of one row: the Agent button, the Space switcher, Downloads (only
//  while something downloads or waits to be seen) and the + menu (2026-12-13, owner: "cluttered and makes no sense":
//  the profile pill, the Archived Tabs button and the Aere logo left it; they are in the + menu and the Command Bar).
//  It sits directly on the window's paper; the web page is the card.
//  The window header (traffic lights, toggle, back/forward/reload) is laid over its top by BrowserRootView.
//

import AppKit
import QuartzCore
import SwiftUI

/// What one window's sidebar shows (built by BrowserWindowController from the Workspace).
struct SidebarContent {
    struct PinnedRow {
        enum Kind {
            case tab(BrowserTabHandle)
            case folder(name: String, isExpanded: Bool)
            /// (M6) An Easel.
            case easel(name: String)
            /// (M14) A Note (its name is the first line of its text).
            case note(name: String)
            /// (2026-12-12) The window's agent chat opened as a tab (presentation only: no workspace item, never saved).
            case agentChat(name: String)
            /// Learn Aere, opened as a tab.
            case learn

            /// A row of the window itself, not an item of the Space.
            var isWindowTab: Bool {
                switch self {
                case .agentChat, .learn: true
                default: false
                }
            }
        }
        let id: UUID
        var kind: Kind
        var depth: Int
        /// (M13a) A pinned tab's home URL (the row shows "/" once the tab has left it).
        var homeURL: URL? = nil
        /// (M14) A feed item of a Live Folder that hasn't been opened yet (the row shows an unread dot).
        var liveUnread = false
        /// (M14) A Live Folder's status (the folder row shows the feed glyph, its status and its unread count).
        var live: LiveFolderStatus? = nil
        /// (Flip side) A quiet note after a folder's name ("5 from 3 threads"); set on a project's "Agent tabs" folder,
        /// which isn't a workspace item (`isVirtual`).
        var detail: String? = nil
        var isVirtual = false
        /// (Tabs on top) Open on the page, and in a folder: it stands right beside that folder.
        var isPeek = false
    }

    struct SpaceEntry: Equatable {
        let id: UUID
        let name: String
        let theme: SpaceTheme
        /// The custom colour blend, if the Space has one.
        var color: SpaceColor? = nil
        /// (2026-12-10) The Space's icon (`SpaceIcon`), drawn instead of the dot.
        var icon: String? = nil
        /// (2026-12-13) With more than one profile, the first letter of the profile of a Space that isn't in the first
        /// one (e.g. "W" for Work), drawn as a small badge on its dot. Nil with one profile.
        var profileInitial: String? = nil
    }

    var favorites: [BrowserTabHandle] = []
    var pinned: [PinnedRow] = []
    /// Today's rows: tabs, Easels, Notes and (Tidy Tabs) folders with their children one level in.
    var today: [PinnedRow] = []
    var spaces: [SpaceEntry] = []
    var currentSpaceID: UUID?
    var profileName = ""
    var isIncognito = false
    /// The practice window: private by nature, but it doesn't say so.
    var isPractice = false
    var selectedID: UUID?
    /// Tabs shown with the selected one in its Split View.
    var splitIDs: Set<UUID> = []
    /// (Split staples) The cards that hold each split's tabs (`applySplitStaples`, SplitStaples.swift).
    var staples: [SidebarStaple] = []
    /// (Project Spaces, step 2) The project section at the top of a project Space (nil: an ordinary Space).
    var project: ProjectSectionModel? = nil
    /// (Sync) What is open on the person's other devices, under Today.
    var devices: [SidebarDevice] = []
}

/// Something in the sidebar that has a context menu.
enum SidebarMenuTarget: Equatable {
    case item(UUID)
    case space(UUID)
    /// (2026-12-09) An extension's toolbar button (its record id).
    case extensionAction(UUID)
    /// The Agents side: a project, and a chat outside projects (`ChatRow.key`).
    case project(UUID)
    case chat(String)
    /// (Your Machines) "Show more" under this Mac's chats.
    case moreChats
}

final class SidebarView: FlippedDrawnView {
    var onSelectTab: ((UUID) -> Void)?
    var onCloseTab: ((UUID) -> Void)?
    /// (M13a) A pinned row's icon was clicked while the tab is away from its pinned URL.
    var onGoHome: ((UUID) -> Void)?
    /// (M13a) A row's speaker was clicked.
    var onToggleMute: ((UUID) -> Void)?
    var onNewTab: (() -> Void)?
    var onActivateAddress: (() -> Void)? {
        didSet { addressPill.onActivate = onActivateAddress }
    }
    var onSelectSpace: ((UUID) -> Void)?
    var onNewSpace: (() -> Void)?
    var onToggleFolder: ((UUID) -> Void)?
    var onNewFolder: (() -> Void)?
    var onNewEasel: (() -> Void)?
    /// (M16b) The Group Tabs button was pressed / the cancel button while the model works.
    var onTidyTabs: (() -> Void)?
    var onCancelTidy: (() -> Void)?
    /// (2026-12-14) The footer's Library button: opens / closes the Library drawer.
    var onShowLibrary: (() -> Void)?
    /// (2026-12-11) The footer's Agent button was pressed.
    var onToggleAgentPane: (() -> Void)?
    var onReader: (() -> Void)?
    var onSiteSettings: (() -> Void)?
    /// (M12d) The translate button over the address pill.
    var onTranslate: (() -> Void)?
    /// (M16c) The AI glyph over the address pill (Summarise Page).
    var onAI: (() -> Void)?
    /// (2026-12-10) The pointer entered a Favorite tile (nil: it left, or pressed one).
    var onFavoriteHover: ((FavoriteTileView?) -> Void)?
    /// Context menus for rows, tiles and Space dots.
    var menuProvider: ((SidebarMenuTarget) -> NSMenu?)?
    /// What a double-click and the keys do on a row (`SidebarKeyboard`).
    var keysProvider: ((SidebarMenuTarget) -> ItemRowKeys)?

    /// Height reserved at the top for the window header row.
    /// (Shell memory) Only a change lays the sidebar out: the root view sets it on every one of its layout passes (a tab
    /// switch, a load starting or ending), and each set laid out the whole sidebar, every row included, for nothing.
    var headerInset: CGFloat = 46 { didSet { if headerInset != oldValue { needsLayout = true } } }

    let addressPill = AddressPillView()
    /// (2026-12-10) Developer mode: the port and the quick actions under the pill (hidden on other pages).
    let devModeBar = DevModeBarView()
    let favoritesGrid = FavoritesGridView()
    /// (Managing things) Holds the keyboard while the keys act on a row.
    private(set) lazy var keyboard = SidebarKeyboard(sidebar: self)
    /// (M6) One button per enabled extension of the window's profile; hidden when there are none.
    let extensionsToolbar = ExtensionsToolbarView()
    /// (Project Spaces, step 2) A project's threads, inbox and coordinator, above Pinned.
    let projectSection = ProjectSectionView()
    let pinnedSection = FlippedView()
    let pinnedHeader = SectionHeaderView(title: "Pinned")
    let newFolderButton = ScribbleIconButton(glyph: .folder, identifier: "aere.newFolderButton", label: "New Folder")
    /// (M6) A new Easel in this Space.
    let newEaselButton = ScribbleIconButton(glyph: .easel, identifier: "aere.newEaselButton", label: "New Sketchbook")
    /// (M16b) Tidy Tabs: the Sort Lines mark beside the Today header (shown when AI is on and enough tabs are there). While the model
    /// works it is replaced by a cancel button and the header says "Tidying…".
    let tidyTabsButton = ScribbleIconButton(glyph: .sortLines, identifier: "aere.tidyTabsButton", label: "Group Today Tabs")
    let tidyCancelButton = ScribbleIconButton(glyph: .close, identifier: "aere.tidyTabsCancel", label: "Stop Grouping")
    let tidyStatusLabel = ScribbleLabels.body("Grouping…", size: 12, swatch: .inkSecondary)
    /// (Ink Threads) While Group Tabs works: threads between the tabs it finds belong together (TidyThreads.swift).
    let tidyThreads = TidyThreadsView()
    let pinnedPlaceholder = ScribbleLabels.body("Pin tabs to keep them here.", size: 11.5)
    let todaySection = FlippedView()
    let devicesSection = DeviceTabsView()
    let todayHeader = SectionHeaderView(title: "Today")
    let newTabButton = NewTabRowButton()
    let scrollView = NSScrollView()
    let listView = FlippedView()
    let spaceSwitcher = NSView()
    let newSpaceButton = ScribbleIconButton(glyph: .plus, identifier: "aere.newSpaceButton", label: "New Space")
    /// (2026-12-14 Library drawer) The footer's Library button (`aere.sidebar.libraryButton`, a shelf mark), always
    /// shown left of the +: it opens and closes the Library drawer. It wears this window's download activity (the red
    /// progress ring while a download runs, the red dot for a finished one not yet seen; `DownloadsActivityButton`), and
    /// a download's flying slip lands on it.
    let libraryButton = DownloadsActivityButton()
    /// (2026-12-11) Opens / closes this window's Agent pane (as ⇧⌘A). Hidden in private windows.
    let agentButton = AgentPaneButton()
    /// Page tools over the right end of the address pill.
    let readerModeButton = ScribbleIconButton(glyph: .reader, identifier: "aere.readerModeButton", label: "Reader")
    let sitePermissionsButton = ScribbleIconButton(glyph: .sliders, identifier: "aere.sitePermissionsButton",
                                                   label: "Site Settings")
    // (2026-12-09, owner: "far too many buttons") Clip to Easel and Boost This Site left the pill: they are in the
    // page's and the tab row's right-click menus and the Command Bar. Reader shows only when the page has one.
    private var readerAvailable = false
    /// (M12d) Shown only when the page is in another language than yours (or is translated).
    let translateButton = ScribbleIconButton(glyph: .translate, identifier: "aere.translateButton", label: "Translate Page")
    /// (M16c) Summarise Page. Shown only while AI and the Summarise switch are on, never in a private window.
    let aiButton = ScribbleIconButton(glyph: .sparkle, identifier: "aere.aiButton", label: "Summarise Page")
    private var translateOffered = false
    private var aiOffered = false
    /// (2026-12-13) In a private window the footer says so, where the profile pill used to (it read "Incognito", now "Private").
    let incognitoTag = ScribbleLabels.body("Private", size: 12, swatch: .inkSecondary)
    /// The mini-player (M5); hidden unless a tab you aren't looking at has media.
    let mediaControls = MediaControlsView()
    /// (2026-12-10) Aere's update card above the footer (and below the mini-player); hidden unless an update is on its way.
    let updateCard = UpdateCardView()
    private(set) var spaceDots: [SpaceDotButton] = []
    private(set) var rows: [TabRowView] = []
    /// (#1023) The tab rows of the Space just left, out of the window but still bound to their tabs, so switching
    /// back reuses them instead of building every row again. Only until the next `apply`: one that doesn't switch
    /// Spaces (any change to the sidebar) drops them, so a closed tab's handle is never kept.
    private var parkedRows: [ObjectIdentifier: TabRowView] = [:]
    private(set) var pinnedRows: [NSView] = []
    /// Today's rows in order: tab rows and Easel rows.
    private(set) var todayRows: [NSView] = []
    /// (Settings) Whether the New Easel glyph shows beside Today ("Show New Easel button in the sidebar").
    var showsEaselButton = true {
        didSet {
            guard showsEaselButton != oldValue else { return }
            newEaselButton.isHidden = content.isIncognito || !showsEaselButton || isAcross
            needsLayout = true
        }
    }
    private(set) var content = SidebarContent()
    /// (Split staples) One card per split's run of rows, by `SidebarStaple.key` (SplitStaples.swift).
    var stapleViews: [String: SplitStapleView] = [:]
    var stapleRun: AereMotion.Run?

    // (M9) Drag and drop (SidebarDragAndDrop.swift).
    /// Whether an item may be dropped on a target (Workspace rules); set by the window.
    var canDrop: ((UUID, SidebarDropTarget) -> Bool)?
    /// Performs a drop; returns false if it was refused.
    var onDrop: ((UUID, SidebarDropTarget) -> Bool)?
    /// (2026-12-10) A shared-Space file (.html / .htm) dropped on the sidebar: the window reads it and previews it.
    var onDropSharedSpaceFile: ((URL) -> Bool)?
    /// (Project Spaces, Front door) A folder dropped from Finder: on a Space's dot (its id) or anywhere else (nil).
    var onDropProjectFolder: ((URL, UUID?) -> Bool)?
    /// (Review) Whether a dropped folder can become a project here (not in a private window, Agents on).
    var acceptsProjectFolders: () -> Bool = { true }
    /// (Play-test) The Space that already is the project of a folder, in the profile of the dot under the drag (nil:
    /// the window's own), so a drop there goes to it.
    var projectSpaceName: (URL, UUID?) -> String? = { _, _ in nil }
    /// `projectSpaceName` answers for the drag in progress, by the dot under it (nil: the list); "" when none.
    var projectDragNames: [UUID?: String] = [:]
    /// The dragged folder's shown name, read once per drag.
    var projectDragFolderName: String?
    /// The folder the drag in progress carries, looked up once per drag (nil inside: none).
    var projectDragFolder: URL??
    /// (Front door) "Drop to make <folder> a project", shown while a folder is dragged over the sidebar.
    let projectDropHint = ProjectDropHint()
    let dropIndicator = SidebarDropIndicatorView()
    /// (#470) The next Space's look, laid over this sidebar's background while it slides in (its opacity is the blend).
    private(set) var lookOverlay: SpaceLookOverlayView?
    /// (#470) False for the preview of the next Space during a swipe: only its rows and controls draw, over the
    /// real sidebar's background (which the colour blend is painting).
    var drawsBackdrop = true {
        didSet { if drawsBackdrop != oldValue { needsDisplay = true } }
    }
    var press: SidebarPress?
    var dragState: SidebarDragState?
    /// (M15a) A drag of this sidebar's item that leaves it, tracked in-process (the XCTest host): the window routes
    /// the point to the page card (Split View drop zones) or another window's sidebar, and drops there when `drop`
    /// is true. A nil point clears whatever it showed. Returns whether a drop there is (or was) accepted.
    var dragElsewhere: ((_ itemID: UUID, _ windowPoint: NSPoint?, _ drop: Bool) -> Bool)?
    /// (M15a) A drag from this sidebar started (the item) or ended (nil): the window arms its page card's drop zone.
    var onDragActivity: ((UUID?) -> Void)?
    /// (M15a) What a dragged item carries to other apps: its page's URL and title (nil = only the item id).
    var dragPayload: ((UUID) -> (url: URL, title: String, profile: TabProfile?)?)?

    static let defaultWidth: CGFloat = SidebarWidth.default
    /// (2026-12-13) One row (it was two: the profile pill and tools, then the logo and the Spaces).
    static let footerHeight: CGFloat = 40

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.sidebar")
        setAccessibilityIdentifier("aere.sidebar")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sidebar")

        for (section, id, label) in [(pinnedSection, "aere.pinnedSection", "Pinned"), (todaySection, "aere.todaySection", "Today")] {
            ScribbleLabels.identify(section, id, label: label)
            section.setAccessibilityElement(true)
            section.setAccessibilityRole(.group)
        }

        newTabButton.target = self
        newTabButton.action = #selector(newTabClicked)
        newFolderButton.target = self
        newFolderButton.action = #selector(newFolderClicked)
        newFolderButton.toolTip = "New Folder"
        newEaselButton.target = self
        newEaselButton.action = #selector(newEaselClicked)
        tidyTabsButton.target = self
        tidyTabsButton.action = #selector(tidyClicked)
        tidyTabsButton.toolTip = "Group Today Tabs into folders"
        tidyTabsButton.isHidden = true
        tidyCancelButton.target = self
        tidyCancelButton.action = #selector(tidyCancelClicked)
        tidyCancelButton.toolTip = "Stop tidying"
        tidyCancelButton.isHidden = true
        ScribbleLabels.identify(tidyStatusLabel, "aere.tidyTabsStatus", label: "Group Tabs status")
        tidyStatusLabel.isHidden = true
        newSpaceButton.target = self
        newSpaceButton.action = #selector(newSpaceClicked)
        newSpaceButton.toolTip = "New Space, Profiles, Archived Tabs, Downloads"
        libraryButton.target = self
        libraryButton.action = #selector(libraryClicked)
        libraryButton.glyphColor = .inkSecondary
        agentButton.target = self
        agentButton.action = #selector(agentClicked)
        readerModeButton.target = self
        readerModeButton.action = #selector(readerClicked)
        readerModeButton.toolTip = "Reader (⇧⌘R)"
        readerModeButton.isEnabled = false
        readerModeButton.isHidden = true
        sitePermissionsButton.target = self
        sitePermissionsButton.action = #selector(siteSettingsClicked)
        sitePermissionsButton.isEnabled = false
        translateButton.target = self
        translateButton.action = #selector(translateClicked)
        translateButton.isHidden = true
        translateButton.setAccessibilityValue("hidden")
        aiButton.target = self
        aiButton.action = #selector(aiClicked)
        aiButton.isHidden = true
        aiButton.toolTip = "Summarise Page (⌥⌘S)"
        aiButton.setAccessibilityValue("hidden")
        addressPill.trailingInset = 25
        addressPill.onToolsVisibilityChange = { [weak self] mode in self?.setPageToolsVisible(mode) }
        ScribbleLabels.identify(incognitoTag, "aere.incognitoTag", label: "Private window")
        incognitoTag.isHidden = true
        favoritesGrid.onSelect = { [weak self] id in self?.onSelectTab?(id) }
        favoritesGrid.onToggleMute = { [weak self] id in self?.onToggleMute?(id) }
        favoritesGrid.onHover = { [weak self] tile in self?.onFavoriteHover?(tile) }
        favoritesGrid.menuProvider = { [weak self] id in self?.menuProvider?(.item(id)) }
        extensionsToolbar.menuProvider = { [weak self] id in self?.menuProvider?(.extensionAction(id)) }

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = listView
        scrollView.contentView.drawsBackground = false

        ScribbleLabels.identify(spaceSwitcher, "aere.spaceSwitcher", label: "Spaces")
        spaceSwitcher.setAccessibilityElement(true)
        spaceSwitcher.setAccessibilityRole(.group)

        [pinnedHeader, newFolderButton, pinnedPlaceholder].forEach(pinnedSection.addSubview)
        [todayHeader, newEaselButton, tidyTabsButton, tidyCancelButton, tidyStatusLabel, newTabButton, tidyThreads].forEach(todaySection.addSubview)
        tidyThreads.sidebar = self
        [projectSection, pinnedSection, todaySection, devicesSection].forEach(listView.addSubview)
        projectSection.isHidden = true
        extensionsToolbar.isHidden = true
        [addressPill, devModeBar, readerModeButton, sitePermissionsButton, translateButton, aiButton, extensionsToolbar, favoritesGrid, scrollView, incognitoTag,
         libraryButton, agentButton, spaceSwitcher, newSpaceButton, mediaControls, updateCard]
            .forEach(addSubview)
        addSubview(keyboard)
        mediaControls.isHidden = true
        addSubview(dropIndicator)
        projectDropHint.isHidden = true
        addSubview(projectDropHint)
        registerForDraggedTypes([.aereSidebarItem, .fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { !isFloating && drawsBackdrop && !isAcross }

    // (Tabs on top, SidebarView+Top.swift)
    /// It lies in two lines across the top of the window instead of standing at its side.
    var isAcross = false { didSet { if isAcross != oldValue { arrange() } } }
    private(set) lazy var top = TopTabsParts(sidebar: self)
    /// Where the header ends in the first line, and the room between its buttons for the Spaces (sidebar coordinates).
    var acrossHeader: (maxX: CGFloat, dots: CGRect) = (0, .zero) { didSet { if acrossHeader != oldValue { needsLayout = true } } }
    /// Where the tabs are, on a right-click where there is nothing.
    var placeMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = superview?.convert(event.locationInWindow, from: nil) ?? .zero
        var view = hitTest(point)
        // (Buttons and fields have no menu of their own here, and none of this one.)
        while let at = view, at !== self {
            if at is NSControl || at is AddressPillView { return nil }
            view = at.superview
        }
        return placeMenu?()
    }
    /// Opens a card below one of its views (the window).
    var onHang: ((OverlayCardView, NSView) -> Void)?
    /// What a folder holds and everything that is open, for the cards of the top (the window).
    var folderRows: ((UUID) -> [SidebarContent.PinnedRow])?
    var allRows: (() -> (today: [SidebarContent.PinnedRow], pinned: [SidebarContent.PinnedRow]))?

    /// (M13a) The collapsed sidebar: it floats over the page card as a card of its own (rounded; the root view draws
    /// its checker shadow and, above it and anything sliding in it, its ink outline: `FloatingSidebarOutlineView`).
    var isFloating = false {
        didSet { if isFloating != oldValue { needsDisplay = true } }
    }

    /// (2026-12-18) How far the sidebar is from where it rests (a floating slide or the collapse moving it past the
    /// window's edge). The backdrop is painted as if it were at rest: moving a view doesn't repaint it, so a paint
    /// made mid-move (a Space colour fade, an appearance change) is what shows once it lands. Painted against the
    /// window where it was, the part past the window's edge was left unpainted and stayed see-through after landing
    /// (the page and the checker shadow showed through a band down the sidebar's side).
    var backdropShift: CGSize = .zero

    static let floatingRadius: CGFloat = 14

    /// The floating card's outline (sidebar coordinates).
    var floatingFace: CGRect { bounds.insetBy(dx: 1, dy: 1) }

    /// Paints its own paper (phase-matched to the window's) so it is opaque on its own — snapshots and
    /// accessibility captures of just the sidebar show the real background.
    override func draw(_ dirtyRect: NSRect) {
        // (Across the top it lies on the window's own paper, over the page card's edge.)
        guard drawsBackdrop, !isAcross || isFloating, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let scale = window?.backingScaleFactor ?? 2
        let seed = AereTheme.seed(for: "floatingSidebar")
        if isFloating {
            ctx.saveGState()
            ctx.addPath(ScribblePen.roughRoundedRect(floatingFace, radius: Self.floatingRadius, seed: seed, wobble: 0.5,
                                                     outline: false, anchored: true).cgPath)
            ctx.clip()
        }
        // The window's canvas and the paper's phase as they are with the sidebar at rest (`backdropShift`).
        let shift = backdropShift
        let canvas = (superview.map { convert($0.bounds, from: $0) } ?? bounds).offsetBy(dx: shift.width, dy: shift.height)
        let restingOrigin = superview.map { convert(NSPoint.zero, to: $0) } ?? frame.origin
        let phase = NSPoint(x: restingOrigin.x - shift.width, y: restingOrigin.y - shift.height)
        if let spaceColor {
            // The window's blend, laid out over the root view so it joins the frame around the sidebar. The
            // sidebar's own appearance already follows the colour's mode.
            SpaceBackdrop.fill(ctx, rect: dirtyRect, canvas: canvas, color: spaceColor, dark: dark, scale: scale)
        } else {
            ScribbleTexture.fillPaper(ctx, rect: dirtyRect, dark: dark, scale: scale, phase: phase)
        }
        if let fade = colorFade, fade.alpha > 0 {
            let systemDark = AereTheme.Swatch.isDark(superview?.effectiveAppearance ?? effectiveAppearance)
            SpaceBackdrop.fade(ctx, alpha: fade.alpha) {
                SpaceBackdrop.paint(ctx, look: fade.look, rect: dirtyRect, canvas: canvas, systemDark: systemDark,
                                    scale: scale, phase: phase)
            }
        }
        if isFloating { ctx.restoreGState() }
    }

    /// (2026-12-18) The floating card's ink outline (the root view's `FloatingSidebarOutlineView` strokes it above the
    /// sidebar and a Space slide's preview, so nothing sliding across the card's edge covers it).
    static func strokeFloatingOutline(_ ctx: CGContext, in bounds: CGRect, dark: Bool) {
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: floatingRadius,
                                                 seed: AereTheme.seed(for: "floatingSidebar"), wobble: 0.5,
                                                 outline: true, anchored: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line * 0.85)
        ctx.strokePath()
    }

    /// (2026-12-18) What a Space slide may show of a floating sidebar (and of the next Space's preview over it): the
    /// card up to the outer edge of its ink, so the next Space's look and the rows crossing the edge stay inside the
    /// outline instead of filling its rounded corners and the sliver outside its line. The hand-drawn card is not
    /// symmetric (each corner has its own radius, the line bows in and out) and whether a mask layer's y runs down or up
    /// in a flipped view's layer is AppKit's business, so the mask is that shape AND its upside-down twin: never past the
    /// ink either way up, and never further in than the ink's inner edge (the twin differs by under the line's width).
    static func floatingSlideMask(in bounds: CGRect) -> CGPath {
        let seed = AereTheme.seed(for: "floatingSidebar")
        let face = bounds.insetBy(dx: 1, dy: 1)
        let fill = ScribblePen.roughRoundedRect(face, radius: floatingRadius, seed: seed, wobble: 0.5, outline: false,
                                                anchored: true).cgPath
        let line = ScribblePen.roughRoundedRect(face, radius: floatingRadius, seed: seed, wobble: 0.5, outline: true,
                                                anchored: true).cgPath
            .copy(strokingWithWidth: AereTheme.line * 0.85, lineCap: .round, lineJoin: .round, miterLimit: 2)
        let card = fill.union(line)
        var flip = CGAffineTransform(translationX: 0, y: bounds.minY + bounds.maxY).scaledBy(x: 1, y: -1)
        guard let twin = card.copy(using: &flip) else { return card }
        return card.intersection(twin)
    }

    /// The last slide mask's size and path (made once per size: a few path operations).
    private static var slideMaskCache: (size: CGSize, path: CGPath)?

    private static func cachedSlideMask(for size: CGSize) -> CGPath {
        if let cache = slideMaskCache, cache.size == size { return cache.path }
        let path = floatingSlideMask(in: CGRect(origin: .zero, size: size))
        slideMaskCache = (size, path)
        return path
    }

    /// (2026-12-18) A Space slide moves the contents: they are clipped to the sidebar (and, floating, to its card).
    func setSlideClipping(_ on: Bool) {
        if clipsToBounds != on { clipsToBounds = on }
        if on, isFloating { wantsLayer = true }
        Self.applySlideMask(to: self, on: on && isFloating)
    }

    /// Puts the floating card's slide mask on `view`'s layer (or takes it off), without implicit animation.
    static func applySlideMask(to view: NSView, on: Bool) {
        guard let layer = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard on else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        mask.frame = view.bounds
        mask.path = cachedSlideMask(for: view.bounds.size)
        if layer.mask !== mask { layer.mask = mask }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        // A size change mid-slide (a width set in another window) keeps the mask on the card.
        if changed, layer?.mask != nil { Self.applySlideMask(to: self, on: true) }
    }

    // MARK: Swipe between Spaces (M13a)

    /// How far the sidebar's contents follow a two-finger swipe or a slide (points; negative = left). The background
    /// stays put. (#470) Moving the contents shifts the frames of the direct subviews by the change; nothing is
    /// laid out (the whole sidebar's layout per scroll event was the old cost).
    var swipeOffset: CGFloat = 0 {
        didSet {
            guard swipeOffset != oldValue else { return }
            let delta = swipeOffset - oldValue
            for view in shiftedSubviews { view.frame.origin.x += delta }
        }
    }

    /// The subviews that follow `swipeOffset` (everything but the drop indicator and the look overlay).
    private var shiftedSubviews: [NSView] {
        isAcross ? top.spaceParts : subviews.filter { $0 !== dropIndicator && $0 !== lookOverlay }
    }

    /// (Tabs on top) What a Space slide moves goes out as the next Space's comes in: both have the line's whole width.
    var swipeFade: CGFloat = 0 {
        didSet { if swipeFade != oldValue { top.spaceParts.forEach { $0.alphaValue = 1 - swipeFade } } }
    }

    /// How far a whole Space slide moves it.
    var slideWidth: CGFloat { isAcross ? TopTabs.slideWidth : bounds.width }

    /// What a Space's look covers.
    var lookBounds: NSRect {
        isAcross && !isFloating ? NSRect(x: 0, y: 0, width: bounds.width, height: TopTabs.bandHeight) : bounds
    }

    /// (#470) Puts `overlay` (or nothing) under every other subview.
    func setLookOverlay(_ overlay: SpaceLookOverlayView?) {
        lookOverlay?.removeFromSuperview()
        lookOverlay = overlay
        guard let overlay else { return }
        overlay.frame = lookBounds
        addSubview(overlay, positioned: .below, relativeTo: subviews.first)
    }

    /// (#470) Ends this view as the next Space's preview: its rows stop observing their tabs.
    func tearDownPreview() {
        rows.forEach { $0.invalidate() }
        addressPill.bind(to: nil)
    }

    /// Whether `scrollView` can scroll vertically in the direction of `deltaY` (> 0 = up toward top, < 0 = down toward
    /// bottom). Returns false when the document does not vertically overflow (`docHeight <= visibleHeight + 1`) or is
    /// already pinned at the vertical boundary in `deltaY`'s direction.
    func canScrollVertically(deltaY: CGFloat) -> Bool {
        guard !isAcross else { return false }
        guard let doc = scrollView.documentView else { return false }
        let visible = scrollView.contentView.bounds
        let maxY = max(0, doc.frame.height - visible.height)
        guard maxY > 1 else { return false }
        if deltaY > 0 { return visible.origin.y > 0.5 }
        if deltaY < 0 { return visible.origin.y < maxY - 0.5 }
        return false
    }

    /// Clamps `scrollView`'s clip origin cleanly within valid vertical bounds (and `x = 0`) when a Space swipe claims
    /// after undecided events may have nudged it.
    func clampScrollPositionIfNeeded() {
        guard !isAcross, let doc = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        let clampedY = min(max(0, origin.y), maxY)
        if origin.x != 0 || origin.y != clampedY {
            origin.x = 0
            origin.y = clampedY
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// (Space colour) The current Space's custom colour blend; nil = paper.
    var spaceColor: SpaceColor? {
        didSet { if spaceColor != oldValue { needsDisplay = true } }
    }

    /// (M15a) The previous Space look fading out over this one (BrowserRootView.showSpaceLook).
    var colorFade: (look: SpaceLook, alpha: CGFloat)? {
        didSet {
            // (#1021) Paper fading over paper (two looks without a colour, no colour of its own) paints the same
            // pixels: no repaint.
            func paintsColor(_ fade: (look: SpaceLook, alpha: CGFloat)?) -> Bool { fade.map { $0.look.color != nil && $0.alpha > 0 } ?? false }
            if spaceColor != nil || paintsColor(colorFade) || paintsColor(oldValue) { needsDisplay = true }
        }
    }

    // MARK: Content

    func apply(_ content: SidebarContent) {
        // (#487) Where every row is now, to slide the survivors from there once the list is laid out again.
        let before = rowPositions()
        let staplesBefore = stapleSnapshots()
        let sameSpace = !before.isEmpty && self.content.currentSpaceID == content.currentSpaceID
        // (A Space without tabs has no rows, and may have projects and chats.)
        let keepsChats = sameSpace || (self.content.project?.side == .agents && self.content.currentSpaceID == content.currentSpaceID)
        // (#1023) A Space switch keeps the rows it takes away (see `parkedRows`); any other change drops them.
        // Not when the Space left is gone (deleted with its tabs).
        let leavesSpace = self.content.currentSpaceID.map { old in
            old != content.currentSpaceID && content.spaces.contains { $0.id == old }
        } ?? false
        let side = isAcross ? nil : sideLeaving(for: content)
        let place = isAcross ? nil : listPlace(for: content), scrolled = scrollView.contentView.bounds.minY
        let across = isAcross ? top.willApply(content, sameSpace: sameSpace) : nil
        self.content = content
        favoritesGrid.setTiles(content.favorites, selectedID: content.selectedID, settles: sameSpace && settlesChanges)
        projectSection.apply(content.project, settles: keepsChats && settlesChanges)
        agentButton.show(content.project?.agents ?? .init())

        // Rows are reused by tab identity, so their ObservationLoops survive unrelated changes.
        var existingTabs: [ObjectIdentifier: TabRowView] = [:]
        for row in rows { existingTabs[ObjectIdentifier(row.tab)] = row }
        let parked = parkedRows
        parkedRows = [:]
        var existingFolders: [UUID: FolderRowView] = [:]
        for case let folder as FolderRowView in pinnedRows + todayRows { existingFolders[folder.itemID] = folder }
        var existingEasels: [UUID: EaselRowView] = [:]
        for case let easel as EaselRowView in pinnedRows + todayRows { existingEasels[easel.itemID] = easel }
        var existingNotes: [UUID: NoteRowView] = [:]
        for case let note as NoteRowView in pinnedRows + todayRows { existingNotes[note.itemID] = note }
        var existingChats: [UUID: AgentChatRowView] = [:]
        for case let chat as AgentChatRowView in pinnedRows + todayRows { existingChats[chat.itemID] = chat }
        let existingLearn = todayRows.lazy.compactMap { $0 as? LearnRowView }.first
        var used = Set<ObjectIdentifier>()

        func tabRow(_ tab: BrowserTabHandle, depth: Int, homeURL: URL? = nil, liveUnread: Bool = false) -> TabRowView {
            let key = ObjectIdentifier(tab)
            let row = existingTabs[key] ?? parked[key].map { row in row.refreshForReuse(); return row } ?? makeRow(for: tab)
            used.insert(ObjectIdentifier(row))
            row.depth = depth
            row.homeURL = homeURL
            row.isLiveUnread = liveUnread
            row.isSelected = tab.id == content.selectedID
            row.isInSplit = content.splitIDs.contains(tab.id) && tab.id != content.selectedID
            return row
        }

        var newPinned: [NSView] = []
        for entry in content.pinned {
            switch entry.kind {
            case .tab(let tab):
                newPinned.append(tabRow(tab, depth: entry.depth, homeURL: entry.homeURL, liveUnread: entry.liveUnread))
            case .folder(let name, let isExpanded):
                let folder = existingFolders.removeValue(forKey: entry.id) ?? makeFolderRow(entry.id)
                folder.configure(name: name, isExpanded: isExpanded, depth: entry.depth, live: entry.live)
                used.insert(ObjectIdentifier(folder))
                newPinned.append(folder)
            case .easel(let name):
                let easel = existingEasels.removeValue(forKey: entry.id) ?? makeEaselRow(entry.id)
                easel.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: true)
                used.insert(ObjectIdentifier(easel))
                newPinned.append(easel)
            case .note(let name):
                let note = existingNotes.removeValue(forKey: entry.id) ?? makeNoteRow(entry.id)
                note.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: true)
                used.insert(ObjectIdentifier(note))
                newPinned.append(note)
            case .agentChat(let name):
                let chat = existingChats.removeValue(forKey: entry.id) ?? makeAgentChatRow(entry.id)
                chat.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: true)
                used.insert(ObjectIdentifier(chat))
                newPinned.append(chat)
            case .learn: break  // only ever in Today
            }
        }
        var newToday: [NSView] = []
        for entry in content.today {
            switch entry.kind {
            case .tab(let tab):
                newToday.append(tabRow(tab, depth: entry.depth))
            case .easel(let name):
                let easel = existingEasels.removeValue(forKey: entry.id) ?? makeEaselRow(entry.id)
                easel.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: false)
                used.insert(ObjectIdentifier(easel))
                newToday.append(easel)
            case .note(let name):
                let note = existingNotes.removeValue(forKey: entry.id) ?? makeNoteRow(entry.id)
                note.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: false)
                used.insert(ObjectIdentifier(note))
                newToday.append(note)
            case .agentChat(let name):
                let chat = existingChats.removeValue(forKey: entry.id) ?? makeAgentChatRow(entry.id)
                chat.configure(name: name, depth: entry.depth, isSelected: entry.id == content.selectedID, isPinned: false)
                used.insert(ObjectIdentifier(chat))
                newToday.append(chat)
            case .learn:
                let learn = existingLearn ?? makeLearnRow(entry.id)
                learn.configure(name: "Learn Aere", depth: 0, isSelected: entry.id == content.selectedID, isPinned: false)
                used.insert(ObjectIdentifier(learn))
                newToday.append(learn)
            case .folder(let name, let isExpanded):
                let folder = existingFolders.removeValue(forKey: entry.id) ?? makeFolderRow(entry.id)
                folder.isVirtual = entry.isVirtual
                folder.configure(name: name, isExpanded: isExpanded, depth: entry.depth, detail: entry.detail)
                used.insert(ObjectIdentifier(folder))
                newToday.append(folder)
            }
        }

        let goneRows = sameSpace && side == nil && !isAcross
            ? ghosts(of: (pinnedRows + todayRows).filter { !used.contains(ObjectIdentifier($0)) }) : []
        let pointer = window?.mouseLocationOutsideOfEventStream
        for row in rows where !used.contains(ObjectIdentifier(row)) {
            // (#1023) Parked: still bound to its tab, out of the window. Never the row under the pointer (its hover
            // and its close button's would be stale when it comes back).
            let underPointer = pointer.map { row.window != nil && row.bounds.contains(row.convert($0, from: nil)) } ?? false
            if leavesSpace && !underPointer {
                parkedRows[ObjectIdentifier(row.tab)] = row
            } else {
                row.invalidate()
            }
            row.removeFromSuperview()
        }
        for row in parked.values where !used.contains(ObjectIdentifier(row)) { row.invalidate() }
        for view in pinnedRows + todayRows where !used.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        pinnedRows = newPinned
        todayRows = newToday
        rows = (newPinned + newToday).compactMap { $0 as? TabRowView }
        for view in newPinned where view.superview !== pinnedSection { pinnedSection.addSubview(view) }
        for row in newToday where row.superview !== todaySection { todaySection.addSubview(row) }
        pinnedPlaceholder.isHidden = !content.pinned.isEmpty || isAcross
        if isAcross { top.dressRows() }
        let goneStaples = syncStapleViews()
        devicesSection.apply(content.devices, settles: sameSpace && settlesChanges && !hidesTabSections)

        setSpaces(content.spaces, current: content.currentSpaceID, settles: sameSpace && settlesChanges)
        incognitoTag.isHidden = !content.isIncognito || content.isPractice
        agentButton.isHidden = content.isIncognito
        newSpaceButton.isHidden = content.isIncognito
        newFolderButton.isEnabled = true
        newEaselButton.isHidden = content.isIncognito || !showsEaselButton || isAcross
        needsLayout = true
        if let across {
            goneStaples.forEach { $0.removeFromSuperview() }
            top.didApply(across)
            keyboard.rowsDidChange()
            return
        }
        layoutSubtreeIfNeeded()
        let cut = projectSection.takeCutAbove()
        if let place { scrollList(to: place) } else if keepsChats, side == nil {
            if cut > 0 { scrollList(to: scrolled - cut) }
            if hidesTabSections { settleList(from: scrolled - cut) }
        }
        if let side { settleSide(side) } else if sameSpace { blendRows(from: before) }
        fadeGoneRows(goneRows)
        keepTidyThreadsOnTop()
        tidyThreads.sidebarDidApply()
        keyboard.rowsDidChange()
        animateStaples(from: staplesBefore, gone: goneStaples, animated: sameSpace)
        let selectedEasel = (pinnedRows + todayRows).first {
            ($0 as? GlyphItemRowView)?.isSelected == true
        }
        // (Not on the Agents side: the tab rows are hidden there, and the chats would jump to where one was.)
        if !hidesTabSections, let selected = rows.first(where: \.isSelected) ?? selectedEasel {
            listView.scrollToVisible(selected.convert(selected.bounds, to: listView))
        }
    }

    /// (Sync) Only what the other devices have open changed, or how much of it shows: the list stays where it is.
    func apply(devices: [SidebarDevice]) {
        guard devices != content.devices else { return }
        content.devices = devices
        if isAcross {
            devicesSection.apply(devices, settles: settlesChanges && devicesSection.window != nil)
            needsLayout = true
            top.contentDidChange()
            return
        }
        let scrolled = scrollView.contentView.bounds.minY
        let cut = devicesSection.apply(devices, settles: settlesChanges && !hidesTabSections)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if cut > 0 { scrollList(to: scrolled - cut) }
        if !hidesTabSections { settleList(from: scrolled - cut) }
    }

    /// Where Tabs and Agents were scrolled to in the Space shown.
    private var listPlaces: [ProjectSide: CGFloat] = [:]

    /// Keeps where the list is when `next` shows its other side; where that side was left (nil: the list stays put).
    private func listPlace(for next: SidebarContent) -> CGFloat? {
        guard content.currentSpaceID == next.currentSpaceID else {
            listPlaces = [:]
            return next.project?.side == .agents ? 0 : nil  // its chats from the top, as the slide's preview shows them
        }
        guard let old = content.project?.side, let new = next.project?.side, old != new else { return nil }
        listPlaces[old] = scrollView.contentView.bounds.minY
        return listPlaces[new] ?? 0
    }

    private func scrollList(to place: CGFloat) {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: min(max(0, place), max(0, listView.frame.height - clip.bounds.height))))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Fewer rows than before, and the list was near its end: it has moved down by what isn't there any more, and settles there.
    private func settleList(from scrolled: CGFloat) {
        let moved = scrollView.contentView.bounds.minY - scrolled
        guard settlesChanges, moved < -0.5 else { return }
        let place = InkSettle.place(of: listView)
        guard let run = InkSettle(in: self) else { return }
        run.take(over: listMotion)
        run.glide(listView, by: CGVector(dx: 0, dy: moved + place.shift.dy), speed: place.speed)
        listMotion = run
        run.start()
    }

    private func setSpaces(_ spaces: [SidebarContent.SpaceEntry], current: UUID?, settles: Bool) {
        if spaceDots.map(\.entry) != spaces {
            // (A Space made or deleted: the others make room. Before a first layout there is nothing to move.)
            let moving = settles ? InkPlaces(spaceDots.map { ($0.entry.id, $0) }, in: spaceSwitcher, next: spaces.map(\.id), earlier: dotMotion) : nil
            defer {
                // (Tabs on top) The header makes room for the dots, and the window places the header.
                let placer: NSView = isAcross ? superview ?? self : self
                if isAcross { placer.needsLayout = true }
                if let moving {
                    needsLayout = true
                    placer.layoutSubtreeIfNeeded()
                    dotMotion = moving.settle(spaceDots.map { ($0.entry.id, $0) }, rise: .zero)
                }
            }
            spaceDots.forEach { $0.removeFromSuperview() }
            spaceDots = spaces.map { entry in
                let dot = SpaceDotButton(entry: entry)
                dot.target = self
                dot.action = #selector(spaceClicked(_:))
                dot.menuProvider = { [weak self] in self?.menuProvider?(.space(entry.id)) }
                spaceSwitcher.addSubview(dot)
                return dot
            }
        }
        for dot in spaceDots { dot.isCurrent = dot.entry.id == current }
    }

    func makeRow(for tab: BrowserTabHandle) -> TabRowView {
        let row = TabRowView(tab: tab)
        let id = tab.id
        row.onSelect = { [weak self] in self?.onSelectTab?(id) }
        row.onClose = { [weak self] in self?.onCloseTab?(id) }
        row.onGoHome = { [weak self] in self?.onGoHome?(id) }
        row.onToggleMute = { [weak self] in self?.onToggleMute?(id) }
        row.menuProvider = { [weak self] in self?.menuProvider?(.item(id)) }
        row.keysProvider = { [weak self] in self?.keysProvider?(.item(id)) ?? ItemRowKeys() }
        return row
    }

    func makeFolderRow(_ id: UUID) -> FolderRowView {
        let row = FolderRowView(itemID: id)
        row.onToggle = { [weak self, weak row] in
            // (Tabs on top) Its card hangs below it instead.
            if let row, row.divider != nil { self?.top.openFolder(row) } else { self?.onToggleFolder?(id) }
        }
        // (Review) The Tabs side's "Agent tabs" folder isn't a workspace folder: no rename / delete menu.
        row.menuProvider = { [weak self, weak row] in row?.isVirtual == true ? nil : self?.menuProvider?(.item(id)) }
        row.keysProvider = { [weak self] in self?.keysProvider?(.item(id)) ?? ItemRowKeys() }
        return row
    }

    @objc private func newTabClicked() { onNewTab?() }
    @objc private func newFolderClicked() { onNewFolder?() }
    @objc private func newEaselClicked() { onNewEasel?() }
    @objc private func tidyClicked() { onTidyTabs?() }
    @objc private func tidyCancelClicked() { onCancelTidy?() }

    /// (M16b) What the Today header shows for Tidy Tabs: nothing, the Group Tabs button, or (while the model works) a
    /// cancel button and the working state. (Ink Threads, 2026-12-18) The working state keeps "Today" and turns its red
    /// underline into the ink trail; without motion (Reduce Motion, the XCTest host, off screen) the header gives way to
    /// the "Grouping…" status label as before.
    private(set) var tidyIsWorking = false
    private(set) var tidyIsAvailable = false
    func setTidy(available: Bool, working: Bool) {
        guard available != tidyIsAvailable || working != tidyIsWorking else { return }
        tidyIsAvailable = available
        tidyIsWorking = working
        let inks = working && !isAcross && ToastMotion.plan(for: self).map { !$0.reduced } ?? false
        tidyTabsButton.isHidden = !available || working
        tidyCancelButton.isHidden = !working
        tidyStatusLabel.isHidden = !working || inks || isAcross
        todayHeader.alphaValue = working && !inks ? 0 : 1
        todayHeader.setWorking(inks)
        needsLayout = true
    }

    /// (Ink Threads) The header shows the ink trail now (tests).
    var tidyHeaderIsInking: Bool { todayHeader.isWorking }

    /// (Ink Threads) A grouping went in: the tick beside "Today".
    func playTidyDoneMark() { todayHeader.playDoneMark() }

    /// (Ink Threads) The threads draw over the Today rows (a row added later would otherwise cover them).
    func keepTidyThreadsOnTop() {
        guard !tidyThreads.isHidden, todaySection.subviews.last !== tidyThreads else { return }
        todaySection.addSubview(tidyThreads, positioned: .above, relativeTo: nil)
    }
    /// (M10) Fades the page tools over the address pill in or out (`AddressPillView.onToolsVisibilityChange`).
    /// Hidden tools keep their place, accessibility and shortcuts; only their ink goes. (M12d QA, #144) While the
    /// tools are in their compact form the translate glyph (when offered) stays at the pill's end while the others fade.
    private func setPageToolsVisible(_ mode: AddressPillView.ToolsMode) {
        for tool in [translateButton, aiButton, readerModeButton, sitePermissionsButton] as [NSView] {
            let visible = mode == .all || (mode == .compact && tool === translateButton)
            let alpha: CGFloat = visible ? 1 : 0
            if AereTheme.reduceMotion || AereLaunchOptions.current.isUITesting {
                tool.alphaValue = alpha
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = AereMotion.Timing.pageTools
                    context.timingFunction = AereMotion.Curve.fastStart.timingFunction
                    tool.animator().alphaValue = alpha
                }
            }
        }
    }

    func makeEaselRow(_ id: UUID) -> EaselRowView {
        let row = EaselRowView(itemID: id)
        row.onSelect = { [weak self] in self?.onSelectTab?(id) }
        row.onClose = { [weak self] in self?.onCloseTab?(id) }
        row.menuProvider = { [weak self] in self?.menuProvider?(.item(id)) }
        row.keysProvider = { [weak self] in self?.keysProvider?(.item(id)) ?? ItemRowKeys() }
        return row
    }

    func makeNoteRow(_ id: UUID) -> NoteRowView {
        let row = NoteRowView(itemID: id)
        row.onSelect = { [weak self] in self?.onSelectTab?(id) }
        row.onClose = { [weak self] in self?.onCloseTab?(id) }
        row.menuProvider = { [weak self] in self?.menuProvider?(.item(id)) }
        row.keysProvider = { [weak self] in self?.keysProvider?(.item(id)) ?? ItemRowKeys() }
        return row
    }

    /// (2026-12-12) The agent chat's row (the chat opened as a tab): a click shows it, × closes the chat (opening the pane again goes back to it).
    func makeAgentChatRow(_ id: UUID) -> AgentChatRowView { connected(AgentChatRowView(itemID: id)) }
    func makeLearnRow(_ id: UUID) -> LearnRowView { connected(LearnRowView(itemID: id)) }

    private func connected<Row: WindowTabRowView>(_ row: Row) -> Row {
        let id = row.itemID
        row.menuProvider = { [weak self] in self?.menuProvider?(.item(id)) }
        row.keysProvider = { [weak self] in self?.keysProvider?(.item(id)) ?? ItemRowKeys() }
        row.onSelect = { [weak self] in self?.onSelectTab?(id) }
        row.onClose = { [weak self] in self?.onCloseTab?(id) }
        return row
    }

    /// The row of an item in the lists (nil: in a closed folder, or a favorite, which is a tile).
    func row(for id: UUID) -> SidebarDraggable? {
        (pinnedRows + todayRows).lazy.compactMap { $0 as? SidebarDraggable }.first { $0.dragItemID == id }
    }

    /// The view that stands for it: a row, a favorite's tile, a Space's dot.
    func view(for target: SidebarMenuTarget) -> NSView? {
        switch target {
        case .item(let id): row(for: id) ?? favoritesGrid.tiles.first { $0.dragItemID == id }
        case .space(let id): spaceDots.first { $0.entry.id == id }
        case .extensionAction: nil
        case .project, .chat, .moreChats: projectSection.row(for: target)
        }
    }

    /// As a click on it.
    func press(_ target: SidebarMenuTarget) { _ = view(for: target)?.accessibilityPerformPress() }

    /// (M14) A note's row follows its first line while it is typed (no rebuild of the list).
    func setNoteTitle(_ name: String, for id: UUID) {
        for case let row as NoteRowView in pinnedRows + todayRows where row.itemID == id {
            row.configure(name: name, depth: row.depth, isSelected: row.isSelected, isPinned: row.isPinned)
        }
        for index in content.pinned.indices where content.pinned[index].id == id { content.pinned[index] = .init(id: id, kind: .note(name: name), depth: content.pinned[index].depth) }
        for index in content.today.indices where content.today[index].id == id { content.today[index] = .init(id: id, kind: .note(name: name), depth: 0) }
    }

    @objc private func newSpaceClicked() { onNewSpace?() }
    @objc private func libraryClicked() { onShowLibrary?() }
    @objc private func agentClicked() { onToggleAgentPane?() }
    @objc private func readerClicked() { onReader?() }
    @objc private func siteSettingsClicked() { onSiteSettings?() }
    @objc private func translateClicked() { onTranslate?() }
    @objc private func aiClicked() { onAI?() }

    /// (M16c) Shows the AI glyph (`offered`); the pill keeps room for it only while it shows. Its accessibility value
    /// is "hidden" or "offered".
    func setAIButton(offered: Bool) {
        guard offered != aiOffered else { return }
        if !offered { willHide(aiButton) }
        aiOffered = offered
        aiButton.isHidden = !offered
        aiButton.setAccessibilityValue(offered ? "offered" : "hidden")
        updateToolInsets()
        needsLayout = true
    }

    /// (2026-12-09) The Reader glyph shows only while the page has a readable article (it used to sit there greyed).
    func setReaderAvailable(_ available: Bool) {
        readerModeButton.isEnabled = available
        guard available != readerAvailable else { return }
        if !available { willHide(readerModeButton) }
        readerAvailable = available
        readerModeButton.isHidden = !available
        updateToolInsets()
        needsLayout = true
    }

    /// Room the pill keeps for the glyphs laid over its end: Site Settings, plus Reader, translate and AI when shown.
    private func updateToolInsets() {
        addressPill.trailingInset = 25 + (readerAvailable ? 25 : 0) + (translateOffered ? 25 : 0) + (aiOffered ? 25 : 0)
        // When the host doesn't fit beside all the tools, the translate glyph alone stays at the pill's end.
        addressPill.compactInset = translateOffered ? 25 : 0
    }

    /// (M12d) Shows the translate button when the page can be translated (`offered`), tinted while the page is
    /// translated. The pill keeps room for it only while it shows. Its accessibility value is "hidden",
    /// "offered", "translating" or "translated".
    func setTranslation(offered: Bool, phase: PageTranslationState.Phase) {
        let value = !offered ? "hidden" : phase == .translated ? "translated" : phase == .translating ? "translating" : "offered"
        guard translateButton.accessibilityValue() as? String != value else { return }
        if !offered { willHide(translateButton) }
        translateButton.isHidden = !offered
        translateButton.glyphColor = phase == .translated || phase == .translating ? .accent : .ink
        translateButton.toolTip = phase == .translated ? "Translated — Show Original" : "Translate Page"
        translateButton.setAccessibilityValue(value)
        translateOffered = offered
        updateToolInsets()
        needsLayout = true
    }

    /// (2026-12-10) The pill's developer face and the bar under it. The bar's port badge shows the address's explicit port.
    func setDevMode(active: Bool, url: URL?) {
        addressPill.setDeveloper(active, url: url)
        let port = active ? RemotePages.shared.site(of: url)?.port ?? DevMode.port(of: url) : nil
        devModeBar.portBadge.setPort(port)
        if devModeBar.isHidden == active {
            if !active { willHide(devModeBar) }
            devModeBar.isHidden = !active
            needsLayout = true
        }
        devModeBar.needsLayout = true
    }

    @objc private func spaceClicked(_ sender: SpaceDotButton) {
        if isAcross, sender.isCurrent, spaceDots.contains(where: \.isHidden) { return top.showSpaces(from: sender) }
        onSelectSpace?(sender.entry.id)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        if isAcross { return top.layout() }
        let w = bounds.width, h = bounds.height
        let inset: CGFloat = 12
        let innerWidth = w - inset * 2
        addressPill.frame = NSRect(x: inset, y: headerInset, width: innerWidth, height: 38)
        layoutPageTools()

        let devBarShown = !devModeBar.isHidden
        devModeBar.frame = NSRect(x: inset, y: addressPill.frame.maxY + 4, width: innerWidth, height: DevModeBarView.height)
        let belowPill = devBarShown ? devModeBar.frame.maxY : addressPill.frame.maxY
        let toolbarHeight = extensionsToolbar.height(forWidth: innerWidth - 8)
        extensionsToolbar.frame = NSRect(x: inset + 4, y: belowPill + (toolbarHeight > 0 ? 8 : 0),
                                         width: innerWidth - 8, height: toolbarHeight)
        let gridHeight = favoritesGrid.height(forWidth: innerWidth)
        favoritesGrid.frame = NSRect(x: inset, y: extensionsToolbar.frame.maxY + (gridHeight > 0 ? 12 : 0), width: innerWidth,
                                     height: gridHeight)

        // (2026-12-13) Footer, one row: Agent (or "Incognito"), the Space icons, Library and "+" (2026-12-14: Library is
        // always there; a private window, which has no +, puts it in the +'s place). The Spaces are centred between.
        let footerY = h - Self.footerHeight - 4
        let rowY = footerY + (Self.footerHeight - 30) / 2
        let plusSize: CGFloat = 28
        newSpaceButton.frame = NSRect(x: w - inset - plusSize, y: rowY + 1, width: plusSize, height: plusSize)
        libraryButton.frame = newSpaceButton.isHidden ? newSpaceButton.frame : newSpaceButton.frame.offsetBy(dx: -30, dy: 0)
        agentButton.frame = NSRect(x: inset, y: rowY + 1, width: 34, height: 28)
        let tagSize = incognitoTag.fittingSize
        incognitoTag.frame = NSRect(x: inset + 4, y: rowY + (30 - tagSize.height) / 2, width: tagSize.width,
                                    height: tagSize.height)
        let leading = !agentButton.isHidden ? agentButton.frame.maxX + 4
            : (!incognitoTag.isHidden ? incognitoTag.frame.maxX + 8 : inset)
        let count = CGFloat(max(1, spaceDots.count))
        let trailing = libraryButton.frame.minX - 4
        let available = max(0, trailing - leading)
        let dotSize = max(1, min(30, floor(available / count)))
        let dotsWidth = CGFloat(spaceDots.count) * dotSize
        spaceSwitcher.frame = NSRect(x: leading + max(0, (available - dotsWidth) / 2), y: rowY, width: dotsWidth, height: 30)
        for (index, dot) in spaceDots.enumerated() {
            dot.frame = NSRect(x: CGFloat(index) * dotSize, y: (30 - dotSize) / 2, width: dotSize, height: dotSize)
        }

        let listTop = favoritesGrid.frame.maxY + 14
        var listBottom = footerY - 4
        if !updateCard.isHidden {
            let height = updateCard.height(forWidth: innerWidth)
            updateCard.frame = NSRect(x: inset, y: listBottom - 2 - height, width: innerWidth, height: height)
            listBottom = updateCard.frame.minY - 6
        }
        if !mediaControls.isHidden {
            let mediaHeight = mediaControls.preferredHeight
            mediaControls.frame = NSRect(x: inset, y: listBottom - 2 - mediaHeight, width: innerWidth, height: mediaHeight)
            listBottom = mediaControls.frame.minY - 6
        }
        scrollView.frame = NSRect(x: inset, y: listTop, width: innerWidth, height: max(0, listBottom - listTop))
        layoutList()
        dropIndicator.frame = bounds
        lookOverlay?.frame = lookBounds
        if swipeOffset != 0 {
            for view in shiftedSubviews { view.frame.origin.x += swipeOffset }
        }
        settleChrome()
    }

    /// The page's tools stand on the address pill's end.
    func layoutPageTools() {
        let toolSize: CGFloat = 24
        // (M12d QA, #144) The translate glyph, when offered, takes the end slot: it is the one tool that stays when
        // the others fade, and it doesn't jump when pointing at the pill brings the others back beside it.
        let endSlot = NSRect(x: addressPill.frame.maxX - 8 - toolSize, y: addressPill.frame.midY - toolSize / 2,
                             width: toolSize, height: toolSize)
        translateButton.frame = endSlot
        // (M16c) The AI glyph sits next to the translate glyph (or at the end when there is none).
        let afterTranslate = translateButton.isHidden ? endSlot : endSlot.offsetBy(dx: -(toolSize + 1), dy: 0)
        aiButton.frame = afterTranslate
        sitePermissionsButton.frame = aiButton.isHidden ? afterTranslate : afterTranslate.offsetBy(dx: -(toolSize + 1), dy: 0)
        readerModeButton.frame = sitePermissionsButton.frame.offsetBy(dx: -(toolSize + 1), dy: 0)
    }

    // MARK: Motion (SidebarMotion.swift)

    /// The window's own sidebar: what comes and goes moves (not a Space slide's preview, which shows a Space as it will be).
    var settlesChanges = false
    var lastChrome = Chrome()
    var leavingParts: [(part: NSView, ghost: InkGhostView)] = []
    var chromeMotion: InkSettle?
    var sideMotion: InkSettle?
    private var listMotion: InkSettle?
    var goneMotion: InkSettle?
    var dotMotion: InkSettle?
    /// When the Space shown came in.
    var spaceShownAt: TimeInterval = 0

    // MARK: Row blends (#487)

    private struct RowPositions {
        /// A row's y inside its section as drawn now, and its opacity as drawn now.
        var rows: [ObjectIdentifier: (y: CGFloat, opacity: Float)] = [:]
        /// (#489) Strong, so a row removed by this change cannot free its address for a new row to be mistaken for it.
        var views: [NSView] = []
        var pinnedSectionY: CGFloat = 0
        var todaySectionY: CGFloat = 0
        var devicesSectionY: CGFloat = 0
        var isEmpty: Bool { rows.isEmpty }
    }
    private var rowRun: AereMotion.Run?
    /// Row blends started / finished (tests).
    private(set) var rowBlendsStarted = 0
    private(set) var rowBlendsFinished = 0

    private func rowPositions() -> RowPositions {
        var result = RowPositions()
        // (#489) Where a row IS on screen differs from its frame while it is still sliding from a previous change:
        // the next slide starts from the picture, not from the place the row is about to reach.
        func drawn(_ view: NSView) -> (dy: CGFloat, opacity: Float) {
            guard let layer = view.layer, layer.animationKeys()?.isEmpty == false, let presentation = layer.presentation() else { return (0, 1) }
            return (presentation.transform.m42, presentation.opacity)
        }
        for view in pinnedRows + todayRows {
            let state = drawn(view)
            result.rows[ObjectIdentifier(view)] = (view.frame.minY + state.dy, state.opacity)
            result.views.append(view)
        }
        result.pinnedSectionY = pinnedSection.frame.minY + drawn(pinnedSection).dy
        result.todaySectionY = todaySection.frame.minY + drawn(todaySection).dy
        result.devicesSectionY = devicesSection.frame.minY + drawn(devicesSection).dy
        return result
    }

    /// Rows that stayed slide from where they were to where they are; rows that came in fade in. The model frames
    /// are already final (hit testing, layout and drag and drop never see the animation).
    private func blendRows(from before: RowPositions) {
        guard swipeOffset == 0, var plan = AereMotion.plan(.sidebarRows, window: window) else { return }
        // (Ink Threads) A Group Tabs plan going in: the rows glide into their folders a little slower.
        if let glide = tidyThreads.takeRowBlendDuration(), !plan.reduced, AereMotion.durationOverride == nil {
            plan = AereMotion.Plan(duration: glide, reduced: false)
        }
        var steps: [AereMotion.Step] = []
        func translation(_ dy: CGFloat) -> NSValue { NSValue(caTransform3D: CATransform3DMakeTranslation(0, dy, 0)) }
        if !plan.reduced {
            for (section, y) in [(pinnedSection, before.pinnedSectionY), (todaySection, before.todaySectionY), (devicesSection, before.devicesSectionY)] {
                let delta = y - section.frame.minY
                guard !section.isHidden, abs(delta) > 0.5 else { continue }
                section.wantsLayer = true
                if let layer = section.layer {
                    steps.append(.init(layer: layer, keyPath: "transform", from: translation(delta), to: AereMotion.identityTransform))
                }
            }
        }
        for view in pinnedRows + todayRows {
            if let old = before.rows[ObjectIdentifier(view)] {
                view.wantsLayer = true
                guard let layer = view.layer else { continue }
                // A row still fading in from the change before keeps fading from where it is.
                if old.opacity < 0.99 {
                    steps.append(.init(layer: layer, keyPath: "opacity", from: old.opacity, to: Float(1)))
                }
                let delta = old.y - view.frame.minY
                guard !plan.reduced, abs(delta) > 0.5 else { continue }
                steps.append(.init(layer: layer, keyPath: "transform", from: translation(delta), to: AereMotion.identityTransform))
            } else {
                view.wantsLayer = true
                if let layer = view.layer {
                    steps.append(.init(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1)))
                }
            }
        }
        guard !steps.isEmpty else { return }
        // A change that moves rows lands the one still going (the same layers carry both animations).
        rowRun?.finish()
        rowBlendsStarted += 1
        rowRun = AereMotion.start(.sidebarRows, plan: plan, steps: steps) { [weak self] in
            self?.rowRun = nil
            self?.rowBlendsFinished += 1
        }
    }

    /// (Flip side) True while a project Space shows its Agents side.
    var hidesTabSections: Bool { !isAcross && !projectSection.isHidden && content.project?.side == .agents }

    private func layoutList() {
        let width = scrollView.contentSize.width
        let spacing: CGFloat = 3
        // (Project Spaces, step 2) The project section, when this Space is a project.
        var top: CGFloat = 0
        if !projectSection.isHidden {
            let height = projectSection.layout(width: width)
            projectSection.frame = NSRect(x: 0, y: 0, width: width, height: height)
            top = height + 14
        }
        // (Flip side) A project's Agents side lists only its coordinator and threads: the tabs wait on the Tabs side.
        let showsTabs = !hidesTabSections
        pinnedSection.isHidden = !showsTabs
        todaySection.isHidden = !showsTabs
        devicesSection.isHidden = !showsTabs || content.devices.isEmpty
        stapleViews.values.forEach { $0.isHidden = !showsTabs }
        guard showsTabs else {
            let contentHeight = top + 8
            listView.frame = NSRect(x: 0, y: 0, width: width, height: max(contentHeight, scrollView.contentSize.height))
            scrollView.verticalScrollElasticity = contentHeight > scrollView.contentSize.height + 1 ? .allowed : .none
            return
        }
        // Pinned
        var y: CGFloat = 0
        pinnedHeader.frame = NSRect(x: 2, y: 0, width: width - 32, height: 24)
        newFolderButton.frame = NSRect(x: width - 28, y: -2, width: 26, height: 26)
        y = 28
        if pinnedRows.isEmpty {
            pinnedPlaceholder.frame = NSRect(x: 4, y: y, width: width - 8, height: 18)
            y += 22
        }
        for view in pinnedRows {
            view.frame = NSRect(x: 0, y: y, width: width, height: TabRowView.height)
            y += TabRowView.height + spacing
        }
        pinnedSection.frame = NSRect(x: 0, y: top, width: width, height: y)

        // Today
        let todayTop = pinnedSection.frame.maxY + 14
        let easelRoom: CGFloat = newEaselButton.isHidden ? 0 : 32
        let tidyRoom: CGFloat = tidyTabsButton.isHidden && tidyCancelButton.isHidden ? 0 : 30
        todayHeader.frame = NSRect(x: 2, y: 0, width: width - easelRoom - tidyRoom, height: 24)
        newEaselButton.frame = NSRect(x: width - 28, y: -2, width: 26, height: 26)
        let tidyX = width - easelRoom - 26 - (easelRoom == 0 ? 2 : 4)
        tidyTabsButton.frame = NSRect(x: tidyX, y: -2, width: 26, height: 26)
        tidyCancelButton.frame = tidyTabsButton.frame
        tidyStatusLabel.frame = NSRect(x: 4, y: 3, width: max(0, tidyX - 8), height: 18)
        newTabButton.frame = NSRect(x: 0, y: 30, width: width - AereTheme.compactShadowOffset, height: 32)
        var ty: CGFloat = 66
        for row in todayRows {
            row.frame = NSRect(x: 0, y: ty, width: width, height: TabRowView.height)
            ty += TabRowView.height + spacing + 1
        }
        todaySection.frame = NSRect(x: 0, y: todayTop, width: width, height: ty)
        // Only the margin left of the tab icons (where the threads run), so it never covers a row for VoiceOver.
        tidyThreads.frame = NSRect(x: 0, y: 0, width: min(width, AereMotion.Timing.TidyThreads.marginWidth), height: ty)
        tidyThreads.layoutThreads()
        layoutStaples()
        // (Placed without a device too, so that the first one doesn't come from somewhere else.)
        devicesSection.frame = NSRect(x: 0, y: todaySection.frame.maxY + 10, width: width, height: devicesSection.layout(width: width))
        let contentHeight = (devicesSection.isHidden ? todaySection : devicesSection).frame.maxY + 8
        listView.frame = NSRect(x: 0, y: 0, width: width, height: max(contentHeight, scrollView.contentSize.height))
        scrollView.verticalScrollElasticity = contentHeight > scrollView.contentSize.height + 1 ? .allowed : .none
    }
}

/// A plain flipped container (top-down layout).
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Window header

/// Traffic lights, sidebar toggle and back / forward / reload-stop. Lives over the sidebar's top when it is
/// open, and in a slim strip above the page when the sidebar is collapsed.
final class ChromeHeaderView: NSView {
    let trafficLights = TrafficLightsView()
    let sidebarToggle = ScribbleIconButton(glyph: .sidebar, identifier: "aere.sidebarToggleButton", label: "Toggle Sidebar")
    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.navBackButton", label: "Back")
    let forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.navForwardButton", label: "Forward")
    let reloadStopButton = ScribbleIconButton(glyph: .reload, identifier: "aere.navReloadStopButton", label: "Reload")
    private var binding: ObservationLoop?
    /// (Tabs on top) It stands at the first line's start, with this much room for the Spaces between the toggle and Back (nil:
    /// over the sidebar's column).
    var roomForSpaces: CGFloat? { didSet { if roomForSpaces != oldValue { needsLayout = true } } }
    /// Back alone.
    var isNarrow = false { didSet { if isNarrow != oldValue { needsLayout = true } } }

    /// How wide it is there.
    static func width(roomForSpaces: CGFloat, isNarrow: Bool) -> CGFloat {
        TrafficLightsView.fittingWidth + 10 + 28 + 6 + roomForSpaces + 6 + (isNarrow ? 28 : 28 * 3 + 4)
    }
    /// Where the Spaces go, in it.
    var spacesFrame: NSRect { NSRect(x: TrafficLightsView.fittingWidth + 44, y: 0, width: roomForSpaces ?? 0, height: bounds.height) }

    /// (The Spaces lie below it.)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return roomForSpaces != nil && hit === self ? nil : hit
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        [trafficLights, sidebarToggle, backButton, forwardButton, reloadStopButton].forEach(addSubview)
        bind(to: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func bind(to tab: BrowserTabHandle?) {
        binding?.cancel()
        guard let tab else {
            binding = nil
            apply(canGoBack: false, canGoForward: false, loading: false, hasPage: false)
            return
        }
        binding = ObservationLoop { [weak self] in
            let state = tab.state
            self?.apply(canGoBack: state.canGoBack, canGoForward: state.canGoForward, loading: state.isLoading,
                        hasPage: state.url != nil || state.isCrashed || state.navigationFailure != nil)
        }
    }

    private func apply(canGoBack: Bool, canGoForward: Bool, loading: Bool, hasPage: Bool) {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        reloadStopButton.isEnabled = hasPage || loading
        reloadStopButton.glyph = loading ? .stop : .reload
        // (Shell memory) Only on a change: this runs on every tab switch and every change of the tab's navigation state.
        let label = loading ? "Stop" : "Reload"
        if reloadStopButton.accessibilityLabel() != label { reloadStopButton.setAccessibilityLabel(label) }
        let value = loading ? "stop" : "reload"
        if reloadStopButton.accessibilityValue() as? String != value { reloadStopButton.setAccessibilityValue(value) }
        let tip = loading ? "Stop" : "Reload (⌘R)"
        if reloadStopButton.toolTip != tip { reloadStopButton.toolTip = tip }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        trafficLights.frame = NSRect(x: 0, y: (h - 16) / 2, width: TrafficLightsView.fittingWidth, height: 16)
        forwardButton.isHidden = roomForSpaces != nil && isNarrow
        reloadStopButton.isHidden = forwardButton.isHidden
        if roomForSpaces != nil {
            let y = (h - 28) / 2
            sidebarToggle.frame = NSRect(x: trafficLights.frame.maxX + 10, y: y, width: 28, height: 28)
            var x = spacesFrame.maxX + 6
            for button in [backButton, forwardButton, reloadStopButton] {
                button.frame = NSRect(x: x, y: y, width: 28, height: 28)
                x += 30
            }
            return
        }
        // (ui-fixes) A narrow sidebar (the resizable minimum) tightens the buttons so they still fit side by side.
        let tight = bounds.width < 200
        let size: CGFloat = tight ? 24 : 28
        let gap: CGFloat = tight ? 0 : 2
        let y = (h - size) / 2
        sidebarToggle.frame = NSRect(x: trafficLights.frame.maxX + (tight ? 6 : 12), y: y, width: size, height: size)
        reloadStopButton.frame = NSRect(x: bounds.width - size, y: y, width: size, height: size)
        forwardButton.frame = NSRect(x: reloadStopButton.frame.minX - size - gap, y: y, width: size, height: size)
        backButton.frame = NSRect(x: forwardButton.frame.minX - size - gap, y: y, width: size, height: size)
    }
}
