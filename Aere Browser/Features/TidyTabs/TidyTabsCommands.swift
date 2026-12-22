//
//  TidyTabsCommands.swift
//  Aere Browser
//
//  (M16b) Tidy Tabs in a browser window: the Group Tabs button (Sort Lines mark) on the Today header, the command, the working state, cancelling, the
//  notices and the undo.
//
//    aere.tidyTabsButton   the Group Tabs button (Sort Lines mark) on the Today header (hidden in a private window and when Settings ▸ AI turns the
//                          feature's switch off)
//    aere.tidyTabsStatus   "Grouping…" while the model works when there is no motion (Reduce Motion, tests); with motion
//                          "Today" stays and its underline is the ink trail (its accessibility value says "Grouping…")
//    aere.tidyThreads      (Ink Threads) the threads between tabs the run finds belong together ("3 found, 1 named")
//    aere.tidyTabsCancel   the × that stops it (so do Esc and pressing the button's key again)
//    aere.tidyUndoNotice   "Tidied 9 tabs into 3 folders" for ~10 s, with
//    aere.tidyUndo         Undo (also Edit ▸ Undo / ⌘Z through the window's undo manager)
//    aere.aiNotice         when AI can't run (off, no Apple Intelligence, private window, …); × or ~10 s hides it.
//                          After "still downloading", a page notice says when Group Tabs works (even after it has gone).
//
//  The run: candidates (Today tabs only) → plan (model, off the main actor) → check nothing moved meanwhile → apply (one
//  Workspace change, exact rollback when it fails) → undo notice. Anything that goes wrong leaves the sidebar as it was.
//

import AppKit
import Foundation
import WebKit

/// Per-window Tidy Tabs state. Also the test hooks.
@MainActor
final class TidyTabsWindowState {
    enum Result: Equatable {
        case none
        case applied(groups: Int, grouped: Int)
        case refused(String)
        case nothingToTidy
        /// (#1415) The run worked but found no tabs that belong together; nothing moved.
        case noGroupsFound
        case changedMeanwhile
        case cancelled
        case timedOut
        case failed(String)
    }

    var task: Task<Void, Never>?
    private(set) var isRunning = false
    var token = 0
    var undoRecord: TidyUndoRecord?
    /// The number of Today tabs when a run covered only the first part of them (nil otherwise).
    var truncatedFrom: Int?
    /// What a new window uses (tests pin it).
    static var defaultStrategy: TidyStrategy = .auto
    let undoManager = UndoManager()
    var settingsObserver: NSObjectProtocol?
    /// (2026-12-17) Armed when Group Tabs was refused because the model was still downloading (or Apple Intelligence was
    /// off): says "ready" once, when it is, even long after the notice has gone. Cleared then, on the next run, and with
    /// the window.
    var readyObserver: NSObjectProtocol?

    // Test hooks (reset per window).
    /// Overall time one run may take.
    var deadlineSeconds: TimeInterval = 90
    var undoNoticeSeconds: TimeInterval = 10
    /// `.groups` won the real-model comparison (docs/features/m16-tidy-tabs.md).
    var strategy: TidyStrategy = TidyTabsWindowState.defaultStrategy

    // Counters (tests).
    private(set) var runs = 0
    private(set) var applied = 0
    private(set) var lastResult = Result.none
    private(set) var lastCalls = 0
    private(set) var lastBatches = 0

    init() {}

    func begin() {
        isRunning = true
        runs += 1
        lastResult = .none
    }

    func finish(_ result: Result, calls: Int = 0, batches: Int = 0) {
        isRunning = false
        lastResult = result
        lastCalls = calls
        lastBatches = batches
        if case .applied = result { applied += 1 }
    }
}

extension BrowserWindowController {
    // MARK: Button state

    /// The button shows when Tidy Tabs is switched on and the window isn't private; it turns into "Tidying…" + × while a
    /// run is going.
    func refreshTidyButton() {
        rootView.sidebar.setTidy(available: offersTidyButton, working: tidy.isRunning)
    }

    var offersTidyButton: Bool { (!isIncognito || workspace.isPractice) && AereSettings.shared.aiFeatureSwitch(.tidyTabs) }

