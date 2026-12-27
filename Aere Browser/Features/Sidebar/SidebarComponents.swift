//
//  SidebarComponents.swift
//  Aere Browser
//
//  AppKit building blocks of the sidebar: the address pill (with the untangling loading mark, security
//  glyph and red progress line), section headers, the New Tab row, tab rows, folder rows, Favorites tiles,
//  and the Space dots.
//  Everything is an NSView so E2E tests can find, press and capture it in-process.
//

import AppKit
import SwiftUI

// MARK: - Address pill

/// Arc-style URL pill. Shows the current host; clicking it opens the Command Bar on the current address.
final class AddressPillView: ScribbleDrawnView {
    var onActivate: (() -> Void)?

    let indicator = AereBrowserMarkView()
    private let label = NSTextField(labelWithString: "")
    private let securityGlyph = GlyphView(glyph: .lock)
    /// (2026-12-10 privacy) A quiet "Not secure" caption beside the open lock. It is the first thing to go when the host
    /// doesn't fit beside it. Safari doesn't warn for local servers, so loopback / localhost hosts get none; developer
    /// mode pages (a dev server on http is normal) get none either.
    private let notSecureLabel = NSTextField(labelWithString: "Not secure")
    private var isNotSecure = false
    private var httpsFellBack = false
    /// Under the XCTest host / `--ui-testing` the caption is off (fixture pages are plain http on loopback and older
    /// tests read the pill's ordinary face) unless a test turns it on here; then loopback counts as not secure too.
    /// Reset to false in tearDown.
    nonisolated(unsafe) static var notSecureCaptionUnderTests = false
    private var progress: Double = 0
    private var isLoading = false
    private var binding: ObservationLoop?
    /// The host as `URLDisplay` gives it; the label shows it shortened to fit (`URLDisplay.shortened`).
    private var fullHost = ""
    /// Whether the label is in its placeholder colour (nil until the first `apply`).
    private var showsPlaceholder: Bool?
    private var isPressed = false { didSet { needsDisplay = true } }
    /// Room kept free at the right end for buttons laid over the pill (Reader, Site Settings).
    var trailingInset: CGFloat = 0 { didSet { needsLayout = true } }
    /// (M10) The page tools laid over the pill's right end take ~100 pt of a 228 pt pill, which left the host
    /// ~50 pt ("…lla.org" for MDN). When the host doesn't fit beside them, they fade out and the host gets the
    /// room; pointing at the pill brings them back (like Arc). Called with whether the tools should show.
    var onToolsVisibilityChange: ((ToolsMode) -> Void)?
    /// (M12d QA) Room for the one tool that stays when the others fade: the translate glyph, an offer that only
    /// shows on pages in another language. With all five tools the host had ~29 pt, so the glyph was faded on
    /// every real host ("127.0.0.1" included) and only appeared while pointing at the pill (#144). 0 = no such tool.
    var compactInset: CGFloat = 0 { didSet { if compactInset != oldValue { needsLayout = true } } }
    /// All tools; only the compact one (the translate glyph) at the pill's end; none.
    enum ToolsMode { case all, compact, none }
    private(set) var toolsMode: ToolsMode = .all
    /// Whether all the page tools show (they always do when the host fits beside them).
    var showsTools: Bool { toolsMode == .all }
    private var isHovering = false { didSet { if isHovering != oldValue { needsLayout = true } } }
    private var hoverArea: NSTrackingArea?
    /// (2026-12-10) Developer mode: the pill shows host:port and the path (`DevMode`), the right-click menu offers the
    /// per-site switch. `fullHost` then holds host:port (the fit rules measure that), `devPath` the rest.
    var menuProvider: (() -> NSMenu?)?
    private(set) var isDeveloper = false
    private var devPath = ""
    private var lastHost = ""
    private var lastURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.addressDisplay")
        setAccessibilityIdentifier("aere.addressDisplay")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Address")

        indicator.showsShadow = false
        indicator.identifier = NSUserInterfaceItemIdentifier("aere.loadingIndicator")
        indicator.setAccessibilityIdentifier("aere.loadingIndicator")
        securityGlyph.identifier = NSUserInterfaceItemIdentifier("aere.securityIndicator")
        securityGlyph.setAccessibilityIdentifier("aere.securityIndicator")
        securityGlyph.setAccessibilityElement(true)
        securityGlyph.setAccessibilityRole(.image)

        label.font = AereTheme.nsBodyFont(size: 13, weight: .medium)
        label.textColor = AereTheme.Swatch.ink.nsColor
        // Head truncation keeps the end of the host (the registrable domain) visible if even that doesn't fit.
        label.lineBreakMode = .byTruncatingHead
        label.cell?.usesSingleLineMode = true
        notSecureLabel.font = AereTheme.nsBodyFont(size: 10.5, weight: .regular)
        notSecureLabel.textColor = AereTheme.Swatch.warningText.nsColor
        notSecureLabel.lineBreakMode = .byClipping
        notSecureLabel.cell?.usesSingleLineMode = true
        notSecureLabel.isHidden = true
        notSecureLabel.identifier = NSUserInterfaceItemIdentifier("aere.addressPill.notSecure")
        notSecureLabel.setAccessibilityIdentifier("aere.addressPill.notSecure")
        [indicator, label, notSecureLabel, securityGlyph].forEach(addSubview)
        bind(to: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// What the pill shows (the host, punycode for IDNs), for tests.
    var shownText: String { label.stringValue }
    /// Whether the label's text fits its width (false = AppKit truncates it on screen), for tests.
    var shownTextFits: Bool {
        let font = label.font ?? AereTheme.nsBodyFont(size: 13, weight: .medium)
        return (label.stringValue as NSString).size(withAttributes: [.font: font]).width + 5 <= label.frame.width
    }

    func bind(to tab: BrowserTabHandle?) {
        binding?.cancel()
        guard let tab else {
            binding = nil
            apply(host: "", url: nil, loading: false, progress: 0, security: .none, fellBack: false, certificateException: false)
            AgentDecorationSlot.sync(&agentSlot, surface: .pill, in: self, tabID: nil, state: nil) { _ in }
            return
        }
        binding = ObservationLoop { [weak self] in
            let state = tab.state
            self?.apply(host: state.displayHost, url: state.shownURL, loading: state.isLoading,
                        progress: state.estimatedProgress, security: state.security,
                        fellBack: state.httpsUpgradeStatus == .fellBack,
                        certificateException: state.usesCertificateException)
            // (M18) "<Agent> is browsing" is drawn by Agents/Sessions into this slot.
            guard let self else { return }
            AgentDecorationSlot.sync(&self.agentSlot, surface: .pill, in: self, tabID: tab.id,
                                     state: state.agentControl) { self.addSubview($0) }
        }
    }

    /// (M18) The agent marking's attachment point (only while the pill shows an agent-controlled tab).
    private(set) var agentSlot: AgentDecorationSlot?
    /// (Your Machines) The page comes from another Mac (`RemotePages`).
    private var isOnOtherMac = false

    /// (2026-12-10) Turns the developer face on or off for `url` (the page the pill shows).
    func setDeveloper(_ on: Bool, url: URL?) {
        let active = on && url != nil
        guard active != isDeveloper || (active && url != lastURL) else { return }
        isDeveloper = active
        label.lineBreakMode = active ? .byTruncatingTail : .byTruncatingHead
        setAccessibilityHelp(active ? "developer" : nil)
        applyHostParts()
    }

    private func applyHostParts() {
        let developerURL = isDeveloper ? lastURL : nil
        let otherMac = RemotePages.shared.shownHost(of: lastURL)
        isOnOtherMac = otherMac != nil
        let host = otherMac ?? developerURL.map { DevMode.hostAndPort(of: $0) }.flatMap { $0.isEmpty ? nil : $0 } ?? lastHost
        devPath = developerURL.map { DevMode.pathAndQuery(of: $0) } ?? ""
        if fullHost != host { needsLayout = true }
        fullHost = host
        fitLabel()
        needsLayout = true
    }

    private func apply(host: String, url: URL?, loading: Bool, progress: Double, security: TabWebState.Security,
                       fellBack: Bool, certificateException: Bool) {
        lastHost = host
        lastURL = url
        let developerURL = isDeveloper ? url : nil
        let otherMac = RemotePages.shared.shownHost(of: url)
        isOnOtherMac = otherMac != nil
        let shownHost = otherMac ?? developerURL.map { DevMode.hostAndPort(of: $0) }.flatMap { $0.isEmpty ? nil : $0 } ?? host
        devPath = developerURL.map { DevMode.pathAndQuery(of: $0) } ?? ""
        if fullHost != shownHost { needsLayout = true }
        fullHost = shownHost
        fitLabel()
        if showsPlaceholder != host.isEmpty {
            showsPlaceholder = host.isEmpty
            label.textColor = (host.isEmpty ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).nsColor
        }
        // (M7) Never expose a URL's user:password, even to accessibility clients.
        // (Shell memory) Everything below is set only when it differs: the binding re-runs on every progress tick of a
        // load (estimatedProgress), and each set re-registered the tooltip or posted an accessibility change for
        // nothing; only the progress line needs those ticks.
        let urlValue = url.map(URLDisplay.withoutCredentials)?.absoluteString ?? ""
        if accessibilityValue() as? String != urlValue { setAccessibilityValue(urlValue) }
        indicator.mode = loading ? .working : .still
        let indicatorValue = loading ? "loading" : "idle"
        if indicator.accessibilityValue() as? String != indicatorValue { indicator.setAccessibilityValue(indicatorValue) }
        securityGlyph.glyph = security == .secure ? .lock : .openLock
        if securityGlyph.isHidden != (security == .none) { securityGlyph.isHidden = security == .none }
        securityGlyph.tint = security == .notSecure ? .warningText : .inkSecondary
        if securityGlyph.accessibilityValue() as? String != security.rawValue {
            securityGlyph.setAccessibilityValue(security.rawValue)
        }
        let fellBackLabel = "Not secure — this site doesn't offer HTTPS"
        // (Pages 2026-12-13) A certificate the person chose to visit anyway is named as the reason.
        let certificateLabel = "Not secure — you chose to visit despite a certificate problem"
        let securityLabel = security == .secure ? "Secure connection"
            : (certificateException ? certificateLabel : (fellBack ? fellBackLabel : "Not secure"))
        if securityGlyph.accessibilityLabel() != securityLabel { securityGlyph.setAccessibilityLabel(securityLabel) }
        let securityTip = security == .secure ? nil : (certificateException ? certificateLabel : (fellBack ? fellBackLabel : nil))
        if securityGlyph.toolTip != securityTip { securityGlyph.toolTip = securityTip }
        let captionApplies = security == .notSecure && (certificateException || Self.captionApplies(to: url))
        if captionApplies != isNotSecure || fellBack != httpsFellBack {
            isNotSecure = captionApplies
            httpsFellBack = fellBack
            needsLayout = true
        }
        // (#1033) The pill draws only its face and, while loading, the progress line: a tab switch between two
        // idle pages changes neither.
        if loading != isLoading || (loading && progress != self.progress) { needsDisplay = true }
        self.isLoading = loading
        self.progress = progress
    }

    /// Whether a page at `url` is offered the "Not secure" caption (see `notSecureLabel`).
    private static func captionApplies(to url: URL?) -> Bool {
        let options = AereLaunchOptions.current
        let underTests = options.isXCTestHost || options.isUITesting
        if underTests { return notSecureCaptionUnderTests }
        guard let host = url?.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return true }
        let loopback = host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
            || host == "[::1]" || host.hasPrefix("127.")
        return !loopback
    }

