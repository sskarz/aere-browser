//
//  AISettingsPage.swift
//  Aere Browser
//
//  (M16a) Settings ▸ AI (`aere.settings.page.ai`, tab `aere.settings.tab.ai`).
//    `aere.settings.ai.enabled`            "Use on-device AI" (key `aere.ai.enabled`, OFF by default)
//    `aere.settings.ai.note`               "Runs entirely on this Mac."
//    `aere.settings.ai.status`             Available / Turn on Apple Intelligence / Model downloading / This Mac can't run
//                                          it / Off; accessibility help = the reason code (`available`, `turnedOff`,
//                                          `appleIntelligenceOff`, `modelNotReady`, `deviceNotEligible`)
//    `aere.settings.ai.openSystemSettings` only while Apple Intelligence is off system-wide (recorded, not opened, under
//                                          tests)
//    `aere.settings.ai.feature.<id>`       one per `AIFeature` (key `aere.ai.feature.<id>`), disabled while the master
//                                          switch is off (their values are kept)
//    `aere.settings.ai.deleteHistoryIndex` "Delete History Index…" with how many pages it has (shown while it has any)
//  AppKit like the other panes, so tests find and press everything.
//

import AppKit
import Foundation

final class AISettingsPageView: SettingsFormView {
    private(set) var enabledToggle: ScribbleToggle!
    let noteLabel = SettingsText.note("Runs entirely on this Mac.")
    let statusLabel = SettingsText.note("")
    private(set) var systemSettingsButton: ScribbleNSButton!
    /// (#1407) Features in groups.
    static let featureGroups: [(title: String, features: [AIFeature])] = {
        var groups: [(title: String, features: [AIFeature])] = [
            ("When you ask", [.tidyTabs, .tidyTitles, .summarise, .askPage, .linkPreview, .askTabsHistory]),
            ("History", [.historySearch, .historyPageText]),
            ("Automatically", [.chatTitles, .awaySummary, .tidyTitlesAutomatic, .tidyDownloads, .spaceSuggest]),
            ("Experimental", [.voiceControl]),
        ]
        let placed = Set(groups.flatMap(\.features))
        let rest = AIFeature.allCases.filter { !placed.contains($0) }
        if !rest.isEmpty { groups[groups.count - 1].features += rest }
        return groups
    }()
    private(set) var featureToggles: [AIFeature: ScribbleToggle] = [:]
    private var featureRows: [AIFeature: SettingsRowView] = [:]
    private var featureGroupViews: [SettingsGroupView] = []
    /// (Managing things) What "Search by meaning" keeps. No pages: the row isn't shown.
    let indexLabel = SettingsText.note("")
    private(set) var deleteIndexButton: ScribbleNSButton!
    private var indexRow: SettingsRowView!
    private var indexedPages = 0
    private var countingPages: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.ai", label: "AI")
        enabledToggle = ScribbleToggle(identifier: "aere.settings.ai.enabled", label: "Use on-device AI", target: self,
                                       action: #selector(enabledToggled))
        enabledToggle.look = .onOff
        ScribbleLabels.identify(noteLabel, "aere.settings.ai.note")
        ScribbleLabels.identify(statusLabel, "aere.settings.ai.status")
        statusLabel.font = AereTheme.nsBodyFont(size: 12, weight: .semibold)
        statusLabel.setAccessibilityElement(true)
        systemSettingsButton = ScribbleNSButton.flat("Open Apple Intelligence Settings", identifier: "aere.settings.ai.openSystemSettings",
                                                     target: self, action: #selector(openSystemSettings))
        deleteIndexButton = ScribbleNSButton.flat("Delete History Index…", identifier: "aere.settings.ai.deleteHistoryIndex", target: self,
                                                  action: #selector(deleteIndexClicked))
        ScribbleLabels.identify(indexLabel, "aere.settings.ai.historyIndexCount")
        indexRow = SettingsRowView(rowID: "aere.settings.ai.deleteHistoryIndex", label: "History index", notes: [indexLabel], controls: [deleteIndexButton])
        for feature in AIFeature.allCases {
            let toggle = ScribbleToggle(identifier: "aere.settings.ai.feature.\(feature.id)", label: feature.title, target: self,
                                        action: #selector(featureToggled(_:)))
            toggle.look = .onOff
            toggle.tag = AIFeature.allCases.firstIndex(of: feature) ?? 0
            featureToggles[feature] = toggle
            let tile = Self.tileText(feature)
            featureRows[feature] = SettingsRowView(rowID: "aere.settings.ai.feature.\(feature.id)", label: tile.title,
                                                   notes: feature == .historyPageText ? [SettingsText.note(tile.detail)] : [],
                                                   controls: [toggle], tutorial: Self.tutorial(feature), isIndented: feature == .historyPageText)
            featureRows[feature]?.otherWords = tile.detail
        }
        featureGroupViews = Self.featureGroups.map { group in
            var rows = group.features.compactMap { featureRows[$0] }
            if group.features.contains(.historySearch) { rows.append(indexRow) }
            return SettingsGroupView(group.title, rows)
        }
        setGroups([SettingsGroupView([SettingsRowView(rowID: "aere.settings.ai.enabled", label: "Use on-device AI", notes: [noteLabel, statusLabel],
                                                      controls: [systemSettingsButton, enabledToggle])])] + featureGroupViews)
        observers.append(NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AIService.statusDidChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The picture that shows a feature at a glance.
    static func tutorial(_ feature: AIFeature) -> SettingsTutorial? {
        switch feature {
        case .tidyTabs: .groupTabs
        case .tidyTitles, .tidyTitlesAutomatic: .tabTitles
        case .summarise: .summary
        case .askPage: .askPage
        case .linkPreview: .linkPreviews
        case .askTabsHistory: .findTabs
        case .historySearch: .searchByMeaning
        case .historyPageText, .awaySummary, .chatTitles: nil
        case .tidyDownloads: .nameDownloads
        case .spaceSuggest: .suggestSpace
        case .voiceControl: .voiceControl
        }
    }

    /// A feature's row: a short name, and what search finds it by (the toggle keeps the feature's full title for VoiceOver).
    /// Only "Index page text" shows its line: it says what Aere reads.
    static func tileText(_ feature: AIFeature) -> (title: String, detail: String) {
        switch feature {
        case .tidyTabs: ("Group Tabs", "Groups Today's tabs into folders when you ask.")
        case .tidyTitles: ("Shorten tab titles", "Shortens tab titles when you ask; Undo brings them back.")
        case .summarise: ("Summarise pages", "Summarises the page you're on (⌥⌘S).")
        case .askPage: ("Ask about a page", "Answers questions about a page from the find bar.")
        case .linkPreview: ("Link previews", "Previews a link while you hold ⇧ over it.")
        case .askTabsHistory: ("Find tabs and History", "Finds open tabs and History pages by topic in the Command Bar.")
        case .historySearch: ("Search by meaning", "Remembers page titles on this Mac so History finds pages by topic.")
        case .historyPageText: ("Index page text", "Reads pages open 20 s or more. Cleared with History.")
        case .tidyTitlesAutomatic: ("Shorten new titles", "Shortens the titles of new pages as they load.")
        case .tidyDownloads: ("Name downloads", "Renames finished downloads readably; Undo keeps the original.")
        case .spaceSuggest: ("Suggest a Space", "Offers to move a new tab to a Space it fits better.")
        case .voiceControl: ("Cue voice control", "Hold ⌃⌥ and say a command: “new tab”, “switch to Work”, “open github.com”. Speech stays on this Mac.")
        case .awaySummary: ("Sum up threads while you’re away", "Says in a few words what a project’s threads worked on while you were away.")
        case .chatTitles: ("Name agent chats", "Gives a chat a short title when its agent doesn’t.")
        }
    }

    // MARK: State

    /// The words and accessibility value of the status line.
    static func statusText(for status: AIAvailability) -> (text: String, code: String) {
        switch status {
        case .available: ("Available", "available")
        case .unavailable(let reason):
            switch reason {
            case .turnedOff: ("Off", reason.code)
            case .appleIntelligenceOff: ("Turn on Apple Intelligence", reason.code)
            case .modelNotReady: ("Model downloading", reason.code)
            case .deviceNotEligible: ("This Mac can't run it", reason.code)
            default: ("Not available", reason.code)
            }
        }
    }

    override func refresh() {
        let settings = AereSettings.shared
        let service = AereAppController.shared.aiService
        enabledToggle.isOn = settings.aiEnabled
        let status = service.status
        let (text, code) = Self.statusText(for: status)
        statusLabel.stringValue = text
        // The switch already says on or off.
        statusLabel.isHidden = status == .available || status == .unavailable(.turnedOff)
        statusLabel.setAccessibilityHelp(code)  // NSTextField always reports its text as its value
        systemSettingsButton.isHidden = !settings.aiEnabled || service.modelAvailability != .unavailable(.appleIntelligenceOff)
        for feature in AIFeature.allCases {
            featureToggles[feature]?.isOn = settings.aiFeatureSwitch(feature)
            featureToggles[feature]?.isEnabled = settings.aiEnabled
            featureRows[feature]?.isAvailable = settings.aiEnabled
        }
        // (#1416) The automatic features skip work silently on battery below 50 %, in Low Power Mode or when hot; say so here.
        if let index = Self.featureGroups.firstIndex(where: { $0.features.contains(.tidyDownloads) }), index < featureGroupViews.count {
            var title = Self.featureGroups[index].title
            if settings.aiEnabled, let reason = Self.pausedReason(AIPolicy.powerRestriction(for: .automatic, service.powerSnapshot)) {
                title += " · paused now: \(reason)"
            }
            featureGroupViews[index].heading = title
        }
        countIndexedPages()
        settingsHeightChanged()
    }

    private func countIndexedPages() {
        showIndexedPages(indexedPages)
        countingPages?.cancel()
        guard let store = AereAppController.shared.workspace?.store else { return }
        countingPages = Task { [weak self] in
            let count = await store.pageVectorCount()
            if !Task.isCancelled { self?.showIndexedPages(count) }
        }
    }

    private func showIndexedPages(_ count: Int) {
        indexedPages = count
        indexLabel.stringValue = count == 1 ? "1 page can be found by meaning." : "\(count.formatted()) pages can be found by meaning."
        for view in [indexLabel, deleteIndexButton!, indexRow!] as [NSView] { view.isHidden = count == 0 }
        indexRow.settingsHeightChanged()
    }

    @objc private func deleteIndexClicked() {
        ItemDeleteConfirm.ask("Delete the history index? Your History stays, but the pages in it can’t be found by topic any more. They are "
                                + "not added again, even if you turn “Search by meaning” on later. Only pages you visit from now on are, while it is on.",
                              identifier: "aere.settings.ai.deleteHistoryIndexConfirm", at: deleteIndexButton) { [weak self] in
            AereAppController.shared.workspace?.deleteHistoryIndex()
            self?.countIndexedPages()
        }
    }

    static func pausedReason(_ restriction: AIPowerRestriction?) -> String? {
        switch restriction {
        case .lowBattery(let percent)?: "battery at \(percent) %"
        case .lowPowerMode?: "Low Power Mode is on"
        case .hot?: "this Mac is running hot"
        case nil: nil
        }
    }

    @objc private func enabledToggled() {
        AereSettings.shared.setAIEnabled(enabledToggle.isOn)
    }

    @objc private func featureToggled(_ sender: ScribbleToggle) {
        guard AIFeature.allCases.indices.contains(sender.tag) else { return }
        AereSettings.shared.setAIFeature(AIFeature.allCases[sender.tag], sender.isOn)
    }

    @objc private func openSystemSettings() {
        AereAppController.shared.aiService.openAppleIntelligenceSettings()
    }
}
