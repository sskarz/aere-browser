//
//  AereSettingsExtraRows.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) Settings rows added by feature areas, appended to their tab's page by
//  `AereSettingsPaneView`: a switch (id, label, read, write, optional enabled check), a row of buttons, or a note
//  (a line of text read on every refresh). One entry here is all a feature needs to appear in Settings.
//

import AppKit

struct AereSettingsExtraToggle {
    let identifier: String
    let label: String
    let group: AereSettingsPaneView.Group
    let isOn: @MainActor () -> Bool
    let set: @MainActor (Bool) -> Void
    var isEnabled: @MainActor () -> Bool = { true }
}

struct AereSettingsExtraButton {
    let identifier: String
    let title: String
    let action: @MainActor () -> Void
}

/// (2026-12-13) A label and a menu button of choices (`<identifier>` the button, `<identifier>.<choice id>` each item).
struct AereSettingsExtraPicker {
    let identifier: String
    let label: String
    let group: AereSettingsPaneView.Group
    /// (id, title) in menu order.
    let choices: [(id: String, title: String)]
    let selected: @MainActor () -> String
    let set: @MainActor (String) -> Void
}

enum AereSettingsExtraRow {
    case toggle(AereSettingsExtraToggle)
    /// Buttons side by side on one line.
    case buttons(AereSettingsPaneView.Group, [AereSettingsExtraButton])
    /// A secondary line of text (empty hides it).
    case note(AereSettingsPaneView.Group, identifier: String, text: @MainActor () -> String)
    /// A label and a menu of choices.
    case picker(AereSettingsExtraPicker)

    var group: AereSettingsPaneView.Group {
        switch self {
        case let .toggle(toggle): toggle.group
        case let .buttons(group, _): group
        case let .note(group, _, _): group
        case let .picker(picker): picker.group
        }
    }
}

