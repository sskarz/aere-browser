//
//  AgentsSettingsPage.swift
//  Aere Browser
//
//  Settings ▸ Agents (`aere.settings.page.agents`, tab `aere.settings.tab.agents`, the 8th tab, after AI).
//    `aere.settings.agents.enabled`   "Let coding agents use Aere" (key `aere.agents.enabled`, OFF by default)
//    `aere.settings.agents.note`      what it means, in one line
//  then the sections, in this order (each has its own file and ids):
//    Installed agents (AgentsInstalledSection) · Connect (AgentsConnectSection) · Accounts and keys
//    (AgentAccountsSectionView, credentials stream) · Agent profile and signed-in sessions (AgentsProfileSection) ·
//    Sites (AgentsSitesSection) · Active sessions (AgentsActiveSessionsSection: per-session run + upload folders) · Agent
//    monitor (AgentsMonitorSection: `aere.settings.agents.showMonitor`, M18b) · Agent pane (AgentsPaneSection:
//    `aere.settings.agents.paneHistory.<kind>`, M18 Phase 5) · Allowed agents
//    (AgentsAllowedClientsSection: remembered "Always" clients, Forget) · Audit log (AgentsAuditSection) · Console capture (AgentsConsoleSection).
//
//  While the master switch is off the sections stay on the page (findable by id) but dimmed and disabled, and NOTHING
//  runs: no detection process, no connector call, no grants or audit read. The page loads only while it is in a window
//  and the switch is on. The page is a scroll view's document (`AereSettingsTabsView`), so it may be taller than the
//  window; its height follows its content (`measuredHeight`, updated after each layout).
//  Agents are their own module, separate from Settings ▸ AI ("on this Mac only"): agents send what they read to the
//  provider they name.
//

import AppKit
import Foundation

enum AgentsSettingsPage {
    /// The page shown by `AereSettingsTabsView` (its `Page.make`).
    @MainActor
    static func makeView() -> AereSettingsPage {
        AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.width, height: height()))
    }

    @MainActor
    static func height() -> CGFloat { AgentsSettingsPageView.height() }
}

final class AgentsSettingsPageView: NSView, AereSettingsPage {
    private let titleLabel = ScribbleLabels.title("Agents", size: 26)
    private(set) var enabledToggle: ScribbleToggle!
    private let enabledLabel = ScribbleLabels.body("Let coding agents use Aere", size: 13, swatch: .ink, weight: .medium)
    let noteLabel = ScribbleLabels.body("Off by default. Agents you connect (Claude Code, Codex, …) can read and use web pages in "
                                        + "clearly marked tabs, only on sites you allow. What they read goes to the provider "
                                        + "they use; this is separate from on-device AI.",
                                        size: 12, swatch: .inkSecondary)
    let installed = AgentsInstalledSection()
    let connect = AgentsConnectSection()
    let accounts = AgentAccountsSectionView(frame: .zero)
    let profile = AgentsProfileSection()
    let sites = AgentsSitesSection()
    let activeSessions = AgentsActiveSessionsSection()
    let monitor = AgentsMonitorSection()
    /// (M18 Phase 5) The Agent pane's shortcut and per-agent history switches.
    let pane = AgentsPaneSection()
    let allowedClients = AgentsAllowedClientsSection()
    let audit = AgentsAuditSection()
    let console = AgentsConsoleSection()
    private var sections: [AgentsSectionView] { [installed, connect, profile, sites, activeSessions, monitor, pane, allowedClients, audit, console] }
    private var observer: NSObjectProtocol?

    /// The height the live page last laid out at (so the window and the scroll view follow what is on the page).
    private static var measuredHeight: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.agents", label: "Agents")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.agents.enabled", label: "Let coding agents use Aere",
                                       target: self, action: #selector(enabledToggled))
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.note")
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 0
        [titleLabel, enabledToggle!, enabledLabel, noteLabel].forEach(addSubview)
        for section in sections { section.onNeedsRelayout = { [weak self] in self?.needsLayout = true }; addSubview(section) }
        accounts.onNeedsRelayout = { [weak self] in self?.needsLayout = true }
        addSubview(accounts)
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

    func refresh() {
        let on = AereSettings.shared.agentsEnabled
        enabledToggle.isOn = on
        for section in sections { section.setAgentsOn(on); section.refresh() }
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
        let page = AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.width, height: 400))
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
        y += noteHeight + 22
        let ordered: [NSView] = [installed, connect, accounts, profile, sites, activeSessions, monitor, pane, allowedClients,
                                 audit, console]
        for section in ordered {
            let height: CGFloat
            if let section = section as? AgentsSectionView { height = ceil(section.height(forWidth: width)) }
            else if let section = section as? AgentAccountsSectionView { height = ceil(section.height(forWidth: width)) }
            else { height = 0 }
            put(section, NSRect(x: x, y: y, width: width, height: height))
            y += height + (height > 0 ? 24 : 0)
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
