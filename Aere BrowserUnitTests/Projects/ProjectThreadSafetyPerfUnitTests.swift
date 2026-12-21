@testable import Aere_Browser
import Foundation
import XCTest

/// (Perf, n8) `ProjectThreadSafety.overlaps` runs for every pair of folders whenever a project lists who shares a folder
/// (`start_thread`, `list_threads`, each thread's row), and it asked the disk about symlinks for both folders every time.
/// Checks its answers are today's on real folders (a symlink too), then times 20,000 calls per pair and prints
/// `PERF-THREADSAFETY` lines. Uses only APIs main has too, so the same file times main and a branch.
@MainActor
final class ProjectThreadSafetyPerfUnitTests: AereUnitTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("threadsafety-perf-\(UUID().uuidString)", isDirectory: true)

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// Today's `overlaps`, copied: every answer must equal it.
    private static func reference(_ a: URL, _ b: URL) -> Bool {
        let one = a.standardizedFileURL.resolvingSymlinksInPath().path
        let two = b.standardizedFileURL.resolvingSymlinksInPath().path
        return one == two || one.hasPrefix(two + "/") || two.hasPrefix(one + "/")
    }

    func testOverlapsIsTodaysAnswerAndQuick() throws {
        let project = root.appendingPathComponent("recipes", isDirectory: true)
        let src = project.appendingPathComponent("src", isDirectory: true)
        let other = root.appendingPathComponent("recipes-2", isDirectory: true)
        let link = root.appendingPathComponent("link-to-src", isDirectory: true)
        for folder in [src, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: src)
        let projectSlash = URL(fileURLWithPath: project.path + "/", isDirectory: true)
        let dotted = project.appendingPathComponent("src/../src", isDirectory: true)

        // The cases of testFoldersOverlapWhenOneHoldsTheOther, on real folders, plus a symlink and a `..`.
        let pairs: [(String, URL, URL, Bool)] = [
            ("same folder", project, projectSlash, true),
            ("same URL", project, project, true),
            ("parent, child", project, src, true),
            ("child, parent", src, project, true),
            ("name prefix", project, other, false),
            ("symlink into it", link, project, true),
            ("symlink, its target", link, src, true),
            ("dot-dot", dotted, src, true),
            ("strangers", src, other, false),
        ]
        for (name, a, b, expected) in pairs {
            XCTAssertEqual(ProjectThreadSafety.overlaps(a, b), expected, name)
            XCTAssertEqual(ProjectThreadSafety.overlaps(a, b), Self.reference(a, b), name)
            XCTAssertEqual(ProjectThreadSafety.overlaps(b, a), Self.reference(b, a), "\(name), turned round")
        }

        let calls = 20_000
        for (name, a, b) in [("same folder", project, projectSlash), ("parent, child", project, src), ("strangers", src, other)] {
            var ms: [Double] = []
            var hits = 0
            for _ in 0..<7 {
                ms.append(perfMs {
                    for _ in 0..<calls where ProjectThreadSafety.overlaps(a, b) { hits += 1 }
                })
            }
            XCTAssertEqual(hits, Self.reference(a, b) ? 7 * calls : 0, name)
            print("PERF-THREADSAFETY overlaps x20000 (\(name)): median \(String(format: "%.3f", perfMedian(ms))) ms")
        }
    }
}