enum AereSettingsExtraRows {
    /// Every extra row, in page order within each tab.
    static var all: [AereSettingsExtraRow] {
        [
            // (2026-12-13) Tabs: how long an unused Today tab stays before it is archived (TodayArchiveSetting.swift).
            .picker(.init(identifier: "aere.settings.archiveTodayAfter", label: "Archive Today tabs after", group: .browsing,
                          choices: TodayArchiveAfter.allCases.map { ($0.rawValue, $0.label) },
                          selected: { AereSettings.shared.todayArchiveAfter.rawValue },
                          set: { raw in TodayArchiveAfter(rawValue: raw).map { AereSettings.shared.setTodayArchiveAfter($0) } })),
            // (Dog-ear 2026-12-18) How soon unused background tabs sleep (TabSleepSetting.swift).
            .picker(.init(identifier: "aere.settings.tabSleep", label: "Put unused tabs to sleep", group: .browsing,
                          choices: TabSleepPace.allCases.map { ($0.rawValue, $0.label) },
                          selected: { AereSettings.shared.tabSleepPace.rawValue },
                          set: { raw in TabSleepPace(rawValue: raw).map { AereSettings.shared.setTabSleepPace($0) } })),
            .note(.browsing, identifier: "aere.settings.tabSleepNote", text: { AereSettings.tabSleepNote }),
            .note(.browsing, identifier: "aere.settings.tabSleepKeptNote", text: { AereSettings.tabSleepKeptNote }),
            // Shell (2026-12-10)
            .toggle(.init(identifier: "aere.settings.devModeToggle", label: "Show a developer bar on sites running on this Mac",
                          group: .browsing, isOn: { AereSettings.shared.devModeEnabled },
                          set: { AereSettings.shared.setDevModeEnabled($0) })),
            // (Polish 2026-12-13) What the switch does, in plain words (it was "Developer mode for local pages").
            .note(.browsing, identifier: "aere.settings.devModeNote", text: {
                "Sites on this Mac, like localhost, get a bar with quick tools: Web Inspector, Reload, Capture."
            }),
            .toggle(.init(identifier: "aere.settings.handoffToggle", label: "Allow Handoff with your other devices",
                          group: .privacy, isOn: { AereSettings.shared.handoffEnabled },
                          set: { AereSettings.shared.setHandoffEnabled($0) })),
            // System (2026-12-10): backups (General), Spotlight (Privacy). Space suggestions are an AIFeature
            // (Settings ▸ AI, `aere.settings.ai.feature.spaceSuggest`).
            .toggle(.init(identifier: "aere.settings.autoBackupToggle", label: "Back up Aere every day",
                          group: .general, isOn: { AereSettings.shared.backupsAutomatic },
                          set: { AereSettings.shared.setBackupsAutomatic($0) })),
            .buttons(.general, [
                .init(identifier: "aere.settings.backupNowButton", title: "Back Up Now",
                      action: { SystemServices.backUpNow() }),
                .init(identifier: "aere.settings.restoreBackupButton", title: "Backups…",
                      action: { SystemServices.showRestoreBackups() }),
            ]),
            // (Managing things) Everything a person can make has a plainly named way in from here.
            .buttons(.general, [
                .init(identifier: "aere.settings.profilesButton", title: "Profiles…", action: { open { $0.showProfilesManager() } }),
            ]),
            .note(.general, identifier: "aere.settings.backupStatusLabel", text: { SystemServices.backupStatusText }),
            // (Report Bug 2026-12-19) Offers after a crash or a failure, and the person's own report.
            .toggle(.init(identifier: "aere.settings.offerBugReportsToggle", label: "Offer to report problems to the Aere team",
                          group: .general, isOn: { AereSettings.shared.offersBugReports },
                          set: { AereSettings.shared.setOffersBugReports($0) })),
            .buttons(.general, [
                .init(identifier: "aere.settings.reportBugButton", title: "Report a Bug…", action: { SystemServices.reportBug() }),
            ]),
            .note(.general, identifier: "aere.settings.bugReportsNote", text: { AereSettings.bugReportsNote }),
            .toggle(.init(identifier: "aere.settings.spotlightToggle",
                          label: "Show pinned tabs, Favorites and Notes in Spotlight",
                          group: .privacy, isOn: { AereSettings.shared.spotlightEnabled },
                          set: { AereSettings.shared.setSpotlightEnabled($0) })),
            .toggle(.init(identifier: "aere.settings.spotlightOpenTabsToggle", label: "Include open tabs",
                          group: .privacy, isOn: { AereSettings.shared.spotlightIncludesOpenTabs },
                          set: { AereSettings.shared.setSpotlightIncludesOpenTabs($0) },
                          isEnabled: { AereSettings.shared.spotlightEnabled })),
            .toggle(.init(identifier: "aere.settings.readingListRemoveAfterReadingToggle",
                          label: "Remove Reading List items after reading",
                          group: .browsing, isOn: { AereSettings.shared.readingListRemovesAfterReading },
                          set: { AereSettings.shared.setReadingListRemovesAfterReading($0) })),
            // (Round 2 2026-12-10) apps: search suggestions, private window lock, web apps.
            .toggle(.init(identifier: "aere.settings.searchSuggestionsToggle", label: "Show search suggestions as you type",
                          group: .privacy, isOn: { AereSettings.shared.searchSuggestionsEnabled },
                          set: { AereSettings.shared.setSearchSuggestionsEnabled($0) })),
            .note(.privacy, identifier: "aere.settings.searchSuggestionsNote",
                  text: { AereSettings.shared.searchSuggestionsExplanation }),
            .toggle(.init(identifier: "aere.settings.privateLockToggle", label: AereSettings.privateLockLabel,
                          group: .privacy, isOn: { AereSettings.shared.privateLockEnabled },
                          set: { AereSettings.shared.setPrivateLockEnabled($0) })),
            .buttons(.browsing, [
                .init(identifier: "aere.settings.manageWebAppsButton", title: "Manage Web Apps…",
                      action: { open { $0.showWebApps() } }),
                .init(identifier: "aere.settings.flightPathsButton", title: "Flight Paths…", action: { open { $0.showAirTrafficControl() } }),
                .init(identifier: "aere.settings.alwaysTranslateButton", title: "Always-Translated Languages…", action: {
                    open { $0.presentCard(AlwaysTranslateCard(), .centered) }
                }),
            ]),
            .buttons(.privacy, [
                .init(identifier: "aere.settings.passwordsButton", title: "Passwords…", action: { open { $0.showPasswords() } }),
                .init(identifier: "aere.settings.neverSavedButton", title: "Never-Saved Sites…",
                      action: { open { $0.showPasswords(atNeverSaved: true) } }),
                .init(identifier: "aere.settings.addressesButton", title: "Addresses…", action: { open { $0.showAddresses() } }),
                .init(identifier: "aere.settings.filterListsButton", title: "Filter Lists…", action: { open { $0.showContentBlocking() } }),
            ]),
            // Privacy (2026-12-10)
            .toggle(.init(identifier: "aere.settings.passwordsCheckCompromisedToggle",
                          label: "Check saved passwords against known data breaches",
                          group: .privacy, isOn: { AereSettings.shared.passwordsCheckCompromised },
                          set: { AereSettings.shared.passwordsCheckCompromised = $0 })),
            .toggle(.init(identifier: "aere.settings.httpsUpgradeToggle", label: "Upgrade connections to HTTPS",
                          group: .privacy, isOn: { AereSettings.shared.httpsUpgradeEnabled },
                          set: { AereSettings.shared.httpsUpgradeEnabled = $0 })),
            .toggle(.init(identifier: "aere.settings.linkCleaningToggle", label: "Remove tracking from links",
                          group: .privacy, isOn: { AereSettings.shared.linkCleaningEnabled },
                          set: { AereSettings.shared.linkCleaningEnabled = $0 })),
            .toggle(.init(identifier: "aere.settings.cookieBannersToggle", label: "Reject cookie banners",
                          group: .privacy, isOn: { AereSettings.shared.cookieBannerRejectionEnabled },
                          set: { AereSettings.shared.cookieBannerRejectionEnabled = $0 })),
            .note(.browsing, identifier: "aere.settings.autoplayNote",
                  text: { "Auto-play on sites without their own answer: \(AereSettings.shared.autoplayDefault.label)" }),
            .buttons(.browsing, AutoplayPolicy.allCases.map { policy in
                .init(identifier: "aere.settings.autoplay.\(policy.rawValue)", title: policy.label,
                      action: { AereSettings.shared.autoplayDefault = policy })
            }),
        ]
    }

    private static func open(_ show: (BrowserWindowController) -> Void) { AereAppController.shared.showFromSettings(show) }

    static func rows(for group: AereSettingsPaneView.Group) -> [AereSettingsExtraRow] {
        all.filter { $0.group == group }
    }
}
