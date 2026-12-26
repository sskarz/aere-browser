@testable import Aere_Browser
import CryptoKit
import Foundation
import XCTest

/// (Perf, n7) A project's memory is read whole on every look: `ProjectMemoryStore.overview(of:)` (the Memory section,
/// every `view /memories`) read, parsed and hashed every note, and a note's hash was formatted a byte at a time. Fills a
/// memory with 150 notes, checks that the overview is the one main makes (also after a save, an edit in place outside
/// Aere and a deleted note), and prints `PERF-MEMORY` lines. Uses only APIs main has too, so the same file times main and
/// a branch.
@MainActor
final class ProjectMemoryOverviewPerfUnitTests: AereUnitTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-perf-\(UUID().uuidString)", isDirectory: true)
        ProjectMemoryTool.folderOverride = folder
        ProjectMemoryTool.resetForTests()
        addTeardownBlock { @MainActor in
            ProjectMemoryTool.folderOverride = nil
            ProjectMemoryTool.resetForTests()
            try? FileManager.default.removeItem(at: folder)
        }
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

    /// A note of 2-3 KB on subject `n`, version `version`.
    private static func noteText(_ n: Int, version: Int = 0) -> String {
        let words = ["release", "sidebar", "layout", "window", "agent", "thread", "review", "build", "notarize", "folder",
                     "cache", "menu", "keyboard", "focus", "scroll", "draw", "measure", "label", "button", "sheet"]
        var body = "# Subject \(n)\n\n"
        var line = 0
        while body.utf8.count < 2_000 + (n * 37) % 900 {
            let picked = (0..<12).map { words[(n * 7 + line * 3 + $0 + version) % words.count] }
            body += "- \(picked.joined(separator: " ")) (\(n).\(line), v\(version))\n"
            line += 1
        }
        return ProjectMemoryStore.compose(name: "Subject \(n) notes", description: "What we know about subject \(n); read before touching it",
                                          isRule: false, body: body)
    }

    private func items(from overview: ProjectMemoryStore.Overview) -> [ProjectContextView.MemoryItem] {
        var items: [ProjectContextView.MemoryItem] = []
        if !overview.isEmpty {
            let lines = "\(overview.indexLines) of \(ProjectMemoryStore.maxIndexLines) lines"
            items.append(.init(file: ProjectMemoryStore.indexName, name: "Index", detail: "MEMORY.md · one line per note, read first by every agent",
                               line: overview.index == nil ? "Not written yet" : lines, isIndex: true))
        }
        for note in overview.notes {
            let line = ProjectMemoryTool.personLine(note)
            items.append(.init(file: note.file, name: note.name, detail: note.description, line: line, isRule: note.isRule,
                               who: line.components(separatedBy: " · ")[0], changed: note.at == .distantPast ? nil : note.at))
        }
        return items
    }

    private func checkSame(_ root: URL, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let overview = ProjectMemoryStore.overview(of: root)
        XCTAssertEqual(overview, ReferenceMemoryOverview.overview(of: root), what, file: file, line: line)
        // Twice: the second one is the one a memo would answer.
        XCTAssertEqual(ProjectMemoryStore.overview(of: root), ReferenceMemoryOverview.overview(of: root), what + " (again)", file: file, line: line)
    }

    func testPerfMemoryOverview() throws {
        let project = UUID()
        let root = ProjectMemoryTool.folder(for: project)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for n in 0..<150 {
            let result = ProjectMemoryStore.write("subject-\(n).md", text: Self.noteText(n), in: root, now: start.addingTimeInterval(Double(n)))
            guard case .success = result else { return XCTFail("note \(n): \(result)") }
        }
        let first = ProjectMemoryStore.overview(of: root)
        XCTAssertEqual(first.notes.count, 150)
        XCTAssertTrue(first.notes.allSatisfy { $0.by == .person && (2_000...3_100).contains($0.bytes) })
        checkSame(root, "after 150 saves")

        // The hash is main's, byte for byte.
        for text in ["", "a", "é\u{0301}", String(repeating: "x", count: 4_096), Self.noteText(3)] {
            XCTAssertEqual(ProjectMemoryStore.digest(text), ReferenceMemoryOverview.digest(text))
        }

        // A save by Aere.
        _ = ProjectMemoryStore.write("subject-7.md", text: Self.noteText(7, version: 1), in: root, now: start.addingTimeInterval(500))
        checkSame(root, "after a save")
        XCTAssertEqual(ProjectMemoryStore.overview(of: root).notes.first?.file, "subject-7.md")

        // An edit in place, outside Aere: the same file, the same size, other words.
        let edited = root.appendingPathComponent("subject-12.md")
        var data = try Data(contentsOf: edited)
        let at = data.count - 5
        data[at] = data[at] == UInt8(ascii: "z") ? UInt8(ascii: "y") : UInt8(ascii: "z")
        let handle = try FileHandle(forWritingTo: edited)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try handle.close()
        checkSame(root, "after an edit in place")
        XCTAssertNil(ProjectMemoryStore.overview(of: root).notes.first { $0.file == "subject-12.md" }?.by, "changed outside Aere")

        // A longer edit in place, a new file from Finder, a deleted note.
        let longer = try FileHandle(forWritingTo: root.appendingPathComponent("subject-13.md"))
        try longer.seekToEnd()
        try longer.write(contentsOf: Data("\nOne more line.\n".utf8))
        try longer.close()
        try Data(Self.noteText(900).utf8).write(to: root.appendingPathComponent("from-finder.md"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("subject-20.md"))
        checkSame(root, "after Finder")

        // The Memory section shows the same rows.
        ProjectMemoryTool.resetForTests()
        XCTAssertEqual(ProjectMemoryTool.items(for: project), items(from: ReferenceMemoryOverview.overview(of: root)))

        // A. The overview, as `view /memories` and the Memory section read it.
        var overviewMs: [Double] = []
        for _ in 0..<7 {
            overviewMs.append(perfMs { for _ in 0..<10 { _ = ProjectMemoryStore.overview(of: root) } })
        }
        // B. A save, then the Memory section's rows (read again: the folder changed).
        var saveMs: [Double] = []
        var version = 2
        for _ in 0..<7 {
            saveMs.append(perfMs {
                for k in 0..<10 {
                    version += 1
                    _ = ProjectMemoryStore.write("subject-\(30 + k).md", text: Self.noteText(30 + k, version: version), in: root,
                                                 now: start.addingTimeInterval(Double(1_000 + version)))
                    _ = ProjectMemoryTool.items(for: project)
                }
            })
        }
        ProjectMemoryTool.resetForTests()
        XCTAssertEqual(ProjectMemoryTool.items(for: project), items(from: ReferenceMemoryOverview.overview(of: root)))
        checkSame(root, "after the timed saves")
        // C. Hashing 150 notes of 4 KB.
        let texts = (0..<150).map { String(repeating: "note \($0) ", count: 600).prefix(4_096) }.map(String.init)
        var digestMs: [Double] = []
        for _ in 0..<7 {
            digestMs.append(perfMs { for text in texts { _ = ProjectMemoryStore.digest(text) } })
        }
        // The reference overview (control: main's work).
        var referenceMs: [Double] = []
        for _ in 0..<7 {
            referenceMs.append(perfMs { for _ in 0..<10 { _ = ReferenceMemoryOverview.overview(of: root) } })
        }
        print("PERF-MEMORY overview x10 (150 notes of 2-3 KB): median \(String(format: "%.3f", perfMedian(overviewMs))) ms")
        print("PERF-MEMORY save + Memory section rows x10 (150 notes): median \(String(format: "%.3f", perfMedian(saveMs))) ms")
        print("PERF-MEMORY digest x150 (4 KB): median \(String(format: "%.3f", perfMedian(digestMs))) ms")
        print("PERF-MEMORY reference overview x10 (control): median \(String(format: "%.3f", perfMedian(referenceMs))) ms")
    }
}

