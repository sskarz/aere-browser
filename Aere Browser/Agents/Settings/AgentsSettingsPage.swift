//
//  AgentsSettingsPage.swift
//  Aere Browser
//
//  Settings ▸ AI Agents (`aere.settings.page.agents`, tab `aere.settings.tab.agents`, the last tab).
//    `aere.settings.agents.enabled`   "Let AI agents use Aere" (key `aere.agents.enabled`, OFF by default)
//    `aere.settings.agents.note`      what it means, in one line
//  (Agents redesign, PR 1, 2026-12-14) Then four blocks:
//    1. Your agents (AgentsConnectSection): one row per agent with its logo, a plain-words status and its sign-in inline
//       (Codex's row carries its ChatGPT sign-in, `accounts` = AgentAccountsSectionView); an agent not on this Mac yet
//       says so and offers "Set it up". Settings and onboarding are the only places setup happens.
//    2. Your own keys (AgentKeysSectionView): the services the user added for agents that use them (today, OpenCode),
//       each checked before it is saved.
//    3. What agents can do (`aere.settings.agents.permissions`): Browse with Aere (AgentsBrowseRow; its "N sites ›"
//       unfolds AgentsSitesSection), the signed-in sessions switch (AgentsProfileSection), history in the agent chat
//       and the default for new chats (AgentsPaneSection) and the floating monitor (AgentsMonitorSection).
//    4. More (`aere.settings.agents.moreToggle`, value "shown" | "hidden", remembered in
//       `aere.settings.agents.showAdvanced`, folded by default; its summary `aere.settings.agents.moreSummary`):
//       Connect agents automatically (AgentsAutoConnectSection) · Running now (AgentsActiveSessionsSection) · Activity
//       log (AgentsAuditSection) · Apps that connect without asking (AgentsAllowedClientsSection) · Agents working at
//       once (AgentsRunLimitSection) · Saved copies (AgentsCopiesSection). While folded those sections are out of the view tree, so they load nothing (tests
//       find them only after `setShowsMore(true)`).
//  The sites list folds the same way (`setShowsSites`, not remembered) but stays in the view tree, so its count is known.
//
//  While the master switch is off the sections stay on the page (findable by id) but dimmed and disabled, and NOTHING
//  runs: no detection process, no connector call, no grants or audit read. The page loads only while it is in a window
//  and the switch is on. The page is a scroll view's document (`AereSettingsTabsView`), so it may be taller than the
//  window; its height follows its content (`measuredHeight`, updated after each layout).
//  Agents are their own module, separate from Settings ▸ On-Device AI ("on this Mac only"): agents send what they read to
//  the provider they name.
//

import AppKit
import Foundation

enum AgentsSettingsPage {
    /// The page shown by `AereSettingsTabsView` (its `Page.make`).
    @MainActor
    static func makeView() -> AereSettingsPage {
        AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: height()))
    }

    @MainActor
    static func height() -> CGFloat { AgentsSettingsPageView.height() }
}

final class AgentsSettingsPageView: NSView, AereSettingsPage {
    static let showAdvancedKey = "aere.settings.agents.showAdvanced"

    private let titleLabel = ScribbleLabels.title("AI Agents", size: 26)
    private(set) var enabledToggle: ScribbleToggle!
    private let enabledLabel = ScribbleLabels.body("Let AI agents use Aere", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Agents like Claude Code and Codex can browse for you in their own clearly marked tabs, "
                                        + "only on the sites you allow. What they read goes to the AI service they use.",
                                        size: 12, swatch: .inkSecondary)
    let connect = AgentsConnectSection()
    /// Codex's ChatGPT sign-in, inside the Codex row of "Your agents".
    let accounts = AgentAccountsSectionView(frame: .zero)
    let keys = AgentKeysSectionView()
    let browse = AgentsBrowseRow()
    let sites = AgentsSitesSection()
    let profile = AgentsProfileSection()
    /// (M18 Phase 5) The Agent pane's shortcut, history switch and the default for new chats.
    let pane = AgentsPaneSection()
    let monitor = AgentsMonitorSection()
    let autoConnect = AgentsAutoConnectSection()
    let activeSessions = AgentsActiveSessionsSection()
    let audit = AgentsAuditSection()
    let allowedClients = AgentsAllowedClientsSection()
    let runLimit = AgentsRunLimitSection()
    let copies = AgentsCopiesSection()
    /// One header over Browse with Aere and the three switches.
    private let permissionsLabel = ScribbleLabels.body("What agents can do", size: 15, swatch: .ink, weight: .semibold)
    /// "More": the sections most people never need.
    private(set) var moreButton: ScribbleNSButton!
    static let moreSummaryText = "Connect automatically · Running now · Activity log · Apps that connect without asking · Agents working at once · Saved copies"
    let moreSummary = ScribbleLabels.body(AgentsSettingsPageView.moreSummaryText, size: 12, swatch: .inkSecondary)
    private var sections: [AgentsSectionView] {
        [connect, keys, browse, sites, profile, pane, monitor, autoConnect, activeSessions, audit, allowedClients, runLimit, copies]
    }
    /// The sections behind "More", in page order.
    private var moreSections: [AgentsSectionView] { [autoConnect, activeSessions, audit, allowedClients, runLimit, copies] }
    private var observer: NSObjectProtocol?

