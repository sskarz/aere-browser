//
//  TidyTitlesCommands.swift
//  Aere Browser
//
//  (AI extras, Tidy Tab Titles) Tidy Tab Titles in a browser window.
//
//    Command Bar "Tidy Tab Titles" (`AppCommand.tidyTabTitles`, also Tools ▸ Tidy Tab Titles…): every website tab of the
//                          current Space (Pinned and Today, folders included; ≤ 400)
//    aere.menu.tidyTitle   a tab's context menu: "Tidy Title" (hidden in private windows and when Settings ▸ AI turns the
//                          feature off)
//    aere.menu.restoreTitle  "Restore Original Title" while a short title, or a name the person gave, is shown
//    aere.tidyTitlesUndoNotice  "Shortened 7 titles" for ~10 s with
//    aere.tidyTitlesUndo        Undo (restores exactly the overrides each tab had before the run)
//    aere.aiNotice         when AI is off, the feature is off, or the window is private (the Command Bar entry is always
//                          listed, like Tidy Tabs; the menu items are hidden instead)
//
//  A run: rules at once (they need no model), the model for what is still longer than 40 characters, nothing is ever
//  loaded or woken (a sleeping tab uses its saved title; only `TabWebState.titleOverride` changes). When Apple's model
//  isn't available but the switches are on, the rules still run and the model part is skipped. Favorites, Easels, Notes,
//  folders and tabs with no address (or `about:`) are left alone.
//

import AppKit
import Foundation

/// Per-window state of Tidy Tab Titles. Also the test hooks.
@MainActor
final class TidyTitlesWindowState {
    enum Result: Equatable {
        case none
        case applied(changed: Int)
        case nothingToChange
        case refused(String)
        case failed(String)
        case cancelled
    }

    struct Previous {
        var id: UUID
        var override: TabTitleOverride?
    }

    var task: Task<Void, Never>?
    private(set) var isRunning = false
    var token = 0
    /// What every touched tab had before the run (first touch wins), for Undo.
    var previous: [Previous] = []
    var changed = 0
    var undoNoticeSeconds: TimeInterval = 10
    var deadlineSeconds: TimeInterval = 60

    private(set) var runs = 0
    private(set) var lastResult = Result.none
    /// Tabs the model was asked about in the last run.
    private(set) var lastModelJobs = 0

    func begin(modelJobs: Int) {
        isRunning = true
        runs += 1
        lastResult = .none
        lastModelJobs = modelJobs
        previous = []
        changed = 0
    }

    func finish(_ result: Result) {
        isRunning = false
        lastResult = result
    }

    func refuse(_ code: String) { lastResult = .refused(code) }
}

extension BrowserWindowController {
    var titleCenter: TabTitleCenter { TabTitleCenter.center(for: workspace) }

    // MARK: Hooks the window calls

    func beginTidyTitles() { titleCenter.sync() }

    func syncTidyTitles() { titleCenter.sync() }

    func endTidyTitles() {
        cancelTidyTitlesRun()
        titleCenter.flush()
    }

    // MARK: Menu items

    /// "Tidy Title" / "Restore Original Title" for a tab row.
    func tidyTitleEntries(for item: SidebarItem) -> [ItemMenu.Entry] {
        let id = item.id
        if let tab = item.tab, titleCenter.isShowingOverride(tab) {
            return [.action(.init("Restore Original Title", "aere.menu.restoreTitle") { [weak self] in self?.restoreTitle(of: id) })]
        }
        guard !isIncognito, AereSettings.shared.aiFeatureEnabled(.tidyTitles) else { return [] }
        return [.action(.init("Shorten Title", "aere.menu.tidyTitle") { [weak self] in self?.tidyTitle(of: id) })]
    }

    // MARK: Commands

    /// Command Bar / Tools menu: every website tab of this Space.
    func tidyTitles() { runTidyTitles(only: nil) }

    /// A tab's context menu.
    func tidyTitle(of id: UUID) { runTidyTitles(only: id) }

