//
//  AereSettingsTabs.swift
//  Aere Browser
//
//  The Settings window's pages: a row of hand-drawn tabs (glyph over label, `aere.settings.tab.<id>`) over the
//  selected page (`aere.settings.page.<id>` for the grouped settings panes). Pages: General, Appearance, Browsing,
//  Privacy, Shortcuts (`ShortcutsEditorView`), Site Search (`SiteSearchEditorView`) and (M16a) AI (`AISettingsPageView`); which setting is on which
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

/// One tab of the strip: a hand-drawn glyph over its title. The chosen tab sits on a card with a checker shadow and a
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
        super.init(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.tabWidth, height: 58))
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
    override var intrinsicContentSize: NSSize { NSSize(width: AereSettingsTabsView.tabWidth, height: 58) }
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
        let glyphBox = CGRect(x: face.midX - 15, y: face.minY + 4, width: 30, height: 30)
        ctx.addPath(glyph.path(in: glyphBox, seed: seed))
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 11, weight: isChosen ? .semibold : .medium),
                                                         .foregroundColor: swatch.resolved(dark: dark)]
        let size = (tabTitle as NSString).size(withAttributes: attributes)
        let labelY = glyphBox.maxY + 1
        (tabTitle as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: labelY), withAttributes: attributes)
        if isChosen {
            let barY = labelY + size.height + 1
            ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: face.midX - 8, y: barY), to: CGPoint(x: face.midX + 8, y: barY), seed: seed &+ 5, wobble: 0.3)).cgPath)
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
        /// The page's height below the strip.
        let height: @MainActor () -> CGFloat
        let make: @MainActor () -> AereSettingsPage
    }

    /// The pages, in tab order.
    static let pages: [Page] = [
        Page(id: "general", title: "General", glyph: .gear, height: { AereSettingsPaneView.height(for: .general) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: width, height: AereSettingsPaneView.height(for: .general)), group: .general)
        },
        Page(id: "appearance", title: "Appearance", glyph: .sidebar, height: { AereSettingsPaneView.height(for: .appearance) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: width, height: AereSettingsPaneView.height(for: .appearance)), group: .appearance)
        },
        Page(id: "browsing", title: "Browsing", glyph: .tabs, height: { AereSettingsPaneView.height(for: .browsing) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: width, height: AereSettingsPaneView.height(for: .browsing)), group: .browsing)
        },
        Page(id: "privacy", title: "Privacy", glyph: .lock, height: { AereSettingsPaneView.height(for: .privacy) }) {
            AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: width, height: AereSettingsPaneView.height(for: .privacy)), group: .privacy)
        },
        Page(id: "shortcuts", title: "Shortcuts", glyph: .keyboard, height: { 600 }) { ShortcutsEditorView(frame: .zero) },
        Page(id: "siteSearch", title: "Site Search", glyph: .magnifier, height: { 600 }) { SiteSearchEditorView(frame: .zero) },
        Page(id: "ai", title: "AI", glyph: .sparkle, height: { AISettingsPageView.height() }) {
            AISettingsPageView(frame: NSRect(x: 0, y: 0, width: width, height: AISettingsPageView.height()))
        },
        // (M18) Agents: their own module, separate from on-device AI (Agents/Settings/AgentsSettingsPage.swift).
        Page(id: "agents", title: "Agents", glyph: .terminal, height: { AgentsSettingsPage.height() }) {
            AgentsSettingsPage.makeView()
        },
    ]

    /// One tab's width: eight tabs and their gaps fit in `width` (78 with seven, 86 with six).
    static let tabWidth: CGFloat = 76
    static let stripHeight: CGFloat = 76
    /// Wide enough for the shortcuts list (name, recorder, Reset) and eight tabs (8 × 76 + 7 × 4 = 636; was 576 with
    /// seven).
    static let width: CGFloat = 648
    /// The default length of a tab switch.
    static let defaultTransitionDuration: TimeInterval = AereMotion.Timing.settingsTab

    /// Test hook: a tab switch lasts this long (seconds, ≥ 0) instead of the default. Reduce Motion still wins.
    /// Nil = 0.25 s in the app, instant under the XCTest host.
    static var transitionDuration: TimeInterval?

    static func size(for id: String) -> NSSize {
        let height = pages.first { $0.id == id }?.height() ?? pages[0].height()
        return NSSize(width: width, height: stripHeight + height)
    }

    /// The shortest the window's content may be made by hand: the strip and a few rows of the page.
    static let minimumContentHeight: CGFloat = stripHeight + 200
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
        NSSize(width: width, height: stripHeight + pages.map { $0.height() }.max()!)
    }

    private(set) var selectedPageID: String
    private(set) var tabButtons: [SettingsTabButton] = []
    private var pageViews: [String: AereSettingsPage] = [:]
    /// (#1406) Each page sits in a scroll view below the strip, so a page taller than the window scrolls.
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
        let scroller = NSScrollView(frame: NSRect(x: 0, y: Self.stripHeight, width: bounds.width,
                                                  height: max(0, bounds.height - Self.stripHeight)))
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
        addSubview(newScroller)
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

    /// The area below the strip that pages scroll in.
    private var scrollerFrame: NSRect {
        NSRect(x: 0, y: Self.stripHeight, width: bounds.width, height: max(0, bounds.height - Self.stripHeight))
    }

    /// Page `id`'s frame inside its scroll view: the view's width, the page's own height.
    private func pageFrame(_ id: String) -> NSRect {
        let height = Self.pages.first { $0.id == id }?.height() ?? 0
        return NSRect(x: 0, y: 0, width: bounds.width, height: height)
    }

    /// Re-reads the visible page (the Settings window was shown again).
    func refresh() { currentPage?.refresh() }

    @objc private func tabPressed(_ sender: SettingsTabButton) {
        guard let index = tabButtons.firstIndex(where: { $0 === sender }) else { return }
        select(Self.pages[index].id)
    }

    override func layout() {
        super.layout()
        let gap: CGFloat = 4
        let total = CGFloat(tabButtons.count) * Self.tabWidth + CGFloat(tabButtons.count - 1) * gap
        var x = (bounds.width - total) / 2
        for button in tabButtons {
            button.frame = NSRect(x: x, y: 8, width: Self.tabWidth, height: 58)
            x += Self.tabWidth + gap
        }
        // Pages keep their own height inside a scroll view that fills the space below the strip (#1406): a page
        // taller than the window scrolls, a shorter one hangs from the strip.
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
        let y = Self.stripHeight - 1
        ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
            from: CGPoint(x: 16, y: y), to: CGPoint(x: bounds.width - 16, y: y),
            seed: AereTheme.seed(for: "settingsTabs.rule"), wobble: 0.5)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}
