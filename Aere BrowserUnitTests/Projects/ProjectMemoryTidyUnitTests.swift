@testable import Aere_Browser
import Darwin
import Foundation
import XCTest

/// (Project memory, part 3) The background tidy: Claude Code's triggers (24 hours and 5 chats), the lock two copies of
/// Aere share, the staged copy that replaces the memory only after a clean finish (and never over a save made
/// meanwhile), snapshots with Undo, and the hidden session's three tools.
@MainActor
final class ProjectMemoryTidyUnitTests: AereUnitTestCase {
    private var root: URL!
    private var project: AereProject!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        ProjectMemoryTool.folderOverride = folder
        ProjectMemoryTool.resetForTests()
        ProjectMemoryTidy.resetForTests()
        let made = AereProjects.create(name: "Site", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: .claude, profileID: UUID())
        project = made
        addTeardownBlock { @MainActor in
            ProjectMemoryTidy.resetForTests()
            ProjectMemoryTool.resetForTests()
            ProjectMemoryTool.folderOverride = nil
            AereProjects.delete(made.id)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private var memory: URL { ProjectMemoryTool.folder(for: project.id) }
    private var tidyFolder: URL { ProjectMemoryTidy.tidyFolder(project.id) }
    private let coordinator = ProjectMemoryAuthor(label: "coordinator", agent: "Claude Code")

    private func note(_ name: String, _ description: String, body: String = "Body.\n") -> String {
        "---\nname: \(name)\ndescription: \(description)\n---\n\(body)"
    }

    private func save(_ file: String, _ text: String) throws {
        _ = try ProjectMemoryStore.create(file, text: text, by: coordinator, in: memory, personTexts: []).get()
    }

    private func call(_ run: ProjectMemoryTidy.Run, _ name: String, _ arguments: [String: Any]) async -> (text: String, isError: Bool) {
        let result = await ProjectMCPTools.call(name, arguments: arguments, session: run.sessionID!)
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, result["isError"] as? Bool == true)
    }

    // MARK: Triggers

