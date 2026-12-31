@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent experience PR C) The lists of artifacts, as plain values: the shelf's order, search, chip filter and what
/// counts as new or updated; the grid's filters; Library ▸ Artifacts' groups; the Command Bar's "Open artifact" rows.
@MainActor
final class ArtifactListsUnitTests: AereUnitTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func item(_ number: Int, _ title: String, kind: ArtifactKind = .page, version: Int = 1, at seconds: TimeInterval = 0,
                      chat: UUID = UUID(), by maker: String = "t1", id: UUID = UUID()) -> ArtifactListItem {
        ArtifactListItem(id: id, number: number, title: title, kind: kind, version: version, updatedAt: base.addingTimeInterval(seconds),
                         chatKey: chat, madeBy: maker)
    }

    private func artifact(_ number: Int, _ title: String, project: UUID? = nil, at seconds: TimeInterval = 0) -> AereArtifact {
        AereArtifact(id: UUID(), profileID: UUID(), projectID: project, chatKey: UUID(), number: number, title: title, kind: .page,
                     summary: "", madeBy: "t1", madeByAgent: "codex", at: base.addingTimeInterval(seconds))
    }

    // MARK: Shelf

    func testTheShelfListsTheNewestChangeFirst() {
        let model = ArtifactShelfModel(projectID: UUID(), items: [item(1, "Plan", at: 10), item(2, "Map", at: 30), item(3, "Report", at: 20),
                                                                  item(4, "Twin", at: 20)])
        XCTAssertEqual(model.items.map(\.handle), ["a2", "a4", "a3", "a1"], "the same moment: the later one first")
    }

    func testSearchMatchesTitleAndIdAndNeedsEveryWord() {
        let model = ArtifactShelfModel(projectID: UUID(), items: [item(4, "Pricing page", at: 3), item(3, "Résumé review", at: 2), item(1, "Launch plan", at: 1)])
        func found(_ query: String) -> [String] { model.matching(query).map(\.handle) }
        XCTAssertEqual(found("pricing"), ["a4"])
        XCTAssertEqual(found("a4"), ["a4"], "the id")
        XCTAssertEqual(found("resume"), ["a3"], "accents don't matter")
        XCTAssertEqual(found("page pricing"), ["a4"], "every word, any order")
        XCTAssertEqual(found("pricing plan"), [])
        XCTAssertEqual(found("  "), ["a4", "a3", "a1"], "no words: all")
    }

    func testAThreadsChipCountsAndFiltersItsOwn() {
        let one = UUID(), two = UUID()
        let model = ArtifactShelfModel(projectID: UUID(), items: [item(1, "Plan", at: 1, chat: one), item(2, "Map", at: 2, chat: one), item(3, "Plan B", at: 3, chat: two)])
        XCTAssertEqual(model.matching("", chat: one).map(\.handle), ["a2", "a1"])
        XCTAssertEqual(model.matching("plan", chat: one).map(\.handle), ["a1"], "with a search, both apply")

        var row = ProjectThreadsModel.Row(id: .live(one), kind: .codex, threadID: "t1", name: "Plan", agentName: "Codex", line: "", since: nil,
                                          group: .idle, question: nil, isSelected: false)
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row), [])
        row.artifacts = 2
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row), [.artifacts(2)])
        XCTAssertEqual(ProjectThreadsRowView.Chip.artifacts(2).label, "2 artifacts")
        XCTAssertEqual(ProjectThreadsRowView.Chip.artifacts(1).label, "1 artifact")

        // (Roomier project page) Pictures that show every artifact stand in for the count.
        let bare = ProjectThreadsRowView.height(for: row, width: 420)
        row.pictures = [.init(id: UUID(), title: "Plan"), .init(id: UUID(), title: "Map")]
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row, width: 420), row.pictures.map { .picture($0) })
        XCTAssertGreaterThan(ProjectThreadsRowView.height(for: row, width: 420), bare + 40, "the pictures have their room")
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row, width: 320), [.artifacts(2), .picture(row.pictures[0])], "one doesn't fit: the count too")
        row.artifacts = 5
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row, width: 420).first, .artifacts(5), "more than the pictures show")
        row.artifacts = 3
        row.pictures.append(.init(id: UUID(), title: "Plan B"))
        XCTAssertEqual(ProjectThreadsRowView.chips(of: row, width: ProjectThreadsPanel.defaultWidth).count, 3, "three fit the usual panel")
    }

    func testOnlyAnAgentsChangesCountAsNewOrUpdated() {
        let project = UUID(), a = item(1, "Plan", at: 1), b = item(2, "Map", at: 2)
        let old = ArtifactShelfModel(projectID: project, items: [a, b])
        let updated = item(1, "Plan", version: 2, at: 5, id: a.id)
        let c = item(3, "Report", at: 4)
        let changes = ArtifactShelfModel(projectID: project, items: [updated, b, c]).changes(since: old)
        XCTAssertEqual(changes.new, [c.id])
        XCTAssertEqual(changes.updated, [a.id])
        let renamed = item(1, "The plan", at: 1, id: a.id)
        XCTAssertTrue(ArtifactShelfModel(projectID: project, items: [renamed, b]).changes(since: old).updated.isEmpty, "a rename is no new version")
        let other = ArtifactShelfModel(projectID: UUID(), items: [c]).changes(since: old)
        XCTAssertTrue(other.new.isEmpty && other.updated.isEmpty, "another project's shelf doesn't animate")
        let loaded = ArtifactShelfModel(projectID: project, items: (1...9).map { item($0, "Page \($0)") }).changes(since: .init(projectID: project))
        XCTAssertTrue(loaded.new.isEmpty, "the store's list arriving isn't news")
    }

    func testTheShelfsHeadingAndFold() {
        let items = [item(1, "Plan"), item(2, "Map")]
        XCTAssertEqual(ArtifactShelfState(items: items).heading, "Artifacts · 2")
        XCTAssertEqual(ArtifactShelfState(items: [items[0]], query: "plan").heading, "Artifacts · 1 match")
        XCTAssertEqual(ArtifactShelfState(items: items, madeBy: "t3").heading, "Artifacts by t3 · 2")
        let folded = ArtifactShelfState(items: items, isFolded: true)
        XCTAssertFalse(folded.showsCards)
        XCTAssertEqual(ArtifactShelfView.height(for: folded), ArtifactShelfView.headingHeight)
        XCTAssertTrue(ArtifactShelfState(items: items, isFolded: true, query: "plan").showsCards, "a search shows its matches")
        XCTAssertTrue(ArtifactShelfState(items: items, isFolded: true, madeBy: "t3").showsCards, "so does a thread's chip")
    }

    func testTheFoldIsKeptPerProject() {
        let one = UUID(), two = UUID()
        defer { for id in [one, two] { ArtifactShelfModel.setFolded(false, for: id) } }
        ArtifactShelfModel.setFolded(true, for: one)
        XCTAssertTrue(ArtifactShelfModel.isFolded(one))
        XCTAssertFalse(ArtifactShelfModel.isFolded(two))
        ArtifactShelfModel.setFolded(false, for: one)
        XCTAssertFalse(ArtifactShelfModel.isFolded(one))
    }

    func testOnlyTheCardsInViewHaveViews() {
        // The usual panel: two whole cards a page.
        let shelf = ArtifactShelfView(frame: NSRect(x: 0, y: 0, width: ProjectThreadsPanel.defaultWidth, height: 176))
        shelf.show(.init(items: (1...500).map { item($0, "Page \($0)", at: TimeInterval(-$0)) }))
        shelf.layoutSubtreeIfNeeded()
        XCTAssertLessThan(shelf.shownCards.count, 8)
        XCTAssertEqual(shelf.shownCards.first?.accessibilityIdentifier(), "aere.artifacts.card.a1")
        XCTAssertTrue(shelf.previousButton.isHidden, "at the start there is nothing to go back to")
        XCTAssertFalse(shelf.nextButton.isHidden)
        shelf.nextButton.performClick(nil)
        XCTAssertFalse(shelf.previousButton.isHidden)
        shelf.nextButton.performClick(nil)
        XCTAssertFalse(shelf.shownCards.contains { $0.item?.number == 1 }, "four cards on, the first one's view is gone")
        XCTAssertLessThan(shelf.shownCards.count, 8)
    }

    func testAnUpdatedCardWearsTheTickForAWhile() async {
        let seconds = ArtifactShelfView.tickSeconds
        defer { ArtifactShelfView.tickSeconds = seconds }
        ArtifactShelfView.tickSeconds = 0.05
        let shelf = ArtifactShelfView(frame: NSRect(x: 0, y: 0, width: 340, height: 148))
        let old = item(4, "Pricing page", version: 3, at: 1)
        shelf.show(.init(items: [item(5, "Map", at: 2), old]))
        shelf.layoutSubtreeIfNeeded()
        let next = item(4, "Pricing page", version: 4, at: 3, id: old.id)
        shelf.show(.init(items: [next, item(5, "Map", at: 2)]), updated: [old.id])
        shelf.layoutSubtreeIfNeeded()
        XCTAssertEqual(shelf.titles, ["Pricing page", "Map"], "it moved to the front")
        XCTAssertEqual(shelf.shownCards.first?.tick, "v4")
        _ = await waitUntil { shelf.ticks.isEmpty }
        XCTAssertNil(shelf.shownCards.first?.tick, "the tick goes")
    }

    // MARK: The panel

    func testThePanelShowsTheShelfTheSearchAndTheGrid() {
        let panel = ProjectThreadsPanel(frame: NSRect(x: 0, y: 0, width: 340, height: 800))
        let project = UUID(), thread = UUID()
        defer { ArtifactShelfModel.setFolded(false, for: project) }
        var row = ProjectThreadsModel.Row(id: .live(thread), kind: .codex, threadID: "t1", name: "Build pricing", agentName: "Codex", line: "",
                                          since: base, group: .working, question: nil, isSelected: false)
        row.artifacts = 1
        var model = ProjectThreadsModel(rows: [row])
        panel.apply(model)
        XCTAssertFalse(panel.items.contains(.shelf(showsCards: true)), "no artifacts: no shelf")
        model.artifacts = ArtifactShelfModel(projectID: project, items: [item(4, "Pricing page", at: 3, chat: thread), item(3, "Site map", kind: .diagram, at: 2, by: "coordinator"),
                                                                         item(1, "Launch plan", kind: .doc, at: 1, by: "coordinator")])
        panel.apply(model)
        XCTAssertEqual(panel.items.first, .shelf(showsCards: true))
        XCTAssertEqual(panel.shelf.titles, ["Pricing page", "Site map", "Launch plan"])

        panel.setQuery("site")
        XCTAssertEqual(panel.items, [.shelf(showsCards: true)], "only an artifact matches: no \"Nothing matches\"")
        XCTAssertEqual(panel.shelf.titles, ["Site map"])
        panel.setQuery("build")
        XCTAssertFalse(panel.items.contains(.shelf(showsCards: true)), "no artifact matches: the shelf goes")
        XCTAssertEqual(panel.shownRows.count, 1)
        panel.setQuery("zebra")
        XCTAssertEqual(panel.items, [.noMatch("zebra")])
        panel.setQuery("")

        panel.showArtifacts(of: row)
        XCTAssertEqual(panel.shelf.titles, ["Pricing page"])
        XCTAssertEqual(panel.shelf.allButton.title, "Show all")
        panel.setQuery("map")
        XCTAssertEqual(panel.shelf.titles, ["Site map"], "a search looks through every artifact")
        panel.setQuery("")
        XCTAssertEqual(panel.shelf.titles, ["Pricing page"], "then the thread's again")
        panel.shelf.allButton.performClick(nil)
        XCTAssertEqual(panel.shelf.titles.count, 3)

        panel.shelf.heading.performClick(nil)
        XCTAssertEqual(panel.items.first, .shelf(showsCards: false))
        XCTAssertTrue(ArtifactShelfModel.isFolded(project))
        panel.shelf.heading.performClick(nil)

        var opened: [UUID] = []
        panel.onOpenArtifact = { opened.append($0) }
        panel.shelf.allButton.performClick(nil)
        XCTAssertTrue(panel.showsGrid)
        XCTAssertEqual(panel.gridHeader.text.components(separatedBy: " · ").first, "3 artifacts")
        XCTAssertEqual(panel.items.count, 2, "two columns")
        panel.setGridFilters(.init(kind: .doc))
        XCTAssertEqual(panel.gridFilterBar.kindChip.title, "Kind: doc")
        XCTAssertTrue(panel.openFirstMatch())
        XCTAssertEqual(opened, [model.artifacts.items[2].id])
        panel.setGridFilters(.init(kind: .image))
        XCTAssertEqual(panel.items, [.noArtifact])
        XCTAssertEqual(panel.makerMenu().items.map(\.title), ["Anyone", "coordinator", "t1"])
        panel.gridHeader.backButton.performClick(nil)
        XCTAssertFalse(panel.showsGrid)
        XCTAssertEqual(panel.items.first, .shelf(showsCards: true))

        // The last artifact goes while the grid shows: the list is back.
        panel.openArtifactGrid()
        model.artifacts = ArtifactShelfModel(projectID: project)
        panel.apply(model)
        XCTAssertFalse(panel.showsGrid)
        XCTAssertEqual(panel.shownRows.count, 1)
    }

    func testWithNoThreadsTheEmptyLineSitsUnderTheShelf() {
        let panel = ProjectThreadsPanel(frame: NSRect(x: 0, y: 0, width: 340, height: 800))
        panel.apply(ProjectThreadsModel(artifacts: .init(projectID: UUID(), items: [item(1, "Plan")])))
        XCTAssertEqual(panel.items, [.shelf(showsCards: true), .empty])
        XCTAssertNotNil(panel.emptyView)
    }

    // MARK: Library

    func testLibraryGroupsByProjectWithChatsLast() {
        let site = UUID(), app = UUID()
        func entry(_ number: Int, _ title: String, _ project: UUID?, _ name: String, at seconds: TimeInterval) -> LibraryArtifactEntry {
            LibraryArtifactEntry(id: UUID(), number: number, title: title, kind: .page, projectID: project, projectName: name,
                                 updatedAt: base.addingTimeInterval(seconds))
        }
        var content = LibraryContent()
        content.artifacts = [entry(1, "Plan", site, "Aere Site", at: 1), entry(1, "Trip", nil, "", at: 9), entry(2, "Icons", app, "Aere App", at: 5),
                             entry(2, "Map", site, "Aere Site", at: 7)]
        XCTAssertEqual(content.total(.artifacts), 4)
        func lines(_ content: LibraryContent) -> [String] {
            LibraryCard.items(for: .artifacts, shown: content, filter: .everything, retention: 0).compactMap {
                switch $0 {
                case .header(let title, _): "# " + title
                case .artifact(let entry): entry.title
                default: nil
                }
            }
        }
        XCTAssertEqual(lines(content), ["# Aere Site", "Map", "Plan", "# Aere App", "Icons", "# Chats", "Trip"])
        XCTAssertEqual(lines(content.filtered(by: LibrarySearch.words("site"))), ["# Aere Site", "Map", "Plan"], "the project's name is searched too")
        XCTAssertEqual(lines(content.filtered(by: LibrarySearch.words("trip"))), ["# Chats", "Trip"])
        XCTAssertEqual(LibrarySection.allCases.last, .artifacts)
        XCTAssertFalse(LibrarySection.artifacts.emptyMessage.isEmpty)
    }

    // MARK: Command Bar

    func testCommandBarFindsAnArtifactByTitleOrId() {
        let site = UUID()
        let all = [artifact(4, "Pricing page", project: site, at: 1), artifact(41, "Old pricing", project: site, at: 2), artifact(4, "Trip to Osaka", at: 3)]
        func rows(_ text: String) -> [CommandBarSuggestion] {
            ArtifactCommandRows.rows(for: text, in: all) { $0 == site ? ("Aere Site", .stamp(.star, .ink)) : nil }
        }
        XCTAssertEqual(rows("pricing").map(\.title), ["Old pricing", "Pricing page"])
        XCTAssertEqual(rows("a4").map(\.title), ["Trip to Osaka", "Pricing page"], "the exact id only, not a41")
        XCTAssertEqual(rows("a4").last?.subtitle, "Open artifact · a4 · Aere Site")
        XCTAssertEqual(rows("a4").last?.projectIcon, .stamp(.star, .ink))
        XCTAssertNil(rows("osaka").first?.projectIcon, "a chat outside projects has no stamp")
        XCTAssertEqual(rows("p"), [], "one letter isn't a title")
        XCTAssertEqual(rows(""), [])
    }

    func testArtifactRowsKeepTheOthersInOrder() {
        func row(_ kind: CommandBarSuggestion.Kind, _ title: String) -> CommandBarSuggestion {
            CommandBarSuggestion(kind: kind, title: title, subtitle: "", action: .switchTab(UUID()))
        }
        let found = [row(.artifact, "A"), row(.artifact, "B")]
        let short = [row(.search, "s"), row(.tab, "t"), row(.history, "h")]
        XCTAssertEqual(ArtifactCommandRows.adding(found, to: short).map(\.title), ["s", "t", "A", "B", "h"])
        let full = [row(.search, "s"), row(.tab, "t")] + (1...4).map { row(.searchSuggestion, "w\($0)") } + (1...3).map { row(.history, "h\($0)") }
        XCTAssertEqual(ArtifactCommandRows.adding(found, to: full).map(\.title), ["s", "t", "A", "B", "w1", "w2", "h1", "h2", "h3"])
        let commands = (1...9).map { row(.command, "c\($0)") }
        XCTAssertEqual(ArtifactCommandRows.adding(found, to: commands).map(\.title), commands.map(\.title), "commands never give way")
        XCTAssertEqual(ArtifactCommandRows.adding([], to: full), full)
        XCTAssertEqual(ArtifactCommandRows.adding(found, to: [row(.history, "h")]).first?.title, "h", "the first row stays the first")
    }

    // MARK: Pictures

    func testAThumbnailIsDecodedOnce() throws {
        var one = artifact(1, "Plan")
        XCTAssertEqual(ArtifactLook.thumbnailStamp(one), 0)
        XCTAssertNil(ArtifactLook.picture(one))
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        one.thumbnail = rep.representation(using: .png, properties: [:])
        let before = ArtifactLook.decodes
        XCTAssertNotNil(ArtifactLook.picture(one))
        XCTAssertNotNil(ArtifactLook.picture(one))
        XCTAssertEqual(ArtifactLook.decodes, before + 1)
        let stamp = ArtifactLook.thumbnailStamp(one)
        XCTAssertGreaterThan(stamp, 0, "non-nil thumbnail stamp must be strictly positive")
        one.latestVersion = 2
        let v2Stamp = ArtifactLook.thumbnailStamp(one)
        XCTAssertGreaterThan(v2Stamp, 0)
        XCTAssertNotEqual(v2Stamp, stamp, "a new version's picture is another one")
        var sameLen = one
        sameLen.thumbnail = Data(repeating: 0xAA, count: 256)
        var changedMiddle = sameLen
        changedMiddle.thumbnail?[128] = 0xBB
        let stampA = ArtifactLook.thumbnailStamp(sameLen)
        let stampB = ArtifactLook.thumbnailStamp(changedMiddle)
        XCTAssertGreaterThan(stampA, 0)
        XCTAssertGreaterThan(stampB, 0)
        XCTAssertEqual(stampA, ArtifactLook.thumbnailStamp(sameLen), "stamp must be deterministic")
        XCTAssertNotEqual(stampA, stampB, "changing byte 128 in a 256-byte thumbnail must produce a distinct stamp")
        let viewURL = try XCTUnwrap(ArtifactRules.url(UUID(), version: 1, file: ArtifactRender.viewFile))
        let pageURL = try XCTUnwrap(ArtifactRules.url(UUID(), version: 1, file: "index.html"))
        XCTAssertTrue(ArtifactThumbnailer.expectsReadyMarker(viewURL: viewURL), "rendered wrapper always publishes aereReady")
        XCTAssertFalse(ArtifactThumbnailer.expectsReadyMarker(viewURL: pageURL))
        XCTAssertFalse(ArtifactThumbnailer.shouldSnapshotOnTimeout(didFinishNavigation: false, isReady: false, hasReadyContract: false))
        XCTAssertFalse(ArtifactThumbnailer.shouldSnapshotOnTimeout(didFinishNavigation: true, isReady: false, hasReadyContract: ArtifactThumbnailer.expectsReadyMarker(viewURL: viewURL)),
                       "views with the readiness marker must retry instead of caching an unready blank surface before first probe")
        XCTAssertTrue(ArtifactThumbnailer.shouldSnapshotOnTimeout(didFinishNavigation: true, isReady: true, hasReadyContract: true))
        XCTAssertTrue(ArtifactThumbnailer.shouldSnapshotOnTimeout(didFinishNavigation: true, isReady: false, hasReadyContract: false))
    }

    func testAgentUpdateClearsStaleThumbnailAndThumbnailerRetriesAndGuardsSameVersion() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-thumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let profileID = UUID(), chatKey = UUID()
        let agent = ArtifactMaker(profileID: profileID, projectID: nil, chatKey: chatKey, label: "chat", agent: "codex")
        let person = ArtifactMaker(profileID: profileID, projectID: nil, chatKey: chatKey, label: "you", agent: "")
        let v1PNG = Data("png-v1".utf8), v2PNG = Data("png-v2".utf8)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = scratch
        ArtifactThumbnailer.start()
        ArtifactThumbnailer.retryDelay = .milliseconds(25)
        ArtifactThumbnailer.pause = .milliseconds(60)
        ArtifactThumbnailer.maxAttempts = 3
        defer {
            AereArtifacts.resetForTests()
            AereArtifacts.storageOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        var calls = 0
        var held: [(@MainActor (Data?) -> Void)] = []
        ArtifactThumbnailer.jobRunner = { _, row, _, done in
            calls += 1
            if row.version == 1 {
                done(calls == 1 ? nil : v1PNG) // fail once, succeed on retry
            } else {
                held.append(done)
            }
        }

        let v1 = try await AereArtifacts.create(title: "Board", kind: .design, summary: "",
                                                payload: try ArtifactFiles.payload(content: "<h1>v1</h1>", kind: .design), by: agent)
        let renderedV1 = await waitUntil(timeout: 2) { AereArtifacts.artifact(v1.id)?.thumbnail == v1PNG }
        XCTAssertTrue(renderedV1, "transient failure should retry and populate v1 thumbnail")
        XCTAssertEqual(calls, 2)

        // Agent update clears v1's thumbnail immediately so v1 is never kept or served for v2.
        _ = try await AereArtifacts.update(v1.id, payload: try ArtifactFiles.payload(content: "<h1>v2a</h1>", kind: .design),
                                           note: "Rebuild", title: nil, summary: nil, by: agent)
        XCTAssertNil(AereArtifacts.artifact(v1.id)?.thumbnail)
        XCTAssertEqual(ArtifactLook.thumbnailStamp(try XCTUnwrap(AereArtifacts.artifact(v1.id))), 0)
        let startedV2a = await waitUntil(timeout: 2) { held.count == 1 }
        XCTAssertTrue(startedV2a)

        // Same-version content update while v2a is rendering: stale v2a completion must be ignored.
        _ = try await AereArtifacts.updateNow(v1.id, payload: try ArtifactFiles.payload(content: "<h1>v2b</h1>", kind: .design),
                                              note: "Rebuild b", title: nil, summary: nil, by: agent, into: 2)
        held.removeFirst()(v1PNG)
        XCTAssertNil(AereArtifacts.artifact(v1.id)?.thumbnail, "stale in-flight capture for older sha256 must be rejected")
        let startedV2b = await waitUntil(timeout: 2) { !held.isEmpty }
        XCTAssertTrue(startedV2b)
        held.removeFirst()(v2PNG)
        XCTAssertEqual(AereArtifacts.artifact(v1.id)?.thumbnail, v2PNG)

        // Person same-version edit keeps the old picture during `pause`, then clears it if all retries fail.
        _ = try await AereArtifacts.update(v1.id, payload: try ArtifactFiles.payload(content: "<h1>v3a</h1>", kind: .design),
                                           note: "Start edit", title: nil, summary: nil, by: person)
        let startedV3a = await waitUntil(timeout: 2) { !held.isEmpty }
        XCTAssertTrue(startedV3a)
        held.removeFirst()(v2PNG)
        XCTAssertEqual(AereArtifacts.artifact(v1.id)?.thumbnail, v2PNG)

        _ = try await AereArtifacts.updateNow(v1.id, payload: try ArtifactFiles.payload(content: "<h1>v3b</h1>", kind: .design),
                                              note: "Drag", title: nil, summary: nil, by: person, into: 3)
        XCTAssertEqual(AereArtifacts.artifact(v1.id)?.thumbnail, v2PNG, "person same-version edit debounces before clearing")
        for attempt in 1...3 {
            let started = await waitUntil(timeout: 2) { !held.isEmpty }
            XCTAssertTrue(started, "expected retry attempt \(attempt)")
            held.removeFirst()(nil)
        }
        XCTAssertNil(AereArtifacts.artifact(v1.id)?.thumbnail, "exhausting retries clears the stale pre-edit thumbnail")
    }
}
