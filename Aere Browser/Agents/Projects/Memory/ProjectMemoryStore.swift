//
//  ProjectMemoryStore.swift
//  Aere Browser
//
//  (Project memory, 2026-12-17) A project's memory, kept like Claude Code's own auto memory: plain Markdown files in one
//  folder (`<storage>/Project Memory/<project id>/`), an index `MEMORY.md` with one line per note, and one note per
//  subject. Every agent of the project (the coordinator, its threads, any harness) and the person share the same
//  notes. Agents change them only through Aere's `memory` tool (`ProjectMemoryTool`), which enforces Claude Code's
//  limits and its update-not-add habit here:
//
//  - **Limits.** The index holds at most 200 lines or 25 KB (Claude Code's own numbers); near the cap a save says to
//    shorten it, over the cap a save is refused. A note is at most 4 KB and starts with a `name` and a one-line
//    `description` (front matter).
//  - **Update, don't add.** `create` is refused when a note on the same subject exists (the same file, or a name or
//    description close enough); the refusal names that note so the agent updates it with `str_replace`.
//  - **Safe together.** Every change runs under one lock and edits the file as it is now: `str_replace` needs its old
//    text to appear exactly once, so an agent working from a stale read is refused with the current text.
//  - **Signed.** Aere records who made each save (the person, the coordinator, t3, the tidy) in `.aere/meta.json`;
//    agents can't write that. A file changed outside Aere (in Finder) shows as such.
//  - **Undo.** The text a save replaces or deletes is kept (`.aere/history/`, the last `keptVersions` per note).
//  - **Rules** are the person's: a note with `type: rule` is made by the person, or by an agent quoting the person's
//    own words from the project's chats (`source:`, checked); the tidy can't make one, and only the person removes one.
//  - Nothing that looks like a key, token or password is saved.
//
//  The files are read fresh on every call (the person may edit them in Finder). Only the person's account may read the
//  folder (0700, files 0600). Nothing here is ever put into an agent's prompt: agents read the memory with a tool call.
//

import AereAgentKit
import CryptoKit
import Foundation

/// Who made a save. Aere fills it in from the chat that called the tool: an agent can't choose it.
nonisolated struct ProjectMemoryAuthor: Codable, Equatable, Hashable, Sendable {
    /// "the person", "coordinator", "t3", "tidy", "chat"
    var label: String
    /// The agent's name ("Claude Code"); nil for the person.
    var agent: String?

    static let person = ProjectMemoryAuthor(label: "the person", agent: nil)
    static let tidyLabel = "tidy"
    /// A chat outside projects.
    static let chatLabel = "chat"

    var isPerson: Bool { self == Self.person }
    var isTidy: Bool { label == Self.tidyLabel }
    /// "t3 (Claude Code)", "the person"
    var line: String { agent.map { "\(label) (\($0))" } ?? label }
}

nonisolated struct ProjectMemoryRefusal: LocalizedError, Equatable, Sendable {
    var text: String
    /// The note on the same subject that is in the way, by name.
    var other: String?
    init(_ text: String, other: String? = nil) { (self.text, self.other) = (text, other) }
    var errorDescription: String? { text }
    /// `text` is for agents, who have commands for it.
    var forPerson: String { other.map { "There is a note on this already: \u{201C}\($0)\u{201D}. Add it there." } ?? text }
}

