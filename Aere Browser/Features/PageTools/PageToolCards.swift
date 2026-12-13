//
//  PageToolCards.swift
//  Aere Browser
//
//  M5 daily-driver cards: the downloads "popover" (an anchored overlay card over DownloadCenter), the site
//  settings card (zoom and remembered camera / microphone / location decisions for the page's origin), and
//  the transient zoom indicator.
//

import AppKit
import Foundation
import SwiftUI

// MARK: - Downloads

/// One download: name, status / progress, and Cancel (running) or Show in Finder (finished). (AI extras) A finished
/// file that Tidy Downloads renamed also offers "Keep Original Name" (`aere.downloadKeepOriginal.<name>`).
/// (Decisions 2026-12-13) A second button left of it: Pause (running, `aere.downloadPauseButton.<name>`), Resume
/// (paused, `aere.downloadResumeButton.<name>`) or Try Again (failed, `aere.downloadRetryButton.<name>`).
final class DownloadRowView: FlippedView {
    let item: DownloadItem
    let nameLabel: NSTextField
    let statusLabel = ScribbleLabels.body("", size: 11)
    let actionButton: ScribbleIconButton
    let keepOriginalButton: ScribbleIconButton
    let controlButton: ScribbleIconButton
    private var binding: ObservationLoop?
    var onPause: ((DownloadItem) -> Void)?
    var onResume: ((DownloadItem) -> Void)?
    var onRetry: ((DownloadItem) -> Void)?
    var onCancel: ((DownloadItem) -> Void)?
    var onReveal: ((DownloadItem) -> Void)?
    var onKeepOriginal: ((DownloadItem) -> Void)?

    static let height: CGFloat = 48

