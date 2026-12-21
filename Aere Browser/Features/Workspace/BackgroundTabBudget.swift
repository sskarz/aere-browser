//
//  BackgroundTabBudget.swift
//  Aere Browser
//
//  (Many-tab idle) Every tab that was shown once keeps its own WebContent process while it is hidden (about 0.03 % CPU
//  and 1.6 wakeups/s each), so 30 to 100 open tabs idle far above a browser that sleeps them. Two rules put tabs to
//  sleep through the existing hibernation path (`Workspace.hibernate`: interaction state and scroll saved, the tab
//  wakes when selected):
//    • Budget: at most `budget` loaded tabs that are not shown, app-wide (every persistent and incognito Workspace:
//      the processes are the cost, not the profile). Over it, the least recently used sleep first.
//    • Glance: a tab shown for less than `glanceVisibleSeconds` in total since it loaded and then left sleeps after
//      `glanceHiddenSeconds` hidden (instead of the 30 minutes of the idle sweep).
//  Never touched: tabs shown in any window (selected, Split View panes, previewed by a Space slide), neighbour-warm
//  tabs (a neighbouring Space's selected tab, or all its Split View panes; they count toward the budget but are never
//  evicted, so a Space switch stays instant), and any tab the
//  Workspace refuses (`Workspace.sleepBackgroundTab` / `awakeReason`: prompts, save banners, sound / PiP, camera / mic,
//  a running page download, typed form text, a load younger than a minute, a site allowed to send notifications).
//  Video playing without sound in a hidden tab (a muted autoplay preview) no longer keeps it awake (Dog-ear, 2026-12-18).
//  Peek and Little Arc tabs have no sidebar item and are never looked at. Settings ▸ Tabs & Spaces ▸ "Put unused tabs to
//  sleep" picks the budget and glance time (`TabSleepSetting.swift`).
//
//  Nothing polls. The budget is checked `delay` seconds after a tab stops being shown or a background tab finishes
//  loading (a later event replaces the pending check, so quick switching never evicts anything); the glance rule has
//  one one-shot timer, set only while a glanced tab is waiting. With both rules off (the XCTest host's default) none of
//  this runs.
//

import Foundation

@MainActor
final class BackgroundTabBudget {
    nonisolated struct Configuration: Equatable, Sendable {
        /// Loaded tabs that are not shown (0 = no budget).
        var budget: Int
        /// Hidden seconds before a glanced tab sleeps (0 = no glance rule).
        var glanceHiddenSeconds: TimeInterval
        /// A tab shown for less than this in total, since it loaded, counts as glanced at.
        var glanceVisibleSeconds: TimeInterval
        /// Seconds between the last change and the budget check.
        var delay: TimeInterval

        static let off = Configuration(budget: 0, glanceHiddenSeconds: 0, glanceVisibleSeconds: 15, delay: 1.5)
        /// The real app's defaults.
        static let appDefault = Configuration(budget: 10, glanceHiddenSeconds: 120, glanceVisibleSeconds: 15, delay: 1.5)

        var isActive: Bool { budget > 0 || glanceHiddenSeconds > 0 }

        /// (Dog-ear) Which of the four flags a launch passed (each then wins over the Settings choice).
        nonisolated struct Flags: Equatable, Sendable {
            var budget = false
            var glanceHidden = false
            var glanceVisible = false
            var delay = false
        }

        private static func number(_ prefix: String, in arguments: [String]) -> Double? {
            guard let raw = arguments.first(where: { $0.hasPrefix(prefix) })?.dropFirst(prefix.count),
                  let value = Double(raw), value >= 0, value.isFinite else { return nil }
            return value
        }

        private static func budgetFlag(in arguments: [String]) -> Int? {
            guard let value = number("--background-tab-budget=", in: arguments), value <= 100_000 else { return nil }
            return Int(value)
        }

        /// `--background-tab-budget=N`, `--glance-hibernate-seconds=N`, `--glance-visible-seconds=N`,
        /// `--background-tab-delay-seconds=N` over the defaults (off under the XCTest host).
        static func parse(arguments: [String], underTests: Bool) -> Configuration {
            var result = underTests ? Configuration.off : Configuration.appDefault
            if let value = budgetFlag(in: arguments) { result.budget = value }
            if let value = number("--glance-hibernate-seconds=", in: arguments) { result.glanceHiddenSeconds = value }
            if let value = number("--glance-visible-seconds=", in: arguments) { result.glanceVisibleSeconds = value }
            if let value = number("--background-tab-delay-seconds=", in: arguments) { result.delay = value }
            return result
        }

        static func flags(in arguments: [String]) -> Flags {
            Flags(budget: budgetFlag(in: arguments) != nil,
                  glanceHidden: number("--glance-hibernate-seconds=", in: arguments) != nil,
                  glanceVisible: number("--glance-visible-seconds=", in: arguments) != nil,
                  delay: number("--background-tab-delay-seconds=", in: arguments) != nil)
        }
    }