    func testATidyIsDueAfterADayAndFiveChats() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var tally = ProjectMemoryTidyStore.Tally()
        XCTAssertFalse(tally.isDue(now: start, hours: 24, chats: 5), "never counted: not due")
        for chat in ["a", "b", "b", "c", "d"] { tally.count(chat, now: start) }
        XCTAssertEqual(tally.chats, ["a", "b", "c", "d"], "a chat counts once")
        XCTAssertFalse(tally.isDue(now: start.addingTimeInterval(30 * 3_600), hours: 24, chats: 5), "4 chats")
        tally.count("e", now: start.addingTimeInterval(3_600))
        XCTAssertFalse(tally.isDue(now: start.addingTimeInterval(23 * 3_600), hours: 24, chats: 5), "not a day yet")
        XCTAssertTrue(tally.isDue(now: start.addingTimeInterval(24 * 3_600), hours: 24, chats: 5))
        // After a tidy the day counts from it, whatever happened before (a laptop off for days catches up once).
        tally.lastTidyAt = start.addingTimeInterval(100 * 3_600)
        XCTAssertFalse(tally.isDue(now: start.addingTimeInterval(110 * 3_600), hours: 24, chats: 5))
        XCTAssertTrue(tally.isDue(now: start.addingTimeInterval(500 * 3_600), hours: 24, chats: 5))
        XCTAssertEqual(tally.overdue(now: start.addingTimeInterval(101 * 3_600)), 3_600, accuracy: 0.001)
    }

    /// (2026-12-26) Nothing saved since the last tidy: it waits a week instead of a day. A save, or a tally from before, doesn't.
    func testAnUnchangedMemoryWaitsAWeek() throws {
        let tidied = Date(timeIntervalSince1970: 1_800_000_000)
        var tally = ProjectMemoryTidyStore.Tally()
        tally.lastTidyAt = tidied
        tally.tidiedFingerprint = "as tidied"
        func isDue(afterDays days: Double, memoryIs fingerprint: String) -> Bool {
            tally.isDue(now: tidied.addingTimeInterval(days * 86_400), hours: 24, chats: 5, memoryIs: fingerprint)
        }
        XCTAssertFalse(isDue(afterDays: 30, memoryIs: "saved to"), "no chats")
        for chat in ["a", "b", "c", "d", "e"] { tally.count(chat, now: tidied) }
        XCTAssertFalse(isDue(afterDays: 0.5, memoryIs: "saved to"), "not a day yet")
        XCTAssertTrue(isDue(afterDays: 1, memoryIs: "saved to"))
        XCTAssertFalse(isDue(afterDays: 1, memoryIs: "as tidied"))
        XCTAssertFalse(isDue(afterDays: 6.9, memoryIs: "as tidied"))
        XCTAssertTrue(isDue(afterDays: 7, memoryIs: "as tidied"))
        // Written by an Aere from before: no fingerprint, so as it always was.
        let old = #"{"chats":["a","b","c","d","e"],"lastTidyAt":"2027-01-15T08:00:00Z","needsRule":false}"#
        try FileManager.default.createDirectory(at: tidyFolder, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: tidyFolder.appendingPathComponent("tally.json"))
        tally = ProjectMemoryTidyStore.tally(in: tidyFolder)
        XCTAssertEqual(tally.chats.count, 5)
        XCTAssertNil(tally.tidiedFingerprint)
        XCTAssertTrue(isDue(afterDays: 1, memoryIs: "as tidied"))
    }

    func testTheTallySurvivesOnDisk() {
        let folder = tidyFolder
        ProjectMemoryTidyStore.updateTally(in: folder) { $0.count("x", now: Date()) }
        ProjectMemoryTidyStore.updateTally(in: folder) { $0.count("y", now: Date()) }
        XCTAssertEqual(ProjectMemoryTidyStore.tally(in: folder).chats, ["x", "y"])
    }

    // MARK: The lock

    func testOnlyOneLiveProcessHoldsTheLock() throws {
        let folder = tidyFolder
        let other = getppid()  // a live process that isn't this one
        XCTAssertTrue(ProjectMemoryTidyStore.acquire(in: folder, pid: other))
        XCTAssertFalse(ProjectMemoryTidyStore.acquire(in: folder), "another live Aere tidies")
        ProjectMemoryTidyStore.release(in: folder)
        XCTAssertNotNil(ProjectMemoryTidyStore.lock(in: folder), "only its owner releases it")
        ProjectMemoryTidyStore.release(in: folder, pid: other)
        // An hour old: free, whoever holds it.
        XCTAssertTrue(ProjectMemoryTidyStore.acquire(in: folder, pid: other, now: Date().addingTimeInterval(-2 * 3_600)))
        XCTAssertTrue(ProjectMemoryTidyStore.acquire(in: folder))
        XCTAssertFalse(ProjectMemoryTidyStore.acquire(in: folder), "not twice, even in one process")
        ProjectMemoryTidyStore.release(in: folder)
        XCTAssertNil(ProjectMemoryTidyStore.lock(in: folder))
        // A process that is gone: free at once.
        XCTAssertTrue(ProjectMemoryTidyStore.acquire(in: folder, pid: 999_999))
        XCTAssertTrue(ProjectMemoryTidyStore.acquire(in: folder))
        ProjectMemoryTidyStore.release(in: folder)
    }

    // MARK: Staged copy, swap and snapshots

    func testACleanFinishSwapsInAndKeepsTheOldSet() throws {
        try save("a.md", note("Alpha", "First subject"))
        try save("b.md", note("Beta", "Second subject"))
        let fingerprint = ProjectMemoryTidyStore.fingerprint(of: memory)
        let staged = try ProjectMemoryTidyStore.stage(memory, in: tidyFolder)
        let tidy = ProjectMemoryAuthor(label: ProjectMemoryAuthor.tidyLabel, agent: "Claude Code")
        _ = try ProjectMemoryStore.replace("a.md", old: "Body.", new: "Body, dated 2026-12-17.", by: tidy, in: staged, personTexts: []).get()
        _ = try ProjectMemoryStore.delete("b.md", by: tidy, in: staged).get()
        XCTAssertEqual(ProjectMemoryStore.read("b.md", in: memory).map { _ in true }, true, "the memory is untouched until the swap")

        let outcome = try XCTUnwrap(ProjectMemoryTidyStore.swapIn(staged: staged, for: memory, in: tidyFolder, startedFrom: fingerprint))
        XCTAssertEqual(outcome.updated.sorted(), ["Alpha", "Index"])
        XCTAssertEqual(outcome.removed, ["Beta"])
        XCTAssertEqual(outcome.words, "updated 2 notes, removed 1")
        XCTAssertNil(ProjectMemoryStore.read("b.md", in: memory))
        XCTAssertTrue(ProjectMemoryStore.read("a.md", in: memory)?.contains("dated 2026-12-17") == true)
        XCTAssertEqual(ProjectMemoryStore.overview(of: memory).notes.first?.by?.isTidy, true, "signed by the tidy")
        let snapshot = try XCTUnwrap(outcome.snapshot)
        XCTAssertEqual(ProjectMemoryTidyStore.snapshots(in: tidyFolder).map(\.name), [snapshot])

        // Undo: the old set comes back; the tidied one is kept as a snapshot too.
        try ProjectMemoryTidyStore.putBack(snapshot, memory: memory, in: tidyFolder)
        XCTAssertNotNil(ProjectMemoryStore.read("b.md", in: memory))
        XCTAssertFalse(ProjectMemoryStore.read("a.md", in: memory)?.contains("dated") == true)
        XCTAssertEqual(ProjectMemoryTidyStore.snapshots(in: tidyFolder).count, 1)
        XCTAssertThrowsError(try ProjectMemoryTidyStore.putBack(snapshot, memory: memory, in: tidyFolder), "used up")
    }

    func testASaveMadeWhileTheTidyRanWins() throws {
        try save("a.md", note("Alpha", "First subject"))
        let fingerprint = ProjectMemoryTidyStore.fingerprint(of: memory)
        let staged = try ProjectMemoryTidyStore.stage(memory, in: tidyFolder)
        _ = try ProjectMemoryStore.delete("a.md", by: .init(label: ProjectMemoryAuthor.tidyLabel, agent: "Claude Code"), in: staged).get()
        try save("c.md", note("Gamma", "A thread's new subject"))
        XCTAssertNil(try ProjectMemoryTidyStore.swapIn(staged: staged, for: memory, in: tidyFolder, startedFrom: fingerprint))
        XCTAssertNotNil(ProjectMemoryStore.read("a.md", in: memory))
        XCTAssertNotNil(ProjectMemoryStore.read("c.md", in: memory))
        XCTAssertTrue(ProjectMemoryTidyStore.snapshots(in: tidyFolder).isEmpty)
    }

    func testOnlySevenSnapshotsAreKept() throws {
        try save("a.md", note("Alpha", "First subject"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for step in 0..<9 {
            let fingerprint = ProjectMemoryTidyStore.fingerprint(of: memory)
            let staged = try ProjectMemoryTidyStore.stage(memory, in: tidyFolder)
            _ = try ProjectMemoryStore.write("a.md", text: note("Alpha", "First subject", body: "Step \(step).\n"), in: staged).get()
            _ = try ProjectMemoryTidyStore.swapIn(staged: staged, for: memory, in: tidyFolder, startedFrom: fingerprint,
                                                  now: start.addingTimeInterval(Double(step) * 60))
        }
        let kept = ProjectMemoryTidyStore.snapshots(in: tidyFolder)
        XCTAssertEqual(kept.count, ProjectMemoryTidyStore.keptSnapshots)
        XCTAssertEqual(kept.first?.at, start.addingTimeInterval(8 * 60), "newest first")
    }

    // MARK: A whole tidy (an agent stand-in calling the real MCP tools)

    func testATidyWorksOnAStagedCopyWithOnlyItsThreeTools() async throws {
        try save("prefs.md", note("Preferences", "How the person likes things", body: "Short replies. Said yesterday.\n"))
        let staged = ProjectMemoryTidyStore.stagedFolder(tidyFolder)
        var seen: [String: (text: String, isError: Bool)] = [:]
        var names: [String] = []
        ProjectMemoryTidy.agentOverride = { run in
            names = ProjectMCPTools.names(for: run.sessionID)
            seen["view"] = await self.call(run, "memory", ["command": "view", "path": "/memories"])
            seen["edit"] = await self.call(run, "memory", ["command": "str_replace", "path": "/memories/prefs.md",
                                                           "old_str": "Said yesterday.", "new_str": "Said on 2026-12-16."])
            seen["rule"] = await self.call(run, "memory", ["command": "create", "path": "/memories/rule.md",
                                                           "file_text": "---\nname: Always rule\ndescription: The person's rule\ntype: rule\nsource: always write short replies please\n---\nShort.\n"])
            seen["list"] = await self.call(run, "list_chats", [:])
            seen["search"] = await self.call(run, "search_chats", ["query": "short"])
            seen["report"] = await self.call(run, "report", ["text": "done"])
            // While it runs, the project's own memory is untouched.
            seen["during"] = (ProjectMemoryStore.read("prefs.md", in: ProjectMemoryTool.folder(for: run.project)) ?? "", false)
            return true
        }
        let result1 = await ProjectMemoryTidy.tidyNow(project.id)
        XCTAssertNil(result1)
        XCTAssertEqual(ProjectMemoryTidy.status(for: project.id, hasNotes: true).isRunning, true)
        let result2 = await ProjectMemoryTidy.tidyNow(project.id)
        XCTAssertNotNil(result2, "one at a time")
        await ProjectMemoryTidy.current?.task?.value

        XCTAssertEqual(names, ProjectMemoryTidy.toolNames)
        XCTAssertTrue(seen["view"]?.text.contains("staged copy") == true)
        XCTAssertEqual(seen["edit"]?.isError, false)
        XCTAssertEqual(seen["rule"]?.isError, true, "the tidy never makes a rule")
        XCTAssertTrue(seen["list"]?.text.contains("no chats") == true, seen["list"]?.text ?? "")
        XCTAssertEqual(seen["search"]?.isError, false)
        XCTAssertEqual(seen["report"]?.isError, true, "only its three tools")
        XCTAssertTrue(seen["during"]?.text.contains("Said yesterday.") == true)

        XCTAssertNil(ProjectMemoryTidy.current)
        XCTAssertTrue(ProjectMemoryStore.read("prefs.md", in: memory)?.contains("2026-12-16") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertNil(ProjectMemoryTidyStore.lock(in: tidyFolder), "the lock is released")
        let tally = ProjectMemoryTidyStore.tally(in: tidyFolder)
        XCTAssertNotNil(tally.lastTidyAt)
        XCTAssertEqual(tally.chats, [])
        XCTAssertEqual(tally.last?.updated.sorted(), ["Preferences"])
        XCTAssertEqual(tally.tidiedFingerprint, ProjectMemoryTidyStore.fingerprint(of: memory), "nothing saved since")
        let status = ProjectMemoryTidy.status(for: project.id, hasNotes: true)
        XCTAssertTrue(status.line.hasPrefix("Tidied "), status.line)
        XCTAssertTrue(status.canUndo)
        XCTAssertEqual(ProjectMemoryTool.personLine(ProjectMemoryStore.overview(of: memory).notes[0]).hasPrefix("Tidied in the background"), true)

        let result3 = await ProjectMemoryTidy.undoLast(project.id)
        XCTAssertNil(result3)
        XCTAssertTrue(ProjectMemoryStore.read("prefs.md", in: memory)?.contains("Said yesterday.") == true)
        XCTAssertTrue(ProjectMemoryTidy.status(for: project.id, hasNotes: true).line.contains("put back"))
        XCTAssertEqual(ProjectMemoryTidy.earlierSets(project.id).count, 1, "the tidied set is kept too")
        let undone = ProjectMemoryTidyStore.fingerprint(of: memory)
        XCTAssertEqual(ProjectMemoryTidyStore.tally(in: tidyFolder).tidiedFingerprint, undone, "the person's choice, not something new to tidy")
        try save("late.md", note("Late", "Saved after the tidy"))
        XCTAssertNotEqual(ProjectMemoryTidyStore.fingerprint(of: memory), undone)
        // (Play-test) Undo sticks: the next tidy's prompt names what was undone.
        XCTAssertTrue(ProjectMemoryTidy.prompt(for: project.id).contains("undid the last tidy, which changed these notes: Preferences"))
        XCTAssertFalse(ProjectMemoryTidy.prompt(for: UUID()).contains("undid"))
    }

    func testAStoppedTidyChangesNothingAndTriesAgainLater() async throws {
        try save("prefs.md", note("Preferences", "How the person likes things"))
        ProjectMemoryTidyStore.updateTally(in: tidyFolder) { tally in
            for chat in ["a", "b", "c", "d", "e"] { tally.count(chat, now: Date().addingTimeInterval(-2 * 86_400)) }
        }
        ProjectMemoryTidy.agentOverride = { run in
            _ = await self.call(run, "memory", ["command": "delete", "path": "/memories/prefs.md"])
            let neverEnds = AsyncStream(Void.self) { _ in }
            for await _ in neverEnds {}   // until the tidy is stopped: the stream ends on cancellation
            return true
        }
        let result4 = await ProjectMemoryTidy.tidyNow(project.id)
        XCTAssertNil(result4)
        let staged = ProjectMemoryTidyStore.stagedFolder(tidyFolder).appendingPathComponent("prefs.md").path
        let deletedInStaged = await waitUntil { !FileManager.default.fileExists(atPath: staged) }
        XCTAssertTrue(deletedInStaged, "the tidy's agent got as far as its delete")
        ProjectMemoryTidy.stop(why: "the Mac went to sleep")
        await ProjectMemoryTidy.current?.task?.value

        XCTAssertNotNil(ProjectMemoryStore.read("prefs.md", in: memory), "nothing changed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectMemoryTidyStore.stagedFolder(tidyFolder).path))
        let tally = ProjectMemoryTidyStore.tally(in: tidyFolder)
        XCTAssertNil(tally.lastTidyAt)
        XCTAssertEqual(tally.chats.count, 5, "the tally isn't reset")
        XCTAssertTrue(ProjectMemoryTidy.status(for: project.id, hasNotes: true).line.contains("the Mac went to sleep"))
    }

    func testASaveDuringTheTidyIsKeptAndTheTidyDropped() async throws {
        try save("prefs.md", note("Preferences", "How the person likes things"))
        ProjectMemoryTidy.agentOverride = { run in
            _ = await self.call(run, "memory", ["command": "delete", "path": "/memories/prefs.md"])
            try? self.save("late.md", self.note("Late", "Saved by a thread meanwhile"))
            return true
        }
        let result5 = await ProjectMemoryTidy.tidyNow(project.id)
        XCTAssertNil(result5)
        await ProjectMemoryTidy.current?.task?.value
        XCTAssertNotNil(ProjectMemoryStore.read("prefs.md", in: memory))
        XCTAssertNotNil(ProjectMemoryStore.read("late.md", in: memory))
        XCTAssertTrue(ProjectMemoryTidy.status(for: project.id, hasNotes: true).line.contains("the memory changed"))
    }

    func testTheSwitchAndTheSearchSnippets() {
        XCTAssertTrue(ProjectMemoryTidy.isOn(project.id))
        ProjectMemoryTidy.setOn(false, for: project.id)
        XCTAssertFalse(ProjectMemoryTidy.isOn(project.id))
        XCTAssertFalse(ProjectMemoryTidy.status(for: project.id, hasNotes: true).isOn)
        ProjectMemoryTidy.setOn(true, for: project.id)
        XCTAssertTrue(ProjectMemoryTidy.isOn(project.id))

        let long = String(repeating: "word ", count: 100) + "needle" + String(repeating: " tail", count: 100)
        let snippet = ProjectMemoryTidy.snippet(long, around: "needle")
        XCTAssertTrue(snippet.contains("needle"))
        XCTAssertTrue(snippet.hasPrefix("…") && snippet.hasSuffix("…"))
        XCTAssertLessThanOrEqual(snippet.count, ProjectMemoryTidy.snippetCharacters + 2)
        XCTAssertEqual(ProjectMemoryTidy.snippet("short\ntext", around: "x"), "short text")
    }
}
