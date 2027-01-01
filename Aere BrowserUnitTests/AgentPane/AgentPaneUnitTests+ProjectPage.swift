@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent experience PR A) The project page's pure rules: the threads search (every field, case- and accent-insensitive,
/// every word), the status line's fallbacks, PR numbers found in reports, the removed coordinator mode's one-time
/// migration and the New project sheet's name rule.
extension AgentPaneUnitTests {
    private func row(_ number: Int, _ name: String, agent: String = "Codex", line: String = "", report: String = "", task: String = "",
                     prs: [Int] = [], branch: String? = nil, group: ProjectThreadsModel.Group = .working,
                     since: Date = Date()) -> ProjectThreadsModel.Row {
        var row = ProjectThreadsModel.Row(id: .live(UUID()), kind: .codex, threadID: "t\(number)", name: name, agentName: agent,
                                          line: line, since: since, group: group, question: nil, isSelected: false)
        row.latestReport = report
        row.firstTask = task
        row.pullRequests = prs.map { .init(number: $0, url: nil) }
        row.branch = branch
        return row
    }

    func testThreadSearchLooksThroughEveryFieldAndNeedsEveryWord() {
        let export = row(3, "Fix export", line: "Waiting on Mac mini", report: "Fixed the CSV export", task: "Raise test coverage",
                         prs: [110], branch: "aere/codex-1a2b")
        let pricing = row(1, "Build pricing page", agent: "Claude Code", line: "Comparing three layouts")
        let accents = row(7, "Résumé bullets", agent: "Antigravity", group: .resolved)
        let model = ProjectThreadsModel(rows: [export, pricing, accents])
        func ids(_ query: String) -> [String] { model.matches(query).compactMap(\.threadID) }

        XCTAssertEqual(ids("export"), ["t3"], "the title")
        XCTAssertEqual(ids("t3"), ["t3"], "the id")
        XCTAssertEqual(ids("waiting on mac mini"), ["t3"], "the status line, every word")
        XCTAssertEqual(ids("CSV"), ["t3"], "the latest report")
        XCTAssertEqual(ids("coverage"), ["t3"], "the first task")
        XCTAssertEqual(ids("claude"), ["t1"], "the agent's name")
        XCTAssertEqual(ids("#110"), ["t3"], "a PR number")
        XCTAssertEqual(ids("aere/codex-1a2b"), ["t3"], "a branch")
        XCTAssertEqual(ids("RESUME"), ["t7"], "case- and accent-insensitive, Resolved included")
        XCTAssertEqual(ids("export pricing"), [], "every word must match the same thread")
        XCTAssertEqual(Set(ids("")), ["t1", "t3", "t7"], "no words: everything")
    }

    func testSearchResultsAreOrderedByLastChange() {
        let now = Date()
        let old = row(1, "Old page", since: now.addingTimeInterval(-3600))
        let new = row(2, "New page", since: now)
        let mid = row(3, "Mid page", group: .resolved, since: now.addingTimeInterval(-60))
        XCTAssertEqual(ProjectThreadsModel(rows: [old, new, mid]).matches("page").compactMap(\.threadID), ["t2", "t3", "t1"])
    }

    func testMatchedWordsAreFoundForTheUnderline() {
        let text = "t3 · Fix the Éxport button"
        let ranges = ProjectThreadsSearch.highlights(of: "export fix", in: text)
        XCTAssertEqual(Set(ranges.map { String(text[$0]) }), ["Éxport", "Fix"])
        XCTAssertTrue(ProjectThreadsSearch.highlights(of: "zebra", in: text).isEmpty)
    }

