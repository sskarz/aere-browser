//
//  AereSettingsTabs.swift
//  Aere Browser
//
//  (Settings redesign, docs/design/settings-redesign) What the Settings window shows: the sidebar (`SettingsSidebarView`:
//  search, "Aere Browser", the sections), and beside it the chosen section: a back button and its name, the picture that
//  explains the row the pointer is on, and its settings, which scroll. Which setting is in which section is in
//  docs/features/settings-tabs.md.
//    `aere.settings.tab.<id>`           a section in the sidebar
//    `aere.settings.back`, `.title`     the line over the page
//    `aere.settings.pageScroll.<id>`    the page's scroll view; the page itself is `aere.settings.page.<id>`
//
//  The window has one size for every section (it no longer resizes as you switch); the last size is remembered. Switching
//  crossfades the pages with NSAnimationContext, so the render server drives it at the display's rate. Reduce Motion and the
//  XCTest host switch instantly; `transitionDuration` is the test hook. The last section is remembered
//  (`AereSettings.selectedSettingsTab`).
//

import AppKit
import Foundation

final class AereSettingsTabsView: NSView {
    struct Page {
        let id: String
        let title: String
        let group: SettingsSectionGroup
        /// nil: Aere's own mark (the first row).
        let icon: SettingsIcon?
        /// The section it opens from, for a page that isn't in the sidebar.
        var parent: String?
        /// Search looks for settings on it.
        var isSearched = true
        let make: @MainActor () -> AereSettingsPage
    }

    /// The window's size the first time, and the smallest it can be made: every section shows in the sidebar, Sync's too.
    static let defaultSize = NSSize(width: 900, height: 700)
    static let minimumSize = NSSize(width: 900, height: 640)
    static let sidebarWidth: CGFloat = SettingsSidebarView.width
    /// The width of a page at the window's first size.
    static let pageWidth: CGFloat = defaultSize.width - sidebarWidth
    /// The line with the back button and the section's name.
    static let headerHeight: CGFloat = 54
    /// The default length of a switch.
    static let defaultTransitionDuration: TimeInterval = AereMotion.Timing.settingsTab
    /// Test hook: a switch lasts this long (seconds, ≥ 0) instead of the default. Reduce Motion still wins.
    /// Nil = the default in the app, instant under the XCTest host.
    static var transitionDuration: TimeInterval?
    /// Space left free above and below a window that fills the screen's height.
    static let screenMargin: CGFloat = 12

    /// The size the window opens at on `screen`: the last one, or `defaultSize`, never larger than the screen allows.
    static func fittedSize(on screen: NSScreen?) -> NSSize {
        let wanted = AereSettings.shared.settingsWindowSize ?? defaultSize
        let visible = (screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: screenMargin, dy: screenMargin).size ?? wanted
        return NSSize(width: min(max(wanted.width, minimumSize.width), max(visible.width, 1)),
                      height: min(max(wanted.height, minimumSize.height), max(visible.height, 1)))
    }

    private(set) var selectedPageID: String
    /// The sections this window was made with, one for each tab.
    private let sections = pages
    private let sidebar: SettingsSidebarView
    private let backButton = SettingsBackButton()
    private let titleLabel = ScribbleLabels.title("", size: 22)
    /// The page's own, at the end of the line with its name.
    private(set) var headerControls: [NSView] = []
    /// The picture over the page; hidden on a page without any.
    let picture = SettingsPicturePanel()
    private var pageViews: [String: AereSettingsPage] = [:]
    /// (#1406) Each page sits in a scroll view right of the sidebar, so a page taller than the window scrolls.
    private var pageScrollers: [String: NSScrollView] = [:]
    /// The pages before this one, oldest first (the back button).
    private(set) var history: [String] = []
    /// A switch is animating.
    private(set) var isTransitioning = false
    private var pendingFinish: (() -> Void)?
    /// Counts switches: a finished animation group whose switch was replaced meanwhile must not end the newer one.
    private var transitionGeneration = 0