    /// Whether the sections under "More" are on the page (remembered across launches).
    private(set) var showsMore: Bool
    /// Whether the sites list under "Browse with Aere" is unfolded (folded each time the page is made).
    private(set) var showsSites = false

    /// The height the live page last laid out at (so the window and the scroll view follow what is on the page).
    private static var measuredHeight: CGFloat?

    override init(frame frameRect: NSRect) {
        showsMore = AereSettings.shared.defaults.bool(forKey: Self.showAdvancedKey)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.agents", label: "AI Agents")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.agents.enabled", label: "Let AI agents use Aere",
                                       target: self, action: #selector(enabledToggled))
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 0
        moreButton = ScribbleNSButton.make("▸ More", identifier: "aere.settings.agents.moreToggle",
                                           target: self, action: #selector(morePressed))
        ScribbleLabels.identify(moreSummary, "aere.settings.agents.moreSummary")
        AgentsLayout.wrap(moreSummary)
        [titleLabel, enabledToggle!, enabledLabel, noteLabel, moreButton!, moreSummary].forEach(addSubview)
        for section in sections { section.onNeedsRelayout = { [weak self] in self?.needsLayout = true } }
        // (Settings redesign) Sign in with ChatGPT is part of the Codex row, not a section of its own.
        accounts.onNeedsRelayout = { [weak self] in
            self?.connect.relayout()
            self?.needsLayout = true
        }
        connect.setAccessory(accounts, for: .codex) { [weak accounts] width in accounts?.height(forWidth: width) ?? 0 }
        // OpenCode's row says how many services it can use.
        keys.onRowsChanged = { [weak self] rows in self?.connect.openCodeServices = rows.count }
        browse.onToggleSites = { [weak self] in self?.sitesPressed() }
        sites.onSitesCounted = { [weak self] count in
            guard let self else { return }
            self.browse.update(count: count, shown: self.showsSites)
        }
        autoConnect.onTurnedOn = { [weak self] in self?.connect.connectFoundAgents() }
        ScribbleLabels.identify(permissionsLabel, "aere.settings.agents.permissions")
        addSubview(permissionsLabel)
        for section in [profile, pane, monitor, sites] as [AgentsSectionView] { section.showsHeader = false }
        placeSections()
        observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated { observer.map(NotificationCenter.default.removeObserver) }
    }

    override var isFlipped: Bool { true }

    /// Puts the main sections on the page, and the ones under "More" only while they are shown.
    private func placeSections() {
        let more = moreSections
        for section in sections {
            let wanted = !more.contains(where: { $0 === section }) || showsMore
            if wanted, section.superview !== self { addSubview(section) }
            if !wanted, section.superview != nil { section.removeFromSuperview() }
        }
        sites.isHidden = !showsSites
        browse.update(count: sites.siteCount, shown: showsSites)
        moreButton.title = showsMore ? "▾ More" : "▸ More"
        moreButton.setAccessibilityLabel("More")
        moreButton.setAccessibilityValue(showsMore ? "shown" : "hidden")
        moreButton.invalidateIntrinsicContentSize()
    }

    /// Folds or unfolds "More" (and remembers the choice).
    func setShowsMore(_ shown: Bool) {
        guard shown != showsMore else { return }
        showsMore = shown
        AereSettings.shared.defaults.set(shown, forKey: Self.showAdvancedKey)
        placeSections()
        refresh()
        needsLayout = true
    }

    /// Folds or unfolds the sites list under "Browse with Aere".
    func setShowsSites(_ shown: Bool) {
        guard shown != showsSites else { return }
        showsSites = shown
        placeSections()
        needsLayout = true
    }

    @objc private func morePressed() {
        setShowsMore(!showsMore)
        if showsMore {
            layoutSubtreeIfNeeded()
            autoConnect.scrollToVisible(autoConnect.bounds)
        }
    }

    private func sitesPressed() {
        setShowsSites(!showsSites)
        if showsSites {
            layoutSubtreeIfNeeded()
            sites.scrollToVisible(sites.bounds)
        }
    }

    func refresh() {
        let on = AereSettings.shared.agentsEnabled
        enabledToggle.isOn = on
        for section in sections where section.superview != nil { section.setAgentsOn(on); section.refresh() }
        // (Review round, perf #12) Every settings change lands here: the accounts' Keychain read runs only while the
        // page is in a window and Agents are on (turning them on, or showing the page, refreshes it).
        if on, window != nil { accounts.refresh() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    @objc private func enabledToggled() {
        AereSettings.shared.setAgentsEnabled(enabledToggle.isOn)
    }

    // MARK: Height

    static func height() -> CGFloat {
        if let measuredHeight { return measuredHeight }
        let page = AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 400))
        return ceil(page.plan(applying: false)) + 24
    }

    static func resetMeasuredHeight() { measuredHeight = nil }

    // MARK: Layout

    override func layout() {
        super.layout()
        let height = ceil(plan(applying: true)) + 24
        if Self.measuredHeight != height {
            Self.measuredHeight = height
            // The scroll view's document follows (AereSettingsTabsView.layout reads the page's height).
            DispatchQueue.main.async { [weak self] in
                guard let tabs = self?.enclosingScrollView?.superview else { return }
                tabs.needsLayout = true
            }
        }
    }

    private func sectionHeight(_ view: NSView, _ width: CGFloat) -> CGFloat {
        if let section = view as? AgentsSectionView { return ceil(section.height(forWidth: width)) }
        return 0
    }

    private func plan(applying: Bool) -> CGFloat {
        let x = AgentsLayout.inset
        let width = bounds.width - 2 * x
        var y: CGFloat = 24
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        let titleSize = titleLabel.fittingSize
        put(titleLabel, NSRect(x: x, y: y, width: width, height: titleSize.height))
        y += titleSize.height + 16
        put(enabledToggle, NSRect(x: x - 3, y: y, width: 24, height: 24))
        let enabledHeight = enabledLabel.fittingSize.height
        put(enabledLabel, NSRect(x: x + 28, y: y + (24 - enabledHeight) / 2, width: width - 28, height: enabledHeight))
        y += 24 + 4
        noteLabel.preferredMaxLayoutWidth = width - 28
        let noteHeight = ceil(noteLabel.sizeThatFits(NSSize(width: width - 28, height: .greatestFiniteMagnitude)).height)
        put(noteLabel, NSRect(x: x + 28, y: y, width: width - 28, height: noteHeight))
        y += noteHeight + 26

        /// A full-width section.
        func full(_ view: NSView) {
            let height = sectionHeight(view, width)
            put(view, NSRect(x: x, y: y, width: width, height: height))
            y += height + (height > 0 ? 28 : 0)
        }

        full(connect)
        full(keys)
        // One group, one column: each switch with at most a line or two under it.
        let permissionsHeight = ceil(permissionsLabel.fittingSize.height)
        put(permissionsLabel, NSRect(x: x, y: y, width: width, height: permissionsHeight))
        y += permissionsHeight + 10
        let browseHeight = sectionHeight(browse, width)
        put(browse, NSRect(x: x, y: y, width: width, height: browseHeight))
        y += browseHeight + 14
        if showsSites {
            // The sites list, set in under its row.
            let sitesHeight = sectionHeight(sites, width - 20)
            put(sites, NSRect(x: x + 20, y: y, width: width - 20, height: sitesHeight))
            y += sitesHeight + 18
        }
        for section in [profile, pane, monitor] as [AgentsSectionView] {
            let height = sectionHeight(section, width)
            put(section, NSRect(x: x, y: y, width: width, height: height))
            y += height + 14
        }
        y += 14
        let button = moreButton.intrinsicContentSize
        let buttonWidth = button.width + 6
        let buttonHeight = max(button.height, 30)
        put(moreButton, NSRect(x: x, y: y, width: buttonWidth, height: buttonHeight))
        let summaryWidth = max(80, width - buttonWidth - 14)
        let summaryHeight = AgentsLayout.height(of: moreSummary, width: summaryWidth)
        put(moreSummary, NSRect(x: x + buttonWidth + 14, y: y + max(0, (buttonHeight - summaryHeight) / 2),
                                width: summaryWidth, height: summaryHeight))
        y += max(buttonHeight, summaryHeight)
        if showsMore {
            y += 24
            for section in moreSections { full(section) }
        }
        return y
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance),
                                  scale: window?.backingScaleFactor ?? 2)
    }
}
