//
//  PageToolCards.swift
//  Aere Browser
//
//  M5 daily-driver cards: the site settings card (zoom and remembered camera / microphone / location decisions for the page's origin), and
//  the transient zoom indicator.
//

import AppKit
import Foundation
import SwiftUI

// MARK: - Site settings

/// Zoom and remembered permissions for one origin, each with a reset / revoke button.
final class SitePermissionsCard: OverlayCardView {
    struct Row {
        var key: String
        var label: String
        var value: String
        var actionTitle: String
        var actionIdentifier: String
        /// (M12e) A second button left of the first ("Reset" beside "Block" / "Allow"); its key is "<key>.reset".
        var secondaryTitle: String? = nil
        var secondaryIdentifier: String? = nil
        /// (Managing things) There is an answer to remove. "Revoke" and "Reset" do it, and the row's menu and ⌫.
        var isRemovable = false
    }

    private var rows: [Row] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.sitePermissions.focusMark")
    private var rowViews: [(view: KeyedItemView, label: NSTextField, value: NSTextField, button: ScribbleNSButton, secondary: ScribbleNSButton?)] = []
    private let emptyLabel = ScribbleLabels.body("Nothing remembered for this site.", size: 12)
    var onAction: ((String) -> Void)?
    var onRemove: ((String) -> Void)?
    /// (M6) Content blocking for this site.
    let blockerToggle = ScribbleToggle(identifier: "aere.contentBlockerToggle", label: "Block ads and trackers on this site")
    private let blockerLabel = ScribbleLabels.body("Block ads and trackers", size: 13, swatch: .ink, weight: .medium)
    var onToggleBlocking: ((Bool) -> Void)?
    /// (M12a) "Forget This Site…": the site's history and website data, after asking at the button. Hidden in incognito
    /// windows.
    private(set) var forgetButton: ScribbleNSButton!
    var onForget: (() -> Void)?
    /// What is forgotten: the whole site ("bbc.co.uk"), not only the page's host.
    private var forgettableSite: String?

