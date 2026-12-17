//
//  AereSettingsTabs.swift
//  Aere Browser
//
//  The Settings window's pages: a sidebar of hand-drawn tabs down the left (glyph beside label, `aere.settings.tab.<id>`)
//  beside the selected page (`aere.settings.page.<id>` for the grouped settings panes). Pages: General, Appearance, Browsing,
//  Privacy, Websites (`WebsitesSettingsView`), Shortcuts (`ShortcutsEditorView`), Site Search (`SiteSearchEditorView`) and (M16a) AI (`AISettingsPageView`); which setting is on which
//  page is in docs/features/settings-tabs.md.
//
//  The window is as tall as the selected page needs. Switching tabs crossfades the pages and animates the
//  window's frame (top-left fixed, ~0.25 s ease-out) with NSAnimationContext, so the render server drives it at the
//  display's rate. Reduce Motion and the XCTest host switch instantly; `transitionDuration` is the test hook.
//  The last selected tab is remembered (`AereSettings.selectedSettingsTab`).
//

import AppKit
import Foundation
import SwiftUI

/// One tab of the sidebar: a hand-drawn glyph beside its title. The chosen tab sits on a card with a checker shadow and a
/// red bar under its title (the one accent, used like a text cursor).
final class SettingsTabButton: NSButton {
    let glyph: ScribbleGlyph
    let tabTitle: String
    private let seed: Int
    var isChosen = false { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    init(title: String, glyph: ScribbleGlyph, identifier: String) {
        self.glyph = glyph
        tabTitle = title
        seed = AereTheme.seed(for: identifier)
        super.init(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.tabWidth, height: AereSettingsTabsView.tabHeight))
        self.title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
        toolTip = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: AereSettingsTabsView.tabWidth, height: AereSettingsTabsView.tabHeight) }
    override var acceptsFirstResponder: Bool { true }

    /// Space and Return press the focused tab (a radio-role button otherwise leaves them to its cell).
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.keyCode == 36 || event.keyCode == 76 {
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    /// VoiceOver's press (the radio-button role would otherwise report no action).
    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let sink: CGFloat = isHighlighted ? off - 1 : 0
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3).offsetBy(dx: sink, dy: sink)
        if isChosen {
            let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off - sink, dy: off - sink), radius: AereTheme.compactCornerRadius,
                                                      seed: seed, wobble: 0.7, outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
            let body = ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7,
                                                    outline: false).cgPath
            ctx.addPath(body)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7,
                                                     outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        } else if isHovering || isHighlighted {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: AereTheme.compactCornerRadius, seed: seed, wobble: 0.7,
                                                     outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.4)!)
            ctx.fillPath()
        }
        let swatch: AereTheme.Swatch = isChosen ? .ink : .inkSecondary
        let glyphBox = CGRect(x: face.minX + 9, y: face.midY - 11, width: 22, height: 22)
        ctx.addPath(glyph.path(in: glyphBox, seed: seed))
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 13, weight: isChosen ? .semibold : .medium),
                                                         .foregroundColor: swatch.resolved(dark: dark)]
        let size = (tabTitle as NSString).size(withAttributes: attributes)
        let labelX = glyphBox.maxX + 9
        let labelY = face.midY - size.height / 2 - 1
        (tabTitle as NSString).draw(at: CGPoint(x: labelX, y: labelY), withAttributes: attributes)
        if isChosen {
            let barY = labelY + size.height
            ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: labelX, y: barY), to: CGPoint(x: labelX + min(size.width, 18), y: barY), seed: seed &+ 5, wobble: 0.3)).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2.2)
            ctx.strokePath()
        }
    }
}

final class AereSettingsTabsView: NSView {
    struct Page {
        let id: String
        /// The tab's label (short); the page names itself.
        let title: String
        let glyph: ScribbleGlyph
        /// The page's own height.
        let height: @MainActor () -> CGFloat
        let make: @MainActor () -> AereSettingsPage
    }