nonisolated enum ProjectMemoryStore {
    static let indexName = "MEMORY.md"
    /// Claude Code's own limits for the part of MEMORY.md it loads.
    static let maxIndexLines = 200
    static let maxIndexBytes = 25_000
    /// From here a save that grows the index says to shorten it.
    static let nearIndexLines = 170
    static let nearIndexBytes = 21_000
    static let maxNoteBytes = 4_096
    static let maxNameCharacters = 60
    static let maxDescriptionCharacters = 150
    static let maxFileNameCharacters = 64
    /// Notes in one project's memory, at most (the index's 200 lines are the real limit).
    static let maxNotes = 150
    /// Earlier versions kept per note.
    static let keptVersions = 20
    /// A rule's `source` (the person's own words) is at least this long, so a word or two can't pass as a quote.
    static let minQuoteCharacters = 12
    static let metaFolderName = ".aere"

    /// One lock for every project's files: saves are rare and small, and two threads saving at once must not interleave.
    private static let lock = NSLock()

    static func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Shapes

    struct FileMeta: Codable, Equatable, Sendable {
        var by: ProjectMemoryAuthor
        var at: Date
        var createdBy: ProjectMemoryAuthor
        var createdAt: Date
        /// The person's rule (made by them, or quoting them; checked).
        var isRule = false
        /// The text Aere last wrote (SHA-256, hex): a different file was changed outside Aere.
        var digest: String
    }

    struct Meta: Codable, Equatable, Sendable {
        var files: [String: FileMeta] = [:]
    }

    /// A note, as the index view and the Memory section list it.
    struct Note: Equatable, Sendable, Identifiable {
        var file: String
        var name: String
        var description: String
        var isRule: Bool
        var bytes: Int
        /// Who made the last change; nil when it was made outside Aere (Finder) or Aere has no record.
        var by: ProjectMemoryAuthor?
        var at: Date
        var id: String { file }
    }

    struct Overview: Equatable, Sendable {
        var index: String?
        var indexLines: Int
        var indexBytes: Int
        var notes: [Note]
        var isEmpty: Bool { (index ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && notes.isEmpty }
    }

    /// What a save did, and anything the agent should do about it next.
    struct Saved: Equatable, Sendable {
        var file: String
        var warnings: [String] = []
        /// The index got a line for a new note, or lost one for a deleted note.
        var indexChanged = false
    }

    struct FrontMatter: Equatable, Sendable {
        var name: String
        var description: String
        var type: String?
        var source: String?
        var isRule: Bool { type?.lowercased() == "rule" }
    }

    /// An earlier version of a note, kept for Undo.
    struct Version: Equatable, Sendable, Identifiable {
        var url: URL
        var at: Date
        var by: String
        var id: URL { url }
    }

    // MARK: Paths

    enum Target: Equatable, Sendable {
        case root
        case file(String)
    }

    /// `/memories`, `/memories/<file>.md` (also without the leading slash, or the bare file name).
    static func target(_ raw: String) -> Result<Target, ProjectMemoryRefusal> {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("/") { path.removeFirst() }
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty || path == "memories" || path == "." { return .success(.root) }
        if path.hasPrefix("memories/") { path.removeFirst("memories/".count) }
        guard !path.contains("/"), !path.contains("\\") else {
            return .failure(ProjectMemoryRefusal("Notes sit right in /memories, with no folders: use /memories/<name>.md."))
        }
        if path.lowercased() == indexName.lowercased() { return .success(.file(indexName)) }
        guard isValidFileName(path) else {
            return .failure(ProjectMemoryRefusal("A note's file name is letters, digits, - or _ and ends in .md (at most "
                                                 + "\(maxFileNameCharacters) characters), like /memories/release-flow.md."))
        }
        return .success(.file(path))
    }

    static func isValidFileName(_ name: String) -> Bool {
        guard name.count <= maxFileNameCharacters, name.count > 3, name.lowercased().hasSuffix(".md") else { return false }
        let stem = name.dropLast(3)
        guard let first = stem.first, first.isASCII, first.isLetter || first.isNumber else { return false }
        return stem.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func metaFolder(_ root: URL) -> URL { root.appendingPathComponent(metaFolderName, isDirectory: true) }
    private static func metaFile(_ root: URL) -> URL { metaFolder(root).appendingPathComponent("meta.json") }
    static func historyFolder(_ root: URL, file: String) -> URL {
        metaFolder(root).appendingPathComponent("history", isDirectory: true).appendingPathComponent(file, isDirectory: true)
    }

    /// The Markdown files in `root` (not hidden), the index first.
    static func fileNames(in root: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let notes = names.filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".md") && $0.lowercased() != indexName.lowercased() }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let index = names.first { $0.lowercased() == indexName.lowercased() }
        return (index.map { [$0] } ?? []) + notes
    }

    /// The file on disk that `name` means (the file system ignores case): its own spelling.
    static func existing(_ name: String, in root: URL) -> String? {
        fileNames(in: root).first { $0.lowercased() == name.lowercased() }
    }

    // MARK: Reading

    static func read(_ name: String, in root: URL) -> String? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func meta(in root: URL) -> Meta {
        guard let data = try? Data(contentsOf: metaFile(root)) else { return Meta() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Meta.self, from: data)) ?? Meta()
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func digest(_ text: String) -> String {
        // (Perf) Hex from a table: the same text as `String(format: "%02x")` per byte, without a format per byte.
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(text.utf8)) {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    static func overview(of root: URL) -> Overview {
        locked { unlockedOverview(of: root) }
    }

    private static func unlockedOverview(of root: URL) -> Overview {
        // (Perf) A note whose file and record are as the last overview of this folder found them is that overview's
        // note again: not read, parsed and hashed on every look at the memory.
        let key = root.standardizedFileURL.path
        var memo = overviewMemos[key] ?? OverviewMemo()
        let meta: Meta
        let metaStamp = FileStamp(metaFile(root))
        if let metaStamp, let kept = memo.meta, kept.stamp == metaStamp {
            meta = kept.meta
        } else {
            meta = Self.meta(in: root)
            memo.meta = metaStamp.map { (stamp: $0, meta: meta) }
        }
        let index = read(indexName, in: root)
        var notes: [Note] = []
        var keptNotes: [String: OverviewMemo.Kept] = [:]
        for name in fileNames(in: root) where name != indexName {
            let stamp = FileStamp(root.appendingPathComponent(name))
            let record = meta.files[name]
            if let stamp, let kept = memo.notes[name], kept.stamp == stamp, kept.record == record {
                notes.append(kept.note)
                keptNotes[name] = kept
                continue
            }
            guard let text = read(name, in: root) else { continue }
            let made = note(name, text: text, meta: record, root: root)
            notes.append(made)
            if let stamp { keptNotes[name] = OverviewMemo.Kept(stamp: stamp, record: record, note: made) }
        }
        memo.notes = keptNotes
        overviewMemos[key] = memo
        notes.sort { $0.at > $1.at }
        return Overview(index: index, indexLines: index.map(lineCount) ?? 0, indexBytes: index?.utf8.count ?? 0, notes: notes)
    }

    /// (Perf) A file as `stat` sees it: a save (Aere's are atomic: a new file), an edit in Finder or a change of its
    /// permissions changes it.
    private struct FileStamp: Equatable {
        var device: Int64
        var inode: UInt64
        var size: Int64
        var modified: Int
        var modifiedNanoseconds: Int
        var changed: Int
        var changedNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            modified = Int(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int(info.st_mtimespec.tv_nsec)
            changed = Int(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int(info.st_ctimespec.tv_nsec)
        }
    }

    /// (Perf) What the last overview of a folder read. Used under `lock` only.
    private struct OverviewMemo {
        struct Kept {
            var stamp: FileStamp
            var record: FileMeta?
            var note: Note
        }
        var meta: (stamp: FileStamp, meta: Meta)?
        var notes: [String: Kept] = [:]
    }

    nonisolated(unsafe) private static var overviewMemos: [String: OverviewMemo] = [:]

    private static func note(_ name: String, text: String, meta: FileMeta?, root: URL) -> Note {
        let front = frontMatter(text)
        let modified = (try? root.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        let signed = meta.flatMap { $0.digest == digest(text) ? $0 : nil }
        let rawDescription = front?.description ?? ""
        let description = rawDescription.isEmpty ? "" : previewDescription(rawDescription, body: body(of: text))
        return Note(file: name, name: front?.name ?? String(name.dropLast(3)), description: description,
                    isRule: meta?.isRule ?? false, bytes: text.utf8.count, by: signed?.by,
                    at: signed?.at ?? modified ?? Date.distantPast)
    }

    /// A note as the Memory section shows it (nil: no such file).
    static func note(_ name: String, in root: URL) -> (note: Note, text: String)? {
        locked {
            guard let file = existing(name, in: root), let text = read(file, in: root) else { return nil }
            return (note(file, text: text, meta: meta(in: root).files[file], root: root), text)
        }
    }

    static func lineCount(_ text: String) -> Int {
        let trimmed = text.hasSuffix("\n") ? String(text.dropLast()) : text
        return trimmed.isEmpty ? 0 : trimmed.components(separatedBy: "\n").count
    }

    // MARK: Front matter

    /// `---` / `name:` / `description:` (/ `type:` / `source:`) / `---` at the top of a note.
    static func frontMatter(_ raw: String) -> FrontMatter? {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return nil }
        let lines = text.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            value = withoutQuotes(value)
            if fields[key] == nil { fields[key] = value }
        }
        guard let name = fields["name"], !name.isEmpty, let description = fields["description"], !description.isEmpty else { return nil }
        return FrontMatter(name: name, description: description, type: fields["type"].flatMap { $0.isEmpty ? nil : $0 },
                           source: fields["source"].flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func withoutQuotes(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }

    /// (Play-test) A note's text after its front matter (the permission card shows what is saved, not the `---` block).
    static func withoutFrontMatter(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return raw }
        let lines = text.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return raw }
        return lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let frontMatterExample = "---\nname: Release flow\ndescription: How betas are released; read before release work\n---"

    /// The line the index gets for a note.
    /// (Review) Whether an index line is the one that links `file` (its first link; a description can't count).
    static func indexLine(_ line: String, links file: String) -> Bool {
        guard line.hasPrefix("- ["), let link = line.range(of: "](") else { return false }
        return line[link.upperBound...].hasPrefix(file + ")")
    }

    static func indexLine(file: String, front: FrontMatter) -> String {
        // (Review) Brackets in a name can't make the line point at another note.
        let name = front.name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "- [\(name)](\(file)): \(front.description)"
    }

    // MARK: Checks

    /// Why `text` can't be a note (nil: it can).
    static func noteProblem(_ text: String) -> String? {
        let bytes = text.utf8.count
        if bytes > maxNoteBytes {
            return "That note is \(bytes) bytes; a note is at most \(maxNoteBytes) (4 KB). Keep one subject per note and only "
                + "what a later chat needs: cut detail, or split it by subject."
        }
        guard let front = frontMatter(text) else {
            return "A note starts with front matter giving its name and a one-line description:\n\(frontMatterExample)"
        }
        if front.name.count > maxNameCharacters { return "The name is too long (at most \(maxNameCharacters) characters)." }
        if front.description.count > maxDescriptionCharacters {
            return "The description is too long (at most \(maxDescriptionCharacters) characters): one line saying when to read the note."
        }
        return nil
    }

    /// Why `text` can't be the index (nil: it can).
    static func indexProblem(_ text: String) -> String? {
        let lines = lineCount(text), bytes = text.utf8.count
        guard lines > maxIndexLines || bytes > maxIndexBytes else { return nil }
        return "That would make MEMORY.md \(lines) lines and \(kb(bytes)); it holds at most \(maxIndexLines) lines or "
            + "\(kb(maxIndexBytes)). Shorten it first: one short line per note, move detail into the notes, merge or drop "
            + "stale lines."
    }

    /// The nudge after a save that left the index near its cap.
    static func indexNudge(_ text: String) -> String? {
        let lines = lineCount(text), bytes = text.utf8.count
        guard lines >= nearIndexLines || bytes >= nearIndexBytes else { return nil }
        return "MEMORY.md is getting long (\(lines) of \(maxIndexLines) lines, \(kb(bytes)) of \(kb(maxIndexBytes))): shorten "
            + "it soon (one short line per note, merge or drop stale lines)."
    }

    static func kb(_ bytes: Int) -> String {
        bytes < 1_000 ? "\(bytes) bytes" : String(format: "%.1f KB", Double(bytes) / 1_000)
    }

    private static let secretPatterns: [NSRegularExpression] = [
        #"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{20,}"#,
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{30,}"#,
        #"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bAIza[0-9A-Za-z_\-]{35}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#,
        #"(?i)\b(?:password|passwd|pwd|api[_ -]?key|secret|access[_ -]?token|auth[_ -]?token|token)\s*[:=]\s*"#
            + #"(?=\S*[0-9])(?=\S*[A-Za-z])\S{12,}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Text that looks like a key, token or password.
    static func looksLikeSecret(_ text: String) -> Bool { secretCount(text) > 0 }

    /// How many key-, token- or password-looking runs `text` holds. (Review) A `str_replace` is checked on the whole
    /// result against the note before it, so a key split over two saves, or appended after an earlier "password", counts.
    static func secretCount(_ text: String) -> Int {
        let range = NSRange(text.startIndex..., in: text)
        return secretPatterns.reduce(0) { $0 + $1.numberOfMatches(in: text, range: range) }
    }

    static let secretRefusal = "That looks like a key, token or password. Memory never keeps secrets: leave it out (say "
        + "where the person keeps it instead, if that helps)."

    private static let relativeDate = try? NSRegularExpression(
        pattern: #"(?i)\b(yesterday|today|tomorrow|tonight|this (morning|afternoon|evening|week|month)|last (night|week|month)|next (week|month)|\d+ (days?|weeks?) ago)\b"#)

    /// The nudge after a save that dates things relative to today.
    static func dateNudge(_ text: String) -> String? {
        guard let relativeDate, relativeDate.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return nil }
        return "Write dates as dates (2026-12-17), not \"yesterday\" or \"last week\": a later chat can't tell when that was."
    }

    // MARK: Same subject

    private static let stopWords: Set<String> = ["a", "an", "the", "and", "or", "of", "for", "to", "in", "on", "with", "how",
                                                 "what", "when", "why", "is", "are", "be", "this", "that", "it", "its", "read",
                                                 "before", "about", "note", "notes", "project", "aere", "md"]

    static func words(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(parts.compactMap { word -> String? in
            guard !stopWords.contains(word) else { return nil }
            // "releases" and "release" are one subject.
            return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        })
    }

    static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// The existing note on the same subject as a note `file` with `front` (nil: none).
    static func sameSubject(as file: String, _ front: FrontMatter, in root: URL) -> (file: String, front: FrontMatter)? {
        let stem = words(String(file.dropLast(3)))
        let name = words(front.name), description = words(front.description)
        for other in fileNames(in: root) where other != indexName && other.lowercased() != file.lowercased() {
            guard let text = read(other, in: root), let theirs = frontMatter(text) else { continue }
            let theirStem = words(String(other.dropLast(3)))
            let theirName = words(theirs.name)
            if !stem.isEmpty, stem == theirStem { return (other, theirs) }
            if !name.isEmpty, name == theirName || similarity(name, theirName) >= 0.75 { return (other, theirs) }
            if description.count >= 3, similarity(description, words(theirs.description)) >= 0.8 { return (other, theirs) }
        }
        return nil
    }

    private static func sameSubjectRefusal(_ found: (file: String, front: FrontMatter)) -> ProjectMemoryRefusal {
        ProjectMemoryRefusal("A note on this subject already exists: /memories/\(found.file) (\"\(found.front.name)\": "
                             + "\(found.front.description)). Update it with str_replace (view it first) instead of adding "
                             + "another note; create a note only for a new subject.", other: found.front.name)
    }

    // MARK: Rules

    /// Text compared for a quote: lower case, one kind of quote mark, single spaces.
    static func normalizedQuote(_ text: String) -> String {
        var folded = text.lowercased()
        for (from, to) in [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\"")] {
            folded = folded.replacingOccurrences(of: from, with: to)
        }
        let collapsed = folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "\"' .,;:!?"))
    }

    /// Whether `quote` is the person's own words: part of a message they wrote in the project (`personTexts`,
    /// already `normalizedQuote`d).
    static func isPersonQuote(_ quote: String?, personTexts: [String]) -> Bool {
        guard let quote else { return false }
        let wanted = normalizedQuote(quote)
        guard wanted.count >= minQuoteCharacters else { return false }
        return personTexts.contains { $0.contains(wanted) }
    }

    static let ruleRefusal = "Only the person makes rules. A note with type: rule needs source: with the person's exact "
        + "words from their chats here (at least \(minQuoteCharacters) characters, as they wrote them), and the note's "
        + "text must be those words (at most a label like \"Rule: \" before them); otherwise save it as an ordinary "
        + "note, without type: rule."

    /// Why a save by `by` can't leave this note a rule (nil: it may). `wasRule`: the note is a rule now. `text`: the
    /// whole new note.
    /// (Review) Agents never change a rule (only the person does, in the Memory section), and a new rule's text must
    /// be the person's quote (`ruleBody`), so a quote can't vouch for other words.
    private static func ruleProblem(_ new: FrontMatter, text: String, wasRule: Bool, by: ProjectMemoryAuthor,
                                    personTexts: [String]) -> ProjectMemoryRefusal? {
        if by.isPerson { return nil }
        if wasRule {
            return ProjectMemoryRefusal("This note is the person's rule: only the person changes it. "
                                        + "Tell them what you think should change.")
        }
        guard new.isRule else { return nil }
        if by.isTidy { return ProjectMemoryRefusal("The tidy can't make a rule: leave rules to the person.") }
        guard isPersonQuote(new.source, personTexts: personTexts), ruleBody(withoutFrontMatter(text), isQuote: new.source ?? "") else {
            return ProjectMemoryRefusal(ruleRefusal)
        }
        return nil
    }

    /// Longest lead-in a rule's text may put before the person's quote ("Rule: ", "From the person: ").
    static let maxRuleLeadIn = 60
    /// (Review) The only lead-ins a rule may put before the quote: labels, never words ("Never review PRs. <quote>").
    static let ruleLeadIns: Set<String> = ["rule:", "rule -", "the person's rule:", "person's rule:", "from the person:",
                                           "rule from the person:", "the person said:", "the person:"]

    /// (Nightly SEC-G3) Whether a rule's text is the person's quote: the same words (normalized as the quote is), or
    /// the quote after a short lead-in. Holding the quote isn't enough: other words around a lifted snippet would be
    /// shown as the person's rule.
    static func ruleBody(_ body: String, isQuote quote: String) -> Bool {
        let body = normalizedQuote(body), wanted = normalizedQuote(quote)
        guard !wanted.isEmpty else { return false }
        if body == wanted { return true }
        guard body.hasSuffix(wanted), body.count - wanted.count <= maxRuleLeadIn else { return false }
        let lead = String(body.dropLast(wanted.count)).trimmingCharacters(in: .whitespaces)
        return ruleLeadIns.contains(lead)
    }

    // MARK: Changing

    /// Creates a note, or the index if there is none. A new note gets its index line.
    static func create(_ name: String, text raw: String, by: ProjectMemoryAuthor, in root: URL,
                       personTexts: [String] = [], now: Date = Date()) -> Result<Saved, ProjectMemoryRefusal> {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        return locked {
            if let found = existing(name, in: root) {
                return .failure(ProjectMemoryRefusal("/memories/\(found) already exists. Update it with str_replace (view it "
                                                     + "first); create is only for a new subject."))
            }
            if looksLikeSecret(text) { return .failure(ProjectMemoryRefusal(secretRefusal)) }
            var meta = Self.meta(in: root)
            if name == indexName {
                if let problem = indexProblem(text) { return .failure(ProjectMemoryRefusal(problem)) }
                do { try write(text, to: name, in: root) } catch { return .failure(writeRefusal(error)) }
                sign(name, text: text, by: by, isRule: false, meta: &meta, now: now)
                saveMeta(meta, in: root)
                return .success(Saved(file: name, warnings: [indexNudge(text), dateNudge(text)].compactMap { $0 }))
            }
            if let problem = noteProblem(text) { return .failure(ProjectMemoryRefusal(problem)) }
            guard let front = frontMatter(text) else { return .failure(ProjectMemoryRefusal(noteProblem("") ?? "")) }
            if let refusal = ruleProblem(front, text: text, wasRule: false, by: by, personTexts: personTexts) { return .failure(refusal) }
            if let found = sameSubject(as: name, front, in: root) { return .failure(sameSubjectRefusal(found)) }
            if fileNames(in: root).filter({ $0 != indexName }).count >= maxNotes {
                return .failure(ProjectMemoryRefusal("The memory already holds \(maxNotes) notes, the most. Merge related "
                                                     + "notes or delete stale ones first."))
            }
            // The index gets the note's line (unless it already names the file).
            let index = read(indexName, in: root) ?? "# Project memory\n"
            var newIndex: String?
            if !index.components(separatedBy: "\n").contains(where: { indexLine($0, links: name) }) {
                let joined = (index.isEmpty || index.hasSuffix("\n") ? index : index + "\n") + indexLine(file: name, front: front) + "\n"
                if let problem = indexProblem(joined) {
                    return .failure(ProjectMemoryRefusal("MEMORY.md is full, so the note wasn't saved. " + problem))
                }
                newIndex = joined
            }
            do {
                try write(text, to: name, in: root)
                if let newIndex {
                    do {
                        try write(newIndex, to: indexName, in: root)
                    } catch {
                        // (Review) Nothing saved means nothing saved: the note goes again.
                        try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
                        throw error
                    }
                }
            } catch { return .failure(writeRefusal(error)) }
            sign(name, text: text, by: by, isRule: front.isRule, meta: &meta, now: now)
            if let newIndex { sign(indexName, text: newIndex, by: by, isRule: false, meta: &meta, now: now) }
            saveMeta(meta, in: root)
            let warnings = [newIndex.flatMap(indexNudge), dateNudge(text)].compactMap { $0 }
            return .success(Saved(file: name, warnings: warnings, indexChanged: newIndex != nil))
        }
    }

    /// Replaces `old` (exactly once in the file as it is now) with `new`.
    static func replace(_ name: String, old: String, new: String, by: ProjectMemoryAuthor, in root: URL,
                        personTexts: [String] = [], now: Date = Date()) -> Result<Saved, ProjectMemoryRefusal> {
        let old = old.replacingOccurrences(of: "\r\n", with: "\n"), new = new.replacingOccurrences(of: "\r\n", with: "\n")
        return locked {
            guard let file = existing(name, in: root), let current = read(file, in: root) else {
                return .failure(ProjectMemoryRefusal("There's no /memories/\(name). view /memories lists the notes; create makes a new one."))
            }
            guard !old.isEmpty else { return .failure(ProjectMemoryRefusal("str_replace needs old_str: the exact text to replace.")) }
            let count = current.components(separatedBy: old).count - 1
            if count == 0 {
                return .failure(ProjectMemoryRefusal("old_str isn't in /memories/\(file) (it may have changed since you read it). "
                                                     + "Its text now:\n" + current))
            }
            if count > 1 {
                return .failure(ProjectMemoryRefusal("old_str appears \(count) times in /memories/\(file): include more of the "
                                                     + "text around it so it appears once."))
            }
            guard let range = current.range(of: old) else { return .failure(ProjectMemoryRefusal("old_str wasn't found.")) }
            let text = current.replacingCharacters(in: range, with: new)
            if text == current { return .success(Saved(file: file)) }
            if looksLikeSecret(new) || secretCount(text) > secretCount(current) { return .failure(ProjectMemoryRefusal(secretRefusal)) }
            var meta = Self.meta(in: root)
            if file == indexName {
                if let problem = indexProblem(text) { return .failure(ProjectMemoryRefusal(problem)) }
                // (Review) A rule's line stays in the index: only the person changes or removes a rule.
                if !by.isPerson {
                    let before = current.components(separatedBy: "\n"), after = text.components(separatedBy: "\n")
                    for (ruleFile, entry) in meta.files where entry.isRule
                        && before.contains(where: { indexLine($0, links: ruleFile) })
                        && !after.contains(where: { indexLine($0, links: ruleFile) }) {
                        return .failure(ProjectMemoryRefusal("That edit drops the index line of /memories/\(ruleFile), the "
                                                             + "person's rule: only the person changes or removes a rule."))
                    }
                }
                do {
                    try keepVersion(of: file, text: current, by: meta.files[file]?.by, in: root, now: now)
                    try write(text, to: file, in: root)
                } catch { return .failure(writeRefusal(error)) }
                sign(file, text: text, by: by, isRule: false, meta: &meta, now: now)
                saveMeta(meta, in: root)
                return .success(Saved(file: file, warnings: [indexNudge(text), dateNudge(new)].compactMap { $0 }))
            }
            if let problem = noteProblem(text) { return .failure(ProjectMemoryRefusal(problem)) }
            guard let front = frontMatter(text) else { return .failure(ProjectMemoryRefusal(noteProblem("") ?? "")) }
            let oldFront = frontMatter(current)
            let signed = meta.files[file].flatMap { $0.digest == digest(current) ? $0 : nil }
            // (Review) A rule stays the person's even after they edited it in Finder (its digest no longer matches).
            let wasRule = meta.files[file]?.isRule ?? false
            if let refusal = ruleProblem(front, text: text, wasRule: wasRule, by: by, personTexts: personTexts) { return .failure(refusal) }
            if oldFront?.name != front.name || oldFront?.description != front.description,
               let found = sameSubject(as: file, front, in: root) {
                return .failure(sameSubjectRefusal(found))
            }
            // The index line Aere wrote for it follows a new name or description.
            var newIndex: String?
            if let oldFront, oldFront != front, let index = read(indexName, in: root) {
                let was = indexLine(file: file, front: oldFront), will = indexLine(file: file, front: front)
                if was != will, index.components(separatedBy: "\n").contains(was) {
                    let updated = index.components(separatedBy: "\n").map { $0 == was ? will : $0 }.joined(separator: "\n")
                    if indexProblem(updated) == nil { newIndex = updated }
                }
            }
            do {
                try keepVersion(of: file, text: current, by: signed?.by, in: root, now: now)
                try write(text, to: file, in: root)
                if let newIndex {
                    do {
                        try write(newIndex, to: indexName, in: root)
                    } catch {
                        // (Review) Nothing saved means nothing saved: the note goes back as it was.
                        try? write(current, to: file, in: root)
                        throw error
                    }
                }
            } catch { return .failure(writeRefusal(error)) }
            sign(file, text: text, by: by, isRule: front.isRule && (by.isPerson || isPersonQuote(front.source, personTexts: personTexts)),
                 meta: &meta, now: now)
            if let newIndex { sign(indexName, text: newIndex, by: by, isRule: false, meta: &meta, now: now) }
            saveMeta(meta, in: root)
            return .success(Saved(file: file, warnings: [dateNudge(new)].compactMap { $0 }, indexChanged: newIndex != nil))
        }
    }

    /// Deletes a note (a copy is kept for Undo) and its index lines. The index itself can't be deleted.
    static func delete(_ name: String, by: ProjectMemoryAuthor, in root: URL, now: Date = Date()) -> Result<Saved, ProjectMemoryRefusal> {
        locked {
            guard let file = existing(name, in: root), let current = read(file, in: root) else {
                return .failure(ProjectMemoryRefusal("There's no /memories/\(name). view /memories lists the notes."))
            }
            if file == indexName {
                return .failure(ProjectMemoryRefusal("MEMORY.md can't be deleted: shorten it with str_replace."))
            }
            var meta = Self.meta(in: root)
            let signed = meta.files[file].flatMap { $0.digest == digest(current) ? $0 : nil }
            if meta.files[file]?.isRule == true, !by.isPerson {
                return .failure(ProjectMemoryRefusal("/memories/\(file) is the person's rule: only the person can remove it."))
            }
            var newIndex: String?
            if let index = read(indexName, in: root) {
                let lines = index.components(separatedBy: "\n")
                let kept = lines.filter { !indexLine($0, links: file) }
                if kept.count != lines.count { newIndex = kept.joined(separator: "\n") }
            }
            // (Review) The index first, then the note: a failure part way leaves both as they were.
            let oldIndex = read(indexName, in: root)
            do {
                try keepVersion(of: file, text: current, by: signed?.by, in: root, now: now)
                if let newIndex {
                    try keepVersion(of: indexName, text: oldIndex ?? "", by: meta.files[indexName]?.by, in: root, now: now)
                    try write(newIndex, to: indexName, in: root)
                }
                do {
                    try FileManager.default.removeItem(at: root.appendingPathComponent(file))
                } catch {
                    if newIndex != nil, let oldIndex { try? write(oldIndex, to: indexName, in: root) }
                    throw error
                }
            } catch { return .failure(writeRefusal(error)) }
            meta.files[file] = nil
            if let newIndex { sign(indexName, text: newIndex, by: by, isRule: false, meta: &meta, now: now) }
            saveMeta(meta, in: root)
            return .success(Saved(file: file, indexChanged: newIndex != nil))
        }
    }

    static let changedMeanwhile = ProjectMemoryRefusal("This note was changed meanwhile. Save again to put yours in its place.")

    /// (The person, in the Memory section) Writes a whole note or the index as given: the person's edit. A note keeps
    /// its own rules (front matter, size, no secrets); the index its caps. `seen`: the text it takes the place of, as the person
    /// has it: it isn't written over another one. Nil: whatever is there.
    static func write(_ name: String, text raw: String, asRule: Bool? = nil, over seen: String? = nil, in root: URL, now: Date = Date()) -> Result<Saved, ProjectMemoryRefusal> {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        return locked {
            if looksLikeSecret(text) { return .failure(ProjectMemoryRefusal(secretRefusal)) }
            let file = existing(name, in: root) ?? name
            let current = read(file, in: root)
            if let seen, let current, current != seen { return .failure(changedMeanwhile) }
            var meta = Self.meta(in: root)
            if file == indexName {
                if let problem = indexProblem(text) { return .failure(ProjectMemoryRefusal(problem)) }
            } else if let problem = noteProblem(text) {
                return .failure(ProjectMemoryRefusal(problem))
            }
            let signed = current.flatMap { text in meta.files[file].flatMap { $0.digest == digest(text) ? $0 : nil } }
            // (Review) A rule edited in Finder is still the person's rule.
            let isRule = file != indexName && (asRule ?? meta.files[file]?.isRule ?? false)
            // (Part 2) A note's index line follows its name and description, and a note without one gets it.
            var newIndex: String?
            if file != indexName, let front = frontMatter(text) {
                newIndex = indexFollowing(file, from: current.flatMap(frontMatter), to: front, in: root)
            }
            do {
                if let current { try keepVersion(of: file, text: current, by: signed?.by, in: root, now: now) }
                try write(text, to: file, in: root)
                if let newIndex { try write(newIndex, to: indexName, in: root) }
            } catch { return .failure(writeRefusal(error)) }
            sign(file, text: text, by: .person, isRule: isRule, meta: &meta, now: now)
            if let newIndex { sign(indexName, text: newIndex, by: .person, isRule: false, meta: &meta, now: now) }
            saveMeta(meta, in: root)
            return .success(Saved(file: file, indexChanged: newIndex != nil))
        }
    }

    /// The index as it should be after note `file` went from `old` to `new` front matter: Aere's line for it follows,
    /// or one is added when the index names it nowhere (nil: no change, or the index has no room).
    private static func indexFollowing(_ file: String, from old: FrontMatter?, to new: FrontMatter, in root: URL) -> String? {
        let index = read(indexName, in: root) ?? "# Project memory\n"
        var lines = index.components(separatedBy: "\n")
        let line = indexLine(file: file, front: new)
        if let old, let at = lines.firstIndex(of: indexLine(file: file, front: old)) {
            guard lines[at] != line else { return nil }
            lines[at] = line
        } else if !lines.contains(where: { indexLine($0, links: file) }) {
            if lines.last == "" { lines.removeLast() }
            lines += [line, ""]
        } else {
            return nil
        }
        let updated = lines.joined(separator: "\n")
        return indexProblem(updated) == nil ? updated : nil
    }

    /// Puts back an earlier version (`url`, from `versions`) of note `file` as the person's save: what is there now is
    /// kept as a version in turn, and the note gets its index line again if it lost it.
    static func restore(_ file: String, from url: URL, in root: URL, now: Date = Date()) -> Result<Saved, ProjectMemoryRefusal> {
        guard url.deletingLastPathComponent().standardizedFileURL == historyFolder(root, file: file).standardizedFileURL,
              let data = try? Data(contentsOf: url) else {
            return .failure(ProjectMemoryRefusal("That version isn't there any more."))
        }
        return write(file, text: String(decoding: data, as: UTF8.self), in: root, now: now)
    }

    /// What a note starts with, without Markdown marks: its line in the index when nobody wrote one.
    static func startLine(of text: String, limit: Int = maxDescriptionCharacters) -> String {
        let line = AgentMessageReply.firstPlainLine(text)
        return AgentAttentionCaption.singleLine(line, limit: limit)
    }

    /// One-line plain preview for a note's front-matter `description` using its `body` context.
    /// Descriptions already derived from `body` via `startLine(of:)` (including literal fenced-code lines such as
    /// `+ added line` or `# shell comment`) stay intact; custom Markdown in `description` is normalized once.
    static func previewDescription(_ description: String, body: String) -> String {
        guard !description.isEmpty else { return "" }
        guard mayContainMarkdown(description) else { return description }
        if isStartLine(description, of: body) { return description }
        let stripped = AgentMessageReply.stripMarkdown(description)
        let line = stripped.isEmpty ? description : stripped
        return AgentAttentionCaption.singleLine(line, limit: maxDescriptionCharacters)
    }

    private static func mayContainMarkdown(_ text: String) -> Bool {
        for ch in text {
            if ch == "*" || ch == "`" || ch == "_" || ch == "~" || ch == "[" || ch == "]"
                || ch == "#" || ch == ">" || ch == "-" || ch == "+" || ch == "|" || ch == "\\"
                || ch == "\n" || ch == "\r" {
                return true
            }
        }
        let trimmed = text.drop(while: { $0 == " " || $0 == "\t" })
        let digits = trimmed.prefix(while: \.isNumber)
        if !digits.isEmpty, let next = trimmed.dropFirst(digits.count).first, next == "." || next == ")" {
            return true
        }
        return false
    }

    /// Whether a note's line in the index is only what its text starts with: nobody wrote one.
    static func isStartLine(_ line: String, of body: String) -> Bool {
        let start = startLine(of: body)
        // (`frontMatter` reads it without the quotes around it.)
        return line == start || line == withoutQuotes(start)
    }

    /// A note's text after its front matter.
    static func body(of raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return text }
        var lines = text.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return text }
        lines.removeFirst(end + 1)
        return lines.joined(separator: "\n")
    }

    /// A note's text with this name, description and rule mark, keeping any other front matter of `old` (an agent's
    /// `source:` for a rule).
    static func compose(name: String, description: String, isRule: Bool, body: String, keeping old: String? = nil) -> String {
        var extra: [String] = []
        if let old = old?.replacingOccurrences(of: "\r\n", with: "\n"), old.hasPrefix("---\n") {
            let lines = old.components(separatedBy: "\n")
            if let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                for line in lines[1..<end] {
                    let key = line.split(separator: ":", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
                    if !["name", "description", "type"].contains(key), !line.trimmingCharacters(in: .whitespaces).isEmpty { extra.append(line) }
                }
            }
        }
        let flat = { (text: String) in text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        var head = ["---", "name: \(flat(name))", "description: \(flat(description))"]
        if isRule { head.append("type: rule") }
        head += extra + ["---"]
        let text = body.hasSuffix("\n") || body.isEmpty ? body : body + "\n"
        return head.joined(separator: "\n") + "\n" + text
    }

    /// A free file name for a note called `name`: "release-flow.md", "release-flow-2.md"…
    static func fileName(for name: String, in root: URL) -> String {
        let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var stem = String(words.joined(separator: "-").prefix(maxFileNameCharacters - 8))
        while stem.hasSuffix("-") { stem.removeLast() }
        if stem.isEmpty { stem = "note" }
        var candidate = stem + ".md", number = 2
        while existing(candidate, in: root) != nil || candidate.lowercased() == indexName.lowercased() {
            candidate = "\(stem)-\(number).md"
            number += 1
        }
        return candidate
    }

    /// Earlier versions of a note, newest first.
    static func versions(of name: String, in root: URL) -> [Version] {
        locked {
            let folder = historyFolder(root, file: name)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "md" }.compactMap(version).sorted { $0.at > $1.at }
        }
    }

    private static func version(_ url: URL) -> Version? {
        // "<stamp>~<who>.md"
        let base = url.deletingPathExtension().lastPathComponent
        let parts = base.components(separatedBy: "~")
        guard parts.count >= 2, let at = stampFormatter.date(from: parts[0]) else { return nil }
        return Version(url: url, at: at, by: parts.dropFirst().joined(separator: "~"))
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return formatter
    }()

    // MARK: Files

    private static func writeRefusal(_ error: Error) -> ProjectMemoryRefusal {
        ProjectMemoryRefusal("Aere couldn't save the memory (\(error.localizedDescription)). Nothing changed.")
    }

    static func prepare(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    private static func write(_ text: String, to name: String, in root: URL) throws {
        try prepare(root)
        let file = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static func sign(_ name: String, text: String, by: ProjectMemoryAuthor, isRule: Bool, meta: inout Meta, now: Date) {
        let old = meta.files[name]
        meta.files[name] = FileMeta(by: by, at: now, createdBy: old?.createdBy ?? by, createdAt: old?.createdAt ?? now,
                                    isRule: isRule, digest: digest(text))
    }

    private static func saveMeta(_ meta: Meta, in root: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(meta) else { return }
        let folder = metaFolder(root)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: metaFile(root), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metaFile(root).path)
    }

    /// Keeps `text` (what a save replaces) as an earlier version, and only the newest `keptVersions`.
    private static func keepVersion(of name: String, text: String, by: ProjectMemoryAuthor?, in root: URL, now: Date) throws {
        let folder = historyFolder(root, file: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let who = (by?.label ?? "outside Aere").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "~", with: "-")
        // (Review) Always after the newest kept copy, so two saves in one millisecond still come back in order.
        var at = now
        let kept = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap(version)
        // Stamps keep milliseconds, so anything within one of the newest would share (or overwrite) its file name.
        if let latest = kept.map(\.at).max(), at < latest.addingTimeInterval(0.001) { at = latest.addingTimeInterval(0.0015) }
        let url = folder.appendingPathComponent("\(stampFormatter.string(from: at))~\(who).md")
        try Data(text.utf8).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap(version).sorted { $0.at > $1.at }
        for old in files.dropFirst(keptVersions) { try? FileManager.default.removeItem(at: old.url) }
    }

    /// A project's memory is gone (the project was deleted, or the person forgot it).
    static func removeAll(at root: URL) {
        locked {
            _ = try? FileManager.default.removeItem(at: root)
            overviewMemos[root.standardizedFileURL.path] = nil
        }
    }
}