    var tabButtons: [SettingsTabButton] { sidebar.tabButtons }
    var searchField: NSTextField { sidebar.searchField.field }
    var searchHits: [SettingsSearchHitButton] { sidebar.hits }

    /// The section whose tab is chosen: the page's own, or the one it opened from.
    private var selectedSectionID: String { Self.section(of: selectedPageID) }
    /// The chosen section's tab.
    var selectedTabButton: SettingsTabButton? {
        sections.firstIndex { $0.id == selectedSectionID }.map { tabButtons[$0] }
    }

    override init(frame frameRect: NSRect) {
        selectedPageID = AereSettings.shared.selectedSettingsTab
        sidebar = SettingsSidebarView(tabs: sections.map { section in
            (SettingsTabButton(title: section.icon == nil ? "Aere Browser" : section.title, icon: section.icon, tile: section.group.tile,
                               detail: section.icon == nil ? AereSettingsPaneView.versionText() : nil,
                               identifier: "aere.settings.tab.\(section.id)"), section.group)
        })
        super.init(frame: frameRect)
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.settingsWindow", label: "Settings")
        ScribbleLabels.identify(titleLabel, "aere.settings.title")
        for button in tabButtons {
            button.target = self
            button.action = #selector(tabPressed(_:))
        }
        sidebar.onSearch = { [weak self] in self?.find($0) ?? [] }
        backButton.target = self
        backButton.action = #selector(backPressed)
        [sidebar, backButton, titleLabel, picture].forEach(addSubview)
        if let view = page(selectedPageID) {
            addSubview(scroller(for: selectedPageID, page: view))
            view.refresh()
            showFirstPicture()
        }
        updateChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The window starts with the chosen section focused, never a text field. Left to AppKit, its first showing focused the
    /// first text field in the key-view loop, and macOS AutoFill answered that focus with an empty, blurred suggestions
    /// panel (SafariPlatformSupport's SPRoundedWindow, about 275×220) over the window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (After the responder has settled: a button knows only then that the keyboard brought it the focus.)
        focusObserver = window?.observe(\.firstResponder) { [weak self] _, _ in
            Task { @MainActor in self?.focusMoved() }
        }
        guard let window, window.contentView === self, let tab = selectedTabButton else { return }
        window.initialFirstResponder = tab
        if window.firstResponder === window { window.makeFirstResponder(tab) }
    }

    // MARK: Pages

    static func page(_ id: String) -> Page? { (pages + subpages).first { $0.id == id } }

    /// The section page `id` belongs to.
    static func section(of id: String) -> String { page(id)?.parent ?? id }

    /// The page on screen.
    var currentPage: AereSettingsPage? { pageViews[selectedPageID] }

    /// The page with `id` (made on first use).
    func page(_ id: String) -> AereSettingsPage? {
        if let view = pageViews[id] { return view }
        guard let view = Self.page(id)?.make() else { return nil }
        pageViews[id] = view
        return view
    }

    /// The scroll view that holds page `id` (made with the page).
    private func scroller(for id: String, page view: AereSettingsPage) -> NSScrollView {
        if let scroller = pageScrollers[id] { return scroller }
        let scroller = NSScrollView(frame: scrollerFrame(for: id))
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.borderType = .noBorder
        scroller.hasVerticalScroller = true
        scroller.hasHorizontalScroller = false
        scroller.autohidesScrollers = true
        scroller.scrollerStyle = .overlay
        scroller.horizontalScrollElasticity = .none
        scroller.verticalScrollElasticity = .allowed
        scroller.setAccessibilityIdentifier("aere.settings.pageScroll.\(id)")
        view.frame = pageFrame(view, id)
        scroller.documentView = view
        pageScrollers[id] = scroller
        return scroller
    }

    /// The scroll view holding the page on screen.
    var currentPageScroller: NSScrollView? { pageScrollers[selectedPageID] }