    /// The pages, in tab order.
    static let pages: [Page] = [
        Page(id: "general", title: "General", glyph: .gear, height: { AereSettingsPaneView.height(for: .general) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: AereSettingsPaneView.height(for: .general)), group: .general)
        },
        Page(id: "appearance", title: "Appearance", glyph: .sidebar, height: { AereSettingsPaneView.height(for: .appearance) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: AereSettingsPaneView.height(for: .appearance)), group: .appearance)
        },
        Page(id: "browsing", title: "Browsing", glyph: .tabs, height: { AereSettingsPaneView.height(for: .browsing) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: AereSettingsPaneView.height(for: .browsing)), group: .browsing)
        },
        Page(id: "privacy", title: "Privacy", glyph: .lock, height: { AereSettingsPaneView.height(for: .privacy) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: AereSettingsPaneView.height(for: .privacy)), group: .privacy)
        },
        // (Managing things) What is remembered about each website (Features/Websites).
        Page(id: "websites", title: "Websites", glyph: .sliders, height: { 600 }) { WebsitesSettingsView(frame: .zero) },
        Page(id: "shortcuts", title: "Shortcuts", glyph: .keyboard, height: { 600 }) { ShortcutsEditorView(frame: .zero) },
        Page(id: "siteSearch", title: "Search Keywords", glyph: .magnifier, height: { 600 }) { SiteSearchEditorView(frame: .zero) },
        Page(id: "ai", title: "On-Device AI", glyph: .sparkle, height: { AISettingsPageView.height() }) {
            AISettingsPageView(frame: NSRect(x: 0, y: 0, width: pageWidth, height: AISettingsPageView.height()))
        },
        // (M18) Agents: their own module, separate from on-device AI (Agents/Settings/AgentsSettingsPage.swift).
        Page(id: "agents", title: "AI Agents", glyph: .terminal, height: { AgentsSettingsPage.height() }) {
            AgentsSettingsPage.makeView()
        },
    ]

    /// (Settings redesign) The tabs are a sidebar down the left, so the window is wide and short instead of a tall
    /// column under a strip of eight tabs. The sidebar's width.
    static let sidebarWidth: CGFloat = 192
    /// A tab row in the sidebar: its width (the sidebar less its margins), its height and the gap between rows.
    static let tabWidth: CGFloat = sidebarWidth - 2 * sidebarMargin
    static let tabHeight: CGFloat = 38
    static let tabGap: CGFloat = 4
    static let sidebarMargin: CGFloat = 14
    /// The width pages are laid out at (right of the sidebar). Pages lay their settings out in two columns where they
    /// can, so this is wider than the old single column (648).
    static let pageWidth: CGFloat = 700
    /// The window's content width: the sidebar and the page.
    static let width: CGFloat = sidebarWidth + pageWidth
    /// The sidebar's own height: every tab, with margins (the window is never shorter).
    static var sidebarHeight: CGFloat {
        2 * sidebarMargin + 4 + CGFloat(pages.count) * tabHeight + CGFloat(pages.count - 1) * tabGap
    }
    /// The default length of a tab switch.
    static let defaultTransitionDuration: TimeInterval = AereMotion.Timing.settingsTab

    /// Test hook: a tab switch lasts this long (seconds, ≥ 0) instead of the default. Reduce Motion still wins.
    /// Nil = 0.25 s in the app, instant under the XCTest host.
    static var transitionDuration: TimeInterval?

    static func size(for id: String) -> NSSize {
        let height = pages.first { $0.id == id }?.height() ?? pages[0].height()
        return NSSize(width: width, height: max(sidebarHeight, height))
    }

    /// The shortest the window's content may be made by hand: the whole sidebar.
    static var minimumContentHeight: CGFloat { sidebarHeight }
    /// Space left free above and below a window that fills the screen's height.
    static let screenMargin: CGFloat = 12

    /// (#1406) The content size page `id` is shown at on `screen`: its full height, or as tall as the screen allows
    /// (a page taller than that scrolls). A page used to size the window past the bottom of a laptop display, with no
    /// way to scroll or resize to the rest (the AI page, with its 13 feature switches).
    static func fittedSize(for id: String, on screen: NSScreen?, titleBarHeight: CGFloat = 28) -> NSSize {
        let natural = size(for: id)
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return natural }
        let available = max(minimumContentHeight, visible.height - titleBarHeight - 2 * screenMargin)
        return NSSize(width: natural.width, height: min(natural.height, available))
    }

    /// The content size page `id` is shown at in this view's window (its screen and title bar).
    func fittedSize(for id: String) -> NSSize {
        guard let window else { return Self.fittedSize(for: id, on: nil) }
        let titleBar = window.frame.height - window.contentLayoutRect.height
        return Self.fittedSize(for: id, on: window.screen, titleBarHeight: max(0, titleBar))
    }

    /// The tallest page (a window that has to hold any of them).
    static var size: NSSize {
        NSSize(width: width, height: max(sidebarHeight, pages.map { $0.height() }.max()!))
    }

    private(set) var selectedPageID: String
    private(set) var tabButtons: [SettingsTabButton] = []
    /// The chosen page's tab.
    var selectedTabButton: SettingsTabButton? {
        Self.pages.firstIndex(where: { $0.id == selectedPageID }).flatMap { tabButtons.indices.contains($0) ? tabButtons[$0] : nil }
    }

    /// The window starts with the chosen tab focused, never a text field. Left to AppKit, its first showing focused the
    /// first text field in the key-view loop (AI Agents ▸ Sites' "example.com" field, far down the page), and macOS
    /// AutoFill answered that focus with an empty, blurred suggestions panel (SafariPlatformSupport's SPRoundedWindow,
    /// about 275×220) that showed over the window once Connect changed the page.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.contentView === self, let tab = selectedTabButton else { return }
        window.initialFirstResponder = tab
        if window.firstResponder === window { window.makeFirstResponder(tab) }
    }
    private var pageViews: [String: AereSettingsPage] = [:]
    /// (#1406) Each page sits in a scroll view right of the sidebar, so a page taller than the window scrolls.
    private var pageScrollers: [String: NSScrollView] = [:]
    /// A tab switch is animating.
    private(set) var isTransitioning = false
    private var pendingFinish: (() -> Void)?
    /// Counts switches: a finished animation group whose switch was replaced meanwhile must not end the newer one.
    private var transitionGeneration = 0

    override init(frame frameRect: NSRect) {
        selectedPageID = AereSettings.shared.selectedSettingsTab
        super.init(frame: frameRect)
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.settingsWindow", label: "Settings")
        for page in Self.pages {
            let button = SettingsTabButton(title: page.title, glyph: page.glyph, identifier: "aere.settings.tab.\(page.id)")
            button.target = self
            button.action = #selector(tabPressed(_:))
            tabButtons.append(button)
            addSubview(button)
        }
        if let view = page(selectedPageID) { addSubview(scroller(for: selectedPageID, page: view)); view.refresh() }
        updateTabs()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// The page on screen.
    var currentPage: AereSettingsPage? { pageViews[selectedPageID] }

    /// The page with `id` (made on first use).
    func page(_ id: String) -> AereSettingsPage? {
        if let view = pageViews[id] { return view }
        guard let page = Self.pages.first(where: { $0.id == id }) else { return nil }
        let view = page.make()
        pageViews[id] = view
        return view
    }

    /// The scroll view that holds page `id` (made with the page).
    private func scroller(for id: String, page view: AereSettingsPage) -> NSScrollView {
        if let scroller = pageScrollers[id] { return scroller }
        let scroller = NSScrollView(frame: scrollerFrame)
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
        view.frame = pageFrame(id)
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

    private func updateTabs() {
        for (index, button) in tabButtons.enumerated() {
            let selected = Self.pages[index].id == selectedPageID
            button.isChosen = selected
            button.setAccessibilityValue(selected ? "selected" : "")
        }
    }

    private var duration: TimeInterval {
        if AereTheme.reduceMotion { return 0 }
        if let hook = Self.transitionDuration { return max(0, hook) }
        return AereLaunchOptions.current.isXCTestHost ? 0 : Self.defaultTransitionDuration
    }

    /// Shows page `id`: crossfades the pages and resizes the window to fit (instantly when `animated` is false, the
    /// view is not in a window, or motion is reduced).
    func select(_ id: String, animated: Bool = true) {
        guard let view = page(id) else { return }
        finishTransition()
        guard id != selectedPageID || view.superview == nil else { return }
        let old = currentPage
        selectedPageID = id
        AereSettings.shared.setSelectedSettingsTab(id)
        updateTabs()
        let newScroller = scroller(for: id, page: view)
        let oldScroller = old.flatMap { $0 === view ? nil : $0.enclosingScrollView }
        // (Under an Undo toast: changing the page doesn't take it away.)
        if let toast = subviews.first(where: { $0 is ItemUndoToast }) {
            addSubview(newScroller, positioned: .below, relativeTo: toast)
        } else {
            addSubview(newScroller)
        }
        view.refresh()
        view.frame = pageFrame(id)
        newScroller.frame = scrollerFrame
        view.scroll(.zero)
        let target = targetWindowFrame(for: id)
        let length = duration
        guard animated, length > 0, let window, window.isVisible else {
            oldScroller?.removeFromSuperview()
            if let target { window?.setFrame(target, display: true) }
            updateWindowLimits()
            needsLayout = true
            layoutSubtreeIfNeeded()
            return
        }
        isTransitioning = true
        transitionGeneration += 1
        let generation = transitionGeneration
        view.alphaValue = 0
        let finish: () -> Void = { [weak self, weak old, weak view, weak oldScroller] in
            guard let self, self.isTransitioning, self.transitionGeneration == generation else { return }
            self.isTransitioning = false
            self.pendingFinish = nil
            if let old, old !== view { oldScroller?.removeFromSuperview(); old.alphaValue = 1 }
            view?.alphaValue = 1
            if let target { self.window?.setFrame(target, display: true) }
            self.updateWindowLimits()
            self.needsLayout = true
        }
        pendingFinish = finish
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = length
            context.timingFunction = AereMotion.Curve.fastStart.timingFunction
            context.allowsImplicitAnimation = true
            old?.animator().alphaValue = old === view ? 1 : 0
            view.animator().alphaValue = 1
            if let target { window.animator().setFrame(target, display: true) }
        }, completionHandler: { finish() })
    }

    /// Ends a running switch at once (the next switch, or a test, does not wait for it).
    func finishTransition() { pendingFinish?() }

    /// The window frame that fits page `id` (no taller than its screen allows), with the window's top-left corner
    /// where it is, moved up if needed so it stays on the screen. Nil when the view is in no window or the frame
    /// already fits.
    private func targetWindowFrame(for id: String) -> NSRect? {
        guard let window else { return nil }
        let delta = fittedSize(for: id).height - bounds.height
        var frame = window.frame
        frame.size.height += delta
        frame.origin.y -= delta
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            if frame.maxY > visible.maxY { frame.origin.y = max(visible.minY, visible.maxY - frame.height) }
        }
        guard abs(delta) > 0.5 || abs(frame.origin.y - window.frame.origin.y) > 0.5 else { return nil }
        return frame
    }

    /// (#1406) The window can be made shorter by hand (the page scrolls) and no taller than the page on screen.
    func updateWindowLimits() {
        guard let window else { return }
        window.contentMinSize = NSSize(width: Self.width, height: min(Self.minimumContentHeight, Self.size(for: selectedPageID).height))
        window.contentMaxSize = NSSize(width: Self.width, height: Self.size(for: selectedPageID).height)
    }

    /// The area right of the sidebar that pages scroll in.
    var scrollerFrame: NSRect {
        NSRect(x: Self.sidebarWidth, y: 0, width: max(0, bounds.width - Self.sidebarWidth), height: bounds.height)
    }

    /// Page `id`'s frame inside its scroll view: the page area's width, the page's own height (at least the visible
    /// height, so a page shorter than the sidebar still hangs from the top and its paper fills the area).
    private func pageFrame(_ id: String) -> NSRect {
        let height = Self.pages.first { $0.id == id }?.height() ?? 0
        let width = max(0, bounds.width - Self.sidebarWidth)
        return NSRect(x: 0, y: 0, width: width, height: max(height, bounds.height))
    }

    /// Re-reads the visible page (the Settings window was shown again).
    func refresh() { currentPage?.refresh() }

    @objc private func tabPressed(_ sender: SettingsTabButton) {
        guard let index = tabButtons.firstIndex(where: { $0 === sender }) else { return }
        select(Self.pages[index].id)
    }

    override func layout() {
        super.layout()
        var y = Self.sidebarMargin + 4
        for button in tabButtons {
            button.frame = NSRect(x: Self.sidebarMargin, y: y, width: Self.tabWidth, height: Self.tabHeight)
            y += Self.tabHeight + Self.tabGap
        }
        // Pages keep their own height inside a scroll view that fills the space right of the sidebar (#1406): a page
        // taller than the window scrolls, a shorter one hangs from the top.
        for page in Self.pages {
            guard let scroller = pageScrollers[page.id], scroller.superview === self, let view = pageViews[page.id] else { continue }
            scroller.frame = scrollerFrame
            let natural = pageFrame(page.id)
            if view.frame.size != NSSize(width: natural.width, height: natural.height) {
                view.frame = NSRect(origin: .zero, size: natural.size)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: window?.backingScaleFactor ?? 2)
        // The sidebar: a faint wash and a hand-drawn rule between it and the page.
        let sidebar = CGRect(x: 0, y: 0, width: Self.sidebarWidth, height: bounds.height)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.12)!)
        ctx.fill(sidebar)
        let x = Self.sidebarWidth - 1
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
            from: CGPoint(x: x, y: 14), to: CGPoint(x: x, y: bounds.height - 14),
            seed: AereTheme.seed(for: "settingsTabs.rule"), wobble: 0.5)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}
