//
//  TabSleepSetting.swift
//  Aere Browser
//
//  (Dog-ear, 2026-12-18) Settings ▸ Browsing ▸ "Put unused tabs to sleep": Sooner, Normally (the default), Later or
//  Never. Aere's name for it is Dog-ear: like folding a page corner, a sleeping tab lets go of its memory and its
//  share of the battery, and opens right where you left off (page, back / forward and scroll position).
//
//  One choice sets all three rules that put background tabs to sleep (docs/features/many-tab-idle.md):
//    • the idle sweep: a background tab unused for `idleSeconds` sleeps (`Workspace.hibernationSweep`);
//    • the budget: at most `budget` loaded tabs that no window shows (`BackgroundTabBudget`);
//    • the glance rule: a tab only glanced at (shown < 15 s) sleeps `glanceHiddenSeconds` after it was left.
//  Never: none of them; macOS memory pressure still frees background tabs (`MemoryPressureUnloader`), as before.
//
//  What never sleeps, whatever the choice: shown tabs, a tab playing sound or in Picture in Picture / the miniplayer,
//  a call (camera or microphone), a running download, typed form text, an open prompt or save banner, a tab an agent
//  works in, and a site the person allowed to send notifications (so its messages keep arriving).
//
//  Launch flags (`--hibernation-threshold-seconds`, `--background-tab-budget`, `--glance-hibernate-seconds`) win over
//  the choice for the rules they name (benchmarks, tests). Under the XCTest host the budget and glance rule stay off
//  until a test passes a flag or picks a choice (`AereLaunchOptions.backgroundTabs`).
//

import Foundation

nonisolated enum TabSleepPace: String, CaseIterable, Sendable {
    case sooner, normally, later, never

    /// The menu's titles.
    var label: String {
        switch self {
        case .sooner: "Sooner"
        case .normally: "Normally"
        case .later: "Later"
        case .never: "Never"
        }
    }

    /// Seconds a background tab may sit unused before the idle sweep puts it to sleep (0 = never).
    var idleSeconds: TimeInterval {
        switch self {
        case .sooner: 10 * 60
        case .normally: 30 * 60  // `AereLaunchOptions.defaultHibernationThreshold`
        case .later: 2 * 3600
        case .never: 0
        }
    }

    /// The budget and glance rule for this choice (the debounce and the "glanced at" length stay the app's).
    var backgroundTabs: BackgroundTabBudget.Configuration {
        var result = BackgroundTabBudget.Configuration.appDefault
        switch self {
        case .sooner:
            result.budget = 5
            result.glanceHiddenSeconds = 60
        case .normally:
            break
        case .later:
            result.budget = 20
            result.glanceHiddenSeconds = 10 * 60
        case .never:
            result.budget = 0
            result.glanceHiddenSeconds = 0
        }
        return result
    }
}

extension AereSettings {
    static let tabSleepPaceKey = "aere.tabs.sleepPace"

    /// The stored choice; nil when the person never picked one (the app then uses Normally; the XCTest host keeps its
    /// rules off).
    var storedTabSleepPace: TabSleepPace? {
        defaults.string(forKey: Self.tabSleepPaceKey).flatMap(TabSleepPace.init(rawValue:))
    }

    /// What the Settings menu shows.
    var tabSleepPace: TabSleepPace { storedTabSleepPace ?? .normally }

    func setTabSleepPace(_ choice: TabSleepPace) {
        guard choice != storedTabSleepPace else { return }
        defaults.set(choice.rawValue, forKey: Self.tabSleepPaceKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The line under the menu, in plain words.
    static let tabSleepNote = "A sleeping tab gives back its memory and battery, and opens right where you left off. "
        + "Sooner saves the most; Later keeps more tabs ready. Tabs playing sound, in a call, in Picture in Picture, "
        + "downloading, holding text you typed, or from sites you allowed to send notifications stay awake."
}

extension AereLaunchOptions {
    /// (Dog-ear) The idle sweep's time for `pace`, unless `--hibernation-threshold-seconds` was passed.
    func hibernationThreshold(for pace: TabSleepPace?) -> TimeInterval {
        if hasHibernationFlag { return hibernationThreshold }
        guard let pace else { return hibernationThreshold }
        return pace.idleSeconds
    }

    /// (Dog-ear) The budget and glance rule for `pace`, each overridden by its own launch flag. With no stored choice the
    /// launch's rules apply as before (on in the app, off under the XCTest host).
    func backgroundTabs(for pace: TabSleepPace?) -> BackgroundTabBudget.Configuration {
        guard let pace else { return backgroundTabs }
        var result = pace.backgroundTabs
        let flags = backgroundTabFlags
        if flags.budget { result.budget = backgroundTabs.budget }
        if flags.glanceHidden { result.glanceHiddenSeconds = backgroundTabs.glanceHiddenSeconds }
        if flags.glanceVisible { result.glanceVisibleSeconds = backgroundTabs.glanceVisibleSeconds }
        if flags.delay { result.delay = backgroundTabs.delay }
        return result
    }
}