    enum Reason: String { case budget, glance }

    struct Sleep: Equatable {
        let itemID: UUID
        let reason: Reason
    }

    static let shared = BackgroundTabBudget()

    var configuration = Configuration.off {
        didSet {
            guard configuration != oldValue else { return }
            if !configuration.isActive {
                epoch += 1
                isChecking = false
                checkAgain = false
                cancelTimers()
            } else {
                activityChanged()
            }
        }
    }

    /// Tabs put to sleep so far (the last 500; tests and diagnostics).
    private(set) var sleeps: [Sleep] = []
    /// Budget checks that ran, and glance timers that fired (tests: nothing runs while idle).
    private(set) var budgetChecks = 0
    private(set) var glanceFires = 0
    /// Whether the one-shot glance timer is set (tests: it exists only while a glanced tab is waiting).
    var isGlanceTimerArmed: Bool { glanceTimer != nil }

    private struct Record {
        /// Seconds this tab was shown since it loaded (closed spans).
        var shownTotal: TimeInterval = 0
        /// Shown at least once since it loaded (a tab loaded in the background and never looked at is not "glanced at").
        var everShown = false
        var shownSince: Date?
        var hiddenSince: Date?
        /// After the Workspace refused (busy tab): not asked again before this.
        var retryAfter: Date?
    }

    private struct WeakWorkspace { weak var value: Workspace? }

    private var workspaces: [WeakWorkspace] = []
    private var records: [UUID: Record] = [:]
    private var checkWork: DispatchWorkItem?
    private var glanceTimer: Timer?
    private var isChecking = false
    /// Bumped by `reset()` and when the rules go off: an answer to an earlier question never sleeps a tab afterwards.
    private var epoch = 0
    private var glanceGeneration = 0
    private var checkStartedAt = Date.distantPast
    private var checkAgain = false
    /// Identifies the tab the budget is waiting on: a late answer (after `stepTimeout`) never sleeps a tab.
    private var stepToken = 0
    /// How long the budget waits for one tab's answer before it moves on to the next candidate (a page whose content
    /// process is hung or stopped never answers; tests shorten it).
    var stepTimeout: TimeInterval = 4

    private var liveWorkspaces: [Workspace] { workspaces.compactMap(\.value) }

    // MARK: Registry

    func register(_ workspace: Workspace) {
        workspaces.removeAll { $0.value == nil }
        if !workspaces.contains(where: { $0.value === workspace }) { workspaces.append(WeakWorkspace(value: workspace)) }
    }

    func unregister(_ workspace: Workspace) {
        workspaces.removeAll { $0.value == nil || $0.value === workspace }
        if workspaces.isEmpty { cancelTimers() }
    }

    /// Forgets everything (a new test session).
    func reset() {
        epoch += 1
        cancelTimers()
        records.removeAll()
        sleeps.removeAll()
        budgetChecks = 0
        glanceFires = 0
        isChecking = false
        checkAgain = false
        stepToken += 1
    }

    private func cancelTimers() {
        checkWork?.cancel()
        checkWork = nil
        glanceTimer?.invalidate()
        glanceTimer = nil
    }

    // MARK: Events

    /// A tab was selected or left, or a window changed what it shows (`Workspace.noteActivity`).
    func activityChanged() {
        guard configuration.isActive else { return }
        reconcile(now: Date())
        scheduleGlanceTimer(now: Date())
        scheduleBudgetCheck()
    }

    /// A tab finished a navigation (a background tab that just loaded may put the app over budget).
    func tabFinishedLoading() { activityChanged() }

