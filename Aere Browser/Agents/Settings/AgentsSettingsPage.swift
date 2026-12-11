//
//  AgentsSettingsPage.swift
//  Aere Browser
//
//  Settings ▸ AI Agents (`aere.settings.page.agents`, tab `aere.settings.tab.agents`, the last tab).
//    `aere.settings.agents.enabled`   "Let AI agents use Aere" (key `aere.agents.enabled`, OFF by default)
//    `aere.settings.agents.note`      what it means, in one line
//  (Settings redesign 2026-12-11) The page reads top to bottom as what most people need, organized around the agent:
//    Your agents (AgentsConnectSection: one row per agent on this Mac with its status and Connect; Codex's row carries
//    its ChatGPT sign-in, `accounts` = AgentAccountsSectionView part .chatGPT; agents not on this Mac in one line) ·
//    Sites agents can use (AgentsSitesSection) · What agents can do (`aere.settings.agents.permissions`): the
//    signed-in sessions switch (AgentsProfileSection, consent card), history in the agent chat (AgentsPaneSection) and
//    the floating monitor (AgentsMonitorSection), one column with their own headers hidden.
//  Then `aere.settings.agents.advancedToggle` ("Show advanced settings" / "Hide advanced settings", value "shown" |
//  "hidden", remembered in `aere.settings.agents.showAdvanced`, hidden by default) shows the rest: Other AI services
//  (`apiKeys`, AgentAccountsSectionView part .keys: Connect OpenRouter, API keys, local model) · Developer tools
//  (AgentsConsoleSection) · Agent programs on this Mac (AgentsInstalledSection) · Running now (AgentsActiveSessionsSection)
//  · Agents that connect without asking (AgentsAllowedClientsSection) · Activity log (AgentsAuditSection). While hidden,
//  those sections are out of the view tree, so they load nothing (and tests find them only after `setShowsAdvanced(true)`).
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
    let installed = AgentsInstalledSection()
    let connect = AgentsConnectSection()
    let accounts = AgentAccountsSectionView(frame: .zero)
    /// "Other AI services" (advanced: OpenRouter, API keys, local model): made the first time advanced settings are shown, so nothing reads the
    /// stored keys' accounts before then; out of the view tree while advanced settings are hidden.
    private(set) var apiKeys: AgentAccountsSectionView?
    let profile = AgentsProfileSection()
    let sites = AgentsSitesSection()
    let activeSessions = AgentsActiveSessionsSection()
    let monitor = AgentsMonitorSection()
    /// (M18 Phase 5) The Agent pane's shortcut and history switch.
    let pane = AgentsPaneSection()
    let allowedClients = AgentsAllowedClientsSection()
    let audit = AgentsAuditSection()
    let console = AgentsConsoleSection()
    /// One header over the three switches (Your logins, history in the chat, the monitor).
    private let permissionsLabel = ScribbleLabels.body("What agents can do", size: 15, swatch: .ink, weight: .semibold)
    /// "Show advanced settings": the sections most people never need.
    private(set) var advancedButton: ScribbleNSButton!
    private var sections: [AgentsSectionView] { [installed, connect, profile, sites, activeSessions, monitor, pane, allowedClients, audit, console] }
    /// The sections behind "Show advanced settings", in page order.
    private var advancedSections: [AgentsSectionView] { [console, installed, activeSessions, allowedClients, audit] }
    private var observer: NSObjectProtocol?

    /// Whether the advanced sections are on the page (remembered across launches).
    private(set) var showsAdvanced: Bool

    /// The height the live page last laid out at (so the window and the scroll view follow what is on the page).
    private static var measuredHeight: CGFloat?

    override init(frame frameRect: NSRect) {
        showsAdvanced = AereSettings.shared.defaults.bool(forKey: Self.showAdvancedKey)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.agents", label: "AI Agents")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.agents.enabled", label: "Let AI agents use Aere",
                                       target: self, action: #selector(enabledToggled))
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 0
        advancedButton = ScribbleNSButton.make("Show advanced settings", identifier: "aere.settings.agents.advancedToggle",
                                               target: self, action: #selector(advancedPressed))
        [titleLabel, enabledToggle!, enabledLabel, noteLabel, advancedButton!].forEach(addSubview)
        for section in sections { section.onNeedsRelayout = { [weak self] in self?.needsLayout = true } }
        // (Settings redesign) Sign in with ChatGPT is part of the Codex row, not a section of its own.
        accounts.onNeedsRelayout = { [weak self] in
            self?.connect.relayout()
            self?.needsLayout = true
        }
        connect.setAccessory(accounts, for: .codex) { [weak accounts] width in accounts?.height(forWidth: width) ?? 0 }
        ScribbleLabels.identify(permissionsLabel, "aere.settings.agents.permissions")
        addSubview(permissionsLabel)
        for section in [profile, pane, monitor] as [AgentsSectionView] { section.showsHeader = false }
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

    /// Puts the main sections on the page, and the advanced ones only while they are shown.
    private func placeSections() {
        if showsAdvanced, apiKeys == nil {
            let keys = AgentAccountsSectionView(frame: .zero, part: .keys)
            keys.onNeedsRelayout = { [weak self] in self?.needsLayout = true }
            apiKeys = keys
        }
        if let apiKeys {
            if showsAdvanced, apiKeys.superview !== self { addSubview(apiKeys) }
            if !showsAdvanced, apiKeys.superview != nil { apiKeys.removeFromSuperview() }
        }
        let advanced = advancedSections
        for section in sections {
            let wanted = !advanced.contains(where: { $0 === section }) || showsAdvanced
            if wanted, section.superview !== self { addSubview(section) }
            if !wanted, section.superview != nil { section.removeFromSuperview() }
        }
        advancedButton.title = showsAdvanced ? "Hide advanced settings" : "Show advanced settings"
        advancedButton.setAccessibilityValue(showsAdvanced ? "shown" : "hidden")
        advancedButton.invalidateIntrinsicContentSize()
    }

    /// Shows or hides the advanced sections (and remembers the choice).
    func setShowsAdvanced(_ shown: Bool) {
        guard shown != showsAdvanced else { return }
        showsAdvanced = shown
        AereSettings.shared.defaults.set(shown, forKey: Self.showAdvancedKey)
        placeSections()
        refresh()
        needsLayout = true
    }

    @objc private func advancedPressed() {
        setShowsAdvanced(!showsAdvanced)
        if showsAdvanced, let apiKeys {
            layoutSubtreeIfNeeded()
            apiKeys.scrollToVisible(apiKeys.bounds)
        }
    }

    func refresh() {
        let on = AereSettings.shared.agentsEnabled
        enabledToggle.isOn = on
        for section in sections where section.superview != nil { section.setAgentsOn(on); section.refresh() }
        // (Review round, perf #12) Every settings change lands here: the accounts' Keychain read runs only while the
        // page is in a window and Agents are on (turning them on, or showing the page, refreshes it).
        if on, window != nil {
            accounts.refresh()
            if let apiKeys, apiKeys.superview != nil { apiKeys.refresh() }
        }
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
        if let section = view as? AgentAccountsSectionView { return ceil(section.height(forWidth: width)) }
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
        full(sites)
        // One group, one column: each switch with at most a line or two under it.
        let permissionsHeight = ceil(permissionsLabel.fittingSize.height)
        put(permissionsLabel, NSRect(x: x, y: y, width: width, height: permissionsHeight))
        y += permissionsHeight + 10
        for section in [profile, pane, monitor] as [AgentsSectionView] {
            let height = sectionHeight(section, width)
            put(section, NSRect(x: x, y: y, width: width, height: height))
            y += height + 14
        }
        y += 14
        let button = advancedButton.intrinsicContentSize
        put(advancedButton, NSRect(x: x, y: y, width: button.width + 6, height: max(button.height, 30)))
        y += max(button.height, 30)
        if showsAdvanced {
            y += 24
            if let apiKeys { full(apiKeys) }
            full(console)
            full(installed)
            full(activeSessions)
            full(allowedClients)
            full(audit)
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