    /// Scrolls the page on screen so `view` (inside it) is visible.
    func scrollToVisible(_ view: NSView) {
        guard let scroller = currentPageScroller, let page = scroller.documentView, view.isDescendant(of: page) else { return }
        page.scrollToVisible(page.convert(view.bounds, from: view).insetBy(dx: 0, dy: -12))
    }

    private func updateChrome() {
        for (index, button) in tabButtons.enumerated() {
            let selected = sections[index].id == selectedSectionID
            button.isChosen = selected
            button.setAccessibilityValue(selected ? "selected" : "")
        }
        backButton.isEnabled = !history.isEmpty
        headerChanged()
    }

    /// The page on screen has another name, or other controls beside it.
    func headerChanged() {
        titleLabel.stringValue = currentPage?.pageTitle ?? Self.page(selectedPageID)?.title ?? ""
        let new = currentPage?.headerControls ?? []
        for old in headerControls where !new.contains(old) { old.removeFromSuperview() }
        headerControls = new
        for control in new where control.superview !== self { addSubview(control) }
        needsLayout = true
    }

    // MARK: Switching

    private var duration: TimeInterval {
        if AereTheme.reduceMotion { return 0 }
        if let hook = Self.transitionDuration { return max(0, hook) }
        return AereLaunchOptions.current.isXCTestHost ? 0 : Self.defaultTransitionDuration
    }

    /// Shows page `id`: crossfades the pages (instantly when `animated` is false, the view is not in a window, or motion is
    /// reduced). The window keeps its size.
    func select(_ id: String, animated: Bool = true) {
        guard Self.page(id) != nil else { return }
        if id != selectedPageID { history.append(selectedPageID) }
        show(id, animated: animated)
    }

    /// Back to the page before this one.
    func goBack() {
        guard let last = history.popLast() else { return }
        show(last, animated: true)
        if window?.firstResponder === backButton, !backButton.isEnabled { window?.makeFirstResponder(selectedTabButton) }
    }