    /// Re-reads the button when Settings ▸ AI changes.
    func observeTidySettings() {
        guard tidy.settingsObserver == nil else { return }
        tidy.settingsObserver = NotificationCenter.default.addObserver(
            forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTidyButton() }
        }
    }

    func endTidy() {
        cancelTidy()
        if let observer = tidy.settingsObserver { NotificationCenter.default.removeObserver(observer) }
        tidy.settingsObserver = nil
        stopWatchingForModelReady()
    }

    /// After a "still downloading" refusal: when the model becomes ready (and Group Tabs is still switched on), the notice
    /// goes if it is still up and a page notice says Group Tabs works now. Once.
    private func watchUntilModelReady() {
        stopWatchingForModelReady()
        let service = AereAppController.shared.aiService
        tidy.readyObserver = NotificationCenter.default.addObserver(
            forName: AIService.statusDidChangeNotification, object: service, queue: .main) { [weak self, weak service] _ in
            MainActor.assumeIsolated {
                guard let self, let service, self.tidy.readyObserver != nil, service.status == .available,
                      AereSettings.shared.aiFeatureSwitch(.tidyTabs), !self.isIncognito else { return }
                self.stopWatchingForModelReady()
                self.aiNoticeView?.dismiss()
                self.rootView.pageNotice.show("Apple Intelligence is ready. Group Tabs works now.", kind: .ready)
            }
        }
    }

    func stopWatchingForModelReady() {
        if let observer = tidy.readyObserver { NotificationCenter.default.removeObserver(observer) }
        tidy.readyObserver = nil
    }

    /// True while a "ready" message is owed (test hook).
    var isWatchingForModelReady: Bool { tidy.readyObserver != nil }

    // MARK: Command

    /// The button, ⌃⌘T, Tools ▸ Tidy Today Tabs and the Command Bar. Pressing it again while a run is going cancels it.
    func tidyToday() {
        commandBar.dismiss()
        if tidy.isRunning {
            cancelTidy()
            return
        }
        hideTidyNotices()
        stopWatchingForModelReady()
        let service = AereAppController.shared.aiService
        // (Learn Aere) Practising needs no model: the answer is written down (`PracticePage.sort`).
        if !workspace.isPractice, let failure = service.refusal(for: .tidyTabs, isIncognito: isIncognito) {
            tidy.finish(.refused(AIService.code(failure)))
            showAINotice(failure)
            return
        }
        let space = currentSpace
        // More tabs than the calls can cover (10 calls of 40): the first (newest) ones are tidied, and the notice says so;
        // before, the run failed whole with "Couldn't tidy these tabs" (QA finding).
        let agentTabs = Set(ProjectSpaces.agentTabs(for: space, in: self).ids)
        let everyCandidate = workspace.tidyCandidates(in: space, excluding: agentTabs)
        let limit = TidyTabsPlanner.maxTabsPerCall * TidyTabsPlanner.maxCalls
        let candidates = Array(everyCandidate.prefix(limit))
        tidy.truncatedFrom = everyCandidate.count > limit ? everyCandidate.count : nil
        guard candidates.count >= 2 else {
            tidy.finish(.nothingToTidy)
            rootView.pageNotice.show("Nothing to group. Open at least two tabs in Today.", kind: .problem)
            return
        }
        let stamp = workspace.tidyStamp(for: space)
        let tabs = candidates.map(\.tab)
        let hadGroups = tabs.contains { $0.group != nil }
        let deadline = Date().addingTimeInterval(tidy.deadlineSeconds)
        let planner = TidyTabsPlanner(service: service, isIncognito: isIncognito, deadline: deadline, strategy: tidy.strategy)
        // The shared embedder of the history index (fake under the XCTest host); nothing is downloaded here.
        planner.embedder = workspace.historyIndex?.embedder
        tidy.token += 1
        let token = tidy.token
        // (Ink Threads) What the run finds shows in the sidebar as it finds it (threads between the tabs of a group).
        let itemIDs = Dictionary(candidates.map { ($0.tab.id, $0.item.id) }, uniquingKeysWith: { first, _ in first })
        planner.onProgress = { [weak self] progress in
            guard let self, self.tidy.token == token else { return }
            self.rootView.sidebar.tidyThreads.show(TidyThreadsView.Progress(progress, itemIDs: itemIDs))
        }
        tidy.begin()
        refreshTidyButton()
        let isPractice = workspace.isPractice
        tidy.task = Task { [weak self] in
            var outcome: TidyTabsPlanner.Outcome?
            var failure: Error?
            do {
                if isPractice {
                    outcome = try await PracticePage.sort(tabs, onProgress: { planner.onProgress?($0) })
                } else {
                    outcome = try await planner.plan(for: tabs, hadExistingGroups: hadGroups)
                }
            } catch { failure = error }
            guard let self, self.tidy.token == token else { return }
            // (Ink Threads) Groups named in the run's last answer: their threads ink in before the rows move (Esc still
            // stops it meanwhile; nothing has moved yet).
            let wait = outcome == nil ? 0 : self.rootView.sidebar.tidyThreads.settleDelay()
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                guard self.tidy.token == token else { return }
            }
            self.finishTidy(outcome: outcome, failure: failure, candidates: candidates, stamp: stamp, space: space,
                            calls: planner.calls)
        }
    }

    /// Esc, × or the button's key while a run is going.
    func cancelTidy() {
        guard tidy.isRunning else { return }
        tidy.token += 1
        tidy.task?.cancel()
        tidy.task = nil
        tidy.finish(.cancelled)
        rootView.sidebar.tidyThreads.untangle()
        refreshTidyButton()
    }

    private func finishTidy(outcome: TidyTabsPlanner.Outcome?, failure: Error?, candidates: [TidyCandidate],
                            stamp: TidyStamp, space: Space, calls: Int) {
        tidy.task = nil
        func end(_ result: TidyTabsWindowState.Result, batches: Int = 0) {
            tidy.finish(result, calls: calls, batches: batches)
            // (Ink Threads) Anything but a grouping that went in: the threads untangle and nothing moves.
            if case .applied = result {} else { rootView.sidebar.tidyThreads.untangle() }
            refreshTidyButton()
        }
        guard let outcome else {
            switch failure {
            case let failure as AIFailure:
                switch failure {
                case .cancelled:
                    end(.cancelled)
                case .timedOut:
                    end(.timedOut)
                    rootView.pageNotice.show("Group Tabs took too long. Nothing moved.", kind: .problem)
                case .unavailable, .unsupportedLanguage:
                    end(.refused(AIService.code(failure)))
                    showAINotice(failure)
                case .malformedOutput:
                    end(.failed("malformedOutput"))
                    rootView.pageNotice.show("The model's answer didn't make sense. Nothing moved.", kind: .problem)
                default:
                    end(.failed(AIService.code(failure)))
                    rootView.pageNotice.show("Couldn't group these tabs. Nothing moved.", kind: .problem)
                }
            case is CancellationError:
                end(.cancelled)
            default:
                end(.failed("error"))
                rootView.pageNotice.show("Couldn't group these tabs. Nothing moved.", kind: .problem)
            }
            return
        }
        // Tabs opened, closed, moved or excluded while the model worked: the plan is for a sidebar that is gone. A title or
        // host that changed (a page finished loading) is not a structure change: the ids are the stamp (#710).
        let candidateIDs = candidates.map(\.item.id)
        guard workspace.tidyStampIsCurrent(stamp), currentSpaceID == space.id,
              workspace.tidyCandidates(in: space).map(\.item.id).filter(Set(candidateIDs).contains) == candidateIDs else {
            end(.changedMeanwhile, batches: outcome.batches)
            rootView.pageNotice.show("Your tabs changed while tidying. Nothing moved.", kind: .problem)
            return
        }
        // (#1415) "Tidied 0 tabs into 0 folders" read like success; say what happened instead.
        guard !outcome.plan.groups.isEmpty else {
            end(.noGroupsFound, batches: outcome.batches)
            rootView.pageNotice.show("These tabs don't share a topic, so nothing moved.", kind: .problem)
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.tab.id, $0.item.id) })
        let groups = outcome.plan.groups.map { group in (name: group.name, itemIDs: group.ids.compactMap { byID[$0] }) }
        let ungrouped = outcome.plan.ungrouped.compactMap { byID[$0] }
        // (Ink Threads) The rows glide into their folders a little slower than an ordinary change, and each new folder's
        // name is written in.
        rootView.sidebar.tidyThreads.willApply()
        do {
            let record = try workspace.applyTidy(groups: groups, ungrouped: ungrouped,
                                                 candidateIDs: Set(candidates.map(\.item.id)), in: space)
            rootView.sidebar.tidyThreads.didApply(createdFolders: record.createdFolders)
            tidy.undoRecord = record
            registerTidyUndo()
            noteMove(.group)
            end(.applied(groups: record.groupCount, grouped: record.groupedCount), batches: outcome.batches)
            showUndoNotice(record, of: candidates.count)
        } catch {
            end(.failed("apply"))
            rootView.pageNotice.show("Couldn't move the tabs. Nothing changed.", kind: .problem)
        }
    }

    // MARK: Undo

    private func registerTidyUndo() {
        let manager = tidy.undoManager
        manager.removeAllActions()
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.undoTidy() }
        }
        manager.setActionName("Group Tabs")
        manager.endUndoGrouping()
    }

    /// Undo notice button, Edit ▸ Undo, ⌘Z.
    func undoTidy() {
        guard let record = tidy.undoRecord else { return }
        tidy.undoRecord = nil
        hideTidyNotices()
        if workspace.undoTidy(record) {
            rootView.pageNotice.show("Grouping undone.", kind: .saved)
        } else {
            rootView.pageNotice.show("Your tabs changed since. Couldn't undo the grouping.", kind: .problem)
        }
        // The action is spent either way. From the notice's button it is still on the manager's stack (Edit ▸ Undo would
        // stay on for nothing); from the manager's own undo it is already off, and removing actions while undoing raises
        // "endUndoGrouping called with no matching begin" (#729).
        if !tidy.undoManager.isUndoing, !tidy.undoManager.isRedoing { tidy.undoManager.removeAllActions() }
    }

    /// The undo manager Edit ▸ Undo / ⌘Z reach through the window while a tidy can be undone / redone, and only when the
    /// first responder is neither a text editor nor a web page: text editors (and web views
    /// other than a tab's, which has its own manager) register their edits with the window's manager and must never put
    /// them on the tidy's stack (#715, #728).
    func tidyUndoManager(forResponder responder: NSResponder?) -> UndoManager? {
        let manager = tidy.undoManager
        guard manager.canUndo || manager.canRedo || manager.isUndoing || manager.isRedoing else { return nil }
        var cursor: NSResponder? = responder
        while let current = cursor {
            if current is NSText || current is WKWebView { return nil }
            cursor = current.nextResponder
        }
        return manager
    }

    /// (Kept for the window delegate protocol; NSWindow does not consult it once it has its own manager, see
    /// `BrowserWindow.undoManager`.)
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        tidyUndoManager(forResponder: window.firstResponder)
    }

    // MARK: Notices

    var tidyUndoNotice: TidyUndoNoticeView? { rootView.subviews.compactMap { $0 as? TidyUndoNoticeView }.first }
    var aiNoticeView: AINoticeView? { rootView.subviews.compactMap { $0 as? AINoticeView }.first }

    func hideTidyNotices() {
        tidyUndoNotice?.removeFromSuperview()
        aiNoticeView?.removeFromSuperview()
    }

    private func cardRectInRoot() -> NSRect {
        rootView.container.convert(rootView.container.cardRect, to: rootView)
    }

    private func showUndoNotice(_ record: TidyUndoRecord, of covered: Int) {
        let notice = TidyUndoNoticeView()
        let folders = record.groupCount == 1 ? "1 folder" : "\(record.groupCount) folders"
        let tabs = record.groupedCount == 1 ? "1 tab" : "\(record.groupedCount) tabs"
        var text = "Tidied \(tabs) into \(folders)"
        if let total = tidy.truncatedFrom { text += " (newest \(covered) of \(total))" }
        notice.present(text, seconds: tidy.undoNoticeSeconds, in: rootView, anchor: cardRectInRoot())
        notice.onUndo = { [weak self] in self?.undoTidy() }
    }

    private func showAINotice(_ failure: AIFailure) {
        presentAINotice(for: failure, fallback: "Group Tabs isn't available right now.", anchor: cardRectInRoot())
        if case .unavailable(let reason) = failure, reason == .modelNotReady || reason == .appleIntelligenceOff {
            watchUntilModelReady()
        }
    }
}

// MARK: - The undo notice

/// "Tidied 9 tabs into 3 folders" with an Undo button, at the bottom of the page card. It goes after `seconds` (a fade
/// under normal motion), when Undo is pressed, or when another notice replaces it.
final class TidyUndoNoticeView: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.tidyUndoNotice", label: "Group Tabs", undoIdentifier: "aere.tidyUndo",
                  seedName: "tidyUndoNotice")
    }
}