    /// Whether the "Not secure" caption shows, for tests.
    var showsNotSecureCaption: Bool { !notSecureLabel.isHidden }

    override func layout() {
        super.layout()
        let h = bounds.height
        indicator.frame = NSRect(x: 10, y: (h - 16) / 2, width: 24, height: 16)
        let font = label.font ?? AereTheme.nsBodyFont(size: 13, weight: .medium)
        let hostWidth = (fullHost as NSString).size(withAttributes: [.font: font]).width + 5
        // With no page the tools have nothing to act on, so they give the placeholder their room (#106).
        let room = bounds.width - 42 - 32
        var mode = ToolsMode.none
        if !fullHost.isEmpty {
            if isHovering || hostWidth <= room - trailingInset {
                mode = .all
            } else if compactInset > 0 {
                // The compact tool may shorten the host by whole leading labels, never past its registrable domain
                // (M10): it shows only when what `URLDisplay.shortened` keeps fits beside it.
                let width = room - compactInset
                let measure = { (text: String) in (text as NSString).size(withAttributes: [.font: font]).width + 5 }
                let shortened = URLDisplay.shortened(host: fullHost) { measure($0) <= width }
                if measure(shortened) <= width { mode = .compact }
            }
        }
        let inset: CGFloat = switch mode {
        case .all: trailingInset
        case .compact: compactInset
        case .none: 0
        }
        securityGlyph.frame = NSRect(x: bounds.width - 28 - inset, y: (h - 18) / 2, width: 18, height: 18)
        let labelHeight = label.fittingSize.height
        // The hidden security glyph's slot goes to the label too (it is hidden whenever there is no page).
        let trailing: CGFloat = securityGlyph.isHidden ? 10 : 32
        var labelWidth = bounds.width - 42 - trailing - inset
        // The caption sits left of the lock; it shows only if the whole host still fits beside it (#95 / #97: the
        // host and the lock are never pushed out for it).
        var captionShown = false
        if isNotSecure, !isDeveloper, !securityGlyph.isHidden, !fullHost.isEmpty {
            let captionFont = notSecureLabel.font ?? font
            let captionWidth = ceil((notSecureLabel.stringValue as NSString).size(withAttributes: [.font: captionFont]).width) + 4
            if hostWidth + captionWidth + 6 <= labelWidth {
                captionShown = true
                labelWidth -= captionWidth + 6
                let captionHeight = ceil(notSecureLabel.fittingSize.height)
                notSecureLabel.frame = NSRect(x: 42 + labelWidth + 6, y: (h - captionHeight) / 2, width: captionWidth,
                                              height: captionHeight)
            }
        }
        if notSecureLabel.isHidden == captionShown { notSecureLabel.isHidden = !captionShown }
        label.frame = NSRect(x: 42, y: (h - labelHeight) / 2, width: labelWidth, height: labelHeight)
        fitLabel()
        if mode != toolsMode {
            toolsMode = mode
            onToolsVisibilityChange?(mode)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&hoverArea, active: .activeInActiveApp)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    /// What the label was last fitted to (host, developer path, developer face, label width): the same inputs give
    /// the same text and tooltip, so a progress tick of a load doesn't measure the host again (`URLDisplay.shortened`
    /// measures a candidate per dropped label) or re-register the tooltip.
    private var lastFit: FitInputs?

    private struct FitInputs: Equatable {
        let host: String
        let path: String
        let developer: Bool
        let width: CGFloat
    }

    /// Puts the host in the label, dropping leading labels until it fits the label's width.
    private func fitLabel() {
        let inputs = FitInputs(host: fullHost, path: devPath, developer: isDeveloper, width: label.frame.width)
        if let lastFit, lastFit == inputs { return }
        lastFit = inputs
        guard !fullHost.isEmpty else {
            label.stringValue = "Search or enter address"
            toolTip = nil
            return
        }
        let width = label.frame.width
        let font = label.font ?? AereTheme.nsBodyFont(size: 13, weight: .medium)
        if isDeveloper {
            // The whole address (host:port stays in front: AppKit cuts the path's tail when it doesn't fit).
            let gap = isOnOtherMac && !devPath.isEmpty ? "  " : ""
            let text = (isOnOtherMac ? otherMacHost(in: width, font) : fullHost) + gap + devPath
            if label.stringValue != text { label.stringValue = text }
            toolTip = fullHost + gap + devPath
            return
        }
        label.lineBreakMode = isOnOtherMac ? .byTruncatingTail : .byTruncatingHead
        let text = isOnOtherMac ? otherMacHost(in: width, font) : width < 1 ? fullHost : URLDisplay.shortened(host: fullHost) { candidate in
            (candidate as NSString).size(withAttributes: [.font: font]).width + 5 <= width
        }
        if label.stringValue != text { label.stringValue = text }
        toolTip = fullHost
    }

    /// "localhost:3000 on Mac mini", or ":3000 on Mac mini" where that is too long: which Mac it is matters most.
    private func otherMacHost(in width: CGFloat, _ font: NSFont) -> String {
        guard width >= 1, fullHost.hasPrefix("localhost:"),
              (fullHost as NSString).size(withAttributes: [.font: font]).width + 5 > width else { return fullHost }
        return String(fullHost.dropFirst("localhost".count))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "address")
        let sink: CGFloat = isPressed ? 1 : 0
        let face = bounds.insetBy(dx: 1, dy: 1).offsetBy(dx: sink, dy: sink)
        let body = ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath
        ctx.addPath(body)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark).copy(alpha: 0.75)!)
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()

        // Progress: the cursor-red line inks itself along the bottom edge while the page loads.
        if isLoading {
            let width = max(6, (face.width - 20) * CGFloat(max(0.05, progress)))
            let y = face.maxY - 4
            let points = ScribblePen.linePoints(from: CGPoint(x: face.minX + 10, y: y),
                                                to: CGPoint(x: face.minX + 10 + width, y: y), seed: seed, wobble: 0.4,
                                                step: 6)
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2.2)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func mouseDown(with event: NSEvent) { isPressed = true }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onActivate?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}