    func testSearchOverFiveHundredThreadsTakesUnderThirtyMilliseconds() {
        let words = ["export", "pricing", "lighthouse", "hero", "video", "docs", "faq", "beta", "download", "audit"]
        let rows = (0..<500).map { n in
            row(n, "\(words[n % words.count]) task \(n)", line: "Running npm test in package \(n % 17)",
                report: String(repeating: "Lots of report text about \(words[(n + 3) % words.count]). ", count: 12),
                task: "Please look at \(words[(n + 5) % words.count]) and fix it", prs: [n + 100], branch: "aere/codex-\(n)")
        }
        let search = ProjectThreadsSearch()
        search.rebuild(rows)
        let index = search.index
        // (Review L7) The median of several runs per query, after a warm-up, so a busy machine doesn't fail it.
        _ = ProjectThreadsSearch.match(index, query: "export")
        var slowest: TimeInterval = 0
        for query in ["export", "npm test package 3", "#450", "codex-499", "nothing matches this"] {
            var times: [TimeInterval] = []
            for _ in 0..<7 {
                let start = Date()
                _ = ProjectThreadsSearch.match(index, query: query)
                times.append(Date().timeIntervalSince(start))
            }
            slowest = max(slowest, times.sorted()[times.count / 2])
        }
        XCTAssertLessThan(slowest, 0.030, "slowest median search: \(Int(slowest * 1000)) ms")
        XCTAssertEqual(ProjectThreadsSearch.match(index, query: "#450").count, 1)
    }