    init(item: DownloadItem) {
        self.item = item
        nameLabel = ScribbleLabels.body(item.displayName, size: 13, swatch: .ink, weight: .medium)
        actionButton = ScribbleIconButton(glyph: .close, identifier: "aere.downloadCancelButton.\(item.displayName)",
                                          label: "Cancel Download")
        keepOriginalButton = ScribbleIconButton(glyph: .undo, identifier: "aere.downloadKeepOriginal.\(item.displayName)",
                                                label: "Keep Original Name")
        controlButton = ScribbleIconButton(glyph: .pause, identifier: "aere.downloadPauseButton.\(item.displayName)",
                                           label: "Pause")
        super.init(frame: .zero)
        controlButton.target = self
        controlButton.action = #selector(controlClicked)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        actionButton.target = self
        actionButton.action = #selector(actionClicked)
        keepOriginalButton.target = self
        keepOriginalButton.action = #selector(keepOriginalClicked)
        [nameLabel, statusLabel, actionButton, keepOriginalButton, controlButton].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        binding = ObservationLoop { [weak self] in self?.update() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func update() {
        let name = item.displayName
        ScribbleLabels.identify(self, "aere.downloadRow.\(name)", label: name)
        nameLabel.stringValue = name
        let status: String
        switch item.status {
        case .inProgress:
            status = item.progress < 0 ? "Downloading…" : "\(Int((item.progress * 100).rounded())) %"
            actionButton.glyph = .close
            ScribbleLabels.identify(actionButton, "aere.downloadCancelButton.\(name)", label: "Cancel Download")
        case .finished:
            status = "Done"
            actionButton.glyph = .folder
            ScribbleLabels.identify(actionButton, "aere.downloadRevealButton.\(name)", label: "Show in Finder")
        case .paused:
            status = item.pausedText
            actionButton.glyph = .close
            ScribbleLabels.identify(actionButton, "aere.downloadCancelButton.\(name)", label: "Cancel Download")
        case .cancelled:
            status = "Cancelled"
        case .failed(let message):
            status = "Failed — \(message)"
        }
        actionButton.isHidden = !(item.status.isActive || item.status == .finished)
        // (Decisions 2026-12-13) Pause / Resume / Try Again.
        if item.canPause {
            controlButton.glyph = .pause
            ScribbleLabels.identify(controlButton, "aere.downloadPauseButton.\(name)", label: "Pause")
        } else if item.status == .paused {
            controlButton.glyph = .play
            ScribbleLabels.identify(controlButton, "aere.downloadResumeButton.\(name)", label: "Resume")
        } else if item.canRetry {
            controlButton.glyph = .reload
            ScribbleLabels.identify(controlButton, "aere.downloadRetryButton.\(name)", label: "Try Again")
        }
        controlButton.isHidden = !(item.canPause || item.status == .paused || item.canRetry)
        let offersOriginal = item.status == .finished && item.originalFilename != nil
        keepOriginalButton.isHidden = !offersOriginal
        if offersOriginal {
            ScribbleLabels.identify(keepOriginalButton, "aere.downloadKeepOriginal.\(name)", label: "Keep Original Name")
        }
        needsLayout = true
        statusLabel.stringValue = status
        setAccessibilityValue(status)
        needsDisplay = true
    }

    @objc private func actionClicked() {
        if item.status.isActive { onCancel?(item) } else if item.status == .finished { onReveal?(item) }
    }

    @objc private func controlClicked() {
        if item.status == .inProgress {
            onPause?(item)
        } else if item.status == .paused {
            onResume?(item)
        } else if item.status.isFailure {
            onRetry?(item)
        }
    }

    @objc private func keepOriginalClicked() {
        if item.status == .finished, item.originalFilename != nil { onKeepOriginal?(item) }
    }

    override func layout() {
        super.layout()
        // Visible buttons from the right edge: the action (Cancel / Show in Finder), then Pause / Resume / Try Again, then
        // Keep Original Name.
        var x = bounds.width
        for button in [actionButton, controlButton, keepOriginalButton] where !button.isHidden {
            button.frame = NSRect(x: x - 28, y: 8, width: 28, height: 28)
            x -= 32
        }
        let width = x + 4 - 8
        nameLabel.frame = NSRect(x: 0, y: 4, width: width, height: nameLabel.fittingSize.height)
        statusLabel.frame = NSRect(x: 0, y: nameLabel.frame.maxY + 1, width: width, height: statusLabel.fittingSize.height)
    }

    /// The progress line: the red cursor ink, like the address pill's loading line, over a faint hand-drawn track
    /// (2026-12-10: the track shows the whole length, so an unknown size still reads as "downloading").
    override func draw(_ dirtyRect: NSRect) {
        guard item.status.isActive, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let leftmost = [actionButton, controlButton].filter { !$0.isHidden }.map(\.frame.minX).min() ?? bounds.width
        let full = leftmost - 8
        let y = bounds.height - 4
        let seed = AereTheme.seed(for: item.displayName)
        ctx.setLineCap(.round)
        let track = ScribblePen.linePoints(from: CGPoint(x: 0, y: y), to: CGPoint(x: max(4, full), y: y),
                                           seed: seed &+ 1, wobble: 0.4, step: 6)
        ctx.addPath(ScribblePen.curve(through: track).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        guard item.progress > 0 else { return }
        let width = full * CGFloat(min(1, item.progress))
        let points = ScribblePen.linePoints(from: CGPoint(x: 0, y: y), to: CGPoint(x: max(4, width), y: y),
                                            seed: seed, wobble: 0.4, step: 6)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        // (Decisions 2026-12-13) A paused download's line stays where it stopped, in quieter ink.
        ctx.setStrokeColor((item.status == .paused ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.accent).cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.strokePath()
    }
}

final class DownloadsCard: OverlayCardView {
    let center: DownloadCenter
    /// Which items this window lists: a normal window never shows incognito downloads; an incognito window shows
    /// only its own.
    let includes: @MainActor (DownloadItem) -> Bool
    private let list = FlippedView()
    private let emptyLabel = ScribbleLabels.body("Nothing downloaded yet.", size: 12)
    private(set) var clearButton: ScribbleNSButton!
    private(set) var rows: [DownloadRowView] = []
    private var binding: ObservationLoop?
    /// (2026-12-10) The finished downloads this card lists, each time that set changes: they are seen, so the
    /// sidebar's Downloads button drops its "new file" dot.
    var onSeen: (([UUID]) -> Void)? { didSet { reportSeen() } }

    static let maxRows = 8

    init(center: DownloadCenter, includes: @escaping @MainActor (DownloadItem) -> Bool = { @MainActor in !$0.isPrivate }) {
        self.center = center
        self.includes = includes
        super.init(identifier: "aere.downloadsPopover", title: "Downloads")
        clearButton = .make("Clear", identifier: "aere.downloadsClearButton", target: self, action: #selector(clearClicked))
        [list, emptyLabel, clearButton].forEach(addSubview)
        binding = ObservationLoop { [weak self] in
            self?.reload()
            self?.reportSeen()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func reportSeen() {
        let finished = center.items.filter(includes).filter { $0.status == .finished }.map(\.id)
        if !finished.isEmpty { onSeen?(finished) }
    }

    /// Rebuilds rows when the list changes (rows update their own progress).
    private func reload() {
        let items = Array(center.items.filter(includes).suffix(Self.maxRows).reversed())
        guard items.map(\.id) != rows.map(\.item.id) else { return }
        rows.forEach { $0.removeFromSuperview() }
        rows = items.map { item in
            let row = DownloadRowView(item: item)
            row.onCancel = { [weak self] item in self?.center.cancel(item) }
            row.onPause = { [weak self] item in self?.center.pause(item) }
            row.onResume = { [weak self] item in self?.center.resume(item) }
            row.onRetry = { [weak self] item in self?.center.retry(item) }
            row.onReveal = { [weak self] item in self?.center.reveal(item) }
            row.onKeepOriginal = { [weak self] item in self?.center.restoreOriginalName(item) }
            list.addSubview(row)
            return row
        }
        emptyLabel.isHidden = !rows.isEmpty
        clearButton.isHidden = rows.isEmpty
        superview?.needsLayout = true
        needsLayout = true
    }

    override func overlayDidDismiss() {
        binding?.cancel()
        binding = nil
    }

    @objc private func clearClicked() {
        let listed = Set(center.items.filter(includes).map(\.id))
        center.clearInactive { listed.contains($0.id) }
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += rows.isEmpty ? 30 : CGFloat(rows.count) * DownloadRowView.height + 44
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(320, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        emptyLabel.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: emptyLabel.fittingSize.height)
        list.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: CGFloat(rows.count) * DownloadRowView.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * DownloadRowView.height, width: rect.width,
                               height: DownloadRowView.height)
        }
        let size = clearButton.intrinsicContentSize
        clearButton.frame = NSRect(x: rect.maxX - size.width, y: list.frame.maxY + 8, width: size.width, height: size.height)
    }
}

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
    }

    private var rows: [Row] = []
    private var rowViews: [(label: NSTextField, value: NSTextField, button: ScribbleNSButton, secondary: ScribbleNSButton?)] = []
    private let emptyLabel = ScribbleLabels.body("Nothing remembered for this site.", size: 12)
    var onAction: ((String) -> Void)?
    /// (M6) Content blocking for this site.
    let blockerToggle = ScribbleToggle(identifier: "aere.contentBlockerToggle", label: "Block ads and trackers on this site")
    private let blockerLabel = ScribbleLabels.body("Block ads and trackers", size: 13, swatch: .ink, weight: .medium)
    var onToggleBlocking: ((Bool) -> Void)?
    /// (M12a) "Forget This Site": the site's history and website data. The first press arms it ("Forget
    /// history and data?", value "armed"); the second forgets. Hidden in incognito windows.
    private(set) var forgetButton: ScribbleNSButton!
    var onForget: (() -> Void)?
    private var isForgetArmed = false

    init(host: String) {
        super.init(identifier: "aere.sitePermissionsCard", title: host.isEmpty ? "This Site" : host)
        blockerToggle.target = self
        blockerToggle.action = #selector(blockerToggled)
        forgetButton = .make("Forget This Site", identifier: "aere.siteForgetButton", target: self,
                             action: #selector(forgetClicked))
        forgetButton.setAccessibilityValue("")
        forgetButton.isHidden = true
        blockerLabel.identifier = NSUserInterfaceItemIdentifier("aere.contentBlockerLabel")
        [emptyLabel, blockerToggle, blockerLabel, forgetButton].forEach(addSubview)
        setBlocking(isOn: nil)
    }

    /// Shows "Forget This Site" (persistent profiles only).
    func setForgetAvailable(_ available: Bool) {
        forgetButton.isHidden = !available
        needsLayout = true
    }

    @objc private func forgetClicked() {
        if isForgetArmed {
            onForget?()
            return
        }
        isForgetArmed = true
        forgetButton.title = "Forget history and data?"
        forgetButton.setAccessibilityValue("armed")
        superview?.needsLayout = true
        needsLayout = true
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
            entry.toggle.isOn = settings.effectiveFlag(entry.column, profile: profile, url: privacyURL)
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
        settings.setFlag(sender.isOn, entry.column, profile: profile, url: privacyURL)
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
        attachPrivacyControls(profile: tab.profile, url: tab.state.url)
    }

    private var privacyHeight: CGFloat { privacyToggles.isEmpty ? 0 : CGFloat(privacyToggles.count) * 30 + 36 }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setRows(_ rows: [Row]) {
        self.rows = rows
        rowViews.forEach {
            $0.label.removeFromSuperview(); $0.value.removeFromSuperview(); $0.button.removeFromSuperview()
            $0.secondary?.removeFromSuperview()
        }
        rowViews = rows.enumerated().map { index, row in
            let label = ScribbleLabels.body(row.label, size: 13, swatch: .ink, weight: .medium)
            let value = ScribbleLabels.body(row.value, size: 12)
            ScribbleLabels.identify(value, "aere.sitePermissionValue.\(row.key)", label: row.label)
            value.setAccessibilityValue(row.value)
            let button = ScribbleNSButton.make(row.actionTitle, identifier: row.actionIdentifier, target: self,
                                               action: #selector(rowAction(_:)))
            button.tag = index
            [label, value, button].forEach(addSubview)
            var secondary: ScribbleNSButton?
            if let title = row.secondaryTitle, let identifier = row.secondaryIdentifier {
                let extra = ScribbleNSButton.make(title, identifier: identifier, target: self,
                                                  action: #selector(rowSecondaryAction(_:)))
                extra.tag = index
                addSubview(extra)
                secondary = extra
            }
            return (label, value, button, secondary)
        }
        emptyLabel.isHidden = !rows.isEmpty
        superview?.needsLayout = true
        needsLayout = true
    }

    @objc private func rowAction(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        onAction?(rows[sender.tag].key)
    }

    @objc private func rowSecondaryAction(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        onAction?(rows[sender.tag].key + ".reset")
    }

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
            let y = rect.minY + CGFloat(index) * rowHeight
            let size = views.button.intrinsicContentSize
            views.button.frame = NSRect(x: rect.maxX - size.width, y: y, width: size.width, height: size.height)
            var leftmost = views.button.frame.minX
            if let secondary = views.secondary {
                let extra = secondary.intrinsicContentSize
                secondary.frame = NSRect(x: leftmost - 6 - extra.width, y: y, width: extra.width, height: extra.height)
                leftmost = secondary.frame.minX
            }
            let width = leftmost - 8 - rect.minX
            views.label.frame = NSRect(x: rect.minX, y: y + 2, width: width, height: views.label.fittingSize.height)
            views.value.frame = NSRect(x: rect.minX, y: views.label.frame.maxY, width: width,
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

    /// Hides the card (or runs `hide`) after `delay`, replacing a pending one.
    func scheduleHide(after delay: TimeInterval, _ hide: (() -> Void)? = nil) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let hide { hide() } else { self.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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

    func show(zoom: Double) {
        let text = "\(Int((zoom * 100).rounded())) %"
        label.stringValue = text
        setAccessibilityValue(text)
        isHidden = false
        needsLayout = true
        scheduleHide(after: 1.5)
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