    private func show(_ id: String, animated: Bool) {
        guard let view = page(id) else { return }
        finishTransition()
        guard id != selectedPageID || view.superview == nil else { return }
        let oldScroller = currentPageScroller
        selectedPageID = id
        AereSettings.shared.setSelectedSettingsTab(selectedSectionID)
        let newScroller = scroller(for: id, page: view)
        // (Under an Undo toast or a question: changing the page doesn't take it away.)
        if let over = subviews.first(where: { $0 is ItemUndoToast || $0 is AgentAskingCardView }) {
            addSubview(newScroller, positioned: .below, relativeTo: over)
        } else {
            addSubview(newScroller)
        }
        view.refresh()
        updateChrome()
        showFirstPicture()
        newScroller.frame = scrollerFrame
        view.frame = pageFrame(view, id)
        view.scroll(.zero)
        layoutSubtreeIfNeeded()
        let length = duration
        guard animated, length > 0, let window, window.isVisible else {
            oldScroller?.removeFromSuperview()
            return
        }
        isTransitioning = true
        transitionGeneration += 1
        let generation = transitionGeneration
        newScroller.alphaValue = 0
        let finish: () -> Void = { [weak self, weak oldScroller, weak newScroller] in
            guard let self, self.isTransitioning, self.transitionGeneration == generation else { return }
            self.isTransitioning = false
            self.pendingFinish = nil
            oldScroller?.removeFromSuperview()
            oldScroller?.alphaValue = 1
            newScroller?.alphaValue = 1
        }
        pendingFinish = finish
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = length
            context.timingFunction = AereMotion.Curve.fastStart.timingFunction
            context.allowsImplicitAnimation = true
            oldScroller?.animator().alphaValue = 0
            newScroller.animator().alphaValue = 1
        }, completionHandler: { finish() })
    }

    /// Ends a running switch at once (the next switch, or a test, does not wait for it).
    func finishTransition() { pendingFinish?() }

    /// Re-reads the visible page (the Settings window was shown again).
    func refresh() {
        currentPage?.refresh()
    }

    @objc private func tabPressed(_ sender: SettingsTabButton) {
        guard let index = tabButtons.firstIndex(where: { $0 === sender }) else { return }
        mark(nil)
        select(sections[index].id)
    }

    @objc private func backPressed() {
        mark(nil)
        goBack()
    }

    // MARK: Search and rows

    /// The settings with every word of `query` in them, in any order. Those that have them in their name come first; else they
    /// are in the sidebar's order.
    private func find(_ query: String) -> [SettingsSearchHitButton] {
        let words = query.split(whereSeparator: \.isWhitespace)
        func matches(_ text: String) -> Bool { words.allSatisfy { text.localizedStandardContains($0) } }
        var named: [SettingsSearchHitButton] = [], others: [SettingsSearchHitButton] = []
        for section in sections + Self.subpages where section.isSearched {
            for row in page(section.id)?.settingsRows ?? [] {
                let heading = row.enclosing(SettingsGroupView.self)?.heading ?? ""
                guard matches("\(row.searchText) \(heading) \(section.title)") else { continue }
                let hit = SettingsSearchHitButton(pageID: section.id, rowID: row.rowID, name: row.name, section: section.title)
                hit.target = self
                hit.action = #selector(hitPressed(_:))
                if matches(row.name) { named.append(hit) } else { others.append(hit) }
            }
        }
        return named + others
    }

    /// The sections again instead of what search found.
    func clearSearch() { sidebar.clearSearch() }

    @objc private func hitPressed(_ sender: SettingsSearchHitButton) {
        sidebar.chosenHit = sender.rowID
        open(sender.rowID, on: sender.pageID)
    }

    /// Opens the page with the row chosen and in sight.
    func open(_ rowID: String, on pageID: String) {
        select(pageID)
        layoutSubtreeIfNeeded()
        guard let row = currentPage?.settingsRows.first(where: { $0.rowID == rowID }) else { return }
        (row as? SettingsRowView)?.point()
        row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -12))
        row.showFound()
    }

    private weak var markedRow: SettingsRowView?

    /// Lights up a row.
    func mark(_ row: SettingsRowView?) {
        markedRow?.isMarked = false
        markedRow = row
        row?.isMarked = true
    }

    /// The row whose picture is on top.
    private(set) weak var picturedRow: SettingsRowView?

    /// The pointer or the keyboard came to a row: its picture shows, if it has one. (Not a row of the page that is fading out.)
    func rowPointed(_ row: SettingsRowView) {
        guard let tutorial = row.tutorial, let page = currentPage, row.isDescendant(of: page) else { return }
        mark(row)
        if row !== picturedRow {
            picturedRow?.playButton?.isShowing = false
            picturedRow = row
            row.playButton?.isShowing = true
        }
        picture.show(tutorial)
    }

    /// A page starts with the picture of its first row that has one.
    private func showFirstPicture() {
        let first = Self.firstPicture(on: currentPage)
        picture.isHidden = first == nil
        picturedRow?.playButton?.isShowing = false
        picturedRow = nil
        mark(nil)
        first.map(rowPointed)
    }

    private static func firstPicture(on page: AereSettingsPage?) -> SettingsRowView? {
        page?.settingsRows.lazy.compactMap { $0 as? SettingsRowView }.first { $0.tutorial != nil }
    }

    /// Follows the keyboard: the row whose control it is on shows its picture and scrolls into sight.
    private var focusObserver: NSKeyValueObservation?

    private func focusMoved() {
        guard let view = window?.firstResponder as? NSView, view.isDescendant(of: self) else { return }
        let row = view as? SettingsRowView ?? view.enclosing(SettingsRowView.self)
        row?.point()
        if let editor = view as? NSText {
            scrollToVisible(row ?? editor.delegate as? NSView ?? editor)
        } else if (view as? ScribbleDrawnButton)?.showsKeyboardFocus == true {
            scrollToVisible(row ?? view)
        }
    }

    // MARK: Keys

    /// ⌘F searches, ⌘[ goes back (Settings has no browser commands of its own to take them).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, window?.isKeyWindow == true,
              (window?.firstResponder as? ShortcutRecorderView)?.isRecording != true else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "f":
            window?.makeFirstResponder(searchField)
            return true
        case "[" where !history.isEmpty:
            backPressed()
            return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Layout and drawing

    /// The area right of the sidebar that the page on screen scrolls in: under its name, and under its picture if it has one.
    var scrollerFrame: NSRect { scrollerFrame(for: selectedPageID) }

    private func scrollerFrame(for id: String) -> NSRect {
        let hasPicture = Self.firstPicture(on: pageViews[id]) != nil
        let top = Self.headerHeight + (hasPicture ? SettingsPicturePanel.height + SettingsPicturePanel.gap : 0)
        return NSRect(x: Self.sidebarWidth, y: top, width: max(0, bounds.width - Self.sidebarWidth), height: max(0, bounds.height - top))
    }

    /// A page's frame inside its scroll view: the area's width, the page's own height (at least the area's, so its paper
    /// fills it, and exactly the area's for a page that scrolls its own list).
    private func pageFrame(_ view: AereSettingsPage, _ id: String) -> NSRect {
        let area = scrollerFrame(for: id).size
        return NSRect(x: 0, y: 0, width: area.width, height: max(view.pageHeight(forWidth: area.width) ?? 0, area.height))
    }

    override func layout() {
        super.layout()
        sidebar.frame = NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: bounds.height)
        let left = Self.sidebarWidth + SettingsMetrics.inset
        backButton.frame = NSRect(x: left - 6, y: (Self.headerHeight - 28) / 2, width: 28, height: 28)
        var end = bounds.width - SettingsMetrics.inset
        for control in headerControls.reversed() where !control.isHidden {
            let own = control.intrinsicContentSize, size = own.width > 0 ? own : control.frame.size
            control.frame = NSRect(x: (end - size.width).rounded(), y: ((Self.headerHeight - size.height) / 2).rounded(), width: size.width, height: size.height)
            end = control.frame.minX - SettingsMetrics.controlGap
        }
        let size = titleLabel.fittingSize
        titleLabel.frame = NSRect(x: backButton.frame.maxX + 8, y: ((Self.headerHeight - size.height) / 2).rounded(),
                                  width: min(size.width + 4, max(0, end - backButton.frame.maxX - 20)), height: size.height)
        picture.frame = NSRect(x: left, y: Self.headerHeight, width: bounds.width - left - SettingsMetrics.inset, height: SettingsPicturePanel.height)
        for (id, scroller) in pageScrollers where scroller.superview === self {
            guard let view = pageViews[id] else { continue }
            let area = scrollerFrame(for: id)
            if scroller.frame != area { scroller.frame = area }
            let frame = pageFrame(view, id)
            if view.frame.size != frame.size { view.setFrameSize(frame.size) }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsPaper.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(dirtyRect)
    }
}

/// ‹ Back to the page before.
final class SettingsBackButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.settings.back", label: "Back")
        toolTip = "Back"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
        if isEnabled, isHovering || isHighlighted { ScribbleFlat.fill(ctx, face, .settingsHover, dark: dark) }
        if showsKeyboardFocus { ScribbleFlat.stroke(ctx, face, .accent, width: ScribbleFlat.focusLine, dark: dark) }
        if !isEnabled { ctx.setAlpha(ScribbleFlat.dimmed) }
        let arrow = CGMutablePath()
        arrow.addLines(between: [CGPoint(x: bounds.midX + 2, y: bounds.midY - 5), CGPoint(x: bounds.midX - 3, y: bounds.midY), CGPoint(x: bounds.midX + 2, y: bounds.midY + 5)])
        ScribbleFlat.stroke(ctx, arrow, .ink, width: 1.7, dark: dark)
    }
}
