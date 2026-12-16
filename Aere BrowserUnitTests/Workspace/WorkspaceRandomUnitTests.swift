@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: tabs, folders, Split Views and Spaces that end up wrong after a sequence nobody scripted (a tab unpinned by a
/// move, notes lost with the archive, a row that doesn't survive a relaunch). Random actions on the real `Workspace` and
/// its real database, with a fake web engine, checked after every step (`WorkspaceRunner`).
///
/// A failure prints its seed and the shortest list of actions that still shows it. `docs/features/unit-tier.md` says how
/// to replay one and how to run more. The sequences are shared out over two classes, which XCTest runs at the same time.
final class WorkspaceRandomUnitTests: WorkspaceRandomTestCase {
    func testRandomActionsKeepTabsAndSpacesRight() async throws { try await playSeeds(half: 0) }
}

final class WorkspaceRandomSecondHalfUnitTests: WorkspaceRandomTestCase {
    func testRandomActionsKeepTabsAndSpacesRight() async throws { try await playSeeds(half: 1) }
}

/// Bug class: a random test that notices nothing. A move that unpins, and a close that takes a neighbour along, are put in
/// on purpose, and a close that selects the wrong tab: each is found and cut down to a few actions.
final class WorkspaceRandomChecksUnitTests: WorkspaceRandomTestCase {
    func testPlantedBugsAreFoundAndShrunk() async throws {
        for (bug, rule, longest) in [
            (WorkspaceRunner.PlantedBug.moveToSpaceUnpins, "a pinned item stays pinned unless the action unpins it", 4),
            (.closeTakesANeighbour, "no action deletes something it wasn't aimed at", 3),
            (.closeSelectsTheLastTab, "closing a tab selects its opener, a pane beside it or a neighbour", 8),
        ] {
            var found: Failure?
            for seed in UInt64(1)...200 where found == nil {
                let failure = try await play(WorkspaceAction.sequence(seed: seed, count: 40), planting: bug)
                if failure?.broken.rule == rule { found = failure }
            }
            let shortest = try await shrink(XCTUnwrap(found, "\(bug) was not found in 200 sequences"), planting: bug, within: .seconds(120))
            XCTAssertEqual(shortest.broken.rule, rule)
            XCTAssertLessThanOrEqual(shortest.actions.count, longest, shortest.log.joined(separator: "\n"))
        }
    }
}

/// Plays random sequences and shortens the ones that fail.
class WorkspaceRandomTestCase: AereUnitTestCase {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static func number(_ key: String) -> Int? { environment[key].flatMap { Int($0) } }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("workspace-random-\(UUID().uuidString)", isDirectory: true)
    private var template: URL?

    // Not the async `tearDown`: XCTest runs it from inside a failing async test and waits for the main actor that test holds.
    override func tearDownWithError() throws {
        AereArtifacts.resetForTests()
        UnitTestDefaults.remove([OpenedNameAddresses.defaultsKey])
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// The same seeds every time, so a change is never failed by a bug it didn't make; a long search starts at new ones
    /// (`AERE_FIRST_SEED`). `half` takes every other one.
    func playSeeds(half: UInt64) async throws {
        let steps = Self.number("AERE_STEPS") ?? 40
        let seeds: [UInt64]
        if let seed = Self.environment["AERE_SEED"] {
            seeds = half == 0 ? [try XCTUnwrap(UInt64(seed), "AERE_SEED must be a number")] : []
        } else {
            let first = UInt64(max(1, Self.number("AERE_FIRST_SEED") ?? 1))
            seeds = (0..<UInt64(max(1, Self.number("AERE_SEQUENCES") ?? 200))).filter { $0 % 2 == half }.map { first + $0 }
        }
        // A search with a time limit instead of a count (`tools/nightly.sh`).
        let deadline = Self.number("AERE_SECONDS").map { ContinuousClock.now + .seconds($0) }
        var played = 0
        defer { if deadline != nil { print("    \(played) random sequences played") } }
        for seed in seeds {
            if let deadline, ContinuousClock.now >= deadline {
                XCTAssertGreaterThan(played, 0, "AERE_SECONDS was over before the first sequence")
                return
            }
            played += 1
            guard let failure = try await play(WorkspaceAction.sequence(seed: seed, count: steps)) else { continue }
            let shortest = try await shrink(failure)
            XCTFail(report(seed: seed, steps: steps, shortest))
            return
        }
    }

    // MARK: Playing and shrinking

    struct Failure {
        var broken: BrokenRule
        /// The actions up to the one that broke it.
        var actions: [WorkspaceAction]
        var log: [String]
    }

    func play(_ actions: [WorkspaceAction], planting bug: WorkspaceRunner.PlantedBug? = nil, patience: Duration? = nil) async throws -> Failure? {
        if template == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            template = try await WorkspaceRunner.makeTemplate(in: folder)
        }
        let runner = try await WorkspaceRunner(template: XCTUnwrap(template), folder: folder.appendingPathComponent(UUID().uuidString, isDirectory: true))
        defer { runner.tearDown() }
        runner.plantedBug = bug
        if let patience { runner.patience = patience }
        guard let (broken, after) = try await runner.run(actions) else { return nil }
        return Failure(broken: broken, actions: Array(actions.prefix(after)), log: runner.log)
    }

    /// Takes out as many actions as it can (halves first, then smaller runs, then one by one) while the same rule still
    /// breaks. Stops after `limit` with the shortest list so far. A bug that doesn't show every time (it can depend on
    /// the order of a Dictionary, which Swift changes from run to run) only gets less short.
    func shrink(_ failure: Failure, planting bug: WorkspaceRunner.PlantedBug? = nil, within limit: Duration = .seconds(20)) async throws -> Failure {
        var best = failure
        let deadline = ContinuousClock.now + limit
        var size = max(1, best.actions.count / 2)
        while ContinuousClock.now < deadline {
            var cut = false
            var start = 0
            while start < best.actions.count, ContinuousClock.now < deadline {
                var fewer = best.actions
                fewer.removeSubrange(start..<min(start + size, fewer.count))
                if !fewer.isEmpty, let failure = try await play(fewer, planting: bug, patience: .milliseconds(500)), failure.broken.rule == best.broken.rule {
                    best = failure
                    cut = true
                } else {
                    start += size
                }
            }
            if size == 1, !cut { break }
            size = max(1, size / 2)
        }
        return best
    }

    private func report(seed: UInt64, steps: Int, _ failure: Failure) -> String {
        let list = failure.log.enumerated().map { "  \($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let extra = steps == 40 ? "" : " AERE_STEPS=\(steps)"
        return """
        Broken rule: \(failure.broken.rule)
        \(failure.broken.detail)
        Seed \(seed). The shortest list of actions that shows it:
        \(list)
        Replay: AERE_SEED=\(seed)\(extra) tools/unit.sh --quick   (some bugs don't show every time: run it a few times)
        """
    }
}