    func restoreTitle(of id: UUID) {
        if titleCenter.name(of: id) != nil { titleCenter.setName(nil, of: id) } else { titleCenter.set(id, to: nil) }
    }

    private struct Candidate {
        var item: SidebarItem
        var tab: BrowserTabHandle
        var source: String
        var host: String?
    }

    private func titleCandidates(only id: UUID?) -> [Candidate] {
        let space = currentSpace
        let items: [SidebarItem]
        if let id {
            items = workspace.items[id].map { [$0] } ?? []
        } else {
            items = (workspace.pinnedTree(in: space, visibleOnly: false) + workspace.todayTree(in: space, visibleOnly: false))
                .map(\.item)
        }
        var result: [Candidate] = []
        for item in items where item.kind == .tab {
            guard let tab = workspace.tab(for: item), titleCenter.name(of: item.id) == nil else { continue }
            let url = tab.state.url ?? item.url
            guard let scheme = url?.scheme?.lowercased(), scheme != "about" else { continue }
            // The page's own title (a sleeping tab keeps the one it was saved with): what `displayTitle` compares an override to.
            let source = tab.state.title
            guard !TidyText.collapsed(source).isEmpty else { continue }
            result.append(Candidate(item: item, tab: tab, source: source, host: url?.host()))
            if result.count >= TabTitleTidier.maxTabsPerRun { break }
        }
        return result
    }

    private func runTidyTitles(only id: UUID?) {
        commandBar.dismiss()
        if titles.isRunning { return }
        aiNoticeView?.removeFromSuperview()
        let service = AereAppController.shared.aiService
        var modelAvailable = true
        if let failure = service.refusal(for: .tidyTitles, isIncognito: isIncognito) {
            switch failure {
            case .unavailable(.turnedOff), .unavailable(.featureOff), .unavailable(.incognito):
                titles.refuse(AIService.code(failure))
                showTitlesAINotice(failure)
                return
            default:
                // The model isn't ready (Apple Intelligence off, still downloading, …): the rules need no model.
                modelAvailable = false
            }
        }
        let center = titleCenter
        let candidates = titleCandidates(only: id)
        guard !candidates.isEmpty else {
            titles.finish(.nothingToChange)
            rootView.pageNotice.show("No website tabs to group.", kind: .problem)
            return
        }
        var jobs: [TitleJob] = []
        var previous: [TidyTitlesWindowState.Previous] = []
        var changed = 0
        var already = 0
        for candidate in candidates {
            let existing = candidate.tab.state.titleOverride
            var afterRules = TabTitleTidier.rules(title: candidate.source, host: candidate.host)
            if let existing, existing.source == candidate.tab.state.title, !existing.title.isEmpty {
                // Tidied before (a run, the automatic mode, a saved title): only a title still too long is asked again.
                guard TabTitleTidier.needsModel(existing.title) else {
                    already += 1
                    continue
                }
                afterRules = existing.title
            } else if afterRules != candidate.source {
                previous.append(.init(id: candidate.item.id, override: existing))
                if center.set(candidate.item.id, to: TabTitleOverride(title: afterRules, source: candidate.source)) { changed += 1 }
            }
            if modelAvailable, TabTitleTidier.needsModel(afterRules) {
                jobs.append(TitleJob(id: candidate.item.id, source: candidate.source, host: candidate.host, afterRules: afterRules))
            }
        }
        // Nothing to do (every title is short or already tidied): the notice and Undo of the last run stay as they were.
        if changed == 0, jobs.isEmpty {
            titles.finish(.nothingToChange)
            rootView.pageNotice.show(already == candidates.count ? "These titles are already tidy." : "Those titles are already short.",
                                     kind: .saved)
            return
        }
        tidyTitlesUndoNotice?.removeFromSuperview()
        titles.token += 1
        let token = titles.token
        titles.begin(modelJobs: jobs.count)
        titles.previous = previous
        titles.changed = changed
        if jobs.isEmpty {
            finishTidyTitles(failure: nil, already: already, candidates: candidates.count)
            return
        }
        if changed > 0 { presentTitlesUndoNotice("Shortened \(changed) title\(changed == 1 ? "" : "s")") }
        let deadline = Date().addingTimeInterval(titles.deadlineSeconds)
        titles.task = Task { [weak self] in
            let failure = await center.runModel(jobs: jobs, feature: .tidyTitles, kind: .userStarted, priority: .userBatch,
                                                deadline: deadline) { job, title in
                guard let self, self.titles.token == token else { return }
                let existing = self.workspace.items[job.id]?.tab?.state.titleOverride
                if center.applyModelAnswer(job, title: title) {
                    if !self.titles.previous.contains(where: { $0.id == job.id }) {
                        self.titles.previous.append(.init(id: job.id, override: existing))
                    }
                    self.titles.changed = self.titles.previous.count
                }
            }
            guard let self, self.titles.token == token else { return }
            self.titles.task = nil
            self.finishTidyTitles(failure: failure, already: already, candidates: candidates.count)
        }
    }