    /// (Review M3) A search waiting out its debounce when the rows change never answers with the old rows' matches.
    func testASearchStartedBeforeTheRowsChangeNeverAnswers() async {
        let search = ProjectThreadsSearch()
        let old = ProjectThreadsSearch.debounce
        ProjectThreadsSearch.debounce = .milliseconds(80)
        defer { ProjectThreadsSearch.debounce = old }
        search.rebuild([row(1, "Fix export")])
        var answers: [Set<ProjectThreadsModel.RowID>] = []
        search.search("export") { answers.append($0) }
        search.rebuild([row(2, "Write docs")])  // the rows change during the debounce
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(answers.isEmpty, "the stale search was dropped")
        search.search("docs") { answers.append($0) }
        _ = await waitUntil { !answers.isEmpty }
        try? await Task.sleep(for: .milliseconds(150))  // and no second one after it
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers.first?.count, 1)
    }

    /// (Review M1) A rename left open is cancelled when what it renames changes: Return then renames nothing.
    func testARenameLeftOpenIsCancelledWhenTheThreadOrProjectChanges() {
        let bar = ProjectThreadBar(frame: NSRect(x: 0, y: 0, width: 440, height: 46))
        var named: [String] = []
        bar.onRename = { named.append($0) }
        bar.apply(.init(kind: .codex, title: "Fix export", threadID: "t3"))
        bar.beginRename()
        XCTAssertTrue(bar.isRenaming)
        XCTAssertEqual(bar.renameField.stringValue, "Fix export", "a thread is renamed without its id")
        bar.renameField.stringValue = "Fix the export"
        bar.apply(.init(kind: .claude, title: "tests · docs", threadID: "t4"))  // another thread opens
        XCTAssertFalse(bar.isRenaming)
        bar.endRename(commit: true)
        XCTAssertTrue(named.isEmpty, "the other thread isn't renamed")
        bar.beginRename()
        XCTAssertEqual(bar.renameField.stringValue, "tests · docs", "all of its name, not only what looks like no id")
        bar.renameField.stringValue = "Write the docs"
        bar.endRename(commit: true)
        XCTAssertEqual(named, ["Write the docs"])

        let header = ProjectPageHeaderView(frame: NSRect(x: 0, y: 0, width: 800, height: 52))
        var renamed: [(String, ProjectPageHeaderView.Model)] = []
        header.onRename = { renamed.append(($0, $1)) }
        let project = ProjectPageHeaderView.Model(projectName: "Aere Site", icon: .stamp(.star, .red))
        header.apply(project)
        header.beginRename()
        header.renameField.stringValue = "Aere Site 2"
        var other = project
        other.projectName = "Docs"
        header.apply(other)
        XCTAssertFalse(header.isRenaming)
        header.endRename(commit: true)
        XCTAssertTrue(renamed.isEmpty)
        header.beginRename()
        header.renameField.stringValue = "Docs 2"
        header.endRename(commit: true)
        XCTAssertEqual(renamed.first?.0, "Docs 2")
        XCTAssertEqual(renamed.first?.1.projectName, "Docs", "what it renames travels with the name")
    }

    func testTheStatusLineFallsBackInOrder() {
        func line(question: String? = nil, report: String? = nil, activity: String? = nil,
                  last: String? = nil, fallback: String? = nil, isWorking: Bool = false) -> String {
            ProjectThreadsModel.statusLine(question: question, report: report, activity: activity, lastMessage: last,
                                           fallback: fallback, isWorking: isWorking)
        }
        XCTAssertEqual(line(question: "Run `ls` in the project", report: "Report sent"), "Needs you · Run `ls` in the project",
                       "a question wins, said once")
        XCTAssertEqual(line(question: "Run `ls` in the project", activity: "Running tests", isWorking: true),
                       "Needs you · Run `ls` in the project", "a question still wins while working")
        XCTAssertEqual(line(question: "Needs you · Run ls"), "Needs you · Run ls")
        // Idle rows prefer the latest report, then activity, last message, and fallback.
        XCTAssertEqual(line(report: "Performance 92\nand more", activity: "Running npm test"), "Performance 92", "then the report's first line")
        XCTAssertEqual(line(activity: "Running npm test", last: "Done"), "Running npm test", "then what it runs")
        XCTAssertEqual(line(last: "\n  All done here.  \nMore"), "All done here.", "then its last message's first line")
        XCTAssertEqual(line(report: "   ", fallback: "Asleep · opens where it left off"), "Asleep · opens where it left off")
        XCTAssertEqual(line(), "Starting…")
        // Active/working rows prefer live tool activity, then phase fallback, never stale report or earlier reply.
        XCTAssertEqual(line(report: "Finished first pass", activity: "Running swift test", last: "Old reply",
                            fallback: "Working…", isWorking: true), "Running swift test",
                       "live tool beats stale report and old reply")
        XCTAssertEqual(line(report: "Finished first pass", activity: nil, last: "Old reply",
                            fallback: "Working…", isWorking: true), "Working…",
                       "active phase fallback beats stale report and old reply")
        XCTAssertEqual(line(report: "Finished first pass", activity: nil, last: "Old reply",
                            fallback: "Starting…", isWorking: true), "Starting…")
        // (Play-test) An agent's Markdown reads as plain words.
        XCTAssertEqual(line(last: "Created [README.md](file:///Users/me/.aere-dev/scratch/p/README.md):"), "Created README.md:")
        XCTAssertEqual(line(last: "## **Done**: ran `npm test`"), "Done: ran npm test")
        XCTAssertEqual(line(last: "- fixed the header"), "fixed the header")
    }

    func testPullRequestsAreFoundInReports() {
        let prs = ProjectThreadsModel.pullRequests(in: [
            "Opened https://github.com/sskarz/aere-browser/pull/110 for review.",
            "Also see PR #111 and #110 again, not issue#5",
        ])
        XCTAssertEqual(prs.map(\.number), [111, 110], "newest text first, each number once")
        XCTAssertEqual(prs.first { $0.number == 110 }?.url?.absoluteString, "https://github.com/sskarz/aere-browser/pull/110",
                       "a link keeps its URL")
        XCTAssertNil(prs.first { $0.number == 111 }?.url)
        XCTAssertEqual(ProjectThreadsModel.pullRequests(in: ["#1 #2 #3 #4 #5"]).count, 3, "at most three chips")
        XCTAssertEqual(ProjectThreadsModel.pullRequests(in: ["Merged PR 157 (PR 158 next), not PRO 12, XPR 13 or 14 PRs"]).map(\.number),
                       [157, 158], "\"PR 157\" without a # counts too")
    }

    // MARK: The roomier threads panel (2026-12-22)

    private func threadsPanel(_ rows: [ProjectThreadsModel.Row]) -> ProjectThreadsPanel {
        let panel = ProjectThreadsPanel(frame: NSRect(x: 0, y: 0, width: ProjectThreadsPanel.snugWidth, height: 900))
        panel.apply(ProjectThreadsModel(rows: rows))
        panel.layoutSubtreeIfNeeded()
        return panel
    }

    func testGroupsAreInTheOrderThePersonActsOnThem() {
        XCTAssertEqual(ProjectThreadsModel.Group.allCases, [.needsYou, .review, .working, .idle, .resolved])
        XCTAssertEqual(ProjectThreadsModel.Group.review.name, "Ready for review")
        let panel = threadsPanel([row(1, "Old", group: .resolved), row(2, "Quiet", group: .idle), row(3, "Done", group: .review), row(4, "Busy")])
        XCTAssertEqual(panel.shownRows.compactMap(\.threadID), ["t3", "t4", "t2"], "Resolved starts folded")
        XCTAssertTrue(panel.isFolded(.resolved))
    }

    func testAThreadIsReadyForReviewWhileItIsNewOrItsPullRequestIsOpen() {
        XCTAssertTrue(ProjectThreadsModel.waitsForReview(isUnread: true, pulls: []))
        XCTAssertFalse(ProjectThreadsModel.waitsForReview(isUnread: false, pulls: []))
        XCTAssertFalse(ProjectThreadsModel.waitsForReview(isUnread: false, pulls: [.init(number: 4, url: nil)]),
                       "a number nothing is known about is not an open pull request")
    }

    /// A finish nobody looked at waits on after a relaunch, until the thread is looked at or resolved. Threads saved before Aere
    /// kept that don't all turn up as new after the update.
    func testASavedThreadStaysReadyForReviewUntilItIsSeen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-project-chats-\(UUID().uuidString)", isDirectory: true)
        let before = ProjectChatStore.folderOverride
        ProjectChatStore.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectChatStore.flushNow()
                ProjectChatStore.folderOverride = before
                ProjectChatStore.resetForTests()
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let project = UUID(), when = Date(timeIntervalSince1970: 1_700_000_000)
        let new = ProjectChatRecord(key: UUID(), projectID: project, role: .thread, kind: .codex, title: "New", number: 1, updatedAt: when)
        let old = ProjectChatRecord(key: UUID(), projectID: project, role: .thread, kind: .codex, title: "Old", number: 2, updatedAt: when)
        for record in [new, old] { ProjectChatStore.save(record) }
        ProjectCoordinator.keepUnseen(true, of: new.key)
        func relaunch() async {
            await ProjectChatStore.flush()
            ProjectChatStore.loadNow()
        }
        func saved(_ record: ProjectChatRecord) -> ProjectThreadsModel.Row? {
            ProjectThreadsModel.build(for: project, shown: nil).rows.first { $0.id == .saved(record.key) }
        }

        await relaunch()
        let file = try String(contentsOf: folder.appendingPathComponent("\(old.key.uuidString).json"), encoding: .utf8)
        XCTAssertFalse(file.contains("isUnseen"), "as every thread saved before the update")
        XCTAssertEqual(saved(new)?.group, .review)
        XCTAssertEqual(saved(new)?.isUnread, true)
        XCTAssertEqual(saved(old)?.group, .idle)
        XCTAssertEqual(saved(old)?.isUnread, false)

        ProjectCoordinator.keepUnseen(false, of: new.key)
        await relaunch()
        XCTAssertEqual(saved(new)?.group, .idle)
        XCTAssertEqual(saved(new)?.since, when, "looking at it doesn't make it newer")

        ProjectCoordinator.keepUnseen(true, of: new.key)
        ProjectCoordinator.resolve(record: new.key, note: nil)
        await relaunch()
        XCTAssertEqual(saved(new)?.group, .resolved)
        XCTAssertEqual(saved(new)?.isUnread, false)
        XCTAssertNil(ProjectChatStore.record(new.key)?.isUnseen, "reopened, it isn't new again")
    }

    func testResolvedOpensByItselfWhenItIsAllThereIs() {
        let panel = threadsPanel([row(1, "One", group: .resolved), row(2, "Two", group: .resolved)])
        XCTAssertEqual(panel.shownRows.count, 2, "never an empty sheet over a folded heading")
        panel.toggle(.resolved)
        XCTAssertEqual(panel.shownRows.count, 0, "the person folded it")
        panel.apply(ProjectThreadsModel(rows: panel.model.rows))
        XCTAssertEqual(panel.shownRows.count, 0, "and it stays folded")
        panel.toggle(.resolved)
        XCTAssertEqual(panel.shownRows.count, 2)
    }

    func testALongQuietGroupListsSixUntilShowMore() throws {
        let short = ProjectThreadsPanel.shortCount
        let quiet = (1...20).map { row($0, "Quiet \($0)", group: .idle, since: Date(timeIntervalSince1970: TimeInterval(1_000 - $0))) }
        let busy = (21...30).map { row($0, "Busy \($0)") }
        let panel = threadsPanel(quiet + busy)
        XCTAssertEqual(panel.shownRows.filter { $0.group == .working }.count, 10, "what works now is always listed whole")
        XCTAssertEqual(panel.shownRows.filter { $0.group == .idle }.count, short)
        XCTAssertEqual(panel.items.last, .more(.idle, hidden: 20 - short))
        XCTAssertEqual(panel.headings[.idle]?.accessibilityValue() as? String, "20", "the heading counts them all")
        let more = try XCTUnwrap(panel.table.view(atColumn: 0, row: panel.items.count - 1, makeIfNecessary: true) as? ProjectThreadsMoreView)
        XCTAssertTrue(more.accessibilityPerformPress())
        XCTAssertEqual(panel.shownRows.count, 30)

        // ↓ on the last row listed opens the group too.
        let keyed = threadsPanel(quiet)
        let shown = keyed.shownRows
        keyed.showMore(after: .thread(shown[0].id))
        XCTAssertEqual(keyed.shownRows.count, short)
        keyed.showMore(after: .thread(shown[short - 1].id))
        XCTAssertEqual(keyed.shownRows.count, 20)

        XCTAssertEqual(threadsPanel(Array(quiet.prefix(short + 1))).shownRows.count, short + 1, "\"Show more\" never stands for one thread")
    }

    func testTheFilterNarrowsTheListAndItsMenuSaysWhichIsOn() throws {
        var new = row(1, "New", group: .review)
        new.isUnread = true
        let shipped = row(2, "Shipped", agent: "Claude Code", prs: [12], group: .idle)
        var drawn = row(3, "Drawn", group: .resolved)
        drawn.artifacts = 2
        let panel = threadsPanel([new, shipped, drawn])
        func ids(_ filter: ProjectThreadsModel.Filter) -> [String] { panel.setFilter(filter); return panel.shownRows.compactMap(\.threadID) }
        XCTAssertEqual(ids(.unread), ["t1"])
        XCTAssertEqual(ids(.withPullRequest), ["t2"])
        XCTAssertEqual(ids(.withArtifact), ["t3"], "a filter looks through Resolved too")
        XCTAssertEqual(ids(.agent(.claude)), [], "none of them is Claude's kind here")
        XCTAssertEqual(panel.items, [.noFiltered])
        XCTAssertEqual(panel.filterMenu().items.filter { $0.state == .on }.count, 0, "an agent without threads isn't in the menu")
        XCTAssertEqual(ids(.everything), ["t1", "t2"])
        XCTAssertEqual(panel.filterMenu().items.filter { $0.state == .on }.map(\.title), ["Everything"])
        // "2 artifacts" on a row brings the shelf back, so the filter goes.
        panel.setFilter(.withArtifact)
        panel.showArtifacts(of: drawn)
        XCTAssertEqual(panel.filter, .everything)
        // A search inside a filter finds only what both keep.
        panel.setFilter(.withPullRequest)
        panel.setQuery("new")
        XCTAssertEqual(panel.shownRows.count, 0)
        panel.setQuery("ship")
        XCTAssertEqual(panel.shownRows.compactMap(\.threadID), ["t2"])
    }

    func testARowShowsItsNameAndItsIdOnlyWhenLookedFor() {
        let thread = row(3, "Fix export")
        XCTAssertEqual(ProjectThreadsRowView.shownTitle(of: thread, query: ""), "Fix export")
        XCTAssertEqual(ProjectThreadsRowView.shownTitle(of: thread, query: "export"), "Fix export")
        XCTAssertEqual(ProjectThreadsRowView.shownTitle(of: thread, query: "T3"), "t3 · Fix export")
        XCTAssertEqual(thread.title, "t3 · Fix export", "VoiceOver, the tooltip and a drag keep it")
    }

    func testANewProjectNeedsANameWithALetter() {
        XCTAssertFalse(ProjectSheetView.nameIsGood(""))
        XCTAssertFalse(ProjectSheetView.nameIsGood("   "))
        XCTAssertFalse(ProjectSheetView.nameIsGood("2025 —"))
        XCTAssertTrue(ProjectSheetView.nameIsGood("Aere Docs"))
        XCTAssertTrue(ProjectSheetView.nameIsGood("日記"))
    }

    func testTheProjectSkillHasNoCoordinatorMode() {
        let text = ProjectSkill.text
        XCTAssertFalse(text.contains("Plans first"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("not offered when"))
        XCTAssertTrue(text.contains("propose_threads"))
    }

    /// (Pages it opened) Desk pages start collapsed behind a compact chip, expand on demand with a visible close button on every row,
    /// and collapse immediately when hidden or when the last page is closed.
    func testDeskPagesColumnStartsCollapsedAllowsCloseAndCollapsesWhenEmpty() {
        let desk = ProjectDeskView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let chat = NSView(frame: .zero)
        desk.host(chat)
        XCTAssertFalse(desk.showsColumn)
        XCTAssertFalse(desk.showsPagesChip)
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertTrue(desk.pagesToggle.isHidden)

        let tabID = UUID()
        let tab = ProjectSectionModel.Tab(id: tabID, title: "x.com", isSelected: false)
        var closedIDs: [UUID] = []
        desk.onCloseTab = { closedIDs.append($0) }
        desk.apply(tabs: [tab])
        desk.layoutSubtreeIfNeeded()

        XCTAssertFalse(desk.showsColumn, "must not permanently open a side column when an agent opens a page")
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertTrue(desk.showsPagesChip)
        XCTAssertFalse(desk.pagesToggle.isHidden)
        XCTAssertEqual(desk.pagesToggle.title, "1 page")
        XCTAssertEqual(chat.frame.width, desk.bounds.width, accuracy: 0.5, "chat keeps full width while collapsed")

        // Expanding shows the column with a visible close button on the row.
        desk.setColumnExpanded(true, animated: false)
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.showsColumn)
        XCTAssertFalse(desk.column.isHidden)
        XCTAssertTrue(desk.pagesToggle.isHidden)
        XCTAssertEqual(desk.tabRows.count, 1)
        let tabRow = desk.tabRows[0]
        XCTAssertFalse(tabRow.closeButton.isHidden, "desk page row must always allow closing")
        tabRow.closeButton.performClick(nil)
        XCTAssertEqual(closedIDs, [tabID])

        // Hide button collapses back to the compact chip while pages remain.
        desk.collapseButton.performClick(nil)
        desk.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.showsColumn)
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertFalse(desk.pagesToggle.isHidden)

        // Closing the last page collapses the column and hides the chip immediately.
        desk.setColumnExpanded(true, animated: false)
        desk.apply(tabs: [])
        desk.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.showsColumn)
        XCTAssertFalse(desk.showsPagesChip)
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertTrue(desk.pagesToggle.isHidden)
    }

    /// (Finding 5) The pages chip accepts keyboard focus, focus transfers cleanly when expanding/collapsing/emptying,
    /// and tab rows activate on Return/Space and close on Delete.
    func testDeskPagesKeyboardFocusAndRowKeys() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let desk = ProjectDeskView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let chat = NSView(frame: .zero)
        desk.host(chat)
        window.contentView = desk
        window.makeKeyAndOrderFront(nil)

        XCTAssertFalse(desk.pagesToggle.refusesFirstResponder, "pages chip must be keyboard reachable")

        let tabID = UUID()
        let tab = ProjectSectionModel.Tab(id: tabID, title: "x.com", isSelected: false)
        var selectedIDs: [UUID] = []
        var closedIDs: [UUID] = []
        desk.onSelectTab = { selectedIDs.append($0) }
        desk.onCloseTab = { closedIDs.append($0) }
        desk.apply(tabs: [tab])
        desk.layoutSubtreeIfNeeded()

        // Focus chip -> expand -> focus moves to collapse button.
        XCTAssertTrue(window.makeFirstResponder(desk.pagesToggle))
        desk.setColumnExpanded(true, animated: false)
        XCTAssertTrue(window.firstResponder === desk.collapseButton, "expanding transfers focus to collapse button")

        // Row keyboard activation: Return selects, Delete closes.
        let row = desk.tabRows[0]
        XCTAssertTrue(window.makeFirstResponder(row))
        if let returnKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            row.keyDown(with: returnKey)
        }
        if let deleteKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51) {
            row.keyDown(with: deleteKey)
        }
        XCTAssertEqual(selectedIDs, [tabID])
        XCTAssertEqual(closedIDs, [tabID])

        // Collapse while focus is inside column -> focus moves back to chip.
        desk.setColumnExpanded(false, animated: false)
        XCTAssertTrue(window.firstResponder === desk.pagesToggle, "collapsing transfers focus back to pages chip")
        window.orderOut(nil)
    }

    /// (Finding 6) When the Threads overlay covers a narrow window, neither the pages chip nor the expanded column
    /// sits hidden underneath the overlay panel.
    func testDeskPagesOverlayHidesCoveredControlsInNarrowWindow() {
        let desk = ProjectDeskView(frame: NSRect(x: 0, y: 0, width: 460, height: 600))
        desk.windowWidthOverride = 900
        desk.showsThreads = true
        desk.panelShown = true
        let chat = NSView(frame: .zero)
        desk.host(chat)
        let tab = ProjectSectionModel.Tab(id: UUID(), title: "x.com", isSelected: false)
        desk.apply(tabs: [tab])
        desk.layoutSubtreeIfNeeded()

        XCTAssertTrue(desk.threadsPanel.isOverlay)
        XCTAssertTrue(desk.pagesToggle.isHidden, "chip must hide when narrow overlay leaves insufficient room")

        desk.setColumnExpanded(true, animated: false)
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.column.isHidden, "expanded column must not sit underneath the frontmost overlay panel")

        // Closing the overlay restores the column immediately.
        desk.panelShown = false
        desk.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.column.isHidden)
    }

    /// (PR 548 re-review #5) Opening or narrowing the Threads overlay while a pages control has focus hands focus
    /// to a visible overlay control instead of leaving it on a hidden view or a covered composer.
    func testDeskPagesOverlayHandoffsFocusToVisibleOverlayControl() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let desk = ProjectDeskView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let chat = AgentPaneView(frame: .zero)
        desk.host(chat)
        desk.showsThreads = true
        desk.panelShown = false
        window.contentView = desk
        window.makeKeyAndOrderFront(nil)

        let tab = ProjectSectionModel.Tab(id: UUID(), title: "x.com", isSelected: false)
        desk.apply(tabs: [tab])
        desk.layoutSubtreeIfNeeded()

        // Narrow window with overlay hiding the chip: focus on chip transfers to the overlay's visible panelButton.
        desk.setFrameSize(NSSize(width: 460, height: 600))
        desk.windowWidthOverride = 900
        desk.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.pagesToggle.isHidden)
        XCTAssertTrue(window.makeFirstResponder(desk.pagesToggle))
        desk.panelShown = true
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.threadsPanel.isOverlay)
        XCTAssertTrue(desk.pagesToggle.isHidden)
        XCTAssertTrue(window.firstResponder === desk.threadsPanel.panelButton,
                      "opening narrow overlay must transfer focus from hidden chip to a visible overlay control")
        XCTAssertFalse(window.firstResponder === chat.composer, "must not focus a composer covered by the overlay")

        // Expanding in a wide window, focusing collapseButton, then narrowing into overlay hands focus to overlay control.
        desk.panelShown = false
        desk.setFrameSize(NSSize(width: 1200, height: 600))
        desk.windowWidthOverride = 1200
        desk.layoutSubtreeIfNeeded()
        desk.setColumnExpanded(true, animated: false)
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(desk.collapseButton))
        desk.panelShown = true
        desk.setFrameSize(NSSize(width: 460, height: 600))
        desk.windowWidthOverride = 900
        desk.layoutSubtreeIfNeeded()
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertTrue(window.firstResponder === desk.threadsPanel.panelButton,
                      "narrowing into overlay must transfer focus from hidden column to a visible overlay control")
        window.orderOut(nil)
    }

    func testTabRowCustomAccessibilityActionClosesTab() {
        let tab = ProjectSectionModel.Tab(id: UUID(), title: "docs.example", isSelected: false)
        let row = ProjectTabRowView(tab: tab, closes: true, showsCloseAlways: false)
        var closed = false
        row.onClose = { closed = true }
        XCTAssertTrue(row.closeButton.isHidden, "non-desk unselected row waits for hover or focus")
        let action = row.accessibilityCustomActions()?.first { $0.name == "Close Tab" }
        XCTAssertNotNil(action)
        XCTAssertEqual(action?.handler?(), true)
        XCTAssertTrue(closed)
    }
}