/// Draws one ScribbleGlyph.
final class GlyphView: NSView {
    var glyph: ScribbleGlyph { didSet { if glyph != oldValue { needsDisplay = true } } }
    var tint: AereTheme.Swatch = .inkSecondary { didSet { if tint != oldValue { needsDisplay = true } } }

    init(glyph: ScribbleGlyph) {
        self.glyph = glyph
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(glyph.path(in: bounds, seed: 5))
        ctx.setStrokeColor(tint.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Section header

/// Serif-italic section title with a red marker underline (AppKit twin of ScribbleSectionHeader).
final class SectionHeaderView: NSView {
    let title: String

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: AereTheme.nsTitleFont(size: 15, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.nsColor]
    }

    /// The red underline's box (the title's size decides it).
    var underlineRect: CGRect {
        let size = (title as NSString).size(withAttributes: attributes)
        return CGRect(x: 0, y: size.height - 1, width: size.width + 8, height: 6)
    }

    // MARK: Working (Ink Threads, 2026-12-18)

    /// While Group Tabs works, the underline is the ink trail (the agents' working mark), written in the same red.
    private var feed: InkFeedLayer?
    var isWorking: Bool { feed != nil }
    var isFeedAnimating: Bool { feed?.isAnimating ?? false }

    func setWorking(_ working: Bool) {
        guard working != isWorking else { return }
        if working {
            wantsLayer = true
            let feed = InkFeedLayer()
            layer?.addSublayer(feed)
            self.feed = feed
            configureFeed()
            feed.start()
            setAccessibilityValue("Grouping…")
        } else {
            feed?.stop()
            feed?.removeFromSuperlayer()
            feed = nil
            setAccessibilityValue(nil)
        }
        needsDisplay = true
    }

    private func configureFeed() {
        guard let feed else { return }
        let box = underlineRect
        // A little taller than the header, so the wave's crests aren't cut.
        feed.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, box.maxY + 4))
        let accent = AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
        feed.configure(geometry: .init(penX: box.maxX, midY: box.midY, amplitude: 2, wavelength: 9,
                                       lineWidth: AereTheme.marker * 0.8, fadeLeft: min(12, box.width / 3)),
                       ink: accent, penColor: accent)
    }

    override func layout() {
        super.layout()
        configureFeed()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        configureFeed()
    }