    private func scheduleBudgetCheck() {
        guard configuration.budget > 0 else { return }
        checkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.checkBudget() }
        }
        checkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, configuration.delay), execute: work)
    }

    // MARK: Bookkeeping

    /// Updates every tab's shown / hidden spans from what the windows show now. A tab is tracked while it is loaded or
    /// shown (a tab being selected is counted before its web view exists); an unloaded tab that no window shows is
    /// forgotten, so a sleep and the wake after it start a fresh count.
    private func reconcile(now: Date) {
        var seen = Set<UUID>()
        for workspace in liveWorkspaces {
            let shown = workspace.selectedItemIDs
            for item in workspace.items.values where item.kind == .tab {
                let isShown = shown.contains(item.id)
                guard isShown || item.tab?.isLoaded == true else { continue }
                seen.insert(item.id)
                var record = records[item.id] ?? Record()
                if isShown {
                    record.everShown = true
                    if record.shownSince == nil {
                        record.shownSince = now
                        record.hiddenSince = nil
                        record.retryAfter = nil
                    }
                } else if let since = record.shownSince {
                    record.shownTotal += now.timeIntervalSince(since)
                    record.shownSince = nil
                    record.hiddenSince = now
                } else if record.hiddenSince == nil {
                    record.hiddenSince = now
                }
                records[item.id] = record
            }
        }
        if records.count != seen.count || records.keys.contains(where: { !seen.contains($0) }) {
            records = records.filter { seen.contains($0.key) }
        }
    }

    /// A tab went to sleep (any path): its next life starts a fresh count.
    func tabSlept(_ id: UUID) {
        records[id] = nil
    }

    /// Loaded tabs no window shows, with whether they are neighbour-warm.
    private func backgroundTabs() -> [(workspace: Workspace, item: SidebarItem, isWarm: Bool)] {
        var result: [(Workspace, SidebarItem, Bool)] = []
        for workspace in liveWorkspaces {
            let protected = workspace.selectedItemIDs.union(workspace.previewedItemIDs)
            let warm = workspace.warmItemIDs
            for item in workspace.items.values where item.kind == .tab {
                guard let tab = item.tab, tab.isLoaded, !protected.contains(item.id) else { continue }
                result.append((workspace, item, warm.contains(item.id)))
            }
        }
        return result
    }

    // MARK: Budget

    private func checkBudget() {
        checkWork = nil
        guard configuration.budget > 0 else { return }
        // A page that never answers `checkCanSleep` must not block the budget for good.
        if isChecking, Date().timeIntervalSince(checkStartedAt) < 10 {
            checkAgain = true
            return
        }
        checkStartedAt = Date()
        budgetChecks += 1
        reconcile(now: Date())
        let now = Date()
        // (Dog-ear) Sites allowed to send notifications stay awake for good: they don't use up the budget either, or a
        // few mail and chat tabs would make every other background tab sleep the moment it is left.
        // (Perf, n8) Each tab's reason is worked out once here and reused for the candidates below.
        var awake: [ObjectIdentifier: TabSleepLog.Reason] = [:]
        let background = backgroundTabs().filter { entry in
            guard let tab = entry.item.tab else { return false }
            let reason = entry.workspace.awakeReason(entry.item, tab, now: now)
            if let reason { awake[ObjectIdentifier(entry.item)] = reason }
            return !entry.workspace.allowsNotifications(tab)
        }
        let excess = background.count - configuration.budget
        guard excess > 0 else { return }
        let candidates = background.filter { entry in
            guard !entry.isWarm, entry.item.tab != nil else { return false }
            // A tab that did not answer lately (hung page) or was refused is left alone until its retry time.
            if let retry = records[entry.item.id]?.retryAfter, retry > now { return false }
            // (Dog-ear) Busy tabs (sound, PiP, prompts, a young load, a site allowed to notify…) aren't candidates.
            return awake[ObjectIdentifier(entry.item)] == nil
        }
            .sorted { lhs, rhs in
                // Shown-once tabs first (least recently used first); tabs nobody has looked at go only when those run out.
                let l = records[lhs.item.id]?.everShown ?? true, r = records[rhs.item.id]?.everShown ?? true
                if l != r { return l }
                return lhs.item.lastActiveAt < rhs.item.lastActiveAt
            }
            .map { ($0.workspace, $0.item) }
        isChecking = true
        sleepNext(ArraySlice(candidates), need: excess)
    }

    /// Puts the oldest candidates to sleep one after another until `need` have gone (a busy one is skipped).
    private func sleepNext(_ list: ArraySlice<(Workspace, SidebarItem)>, need: Int) {
        // What is still over budget now (a tab that was selected, closed or slept meanwhile changes the count).
        let counted = backgroundTabs().filter { entry in
            entry.item.tab.map { !entry.workspace.allowsNotifications($0) } ?? false
        }
        let need = min(need, counted.count - configuration.budget)
        guard need > 0, let (workspace, item) = list.first else {
            isChecking = false
            if checkAgain {
                checkAgain = false
                scheduleBudgetCheck()
            }
            scheduleGlanceTimer(now: Date())
            return
        }
        let asked = epoch
        stepToken += 1
        let token = stepToken
        // One hung page must not block every tab behind it: after `stepTimeout` the budget moves on and ignores a late answer.
        let watchdog = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.epoch == asked, self.stepToken == token else { return }
                self.stepToken += 1
                self.deferRetry(item.id)
                self.sleepNext(list.dropFirst(), need: need)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + stepTimeout, execute: watchdog)
        workspace.sleepBackgroundTab(item, isWanted: { [weak self] in self?.epoch == asked && self?.stepToken == token }) { [weak self] slept in
            watchdog.cancel()
            guard let self, self.epoch == asked, self.stepToken == token else { return }
            if slept { self.record(item.id, .budget) }
            self.sleepNext(list.dropFirst(), need: need - (slept ? 1 : 0))
        }
    }

    /// A tab that didn't answer or was busy: not asked again for a while (a forgotten tab stays forgotten).
    private func deferRetry(_ id: UUID) {
        records[id]?.retryAfter = Date().addingTimeInterval(max(30, configuration.glanceHiddenSeconds))
    }

    private func record(_ id: UUID, _ reason: Reason) {
        sleeps.append(Sleep(itemID: id, reason: reason))
        if sleeps.count > 500 { sleeps.removeFirst(sleeps.count - 500) }
    }

    // MARK: Glance

    /// Hidden loaded tabs that were shown for less than the visible threshold, with when they are due.
    private func glanceDeadlines() -> [(workspace: Workspace, item: SidebarItem, due: Date)] {
        let hidden = configuration.glanceHiddenSeconds
        guard hidden > 0 else { return [] }
        return backgroundTabs().compactMap { entry in
            guard !entry.isWarm, let record = records[entry.item.id], record.everShown, record.shownSince == nil,
                  record.shownTotal < configuration.glanceVisibleSeconds, let since = record.hiddenSince else { return nil }
            let due = max(since.addingTimeInterval(hidden), record.retryAfter ?? .distantPast)
            return (entry.workspace, entry.item, due)
        }
    }

    /// One one-shot timer for the earliest glanced tab; none when there is none.
    private func scheduleGlanceTimer(now: Date) {
        glanceTimer?.invalidate()
        glanceTimer = nil
        guard configuration.glanceHiddenSeconds > 0, let next = glanceDeadlines().map(\.due).min() else { return }
        let timer = Timer(timeInterval: max(0.05, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.glanceTimerFired() }
        }
        timer.tolerance = min(2, max(0.05, configuration.glanceHiddenSeconds * 0.1))
        RunLoop.main.add(timer, forMode: .common)
        glanceTimer = timer
    }

    private func glanceTimerFired() {
        glanceTimer = nil
        glanceFires += 1
        let now = Date()
        reconcile(now: now)
        let due = glanceDeadlines().filter { $0.due <= now.addingTimeInterval(0.05) }
        guard !due.isEmpty else {
            scheduleGlanceTimer(now: now)
            return
        }
        var pending = due.count
        glanceGeneration += 1
        let generation = glanceGeneration, asked = epoch
        // A page that never answers `checkCanSleep` must not stop the timer for good: re-arm after 10 s whatever happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.glanceGeneration == generation, self.epoch == asked, pending > 0 else { return }
                pending = 0
                self.glanceGeneration += 1
                for entry in due { self.deferRetry(entry.item.id) }
                self.scheduleGlanceTimer(now: Date())
            }
        }
        for entry in due {
            entry.workspace.sleepBackgroundTab(entry.item, rule: "glance", isWanted: { [weak self] in self?.epoch == asked }) { [weak self] slept in
                guard let self, self.epoch == asked else { return }
                if slept {
                    self.record(entry.item.id, .glance)
                } else {
                    // Busy (or typed into): look again later, not on the next tick.
                    self.deferRetry(entry.item.id)
                }
                guard self.glanceGeneration == generation, pending > 0 else { return }
                pending -= 1
                if pending == 0 { self.scheduleGlanceTimer(now: Date()) }
            }
        }
    }
}