    private func finishTidyTitles(failure: AIFailure?, already: Int, candidates: Int) {
        let changed = Set(titles.previous.map(\.id)).count
        titles.changed = changed
        switch failure {
        case .some(.cancelled): titles.finish(.cancelled)
        case .some(let failure): titles.finish(changed > 0 ? .applied(changed: changed) : .failed(AIService.code(failure)))
        case .none: titles.finish(changed > 0 ? .applied(changed: changed) : .nothingToChange)
        }
        if failure == .cancelled { return }
        if changed == 0 {
            hideTidyTitlesNotices()
            let text = already > 0 && already == candidates ? "These titles are already tidy." : "Those titles are already short."
            rootView.pageNotice.show(failure == nil ? text : "The model couldn't shorten these titles.", kind: failure == nil ? .saved : .problem)
            return
        }
        var text = "Shortened \(changed) title\(changed == 1 ? "" : "s")"
        if let failure, failure != .cancelled { text += ". The model couldn't help with the rest." }
        presentTitlesUndoNotice(text)
    }

    func cancelTidyTitlesRun() {
        guard titles.isRunning else { return }
        titles.token += 1
        titles.task?.cancel()
        titles.task = nil
        titles.finish(.cancelled)
    }

    /// The notice's Undo.
    func undoTidyTitles() {
        cancelTidyTitlesRun()
        let record = titles.previous
        titles.previous = []
        hideTidyTitlesNotices()
        for entry in record.reversed() { titleCenter.set(entry.id, to: entry.override) }
        rootView.pageNotice.show("Titles restored.", kind: .saved)
    }

    // MARK: Notices

    var tidyTitlesUndoNotice: TidyTitlesUndoNoticeView? { rootView.subviews.compactMap { $0 as? TidyTitlesUndoNoticeView }.first }

    func hideTidyTitlesNotices() {
        tidyTitlesUndoNotice?.removeFromSuperview()
        aiNoticeView?.removeFromSuperview()
    }

    private func titlesCardRect() -> NSRect {
        rootView.container.convert(rootView.container.cardRect, to: rootView)
    }

    private func presentTitlesUndoNotice(_ text: String) {
        tidyTitlesUndoNotice?.removeFromSuperview()
        let notice = TidyTitlesUndoNoticeView()
        notice.present(text, seconds: titles.undoNoticeSeconds, in: rootView, anchor: titlesCardRect())
        notice.onUndo = { [weak self] in self?.undoTidyTitles() }
    }

    private func showTitlesAINotice(_ failure: AIFailure) {
        presentAINotice(for: failure, fallback: "Shorten Tab Titles isn't available right now.", anchor: titlesCardRect())
    }
}

// MARK: - The undo notice

/// "Shortened 7 titles" with an Undo button, at the bottom of the page card; goes after `seconds`, on Undo, or when
/// another notice replaces it.
final class TidyTitlesUndoNoticeView: UndoToastView {
    convenience init() {
        self.init(identifier: "aere.tidyTitlesUndoNotice", label: "Shorten Tab Titles", undoIdentifier: "aere.tidyTitlesUndo",
                  seedName: "tidyTitlesUndoNotice")
    }
}