    init(host: String) {
        super.init(identifier: "aere.sitePermissionsCard", title: host.isEmpty ? "This Site" : host)
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        blockerToggle.target = self
        blockerToggle.action = #selector(blockerToggled)
        forgetButton = .make("Forget This Site…", identifier: "aere.siteForgetButton", target: self,
                             action: #selector(forgetClicked))
        forgetButton.isHidden = true
        blockerLabel.identifier = NSUserInterfaceItemIdentifier("aere.contentBlockerLabel")
        [emptyLabel, blockerToggle, blockerLabel, forgetButton].forEach(addSubview)
        setBlocking(isOn: nil)
    }

    /// Shows "Forget This Site…" for `site` (persistent profiles only).
    func setForgettable(site: String) {
        forgettableSite = site
        forgetButton.isHidden = site.isEmpty
        needsLayout = true
    }

    /// What goes and what stays: see `Workspace.forgetSite`.
    @objc private func forgetClicked() {
        guard let forgettableSite else { return }
        ItemDeleteConfirm.ask(WebsiteAnswers.forgetQuestion(forgettableSite), identifier: "aere.siteForgetAsk", deleteTitle: "Forget", at: forgetButton) { [weak self] in
            self?.onForget?()
        }
    }

    /// Shows the content-blocking switch (nil hides it). (Play-test 2026-12-13) `offInSpace`: blocking is off for the
    /// whole Space, so nothing is blocked on this site whatever its answer: the switch shows off, can't be changed
    /// here and says why (before, it showed the site's answer, ticked, while ads loaded).
    func setBlocking(isOn: Bool?, offInSpace: Bool = false) {
        blockerToggle.isHidden = isOn == nil
        blockerLabel.isHidden = isOn == nil
        if let isOn { blockerToggle.isOn = isOn && !offInSpace }
        blockerToggle.isEnabled = !offInSpace
        blockerToggle.alphaValue = offInSpace ? 0.45 : 1
        blockerLabel.stringValue = offInSpace ? "Ad blocking is off in this Space" : "Block ads and trackers"
        blockerLabel.textColor = (offInSpace ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).nsColor
        blockerToggle.setAccessibilityHelp(offInSpace ? "Ad blocking is off in this Space. Turn it on in Settings." : nil)
        needsLayout = true
    }

    @objc private func blockerToggled() { onToggleBlocking?(blockerToggle.isOn) }

    // MARK: Privacy and media answers (privacy round 2026-12-10)

    /// One switch per protection: id `aere.sitePrivacy.<column>` (httpsUpgrade, linkCleaning, cookieBanners,
    /// forceDark), value "on" / "off" = what applies to this site now (its answer, else the global switch).
    private var privacyToggles: [(column: PrivacySiteColumn, toggle: ScribbleToggle, label: NSTextField)] = []
    /// Auto-play for this site: `aere.sitePrivacy.autoplay` (items `aere.sitePrivacy.autoplay.<allow|blockAudio|block>`).
    private(set) var autoplayPicker: ScribbleMenuButton?
    private let autoplayLabel = ScribbleLabels.body("Auto-Play", size: 13, swatch: .ink, weight: .medium)
    private var privacyProfile: TabProfile?
    private var privacyURL: URL?
    /// The page may insist on a look, which only its tab knows (`PageLook`).
    private weak var privacyTab: WebKitTab?
    /// Called after the user changes one of the answers (the shell may reload or re-apply).
    var onPrivacyChange: ((PrivacySiteColumn) -> Void)?

    static let privacyToggleOrder: [(PrivacySiteColumn, String)] = [
        (.httpsUpgrade, "Upgrade to HTTPS"),
        (.linkCleaning, "Remove tracking from links"),
        (.cookieBanners, "Reject cookie banners"),
        (.forceDark, "Dark appearance"),
    ]

    /// `aere.sitePrivacy.<httpsUpgrade|linkCleaning|cookieBanners|forceDark>` (camel case, as documented; the column's
    /// raw value is its SQL name, `https_upgrade`, and was used by mistake at first).
    static func privacyToggleIdentifier(_ column: PrivacySiteColumn) -> String {
        let name = switch column {
        case .httpsUpgrade: "httpsUpgrade"
        case .linkCleaning: "linkCleaning"
        case .cookieBanners: "cookieBanners"
        case .forceDark: "forceDark"
        case .autoplay: "autoplay"
        }
        return "aere.sitePrivacy.\(name)"
    }

    /// Shows the per-site privacy and media answers for `url` (an http or https page) in `profile`.
    func attachPrivacyControls(profile: TabProfile, url: URL?) {
        guard PrivacySiteSettings.siteKey(for: url) != nil, PrivacySiteSettings.current != nil else { return }
        privacyProfile = profile
        privacyURL = url
        if privacyToggles.isEmpty {
            for (column, title) in Self.privacyToggleOrder {
                let toggle = ScribbleToggle(identifier: Self.privacyToggleIdentifier(column), label: title, target: self,
                                            action: #selector(privacyToggled(_:)))
                let label = ScribbleLabels.body(title, size: 13, swatch: .ink, weight: .medium)
                addSubview(toggle)
                addSubview(label)
                privacyToggles.append((column, toggle, label))
            }
            let picker = ScribbleMenuButton(identifier: "aere.sitePrivacy.autoplay", title: "")
            picker.menuProvider = { [weak self] in self?.autoplayMenu() ?? NSMenu() }
            addSubview(picker)
            addSubview(autoplayLabel)
            autoplayPicker = picker
        }
        refreshPrivacyControls()
    }

    /// Re-reads the answers (after a change here or elsewhere).
    func refreshPrivacyControls() {
        guard let settings = PrivacySiteSettings.current, let profile = privacyProfile else { return }
        for entry in privacyToggles {
            entry.toggle.isOn = if entry.column == .forceDark, let privacyTab { PageLook.isDark(privacyTab, url: privacyURL) } else { settings.effectiveFlag(entry.column, profile: profile, url: privacyURL) }
        }
        let policy = settings.effectiveAutoplay(profile: profile, url: privacyURL)
        autoplayPicker?.title = policy.label
        autoplayPicker?.button.setAccessibilityValue(policy.rawValue)
        superview?.needsLayout = true
        needsLayout = true
    }

    @objc private func privacyToggled(_ sender: ScribbleToggle) {
        guard let entry = privacyToggles.first(where: { $0.toggle === sender }), let profile = privacyProfile,
              let settings = PrivacySiteSettings.current else { return }
        if entry.column == .forceDark, let privacyTab {
            PageLook.choose(dark: sender.isOn, for: privacyTab, url: privacyURL)
        } else {
            settings.setFlag(sender.isOn, entry.column, profile: profile, url: privacyURL)
        }
        refreshPrivacyControls()
        onPrivacyChange?(entry.column)
    }

    private func autoplayMenu() -> NSMenu {
        let menu = NSMenu()
        let current = privacyProfile.flatMap { PrivacySiteSettings.current?.effectiveAutoplay(profile: $0, url: privacyURL) }
        for policy in AutoplayPolicy.allCases {
            let item = NSMenuItem(title: policy.label, action: #selector(autoplayChosen(_:)), keyEquivalent: "")
            item.target = self
            item.identifier = NSUserInterfaceItemIdentifier("aere.sitePrivacy.autoplay.\(policy.rawValue)")
            item.representedObject = policy.rawValue
            item.state = policy == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func autoplayChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let policy = AutoplayPolicy(rawValue: raw),
              let profile = privacyProfile, let settings = PrivacySiteSettings.current else { return }
        // The global default is stored as "no answer", so the site follows a later change of the default.
        settings.setAutoplay(policy == AereSettings.shared.autoplayDefault ? nil : policy, profile: profile, url: privacyURL)
        refreshPrivacyControls()
        onPrivacyChange?(.autoplay)
    }

    /// Until the shell passes the page explicitly, the card finds it itself: the Site Settings card is always about
    /// the window's selected tab (`BrowserWindowController.showSiteSettings`).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard privacyProfile == nil, let tab = (window?.windowController as? BrowserWindowController)?.selectedTab else { return }
        privacyTab = tab as? WebKitTab
        attachPrivacyControls(profile: tab.profile, url: tab.state.url)
    }

    private var privacyHeight: CGFloat { privacyToggles.isEmpty ? 0 : CGFloat(privacyToggles.count) * 30 + 36 }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setRows(_ rows: [Row]) {
        self.rows = rows
        keyed.update {
            makeRows()
            return rowViews.map(\.view)
        }
        emptyLabel.isHidden = !rows.isEmpty
        superview?.needsLayout = true
        needsLayout = true
    }

    private func makeRows() {
        rowViews.forEach { $0.view.removeFromSuperview() }
        rowViews = rows.map { row in
            let view = KeyedItemView(itemID: row.key)
            if row.isRemovable { view.onDelete = { [weak self] in self?.onRemove?(row.key) } }
            view.itemMenu = { [weak self] in
                // (Revoke is the removal; Allow and Block change the answer.)
                let changes = !row.isRemovable || row.secondaryTitle != nil
                return ItemMenu(own: changes ? [.action(.init(row.actionTitle, "aere.menu.sitePermission.change") { self?.onAction?(row.key) })] : [],
                                delete: row.isRemovable ? [.init("Remove This Answer", "aere.menu.sitePermission.remove") { self?.onRemove?(row.key) }] : [])
            }
            addSubview(view)
            let label = ScribbleLabels.body(row.label, size: 13, swatch: .ink, weight: .medium)
            let value = ScribbleLabels.body(row.value, size: 12)
            ScribbleLabels.identify(value, "aere.sitePermissionValue.\(row.key)", label: row.label)
            value.setAccessibilityValue(row.value)
            let button = ScribbleNSButton.make(row.actionTitle, identifier: row.actionIdentifier, target: self,
                                               action: #selector(rowAction(_:)))
            [label, value, button].forEach(view.addSubview)
            var secondary: ScribbleNSButton?
            if let title = row.secondaryTitle, let identifier = row.secondaryIdentifier {
                let extra = ScribbleNSButton.make(title, identifier: identifier, target: self,
                                                  action: #selector(rowSecondaryAction(_:)))
                view.addSubview(extra)
                secondary = extra
            }
            return (view, label, value, button, secondary)
        }
    }

    private func row(of sender: NSButton) -> Row? { (sender.superview as? KeyedItemView).flatMap { view in rows.first { $0.key == view.itemID } } }

    /// Revoke, or Allow / Block where there is a Reset beside it or nothing to remove.
    @objc private func rowAction(_ sender: NSButton) {
        guard let row = row(of: sender) else { return }
        if row.isRemovable, row.secondaryTitle == nil { onRemove?(row.key) } else { onAction?(row.key) }
    }

    @objc private func rowSecondaryAction(_ sender: NSButton) { row(of: sender).map { onRemove?($0.key) } }

    private let rowHeight: CGFloat = 40

    private var blockerHeight: CGFloat { blockerToggle.isHidden ? 0 : 36 }
    private var forgetHeight: CGFloat { forgetButton.isHidden ? 0 : forgetButton.intrinsicContentSize.height + 12 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14 + blockerHeight + privacyHeight
        h += rows.isEmpty ? 30 : CGFloat(rows.count) * rowHeight
        h += forgetHeight
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(320, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        var rect = contentRect
        if !blockerToggle.isHidden {
            blockerToggle.frame = NSRect(x: rect.minX - 3, y: rect.minY, width: 24, height: 24)
            let height = blockerLabel.fittingSize.height
            blockerLabel.frame = NSRect(x: rect.minX + 28, y: rect.minY + (24 - height) / 2, width: rect.width - 28,
                                        height: height)
            rect.origin.y += blockerHeight
        }
        if !privacyToggles.isEmpty {
            for (index, entry) in privacyToggles.enumerated() {
                let y = rect.minY + CGFloat(index) * 30
                entry.toggle.frame = NSRect(x: rect.minX - 3, y: y, width: 24, height: 24)
                let height = entry.label.fittingSize.height
                entry.label.frame = NSRect(x: rect.minX + 28, y: y + (24 - height) / 2, width: rect.width - 28, height: height)
            }
            let y = rect.minY + CGFloat(privacyToggles.count) * 30
            if let picker = autoplayPicker {
                let size = picker.button.intrinsicContentSize
                picker.frame = NSRect(x: rect.maxX - size.width, y: y, width: size.width, height: size.height)
                picker.button.frame = NSRect(origin: .zero, size: size)
                let height = autoplayLabel.fittingSize.height
                autoplayLabel.frame = NSRect(x: rect.minX, y: y + (size.height - height) / 2,
                                             width: max(0, picker.frame.minX - 8 - rect.minX), height: height)
            }
            rect.origin.y += privacyHeight
        }
        emptyLabel.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: emptyLabel.fittingSize.height)
        for (index, views) in rowViews.enumerated() {
            views.view.frame = NSRect(x: rect.minX - 8, y: rect.minY + CGFloat(index) * rowHeight - 2, width: rect.width + 16, height: rowHeight)
            let y: CGFloat = 2, minX: CGFloat = 8, maxX = rect.width + 8
            let size = views.button.intrinsicContentSize
            views.button.frame = NSRect(x: maxX - size.width, y: y, width: size.width, height: size.height)
            var leftmost = views.button.frame.minX
            if let secondary = views.secondary {
                let extra = secondary.intrinsicContentSize
                secondary.frame = NSRect(x: leftmost - 6 - extra.width, y: y, width: extra.width, height: extra.height)
                leftmost = secondary.frame.minX
            }
            let width = leftmost - 8 - minX
            views.label.frame = NSRect(x: minX, y: y + 2, width: width, height: views.label.fittingSize.height)
            views.value.frame = NSRect(x: minX, y: views.label.frame.maxY, width: width,
                                       height: views.value.fittingSize.height)
        }
        if !forgetButton.isHidden {
            let size = forgetButton.intrinsicContentSize
            let top = rect.minY + (rows.isEmpty ? 30 : CGFloat(rows.count) * rowHeight) + 6
            forgetButton.frame = NSRect(x: rect.minX, y: top, width: min(rect.width, size.width), height: size.height)
        }
    }
}

// MARK: - Transient cards

/// A short-lived card over the page (the zoom indicator, the page notice, the Copied toast): flipped, never takes a
/// click, read by VoiceOver as text (its message is its value), hidden until shown, and hidden again after a delay.
class TransientCardView: ScribbleDrawnView {
    private var hideWork: DispatchWorkItem?
    /// (Ink Pop) Its entrance, exit and marks (docs/features/toast-motion.md).
    private(set) lazy var motor = ToastMotor(view: self, edge: motionEdge, face: { ($0 as? TransientCardView)?.faceRect ?? $0.bounds })
    /// The page edge it comes from.
    var motionEdge: ToastMotion.Edge { .top }
    /// (Ink Pop) It moves (the Copied toast, the page notice, zoom); others (the favourite preview) keep no motor.
    var hasInkPop: Bool { false }
    var ink: ToastInk { motor.ink }
    /// The card's face inside its checker offset.
    var faceRect: NSRect {
        let off = AereTheme.compactShadowOffset
        return NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
    }

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Hides the card (or runs `hide`) after `delay`, replacing a pending one. (Ink Pop) It goes at once, as before;
    /// its exit plays on a ghost.
    func scheduleHide(after delay: TimeInterval, _ hide: (() -> Void)? = nil) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let hide { hide() } else if self.hasInkPop { self.motor.leave { self.isHidden = true } } else { self.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func layout() {
        super.layout()
        guard hasInkPop else { return }
        layoutMarks()
        motor.layoutDidFinish()
    }

    /// Sets the marks' paths for the current size (subclasses).
    func layoutMarks() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if hasInkPop { ink.restyle() }
    }

    /// Draws the card inside its checker offset; returns the context, the face and the appearance for a mark on it.
    @discardableResult
    func drawCardFace(seed: String, radius: CGFloat = AereTheme.compactCornerRadius) -> (CGContext, NSRect, Bool)? {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: seed), dark: dark, radius: radius, offset: off)
        return (ctx, face, dark)
    }
}

// MARK: - Zoom indicator

/// "125 %" in a small card at the top of the page for a moment after ⌘+ / ⌘− / ⌘0.
final class ZoomIndicatorView: TransientCardView {
    private let label = ScribbleLabels.body("", size: 14, swatch: .ink, weight: .semibold)

    init() {
        super.init(identifier: "aere.zoomIndicator", label: "Zoom")
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let size = NSSize(width: 96, height: 40)
    override var motionEdge: ToastMotion.Edge { .none }
    override var hasInkPop: Bool { true }
    /// The last number roll (a newer one replaces it; tests read it).
    private(set) weak var numberRoll: CALayer?
    /// The zoom it shows (the roll's direction).
    private var shownZoom: Double?

    /// Shows it in a window or card of its own (a Fold, a Paper Plane, a web app): over `page`, in `host`'s coordinates.
    static func show(zoom: Double, in host: NSView, over page: NSRect) {
        let card = host.subviews.lazy.compactMap { $0 as? ZoomIndicatorView }.first ?? ZoomIndicatorView()
        if card.superview == nil { host.addSubview(card) }
        card.frame = NSRect(x: page.midX - size.width / 2, y: host.isFlipped ? page.minY + 14 : page.maxY - 14 - size.height,
                            width: size.width, height: size.height)
        card.show(zoom: zoom)
    }

    func show(zoom: Double) {
        let text = "\(Int((zoom * 100).rounded())) %"
        let again = motor.isShowing
        let previous = shownZoom
        shownZoom = zoom
        setAccessibilityValue(text)
        isHidden = false
        needsLayout = true
        scheduleHide(after: 1.5)
        // (Ink Pop) Pops in; stepped again while it shows, the number rolls (from below when zooming in) and a small
        // red "+" or "−" flicks up from the corner.
        let plan = ToastMotion.plan(for: self)
        guard again, let previous, label.stringValue != text, let plan, !plan.reduced else {
            label.stringValue = text
            motor.show(again: again)
            return
        }
        let zoomedIn = zoom > previous
        // The number rolls: two small text layers slide in a clip over the label (no snapshot; a quick ⌘+ ⌘+
        // replaces the last roll, nothing piles up). Zooming in, the new number comes in from below.
        let old = label.stringValue
        label.stringValue = text
        layoutSubtreeIfNeeded()
        let font = label.font ?? AereTheme.nsBodyFont(size: 14, weight: .semibold)
        let height = (text as NSString).size(withAttributes: [.font: font]).height
        // A band just taller than the number, so the slide stays inside the card's line.
        let textTop = label.frame.midY - height / 2
        let band = CGRect(x: label.frame.minX + 6, y: textTop - 2, width: label.frame.width - 12, height: height + 4)
        let rect = band.intersection(faceRect.insetBy(dx: 3, dy: 3))
        if rect.width > 2, rect.height > 2 {
            numberRoll = ToastMotion.rollText(old, to: text, font: font, color: ink.color(.ink), face: ink.color(.card), in: rect,
                                              textLeft: rect.minX, textTop: textTop, host: ink.root,
                                              up: zoomedIn, duration: AereMotion.Timing.Toast.zoomRoll,
                                              scale: window?.backingScaleFactor ?? 2, centered: true, replacing: numberRoll)
        }
        flick(plus: zoomedIn, dark: ink.dark)
    }

    /// The small red "+" / "−" that flicks up from the top-right corner and fades.
    private func flick(plus: Bool, dark: Bool) {
        typealias T = AereMotion.Timing.Toast
        let face = faceRect
        let center = CGPoint(x: face.maxX - 6, y: face.minY + 6)
        let mark = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.accent.cgColor(dark: dark), width: 2)
        mark.bounds = CGRect(x: -6, y: -6, width: 12, height: 12)
        mark.position = center
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -4, y: 0))
        path.addLine(to: CGPoint(x: 4, y: 0))
        if plus {
            path.move(to: CGPoint(x: 0, y: -4))
            path.addLine(to: CGPoint(x: 0, y: 4))
        }
        mark.path = path
        mark.opacity = 0
        ToastMotion.add(ToastMotion.basic("position.y", from: center.y, to: center.y - 10, duration: T.zoomFlick,
                                          timing: ToastMotion.easeOut), to: mark, key: "aere.toast.flick", delay: T.zoomFlickStart)
        ToastMotion.add(ToastMotion.basic("opacity", from: 1, to: 0, duration: T.zoomFlick, timing: ToastMotion.linear),
                        to: mark, key: "aere.toast.flickFade", delay: T.zoomFlickStart, unseenUntilStart: true)
        ToastMotion.addTemporary(mark, to: ink.root, lifetime: T.zoomFlickStart + T.zoomFlick)
    }

    override func layout() {
        super.layout()
        let height = label.fittingSize.height
        let off = AereTheme.compactShadowOffset
        label.frame = NSRect(x: 0, y: (bounds.height - off - height) / 2, width: bounds.width - off, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawCardFace(seed: "zoomIndicator", radius: AereTheme.cornerRadius)
    }
}