// MARK: - Reference

/// `ProjectMemoryStore.overview(of:)` and `digest` as main (b8da52b) has them: every note read, parsed and hashed.
private nonisolated enum ReferenceMemoryOverview {
    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func overview(of root: URL) -> ProjectMemoryStore.Overview {
        ProjectMemoryStore.locked {
            let meta = ProjectMemoryStore.meta(in: root)
            let index = ProjectMemoryStore.read(ProjectMemoryStore.indexName, in: root)
            var notes: [ProjectMemoryStore.Note] = []
            for name in ProjectMemoryStore.fileNames(in: root) where name != ProjectMemoryStore.indexName {
                guard let text = ProjectMemoryStore.read(name, in: root) else { continue }
                notes.append(note(name, text: text, meta: meta.files[name], root: root))
            }
            notes.sort { $0.at > $1.at }
            return ProjectMemoryStore.Overview(index: index, indexLines: index.map(ProjectMemoryStore.lineCount) ?? 0,
                                               indexBytes: index?.utf8.count ?? 0, notes: notes)
        }
    }

    private static func note(_ name: String, text: String, meta: ProjectMemoryStore.FileMeta?, root: URL) -> ProjectMemoryStore.Note {
        let front = ProjectMemoryStore.frontMatter(text)
        let modified = (try? root.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        let signed = meta.flatMap { $0.digest == digest(text) ? $0 : nil }
        return ProjectMemoryStore.Note(file: name, name: front?.name ?? String(name.dropLast(3)), description: front?.description ?? "",
                                       isRule: meta?.isRule ?? false, bytes: text.utf8.count, by: signed?.by,
                                       at: signed?.at ?? modified ?? Date.distantPast)
    }
}
