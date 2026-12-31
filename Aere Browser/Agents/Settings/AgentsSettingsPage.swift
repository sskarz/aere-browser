//
//  AgentsSettingsPage.swift
//  Aere Browser
//
//  Settings ▸ AI Agents (`aere.settings.page.agents`, tab `aere.settings.tab.agents`, the last tab).
//    `aere.settings.agents.enabled`   "Let AI agents use Aere" (key `aere.agents.enabled`, OFF by default)
//    `aere.settings.agents.note`      what it means, in one line
//  (Agents redesign, PR 1, 2026-12-14) Then four blocks:
//    1. Your agents (AgentsConnectSection): one row per agent with its logo, a plain-words status and its sign-in inline
//       (Codex's row carries its ChatGPT sign-in, `accounts` = AgentAccountsSectionView, OpenCode's the accounts it is
//       signed in to, OpenCodeAccountsView); an agent not on this Mac yet
//       says so and offers "Set it up". Settings and onboarding are the only places setup happens.
//    2. Your own keys (AgentKeysSectionView): the services the user added for agents that use them (today, OpenCode),
//       each checked before it is saved.
//    3. What agents can do (`aere.settings.agents.permissions`): Browse with Aere (AgentsBrowseRow; its "N sites ›"
//       unfolds AgentsSitesSection), Remember across chats (AgentsMemoryRow; its "N notes ›" unfolds AgentsMemorySection), the signed-in sessions switch (AgentsProfileSection), history in the agent chat
//       (AgentsPaneSection) and the floating monitor (AgentsMonitorSection). Then "New chats start in", a mode for each agent
//       (AgentsNewChatsSection).
//    4. More (`aere.settings.agents.moreToggle`, value "shown" | "hidden", remembered in
//       `aere.settings.agents.showAdvanced`, folded by default):
//       Connect agents automatically (AgentsAutoConnectSection) · Running now (AgentsActiveSessionsSection) · Activity
//       log (AgentsAuditSection) · Apps that connect without asking (AgentsAllowedClientsSection) · Saved copies (AgentsCopiesSection). While folded those sections are out of the view tree, so they load nothing (tests
//       find them only after `setShowsMore(true)`).
//  The sites list folds the same way (`setShowsSites`, not remembered) but stays in the view tree, so its count is known.
//
//  While the master switch is off the sections stay on the page (findable by id) but dimmed and disabled, and NOTHING
//  runs: no detection process, no connector call, no grants or audit read. The page loads only while it is in a window
//  and the switch is on. The page is a scroll view's document (`AereSettingsTabsView`), so it may be taller than the
//  window; its height follows its content.
//  (Settings redesign, docs/design/settings-redesign) Each block is a group of rows (`SettingsGroupView`).
//  Agents are their own module, separate from Settings ▸ On-Device AI ("on this Mac only"): agents send what they read to
//  the provider they name.
//

import AereAgentKit
import AppKit
import Foundation

enum AgentsSettingsPage {
    /// The page shown by `AereSettingsTabsView` (its `Page.make`).
    @MainActor
    static func makeView() -> AereSettingsPage {
        AgentsSettingsPageView(frame: .zero)
    }
}

final class AgentsSettingsPageView: SettingsFormView {
    static let showAdvancedKey = "aere.settings.agents.showAdvanced"

    private(set) var enabledToggle: ScribbleToggle!
    let noteLabel = SettingsText.note("They browse only the sites you allow. What they read goes to their AI service.")
    let projectDefaults = AgentsProjectDefaultsSection()
    let usageRow = AgentsUsageRow()
    let connect = AgentsConnectSection()
    /// Codex's ChatGPT sign-in, inside the Codex row of "Your agents".
    let accounts = AgentAccountsSectionView(frame: .zero)
    /// The accounts OpenCode is signed in to, inside its row.
    let openCodeAccounts = OpenCodeAccountsView(frame: .zero)
    let keys = AgentKeysSectionView()
    let browse = AgentsBrowseRow()
    let sites = AgentsSitesSection()
    let remember = AgentsMemoryRow()
    let memory = AgentsMemorySection()
    let profile = AgentsProfileSection()
    let strict = AgentsStrictSection()
    /// (M18 Phase 5) The Agent pane's shortcut and history switch, and the mode each agent's new chats start in.
    let pane = AgentsPaneSection()
    let newChats = AgentsNewChatsSection()
    let monitor = AgentsMonitorSection()
    let autoConnect = AgentsAutoConnectSection()
    let activeSessions = AgentsActiveSessionsSection()
    let audit = AgentsAuditSection()
    let allowedClients = AgentsAllowedClientsSection()
    let copies = AgentsCopiesSection()
    /// "More": the sections most people never need.
    private(set) var moreButton: ScribbleNSButton!
    /// What is under "More", for search while it is folded.
    static let moreWords = "Connect automatically · Running now · Activity log · Apps that connect without asking · Saved copies"
    private var sections: [AgentsSectionView] {
        [projectDefaults, usageRow, connect, keys, browse, sites, remember, memory, profile, strict, pane, newChats, monitor, autoConnect, activeSessions, audit, allowedClients, copies]
    }
    private var mainGroups: [SettingsGroupView] = []
    /// The groups behind "More", in page order.
    private var moreGroups: [SettingsGroupView] = []
    /// The sites list, under its row.
    private var sitesBox: AgentsSectionBox!
    /// The notes, under theirs.
    private var notesBox: AgentsSectionBox!
    private var observer: NSObjectProtocol?
    private var modelObservers: [NSObjectProtocol] = []