    /// The run's grouping went in: a red tick and a sparkle beside the underline for a moment.
    func playDoneMark() {
        guard let plan = ToastMotion.plan(for: self) else { return }
        wantsLayer = true
        guard let host = layer else { return }
        let box = underlineRect
        TidyDoneMark.play(in: host, at: CGPoint(x: box.maxX + 6, y: box.minY - 6),
                          dark: AereTheme.Swatch.isDark(effectiveAppearance), reduced: plan.reduced)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        (title as NSString).draw(at: CGPoint(x: 2, y: 0), withAttributes: attributes)
        guard feed == nil else { return }
        let underline = underlineRect
        ctx.addPath(ScribblePen.underline(in: underline, seed: AereTheme.seed(for: title)).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker * 0.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

// MARK: - New Tab row

final class NewTabRowButton: NSButton, HoverTipped {
    /// (Tips from Cue) A hover tip instead of the plain tooltip; VoiceOver keeps the words.
    var hasHoverTip = false {
        didSet {
            guard hasHoverTip, let words = toolTip else { return }
            setAccessibilityHelp(words)
            toolTip = nil
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = "New Tab"
        setButtonType(.momentaryChange)
        focusRingType = .none
        identifier = NSUserInterfaceItemIdentifier("aere.newTabButton")
        setAccessibilityIdentifier("aere.newTabButton")
        setAccessibilityLabel("New Tab")
        toolTip = "New Tab (⌘T)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "newTab")
        if isHovering || isHighlighted {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 8, seed: seed, wobble: 0.5,
                                                     outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }
        // (Tabs on top) A plus after the last tab.
        let isSquare = bounds.width < 60
        ctx.addPath(ScribbleGlyph.plus.path(in: CGRect(x: isSquare ? (bounds.width - 18) / 2 : 8, y: (bounds.height - 18) / 2, width: 18, height: 18), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.strokePath()
        guard !isSquare else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 13, weight: .medium),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: CGPoint(x: 34, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

// MARK: - Tab row

/// One tab in the Today list. Selected = a raised card with checker shadow; hover = faint ink wash.
/// The row binds to its own tab's state only.
final class TabRowView: ScribbleDrawnView, SidebarRenamableRow {
    let tab: BrowserTabHandle
    var dragItemID: UUID { tab.id }
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var keysProvider: (() -> ItemRowKeys)?
    private let rename = SidebarRowRename()
    /// (M13a) The icon of a pinned tab that left its home URL was clicked.
    var onGoHome: (() -> Void)?
    /// (M13a) The speaker was clicked.
    var onToggleMute: (() -> Void)?
    /// (M13a) A pinned tab's home URL (`SidebarItem.url`); nil for Today tabs. The row shows "/" when the tab has
    /// navigated away from it (`PinnedHome`).
    var homeURL: URL? {
        didSet {
            guard homeURL != oldValue else { return }
            updateHomeMarker()
            updateUnreadBadge()
        }
    }
    /// Nesting level inside Pinned folders (indents the row).
    var depth = 0 { didSet { if depth != oldValue { needsLayout = true; needsDisplay = true } } }

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            updateAccessibilityValue()
            updateCloseVisibility()
            needsDisplay = true
        }
    }

    /// VoiceOver reads the row, not its children: "selected" and (Live Folder items) "unread" go in its value.
    private func updateAccessibilityValue() {
        setAccessibilityValue([isSelected ? "selected" : nil, isLiveUnread ? "unread" : nil].compactMap { $0 }.joined(separator: ", "))
    }

    /// Shown beside the selected tab in a Split View: drawn as an outlined (unshadowed) card.
    var isInSplit = false {
        didSet {
            guard isInSplit != oldValue else { return }
            setAccessibilityHelp(isInSplit ? "split" : nil)
            needsDisplay = true
        }
    }

    /// (Split staples) The row sits in its split's card (`SplitStapleView`), which draws the card: the row draws
    /// only its hover wash.
    var isStapled = false {
        didSet { if isStapled != oldValue { needsDisplay = true } }
    }

    /// (Tabs on top) It stands in the line across the top (nil: a row of the list).
    var divider: DividerLook? {
        didSet {
            guard divider != oldValue else { return }
            updateCloseVisibility()
            needsLayout = true
            needsDisplay = true
        }
    }
    private var isIcon: Bool { divider != nil && bounds.width < DividerFace.iconOnly }

    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton: ScribbleIconButton
    /// (M13a) Shown while the tab makes sound or is muted. Value "playing" / "muted".
    let muteButton: ScribbleIconButton
    /// (M14) The row is an unopened item of a Live Folder: the dot shows until it is opened.
    var isLiveUnread = false {
        didSet {
            guard isLiveUnread != oldValue else { return }
            unreadDot.isHidden = !isLiveUnread
            updateAccessibilityValue()
            needsLayout = true
        }
    }

    /// (M13a) "/" after the icon while a pinned tab is away from its home URL.
    let homeButton: PinnedHomeButton
    /// Made the first time the tab loads: most rows of a restored session are unloaded tabs that never show it.
    private var loadingMark: AereBrowserMarkView?
    /// (M14) The unread dot of a Live Folder's feed item (`aere.liveFolderUnreadDot.<id>`).
    let unreadDot: LiveUnreadDotView
    /// (2026-12-10) A pinned row's unread count from the page's own title (`aere.unreadBadge.<id>`); never in incognito.
    let unreadBadge: UnreadBadgeView
    private var rawTitle = ""
    private var badgeLetter = ""
    private var isLoading = false
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            updateCloseVisibility()
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?
    private var binding: ObservationLoop?

    static let height: CGFloat = 34

    init(tab: BrowserTabHandle) {
        self.tab = tab
        let id = tab.id.uuidString
        closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.tabCloseButton.\(id)", label: "Close Tab")
        muteButton = ScribbleIconButton(glyph: .speaker, identifier: "aere.tabMuteButton.\(id)", label: "Mute Tab")
        homeButton = PinnedHomeButton(tabID: tab.id)
        unreadDot = LiveUnreadDotView(itemID: tab.id)
        unreadBadge = UnreadBadgeView(itemID: tab.id)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        identifier = NSUserInterfaceItemIdentifier("aere.tabRow.\(id)")
        setAccessibilityIdentifier("aere.tabRow.\(id)")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)

        titleLabel.font = AereTheme.nsBodyFont(size: 13)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        closeButton.lineWidth = 1.4
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        muteButton.lineWidth = 1.4
        muteButton.glyphOutset = 3
        muteButton.target = self
        muteButton.action = #selector(muteClicked)
        muteButton.isHidden = true
        homeButton.target = self
        homeButton.action = #selector(homeClicked)
        homeButton.isHidden = true
        [titleLabel, homeButton, muteButton, unreadDot, unreadBadge, closeButton].forEach(addSubview)
        unreadDot.isHidden = true
        updateCloseVisibility()

        binding = ObservationLoop { [weak self] in self?.applyTabState() }
    }

    /// Shows the tab's current state (the binding's body).
    private func applyTabState() {
        let state = tab.state
        apply(title: state.displayTitle, host: state.displayHost, loading: state.isLoading,
              crashed: state.isCrashed, hibernated: state.isHibernated)
        favicon = state.favicon
        applySound(audible: state.isAudible, muted: state.isAudioMuted)
        rawTitle = state.title
        updateUnreadBadge()
        currentURL = state.url
        currentInitialURL = state.currentItemInitialURL
        updateHomeMarker()
        // (M18) The agent ring on the row is drawn by Agents/Sessions into this slot.
        AgentDecorationSlot.sync(&agentSlot, surface: .row, in: self, tabID: tab.id, state: state.agentControl) {
            self.addSubview($0)
        }
    }

    /// (M18) The agent marking's attachment point (only while the tab is agent-controlled).
    private(set) var agentSlot: AgentDecorationSlot?

    /// (#1023) A row kept out of the window across a Space switch comes back showing its tab as it is now, as a new
    /// row would (its binding catches up one main-actor turn after a change, which may be after the switch).
    func refreshForReuse() { applyTabState() }

    private var currentURL: URL?
    private var currentInitialURL: URL?

    /// (M13a) Whether the "/" shows (a pinned tab away from its home URL).
    var isAwayFromHome: Bool { !homeButton.isHidden }

    private func updateHomeMarker() {
        let away = PinnedHome.isAway(current: currentURL, initial: currentInitialURL, home: homeURL)
        guard away == homeButton.isHidden else { return }
        homeButton.isHidden = !away
        needsLayout = true
    }

    /// (2026-12-10) Pinned rows only (Today tabs show no badge).
    private func updateUnreadBadge() {
        let count = homeURL != nil && !tab.profile.isIncognito ? UnreadCount.parse(title: rawTitle) : nil
        if unreadBadge.setCount(count) { needsLayout = true }
    }

    private func applySound(audible: Bool, muted: Bool) {
        if muteButton.showSound(audible: audible, muted: muted) { needsLayout = true }
    }

    @objc private func muteClicked() { onToggleMute?() }
    @objc private func homeClicked() { onGoHome?() }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func invalidate() { binding?.cancel() }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    private var indent: CGFloat { divider == nil ? CGFloat(depth) * 14 : 0 }
    private var isHibernated = false
    /// (M9) The site's icon, drawn instead of the letter badge when known.
    private(set) var favicon: NSImage? {
        didSet { if favicon !== oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// (#1033) Redraws (row and title) only for what they show: a load's title / address changes left the letter,
    /// the quiet colour and the loading state as they were.
    private func apply(title: String, host: String, loading: Bool, crashed: Bool, hibernated: Bool) {
        let text = crashed ? "\(title) — crashed" : title
        if titleLabel.stringValue != text { titleLabel.stringValue = text }
        let letter = String((host.isEmpty ? title : host).prefix(1)).uppercased()
        if hibernated != isHibernated || letter != badgeLetter || loading != isLoading { needsDisplay = true }
        // Unloaded / hibernated tabs read a little quieter, like Arc's sleeping tabs (the label starts in ink).
        if hibernated != isHibernated {
            titleLabel.textColor = (hibernated ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).nsColor
        }
        isHibernated = hibernated
        // (Shell memory) Label and tooltip only when they change: the binding re-runs for every change of the tab's
        // state (a load's URL, title, loading flag, icon, sound), and a tooltip set re-registers it with AppKit.
        if accessibilityLabel() != title { setAccessibilityLabel(title) }
        badgeLetter = letter
        isLoading = loading
        if loading || loadingMark != nil {
            let mark = loadingMark ?? makeLoadingMark()
            mark.isHidden = !loading
            // (M17) Only a loading row's mark animates: a hidden `.working` mark still held a display link (#260).
            let mode: AereBrowserMarkView.Mode = loading ? .working : .still
            if mark.mode != mode { mark.mode = mode }
        }
        let tip = tab.state.url.map(URLDisplay.withoutCredentials)?.absoluteString
        if toolTip != tip { toolTip = tip }
    }

    private func updateCloseVisibility() {
        let shows = !isIcon && (isSelected || isHovering)
        // (Tabs on top) The name has the room of a × that isn't there.
        if divider != nil, closeButton.isHidden == shows { needsLayout = true }
        closeButton.isHidden = !shows
    }

    override func setFrameSize(_ newSize: NSSize) {
        let wasIcon = isIcon
        super.setFrameSize(newSize)
        if wasIcon != isIcon {
            updateCloseVisibility()
            needsLayout = true
        }
    }

    /// The loading mark in its place among the row's views (above the title, below the home button).
    private func makeLoadingMark() -> AereBrowserMarkView {
        let mark = AereBrowserMarkView()
        mark.showsShadow = false
        mark.mode = .still
        mark.isHidden = true
        addSubview(mark, positioned: .above, relativeTo: titleLabel)
        loadingMark = mark
        needsLayout = true
        return mark
    }

    override func layout() {
        super.layout()
        if divider != nil { return layoutDivider() }
        titleLabel.isHidden = rename.isActive
        muteButton.glyphOutset = 3
        let h = bounds.height
        loadingMark?.frame = NSRect(x: 9 + indent, y: (h - 14) / 2, width: 20, height: 14)
        closeButton.frame = NSRect(x: bounds.width - 30, y: (h - 24) / 2 - 1, width: 24, height: 24)
        // (M13a) The speaker sits just before the close button's slot (it doesn't move when × appears on hover).
        muteButton.frame = closeButton.frame.offsetBy(dx: -24, dy: 0)
        // (M13a) The home button covers the icon and the "/" after it.
        let face = faceRect
        homeButton.frame = NSRect(x: 4 + indent, y: 0, width: 40, height: h)
        homeButton.iconRect = homeButton.convert(badgeRect(in: face), from: self)
        let titleX: CGFloat = (homeButton.isHidden ? 36 : 46) + indent
        let badgeWidth = unreadBadge.idealWidth
        let trailing: CGFloat = (muteButton.isHidden ? 34 : 58) + (isLiveUnread ? 14 : 0) + (badgeWidth > 0 ? badgeWidth + 4 : 0)
        unreadDot.frame = NSRect(x: bounds.width - 46, y: (h - 10) / 2 - 1, width: 10, height: 10)
        // Just before the speaker's slot (or the close button's), like the speaker, so × appearing on hover doesn't move it.
        let badgeRight = muteButton.isHidden ? closeButton.frame.minX : muteButton.frame.minX
        unreadBadge.frame = NSRect(x: badgeRight - badgeWidth - 2, y: (h - UnreadBadgeView.height) / 2 - 1, width: badgeWidth,
                                   height: UnreadBadgeView.height)
        let labelHeight = titleHeight()
        titleLabel.frame = NSRect(x: titleX, y: (h - labelHeight) / 2 - 1, width: bounds.width - titleX - trailing,
                                  height: labelHeight)
        let boxHeight: CGFloat = 26
        rename.box?.frame = NSRect(x: titleX - 8, y: (h - AereTheme.compactShadowOffset - boxHeight) / 2,
                                   width: max(60, bounds.width - titleX + 2), height: boxHeight)
    }

    /// (Tabs on top) The same parts in less room: a narrow tab gives up its × until the pointer is there, an icon all words.
    private func layoutDivider() {
        let h = bounds.height - TopTabs.join, width = bounds.width
        let icon = isIcon
        let mark = badgeRect(in: faceRect)
        loadingMark?.frame = NSRect(x: mark.midX - 10, y: mark.midY - 7, width: 20, height: 14)
        homeButton.frame = NSRect(x: 2, y: 0, width: icon ? width - 4 : 40, height: h)
        homeButton.iconRect = homeButton.convert(mark, from: self)
        titleLabel.isHidden = icon || rename.isActive
        muteButton.glyphOutset = icon ? 1 : 3
        let badge = unreadBadge.idealWidth
        guard !icon else {
            muteButton.frame = NSRect(x: width - 17, y: h - 17, width: 16, height: 16)
            unreadDot.frame = NSRect(x: width - 12, y: 3, width: 10, height: 10)
            unreadBadge.frame = NSRect(x: max(0, width - badge - 1), y: 1, width: badge, height: UnreadBadgeView.height)
            return
        }
        var right = width - 7
        closeButton.frame = NSRect(x: width - 27, y: (h - 22) / 2 + 1, width: 22, height: 22)
        if !closeButton.isHidden { right = closeButton.frame.minX - 1 }
        if !muteButton.isHidden {
            muteButton.frame = NSRect(x: right - 22, y: closeButton.frame.minY, width: 22, height: 22)
            right -= 23
        }
        if badge > 0 {
            unreadBadge.frame = NSRect(x: right - badge, y: (h - UnreadBadgeView.height) / 2 + 1, width: badge, height: UnreadBadgeView.height)
            right -= badge + 3
        }
        unreadDot.frame = NSRect(x: right - 10, y: (h - 10) / 2 + 1, width: 10, height: 10)
        if isLiveUnread { right -= 13 }
        let titleX: CGFloat = homeButton.isHidden ? 32 : 42, height = titleHeight()
        titleLabel.frame = NSRect(x: titleX, y: (h - height) / 2 + 1, width: max(0, right - titleX), height: height)
        rename.box?.frame = NSRect(x: titleX - 6, y: (h - 25) / 2 + 1, width: max(60, width - titleX + 2), height: 25)
    }

    var isRenaming: Bool { rename.isActive }

    func beginInlineRename(_ done: @escaping (String?) -> Void) {
        // Emptied, it shows what the tab will be called: its page's title.
        rename.begin(on: self, name: tab.state.displayTitle, placeholder: tab.state.title.isEmpty ? "Tab name" : tab.state.title,
                     covering: [titleLabel], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        rename.rowWillMove(to: newWindow)
        super.viewWillMove(toWindow: newWindow)
    }

    /// (#1036) The title label's `fittingSize.height`, measured once per text (and scale and appearance) instead of on
    /// every layout: a launch with 100 tabs measured every title twice (rows laid out in the sidebar's first apply and
    /// again in the window's first layout), about a quarter of the window's setup. Plain ASCII text in the row's font
    /// lays out on one line of the font's own height whatever the letters, so it is measured once for all rows; any
    /// other text (accents, emoji, other scripts can bring in taller fallback fonts) is measured for itself. Text with a
    /// line break is measured on every layout as before: its height follows the label's width.
    private func titleHeight() -> CGFloat {
        let text = titleLabel.stringValue
        if text.unicodeScalars.contains(where: CharacterSet.newlines.contains) {
            measuredTitle = nil
            return titleLabel.fittingSize.height
        }
        let key = LabelHeightKey(text: text, font: titleLabel.font, scale: window?.backingScaleFactor ?? 0,
                                 appearance: effectiveAppearance.name)
        if let measuredTitle, measuredTitle.key == key { return measuredTitle.height }
        let plain = !key.text.isEmpty && key.text.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
        let plainKey = LabelHeightKey(text: "", font: key.font, scale: key.scale, appearance: key.appearance)
        let height = (plain ? Self.plainTextHeights[plainKey] : nil) ?? titleLabel.fittingSize.height
        if plain { Self.plainTextHeights[plainKey] = height }
        measuredTitle = (key, height)
        return height
    }

    private struct LabelHeightKey: Hashable {
        let text: String
        let font: NSFont?
        let scale: CGFloat
        let appearance: NSAppearance.Name
    }

    private var measuredTitle: (key: LabelHeightKey, height: CGFloat)?
    /// (#1036) One height per font, scale and appearance for plain ASCII titles.
    private static var plainTextHeights: [LabelHeightKey: CGFloat] = [:]

    /// The row's card face (also where a split's card puts this row, SplitStaples.swift).
    var faceRect: CGRect {
        if divider != nil { return CGRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - 1 - TopTabs.join) }
        let off = AereTheme.compactShadowOffset
        return CGRect(x: 1 + indent, y: 1, width: bounds.width - off - 2 - indent, height: bounds.height - off - 2)
    }

    private func badgeRect(in face: CGRect) -> CGRect {
        CGRect(x: isIcon ? face.midX - 9 : 10 + indent, y: (face.height - 18) / 2 + face.minY, width: 18, height: 18)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The row takes its own clicks (not its title label), so presses and drags start here; only the close
    /// and mute buttons keep their own. (M13a QA, #200) Not the home button: it covers the icon, where rows are
    /// grabbed to drag them, so the row takes that press too and only a click (no drag) goes home.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if rename.takes(hit) { return hit }
        for button in [closeButton, muteButton] as [NSView] where !button.isHidden && hit.isDescendant(of: button) {
            return hit
        }
        return self
    }

    /// (M13a QA, #200) The press began on the visible home button (the icon of a pinned tab away from home).
    private var pressBeganOnHome = false

    // (M9) Press, then select on release unless the press became a drag (SidebarDragAndDrop.swift).
    override func mouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 || rename.isActive { return }
        pressBeganOnHome = !homeButton.isHidden && homeButton.frame.contains(convert(event.locationInWindow, from: nil))
        if let sidebar = enclosingSidebar { sidebar.beginPress(self, event: event) } else { clicked() }
    }

    override func mouseDragged(with event: NSEvent) { enclosingSidebar?.continuePress(event) }

    override func mouseUp(with event: NSEvent) {
        guard let sidebar = enclosingSidebar, sidebar.press != nil, !sidebar.endPress(event) else { return }
        // The first click of a double-click has selected it already, so a single click never waits for a second.
        if titleLabel.frame.contains(convert(event.locationInWindow, from: nil)), keysProvider?().handleDoubleClick(event) == true { return }
        clicked()
    }

    /// A click (not a drag): home from the icon of a pinned tab away from home, else select.
    private func clicked() {
        let home = pressBeganOnHome
        pressBeganOnHome = false
        if home { onGoHome?() } else { onSelect?() }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    @objc private func closeClicked() { onClose?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: tab.id.uuidString)
        let off = AereTheme.compactShadowOffset
        let face = faceRect

        if let divider {
            DividerFace.draw(ctx, in: bounds, look: divider, state: isSelected ? .open : isInSplit ? .shown : isHovering ? .hovered : .rest,
                             seed: seed, dark: dark)
            if isSelected, isStapled, !titleLabel.isHidden {
                DividerFace.drawFocus(ctx, under: titleLabel.frame, textWidth: titleLabel.attributedStringValue.size().width, seed: seed, dark: dark)
            }
        } else if isSelected && !isStapled {
            let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: 9, seed: seed, wobble: 0.5,
                                                      outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                        cell: AereTheme.checkerCell)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line * 0.85)
            ctx.strokePath()
        } else if isInSplit && !isStapled {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.strokePath()
        } else if isHovering && !(isStapled && isSelected) {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 9, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
        }

        guard !isLoading else { return }
        let badge = badgeRect(in: face)
        if let favicon {
            // (M9) The site's icon; a sleeping tab's reads quieter, like its title.
            favicon.draw(in: badge.insetBy(dx: 1, dy: 1), from: .zero, operation: .sourceOver,
                         fraction: isHibernated ? 0.55 : 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return
        }
        Self.drawLetter(badgeLetter, in: badge, seed: seed, faded: isHibernated, ctx, dark: dark)
    }

    /// Letter badge: a small inked circle with the site's initial (no icon known yet).
    static func drawLetter(_ letter: String, in badge: CGRect, seed: Int, faded: Bool, _ ctx: CGContext, dark: Bool) {
        ctx.addPath(ScribblePen.loop(in: badge, seed: seed, extraTurn: 0.1, tilt: 0, drift: 0.02, wobble: 0.03).cgPath)
        ctx.setStrokeColor((faded ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 10, weight: .bold),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]
        let size = (letter as NSString).size(withAttributes: attributes)
        (letter as NSString).draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                                       withAttributes: attributes)
    }
}

// MARK: - Space dot

/// A Space in the footer switcher: a hand-drawn disc in the Space's face colour; the current one is circled
/// in red. Identified by the Space's (unique) name: `aere.spaceButton.<name>`.
final class SpaceDotButton: ScribbleDrawnButton {
    let entry: SidebarContent.SpaceEntry
    var menuProvider: (() -> NSMenu?)?
    var isCurrent = false {
        didSet {
            guard isCurrent != oldValue else { return }
            setAccessibilityValue(isCurrent ? "selected" : "")
            needsDisplay = true
        }
    }

    init(entry: SidebarContent.SpaceEntry) {
        self.entry = entry
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        let id = "aere.spaceButton.\(entry.name)"
        identifier = NSUserInterfaceItemIdentifier(id)
        setAccessibilityIdentifier(id)
        setAccessibilityLabel(entry.name)
        setAccessibilityValue("")
        setAccessibilityHelp(entry.color == nil ? entry.theme.rawValue : "custom")
        toolTip = entry.name
        if let initial = entry.profileInitial {
            // (2026-12-13) Read with the name by VoiceOver: the identifier still names only the Space.
            setAccessibilityLabel("\(entry.name), profile \(initial)")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: entry.id.uuidString)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let inset = max(4, bounds.width * 0.27)
        let disc = bounds.insetBy(dx: inset, dy: inset).offsetBy(dx: sink, dy: sink)
        if let icon = entry.icon {
            // (2026-12-10) The chosen icon stands in for the dot (the red loop still marks the current Space).
            SpaceIcon.draw(icon, in: bounds.insetBy(dx: 5, dy: 5).offsetBy(dx: sink, dy: sink), dark: dark,
                           look: .init(color: entry.color, theme: entry.theme))
        } else {
            SpaceBackdrop.drawSpaceDisc(ctx, in: disc, color: entry.color, theme: entry.theme, seed: seed, dark: dark,
                                        lineWidth: 1.3)
        }
        if isCurrent {
            ctx.addPath(ScribblePen.loop(in: bounds.insetBy(dx: 2.5, dy: 2.5), seed: seed &+ 11).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker * 0.8)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
        if let initial = entry.profileInitial, bounds.width >= 14 {
            // (2026-12-13) The Space's profile, as a small ink badge at the bottom right (only with several profiles).
            let side = min(11, bounds.width * 0.38)
            let badge = CGRect(x: bounds.maxX - side - 0.5, y: bounds.maxY - side - 0.5, width: side, height: side)
            ctx.addPath(ScribblePen.loop(in: badge, seed: seed &+ 23, extraTurn: 0.05, tilt: 0, drift: 0.02,
                                         wobble: 0.03).cgPath)
            ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.fillPath()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: AereTheme.nsBodyFont(size: side * 0.68, weight: .bold),
                .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark),
            ]
            let size = (initial as NSString).size(withAttributes: attributes)
            (initial as NSString).draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                                       withAttributes: attributes)
        }
    }
}

// MARK: - Folder row

/// A folder in the Pinned section: disclosure chevron + folder glyph + name. Value "expanded"/"collapsed".
final class FolderRowView: ScribbleDrawnView, SidebarRenamableRow {
    let itemID: UUID
    var dragItemID: UUID { itemID }
    var onToggle: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var keysProvider: (() -> ItemRowKeys)?
    private(set) var name = ""
    private(set) var isExpanded = true
    private var depth = 0
    /// (M14) Set for a Live Folder: its feed glyph, status line and unread count.
    private(set) var live: LiveFolderStatus?
    private let titleLabel = NSTextField(labelWithString: "")
    /// (Flip side) A quiet note after the name ("5 from 3 threads").
    private let detailLabel = ScribbleLabels.body("", size: 11.5)
    /// (Flip side) Not a workspace folder (a project's "Agent tabs"): a click toggles it, it never drags.
    var isVirtual = false

    init(itemID: UUID) {
        self.itemID = itemID
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: TabRowView.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        titleLabel.font = AereTheme.nsBodyFont(size: 13, weight: .medium)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.isHidden = true
        addSubview(titleLabel)
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func configure(name: String, isExpanded: Bool, depth: Int, live: LiveFolderStatus? = nil, detail: String? = nil) {
        detailLabel.stringValue = detail ?? ""
        detailLabel.isHidden = detail == nil || isRenaming
        setAccessibilityHelp(detail)
        if name != self.name {
            self.name = name
            // (Review) The virtual "Agent tabs" folder has its own id (a real folder may be called that too).
            ScribbleLabels.identify(self, isVirtual ? "aere.project.agentTabsFolder" : "aere.folderRow.\(name)", label: name)
            titleLabel.stringValue = name
        }
        self.isExpanded = isExpanded
        self.depth = depth
        self.live = live
        var value = isExpanded ? "expanded" : "collapsed"
        if let live {
            if live.unread > 0 { value += ", \(live.unread) unread" }
            value += ", " + live.summary
            toolTip = "\(live.feedURL.absoluteString)\n\(live.summary)"
        } else {
            toolTip = nil
        }
        setAccessibilityValue(value)
        needsLayout = true
        needsDisplay = true
    }

    private var indent: CGFloat { divider == nil ? CGFloat(depth) * 14 : 0 }

    /// (Tabs on top) It stands in the line across the top (nil: a row of the list): no arrow, its card hangs below it.
    var divider: DividerLook? {
        didSet {
            guard divider != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }
    private var isIcon: Bool { divider != nil && bounds.width < DividerFace.iconOnly }
    /// (Tabs on top) Its card is open below it.
    var isCardOpen = false { didSet { if isCardOpen != oldValue { needsDisplay = true } } }
    private var isHovering = false { didSet { if isHovering != oldValue, divider != nil { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?
    /// How wide its name (and what is unread) wants to be there.
    var dividerNameWidth: CGFloat {
        let font = titleLabel.font ?? AereTheme.nsBodyFont(size: 13, weight: .medium)
        return ceil((name as NSString).size(withAttributes: [.font: font]).width) + (live.map { $0.unread > 0 } == true ? 22 : 0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if divider != nil { refreshHoverArea(&hoverArea) }
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func setFrameSize(_ newSize: NSSize) {
        let wasIcon = isIcon
        super.setFrameSize(newSize)
        if wasIcon != isIcon {
            needsLayout = true
            needsDisplay = true
        }
    }

    private func drawDivider(_ ctx: CGContext, _ look: DividerLook, dark: Bool, seed: Int) {
        DividerFace.draw(ctx, in: bounds, look: look, state: isCardOpen ? .shown : isHovering ? .hovered : .rest, seed: seed, dark: dark)
        let middle = (bounds.height - TopTabs.join) / 2 + 1, side: CGFloat = isIcon ? 24 : 20
        let mark = CGRect(x: isIcon ? (bounds.width - side) / 2 : 8, y: middle - side / 2, width: side, height: side)
        ctx.addPath((live == nil ? ScribbleGlyph.folder : .feed).path(in: mark, seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        func write(_ text: String, size: CGFloat, _ color: AereTheme.Swatch, middle: CGPoint) {
            let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: size, weight: .bold), .foregroundColor: color.resolved(dark: dark)]
            let box = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: CGPoint(x: middle.x - box.width / 2, y: middle.y - box.height / 2), withAttributes: attributes)
        }
        // Small, a folder is told by its first letter.
        if isIcon, live == nil { write(String(name.prefix(1)).uppercased(), size: 9.5, .ink, middle: CGPoint(x: mark.midX, y: mark.midY + 2)) }
        if let unread = live?.unread, unread > 0 {
            let text = unread > 99 ? "99+" : "\(unread)"
            let width: CGFloat = max(16, 7 + CGFloat(text.count) * 6)
            let face = CGRect(x: bounds.width - width - (isIcon ? 1 : 7), y: isIcon ? 2 : middle - 7.5, width: width, height: 15)
            ctx.addPath(CGPath(roundedRect: face, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.fillPath()
            write(text, size: 9.5, .onInk, middle: CGPoint(x: face.midX, y: face.midY))
        }
    }

    /// (Ink Threads) Where the name is drawn, and its font (a new folder's name is typed in there).
    var nameFrame: NSRect { titleLabel.frame }
    var nameFont: NSFont { titleLabel.font ?? AereTheme.nsBodyFont(size: 13, weight: .medium) }
    /// How far inside the label its text starts (the cell's padding).
    var nameTextInset: CGFloat { titleLabel.cell?.titleRect(forBounds: titleLabel.bounds).minX ?? 2 }

    override func layout() {
        super.layout()
        let labelHeight = titleLabel.fittingSize.height
        if divider != nil {
            let middle = (bounds.height - TopTabs.join) / 2 + 1
            detailLabel.isHidden = true
            titleLabel.isHidden = isIcon || isRenaming
            titleLabel.frame = NSRect(x: 31, y: middle - labelHeight / 2, width: max(0, bounds.width - 37 - (live.map { $0.unread > 0 } == true ? 24 : 0)), height: labelHeight)
            rename.box?.frame = NSRect(x: 25, y: middle - 12.5, width: max(60, bounds.width - 29), height: 25)
            return
        }
        titleLabel.isHidden = isRenaming
        detailLabel.isHidden = detailLabel.stringValue.isEmpty || isRenaming
        var titleWidth = bounds.width - 56 - indent
        if !detailLabel.isHidden {
            // (Play-test) The name comes first; the note gets what's left.
            // Measured from the text itself (a label's intrinsic size can come back short or unset here).
            func textWidth(_ label: NSTextField) -> CGFloat {
                ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font ?? NSFont.systemFont(ofSize: 13)]).width) + 4
            }
            let room = titleWidth
            let detailWidth: CGFloat
            if isVirtual {
                // The "Agent tabs" name is short and always whole; its count gets what's left.
                titleWidth = min(textWidth(titleLabel), room)
                detailWidth = max(0, min(textWidth(detailLabel), room - titleWidth - 6))
            } else {
                // Other folders (a live folder's count) keep up to about half the row for their note.
                detailWidth = min(textWidth(detailLabel), room * 0.55)
                titleWidth = min(textWidth(titleLabel), room - detailWidth - 6)
            }
            detailLabel.frame = NSRect(x: 50 + indent + titleWidth + 6, y: (bounds.height - 16) / 2 - 1, width: detailWidth, height: 16)
        }
        titleLabel.frame = NSRect(x: 50 + indent, y: (bounds.height - labelHeight) / 2 - 1,
                                  width: titleWidth, height: labelHeight)
        if let box = rename.box {
            let height: CGFloat = 26
            box.frame = NSRect(x: 42 + indent, y: (bounds.height - AereTheme.compactShadowOffset - height) / 2,
                                     width: max(60, bounds.width - 48 - indent), height: height)
        }
    }

    // MARK: Renaming in place (2026-12-14)

    private let rename = SidebarRowRename()
    var isRenaming: Bool { rename.isActive }

    func beginInlineRename(_ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: name, placeholder: "Folder name", covering: [titleLabel, detailLabel], done)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        rename.rowWillMove(to: newWindow)
        super.viewWillMove(toWindow: newWindow)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return rename.takes(hit) ? hit : self
    }
    // (M9) Toggle on release unless the press became a drag.
    override func mouseDown(with event: NSEvent) {
        if isVirtual || isRenaming { return }  // a press in the name box's margin is not a toggle
        if let sidebar = enclosingSidebar { sidebar.beginPress(self, event: event) } else { onToggle?() }
    }
    override func mouseDragged(with event: NSEvent) {
        if isVirtual { return }
        enclosingSidebar?.continuePress(event)
    }
    override func mouseUp(with event: NSEvent) {
        if isRenaming { return }
        if isVirtual {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onToggle?() }
            return
        }
        guard let sidebar = enclosingSidebar, sidebar.press != nil else { return }
        guard !sidebar.endPress(event) else { return }
        onToggle?()
        // The second click of a double-click has just put the folder back as it was.
        if titleLabel.frame.contains(convert(event.locationInWindow, from: nil)) {
            _ = keysProvider?().handleDoubleClick(event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: itemID.uuidString)
        if let divider { return drawDivider(ctx, divider, dark: dark, seed: seed) }
        let midY = (bounds.height - AereTheme.compactShadowOffset) / 2
        let chevron = isExpanded ? ScribbleGlyph.disclosureDown : .disclosureRight
        ctx.addPath(chevron.path(in: CGRect(x: 6 + indent, y: midY - 8, width: 16, height: 16), seed: seed))
        ctx.addPath((live == nil ? ScribbleGlyph.folder : .feed).path(in: CGRect(x: 24 + indent, y: midY - 10, width: 20, height: 20), seed: seed))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Favorites grid

/// Favorites: a grid of square tiles (letter badges) above Pinned, shared by every Space of a profile.
final class FavoritesGridView: NSView {
    var onSelect: ((UUID) -> Void)?
    /// A tile's speaker was clicked.
    var onToggleMute: ((UUID) -> Void)?
    var menuProvider: ((UUID) -> NSMenu?)?
    /// (2026-12-10) The pointer entered a tile (nil: left or pressed).
    var onHover: ((FavoriteTileView?) -> Void)?
    private(set) var tiles: [FavoriteTileView] = []

    static let columns = 4
    static let tileHeight: CGFloat = 44

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.favoritesGrid", label: "Favorites")
        setAccessibilityElement(true)
        setAccessibilityValue("")
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// (M9) While a tab is dragged and there are no favorites yet: an empty slot to drop it in.
    var showsDropSlot = false {
        didSet {
            guard showsDropSlot != oldValue else { return }
            setAccessibilityValue(showsDropSlot ? "drop-slot" : "")
            needsDisplay = true
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if tiles.isEmpty && showsDropSlot { return Self.tileHeight }
        guard !tiles.isEmpty else { return 0 }
        let rows = (tiles.count + Self.columns - 1) / Self.columns
        return CGFloat(rows) * (Self.tileHeight + 8) - 8
    }

    /// (Tabs on top) One line of small tiles, as many as there is room for (nil: the grid).
    var oneLine: Int? {
        didSet {
            guard oneLine != oldValue else { return }
            tiles.forEach { $0.isSmall = oneLine != nil }
            needsLayout = true
        }
    }

    private var motion: InkSettle?

    /// `settles`: tiles that stay glide to their new places.
    func setTiles(_ tabs: [BrowserTabHandle], selectedID: UUID?, settles: Bool = false) {
        if tiles.map({ ObjectIdentifier($0.tab) }) != tabs.map({ ObjectIdentifier($0) }) {
            let moving = settles ? InkPlaces(tiles.map { ($0.tab.id, $0) }, in: self, next: tabs.map(\.id), earlier: motion) : nil
            defer {
                if let moving {
                    needsLayout = true
                    layoutSubtreeIfNeeded()
                    motion = moving.settle(tiles.map { ($0.tab.id, $0) })
                }
            }
            tiles.forEach { $0.invalidate(); $0.removeFromSuperview() }
            tiles = tabs.enumerated().map { index, tab in
                let tile = FavoriteTileView(tab: tab, index: index)
                let id = tab.id
                tile.onSelect = { [weak self] in self?.onSelect?(id) }
                tile.onToggleMute = { [weak self] in self?.onToggleMute?(id) }
                tile.menuProvider = { [weak self] in self?.menuProvider?(id) }
                tile.onHover = { [weak self] tile in self?.onHover?(tile) }
                tile.isSmall = oneLine != nil
                addSubview(tile)
                return tile
            }
            needsLayout = true
        }
        for tile in tiles { tile.isSelected = tile.tab.id == selectedID }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard tiles.isEmpty, showsDropSlot, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let slot = bounds.insetBy(dx: 2, dy: 2)
        ctx.addPath(ScribblePen.roughRoundedRect(slot, radius: 9, seed: AereTheme.seed(for: "favoritesSlot"), wobble: 0.5,
                                                 outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.strokePath()
        let text = "Drop here to add to Favorites"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 11.5, weight: .medium),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2),
                                withAttributes: attributes)
    }

    override func layout() {
        super.layout()
        if let oneLine {
            for (index, tile) in tiles.enumerated() {
                tile.isHidden = index >= oneLine
                tile.frame = NSRect(x: CGFloat(min(index, oneLine)) * TopTabs.favoriteStep, y: 0, width: TopTabs.favoriteStep, height: bounds.height)
            }
            return
        }
        let gap: CGFloat = 8
        let width = (bounds.width - gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
        for (index, tile) in tiles.enumerated() {
            let column = index % Self.columns, row = index / Self.columns
            tile.isHidden = false
            tile.frame = NSRect(x: CGFloat(column) * (width + gap), y: CGFloat(row) * (Self.tileHeight + gap),
                                width: width, height: Self.tileHeight)
        }
    }
}

final class FavoriteTileView: ScribbleDrawnView, SidebarDraggable {
    let tab: BrowserTabHandle
    var dragItemID: UUID { tab.id }
    var onSelect: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            updateAccessibilityValue()
            needsDisplay = true
        }
    }
    /// (Tabs on top) A small tile in the first line.
    var isSmall = false { didSet { if isSmall != oldValue { needsDisplay = true } } }
    private var letter = ""
    /// (M9) The site's icon (drawn instead of the letter when known).
    private(set) var favicon: NSImage?
    private var binding: ObservationLoop?
    /// (2026-12-10) The unread count the page's title carries (`aere.unreadBadge.<id>`), never in incognito.
    let unreadBadge: UnreadBadgeView
    /// (2026-12-22) The row's speaker, for a favorite: shown while the tab makes sound or is muted. Value "playing" / "muted".
    let muteButton: FavoriteSoundButton
    var onToggleMute: (() -> Void)?
    /// (2026-12-10) The pointer entered (self) or left / pressed (nil).
    var onHover: ((FavoriteTileView?) -> Void)?
    private var hoverArea: NSTrackingArea?

    init(tab: BrowserTabHandle, index: Int) {
        self.tab = tab
        unreadBadge = UnreadBadgeView(itemID: tab.id)
        muteButton = FavoriteSoundButton(glyph: .speaker, identifier: "aere.tabMuteButton.\(tab.id.uuidString)", label: "Mute Tab")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.favoriteTile.\(index)")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue("")
        muteButton.target = self
        muteButton.action = #selector(muteClicked)
        muteButton.isHidden = true
        addSubview(unreadBadge)
        addSubview(muteButton)
        binding = ObservationLoop { [weak self] in
            guard let self else { return }
            let state = self.tab.state
            let host = state.displayHost, title = state.displayTitle
            self.letter = String((host.isEmpty ? title : host).prefix(1)).uppercased()
            self.favicon = state.favicon
            self.setAccessibilityLabel(title)
            self.toolTip = title
            if self.muteButton.showSound(audible: state.isAudible, muted: state.isAudioMuted) { self.needsLayout = true }
            self.updateAccessibilityValue()
            // (2026-12-10) The count in the page's own title (not a tidied override), none in incognito.
            let count = self.tab.profile.isIncognito ? nil : UnreadCount.parse(title: state.title)
            if self.unreadBadge.setCount(count) {
                self.updateAccessibilityValue()
                self.needsLayout = true
            }
            self.needsDisplay = true
        }
    }

    /// "selected", "unread N" and "playing sound" / "muted" for VoiceOver (the tile is read as one button; its menu mutes).
    private func updateAccessibilityValue() {
        let unread = unreadBadge.text.isEmpty ? nil : "unread \(unreadBadge.text)"
        let sound = tab.state.isAudioMuted ? "muted" : (tab.state.isAudible ? "playing sound" : nil)
        let value = [isSelected ? "selected" : nil, unread, sound].compactMap { $0 }.joined(separator: ", ")
        if accessibilityValue() as? String != value { setAccessibilityValue(value) }
    }

    override func layout() {
        super.layout()
        let width = unreadBadge.idealWidth
        unreadBadge.frame = NSRect(x: max(0, bounds.width - AereTheme.compactShadowOffset - width - 1), y: -1, width: width,
                                   height: UnreadBadgeView.height)
        // The bottom corner under the unread badge's, over the card's edge.
        let side = FavoriteSoundButton.side
        muteButton.frame = NSRect(x: bounds.width - AereTheme.compactShadowOffset - side + 1,
                                  y: bounds.height - AereTheme.compactShadowOffset - side + 1, width: side, height: side)
    }

    @objc private func muteClicked() {
        onHover?(nil)
        onToggleMute?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&hoverArea)
    }

    override func mouseEntered(with event: NSEvent) { onHover?(self) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func invalidate() { binding?.cancel() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return !muteButton.isHidden && hit.isDescendant(of: muteButton) ? hit : self
    }
    // (M9) Select on release unless the press became a drag (reorders Favorites).
    override func mouseDown(with event: NSEvent) {
        onHover?(nil)
        if let sidebar = enclosingSidebar { sidebar.beginPress(self, event: event) } else { onSelect?() }
    }
    override func mouseDragged(with event: NSEvent) { enclosingSidebar?.continuePress(event) }
    override func mouseUp(with event: NSEvent) {
        guard let sidebar = enclosingSidebar, sidebar.press != nil else { return }
        if !sidebar.endPress(event) { onSelect?() }
    }
    override func menu(for event: NSEvent) -> NSMenu? { onHover?(nil); return menuProvider?() }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = CGRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: tab.id.uuidString), dark: dark, radius: 9,
                                     offset: isSelected ? off : 0, face: .card,
                                     lineWidth: isSelected ? AereTheme.line * 0.85 : AereTheme.hairline, wobble: 0.5,
                                     anchored: true)
        if let favicon {
            let side = isSmall ? 16 : min(22, face.height - 12)
            favicon.draw(in: CGRect(x: face.midX - side / 2, y: face.midY - side / 2, width: side, height: side),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: isSmall ? 12.5 : 15, weight: .bold),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]
        let size = (letter as NSString).size(withAttributes: attributes)
        (letter as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2),
                                  withAttributes: attributes)
    }
}

// MARK: - The speaker on rows and tiles (M13a)

extension ScribbleIconButton {
    /// The speaker of a tab: shown while the tab makes sound, and stays (crossed out) while it is muted. Returns
    /// whether it appeared or went away (the owner then lays out again).
    func showSound(audible: Bool, muted: Bool) -> Bool {
        let hides = !(audible || muted), changed = isHidden != hides
        if changed { isHidden = hides }
        glyph = muted ? .speakerMuted : .speaker
        let value = muted ? "muted" : (audible ? "playing" : "")
        if accessibilityValue() as? String != value {
            setAccessibilityValue(value)
            setAccessibilityLabel(muted ? "Unmute Tab" : "Mute Tab")
            toolTip = muted ? "Unmute Tab" : "Mute Tab"
        }
        return changed
    }
}

/// The speaker on a favorite's tile: on a small card of its own, as it sits over the site's icon.
final class FavoriteSoundButton: ScribbleIconButton {
    static let side: CGFloat = 18

    override init(glyph: ScribbleGlyph, identifier: String, label: String) {
        super.init(glyph: glyph, identifier: identifier, label: label)
        lineWidth = 1.3
        glyphOutset = 2.5
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 1, dy: 1)
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 6, seed: seed, wobble: 0.3, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 6, seed: seed, wobble: 0.3, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
        super.draw(dirtyRect)
    }
}

// MARK: - Live Folder unread dot (M14)

/// A small inked dot: the feed item of a Live Folder hasn't been opened yet. Never takes the mouse.
final class LiveUnreadDotView: ScribbleDrawnView {
    let itemID: UUID

    init(itemID: UUID) {
        self.itemID = itemID
        super.init(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        ScribbleLabels.identify(self, "aere.liveFolderUnreadDot.\(itemID.uuidString)", label: "Unread")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let disc = bounds.insetBy(dx: 1.5, dy: 1.5)
        ctx.addPath(ScribblePen.loop(in: disc, seed: AereTheme.seed(for: itemID.uuidString), extraTurn: 0.05, tilt: 0,
                                     drift: 0.02, wobble: 0.03).cgPath)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.drawPath(using: .fillStroke)
    }
}