    /// Whether the sections under "More" are on the page (remembered across launches).
    private(set) var showsMore: Bool
    /// Whether the sites list under "Browse with Aere" is unfolded (folded each time the page is made).
    private(set) var showsSites = false
    /// The same for the notes under "Remember across chats".
    private(set) var showsNotes = false

    override init(frame frameRect: NSRect) {
        showsMore = AereSettings.shared.defaults.bool(forKey: Self.showAdvancedKey)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.agents", label: "AI Agents")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.agents.enabled", label: "Let AI agents use Aere",
                                       target: self, action: #selector(enabledToggled))
        enabledToggle.look = .onOff
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.note")
        moreButton = ScribbleNSButton.flat("Show", identifier: "aere.settings.agents.moreToggle", target: self, action: #selector(morePressed))
        for section in sections { section.onNeedsRelayout = { [weak section] in section?.settingsHeightChanged() } }
        // (Settings redesign) Sign in with ChatGPT is part of the Codex row, not a section of its own.
        accounts.onNeedsRelayout = { [weak self] in self?.connect.relayout() }
        connect.setAccessory(accounts, for: .codex) { [weak accounts] width in accounts?.height(forWidth: width) ?? 0 }
        accounts.onCodex = { [weak self] in self?.keys.codex = $0 }
        keys.onCodexChanged = { [weak self] in self?.accounts.refresh(forceCodex: true) }
        accounts.onSignedOut = { [weak self] in self?.connect.codexIsSignedOut = $0 }
        openCodeAccounts.onNeedsRelayout = { [weak self] in self?.connect.relayout() }
        openCodeAccounts.onAccounts = { [weak self] in self?.connect.openCodeAccounts = $0 }
        connect.setAccessory(openCodeAccounts, for: .opencode) { [weak openCodeAccounts] width in openCodeAccounts?.height(forWidth: width) ?? 0 }
        connect.onSignInsChanged = { [weak self] in
            self?.accounts.refresh(forceCodex: true)
            self?.openCodeAccounts.refresh(force: true)
            self?.keys.reload()
        }
        // OpenCode's row says how many services it can use, the others' whether they have a key of their own.
        keys.onRowsChanged = { [weak self] rows in
            self?.connect.openCodeServices = rows.count { $0.agent == nil }
            self?.connect.withOwnKey = Set(rows.compactMap(\.agent))
        }
        browse.onToggleSites = { [weak self] in self?.sitesPressed() }
        sites.onSitesCounted = { [weak self] count in
            guard let self else { return }
            self.browse.update(count: count, shown: self.showsSites)
        }
        remember.onToggleNotes = { [weak self] in self?.notesPressed() }
        memory.onNotesCounted = { [weak self] count in
            guard let self else { return }
            self.remember.update(count: count, shown: self.showsNotes)
        }
        autoConnect.onTurnedOn = { [weak self] in self?.connect.connectFoundAgents() }
        sitesBox = AgentsSectionBox(sites, left: SettingsMetrics.rowInset + SettingsMetrics.indent)
        notesBox = AgentsSectionBox(memory, left: SettingsMetrics.rowInset + SettingsMetrics.indent)
        let permissions = SettingsGroupView("What agents can do", [browse, sitesBox, remember, notesBox, monitor, profile, strict, pane])
        ScribbleLabels.identify(permissions.headingLabel, "aere.settings.agents.permissions")
        let moreRow = SettingsRowView(rowID: "aere.settings.agents.moreToggle", label: "More", controls: [moreButton])
        moreRow.otherWords = Self.moreWords
        mainGroups = [
            SettingsGroupView([SettingsRowView(rowID: "aere.settings.agents.enabled", label: "Let AI agents use Aere", notes: [noteLabel],
                                               controls: [enabledToggle])]),
            SettingsGroupView("Projects", [projectDefaults]),
            SettingsGroupView("Usage", [usageRow]),
            SettingsGroupView("Your agents", accessory: connect.refreshButton, [AgentsSectionBox(connect, words: AereAgent.allCases.map(\.displayName) + ["ChatGPT plan", "Sign in"])]),
            SettingsGroupView("Your own keys", [AgentsSectionBox(keys, words: AgentKeyService.allCases.map(\.title) + ["API key", "Add a service"])]),
            permissions,
            SettingsGroupView("New chats start in", [newChats]),
            SettingsGroupView([moreRow]),
        ]
        moreGroups = [
            SettingsGroupView([autoConnect]),
            SettingsGroupView("Running now", [AgentsSectionBox(activeSessions)]),
            SettingsGroupView("Activity log", [AgentsSectionBox(audit)]),
            SettingsGroupView("Apps that connect without asking", [AgentsSectionBox(allowedClients)]),
            SettingsGroupView("Saved copies", [AgentsSectionBox(copies)]),
        ]
        placeSections()
        observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        modelObservers = [AgentPaneOptionsMemory.didChange, ProjectModels.defaultsDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.projectDefaults.refresh()
                    self?.connect.refreshModelPickers()
                }
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observer.map(NotificationCenter.default.removeObserver)
        modelObservers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Puts the main groups on the page, and the ones under "More" only while they are shown.
    private func placeSections() {
        setGroups(mainGroups + (showsMore ? moreGroups : []))
        sitesBox.isHidden = !showsSites
        sites.isHidden = !showsSites
        browse.update(count: sites.siteCount, shown: showsSites)
        notesBox.isHidden = !showsNotes
        memory.isHidden = !showsNotes
        remember.update(count: memory.noteCount, shown: showsNotes)
        moreButton.title = showsMore ? "Hide" : "Show"
        moreButton.setAccessibilityLabel("More")
        moreButton.setAccessibilityValue(showsMore ? "shown" : "hidden")
        moreButton.settingsHeightChanged()
    }

    /// Folds or unfolds "More" (and remembers the choice).
    func setShowsMore(_ shown: Bool) {
        guard shown != showsMore else { return }
        showsMore = shown
        AereSettings.shared.defaults.set(shown, forKey: Self.showAdvancedKey)
        placeSections()
        refresh()
    }

    /// Folds or unfolds the sites list under "Browse with Aere".
    func setShowsSites(_ shown: Bool) {
        guard shown != showsSites else { return }
        showsSites = shown
        placeSections()
        sitesBox.settingsHeightChanged()
    }

    /// Folds or unfolds the notes under "Remember across chats".
    func setShowsNotes(_ shown: Bool) {
        guard shown != showsNotes else { return }
        showsNotes = shown
        placeSections()
        notesBox.settingsHeightChanged()
    }

    private func notesPressed() {
        setShowsNotes(!showsNotes)
        if showsNotes { reveal(memory) }
    }

    @objc private func morePressed() {
        setShowsMore(!showsMore)
        if showsMore { reveal(autoConnect) }
    }

    private func sitesPressed() {
        setShowsSites(!showsSites)
        if showsSites { reveal(sites) }
    }

    private func reveal(_ view: NSView) {
        enclosing(AereSettingsTabsView.self)?.layoutSubtreeIfNeeded()
        layoutSubtreeIfNeeded()
        view.scrollToVisible(view.bounds)
    }

    override func refresh() {
        let on = AereSettings.shared.agentsEnabled
        enabledToggle.isOn = on
        for section in sections where section.isDescendant(of: self) { section.setAgentsOn(on); section.refresh() }
        // (Review round, perf #12) Every settings change lands here: the accounts' Keychain read runs only while the
        // page is in a window and Agents are on (turning them on, or showing the page, refreshes it).
        if on, window != nil {
            accounts.refresh()
            openCodeAccounts.refresh()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            refresh()
            if AereSettings.shared.agentsEnabled { RemoteHostOptions.refreshStaleAgents() }
        }
    }

    @objc private func enabledToggled() {
        AereSettings.shared.setAgentsEnabled(enabledToggle.isOn)
    }
}
