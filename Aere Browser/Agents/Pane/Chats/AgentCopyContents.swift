//
//  AgentCopyContents.swift
//  Aere Browser
//
//  (Managing things, part 5; review) What is in a saved copy and nowhere else, as git tells it. "Everything in it is committed" is
//  said only when every check proved it, the same ones the launch sweep makes before it removes a copy
//  (`AgentWorktrees.sweepLeftoverCopies`): a worktree of a project that is still there, on a branch, nothing half-done, no file
//  uncommitted. Files git ignores count too: they are in no commit. A check that failed or took too long means "can't tell".
//  Two answers are equal only when nothing in the copy changed between them, the contents of each file included (`mark`).
//

import Foundation

struct AgentCopyContents: Equatable, Sendable {
    /// Every check answered. false: there may be more in it than the rest of this says.
    var isKnown = false
    /// Files with changes that aren't committed.
    var files = 0
    /// git listed more than Aere reads: there are more than `files`.
    var hasMoreFiles = false
    /// What git ignores in it (a whole folder counts as one), by name.
    var ignored: [String] = []
    /// It is a git project of its own (or has one inside): its commits, branches and stashes aren't in the person's project.
    var isOwnProject = false
    /// On no branch, or in the middle of a merge or rebase: commits made in it may be on no branch of the project.
    var isOffBranch = false
    /// git said which files aren't committed (false: `files` means nothing).
    var isListed = false
    /// The branch it is on (nil: none, or a merge or rebase isn't finished).
    var branch: String?
    /// What git said, with each uncommitted file's size and time of change, to notice a change while the person was asked.
    var mark = ""

    static let unknown = AgentCopyContents()

    /// Nothing is only in this folder.
    var isSafe: Bool { isKnown && files == 0 && ignored.isEmpty && !isOwnProject && !isOffBranch }

    /// The number of files says what would be gone with it: no commits that are nowhere else, nothing Aere couldn't read.
    /// (Files git ignores go with any copy.)
    var isOnlyFiles: Bool { isKnown && !hasMoreFiles && !isOwnProject && !isOffBranch }

    /// Why a copy stays whatever the person says about its files, after "it" (nil: nothing but files is in it).
    var keptBecause: String? {
        if !isListed { return "can't be read by git" }
        if isOwnProject { return "has a git project of its own in it" }
        if isOffBranch { return "isn't on a branch, or a merge or rebase in it isn't finished" }
        return isOnlyFiles ? nil : "holds more than Aere can check"
    }

    // MARK: Words

    var filesCount: String { hasMoreFiles ? "More than \(files) files" : files == 1 ? "1 file" : "\(files) files" }

    /// For the copy's row.
    var line: String {
        var parts: [String] = []
        if files > 0 { parts.append("\(filesCount) not committed") }
        if isOwnProject { parts.append("Has a git project of its own") }
        if isOffBranch { parts.append("Not on a branch") }
        if !isKnown { parts.append("Aere can’t tell what is only in this folder") }
        if isKnown, parts.isEmpty { parts.append(ignored.isEmpty ? "Everything is committed" : "Everything is committed except files git ignores") }
        return parts.joined(separator: " · ")
    }

    /// For the question before it is removed: what is nowhere else.
    var sentences: String {
        guard !isSafe else { return "Everything in it is committed." }
        var parts: [String] = []
        if files > 0 { parts.append("\(filesCount) in it \(files == 1 && !hasMoreFiles ? "isn’t committed and is" : "aren’t committed and are") nowhere else.") }
        if isOwnProject { parts.append("It has a git project of its own: the commits, branches and stashes in it may be nowhere else.") }
        if isOffBranch { parts.append("It isn’t on a branch, or a merge or rebase in it isn’t finished: commits made in it may be nowhere else.") }
        if !ignored.isEmpty {
            let names = ignored.prefix(3).joined(separator: ", ") + (ignored.count > 3 ? " and more" : "")
            parts.append("It has files git ignores (\(names)), which are in no commit.")
        }
        if !isKnown { parts.append("Aere can’t tell \(parts.isEmpty ? "what" : "what else") is only in this folder, so look inside first.") }
        return parts.joined(separator: " ")
    }

    // MARK: Asking git

    /// This much of a list of files is read (tens of thousands of changed files).
    nonisolated private static var readLimit: Int { testReadLimit ?? 8 * 1_048_576 }
    /// (Tests) A smaller limit.
    nonisolated(unsafe) static var testReadLimit: Int?
    /// A project with more files than fit in this isn't looked through (about 300 000).
    nonisolated private static let indexLimit = 32 * 1_048_576

    /// The paths in `git status --porcelain=v2 -z`: every line names its path last, after a fixed number of words.
    nonisolated private static func changedPaths(_ status: String) -> [String] {
        var paths: [String] = []
        var isOldName = false
        for line in status.split(separator: "\0") {
            // (A renamed file's old name comes by itself after it.)
            if isOldName { isOldName = false; continue }
            // (About the project, not a file: "# stash 2", with the setting `status.showStash`.)
            if line.first == "#" { continue }
            let words = switch line.first {
            case "1": 8
            case "2": 9
            case "u": 10
            default: 1
            }
            isOldName = line.first == "2"
            guard let path = line.split(separator: " ", maxSplits: words, omittingEmptySubsequences: false).dropFirst(words).first else { continue }
            paths.append(String(path))
        }
        return paths
    }

    /// The size, kind and time of change of a file ("-": it isn't there).
    nonisolated static func stamp(_ file: URL) -> String {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return "-" }
        return "\(info.st_mode):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    @concurrent
    nonisolated static func check(_ copy: URL) async -> AgentCopyContents {
        func git(_ arguments: [String], limit: Int = 65_536) async -> String? {
            try? await AgentWorktrees.git(arguments, in: copy, includeErrors: false, limit: limit)
        }
        let fm = FileManager.default
        var found = AgentCopyContents()
        var isDirectory: ObjCBool = false
        // Without a `.git` of its own git answers for whatever project is around it (a home folder can be one).
        guard fm.fileExists(atPath: copy.appendingPathComponent(".git").path, isDirectory: &isDirectory) else { return found }
        found.isOwnProject = isDirectory.boolValue
        found.isKnown = true

        // (A whole new folder is one line in the normal listing: every file is asked for.)
        if let run = try? await AgentWorktrees.gitRun(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=none"],
                                                      in: copy, includeErrors: false, limit: readLimit) {
            let status = run.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let paths = changedPaths(status)
            found.isListed = true
            found.files = paths.count
            // (Review) What git wrote, not the text it became.
            found.hasMoreFiles = run.bytes > readLimit
            // git never looks into a project inside the project: it lists the folder.
            if paths.contains(where: { $0.hasSuffix("/") }) { found.isOwnProject = true }
            // (A stash made elsewhere in the project is no change here.)
            found.mark = status.split(separator: "\0").filter { !$0.hasPrefix("# ") }.joined(separator: "\0") + "\n" + paths.map { stamp(copy.appendingPathComponent($0)) }.joined(separator: " ")
        } else {
            found.isKnown = false
        }
        if let ignored = await git(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory"], limit: readLimit) {
            found.ignored = ignored.split(whereSeparator: \.isNewline).map { line in
                AgentWorktrees.plainLine(line.hasSuffix("/") ? String(line.dropLast()) : String(line))
            }
            found.mark += "\n" + ignored
        } else {
            found.isKnown = false
        }
        // (Review) A project inside that was committed is a pointer to one of its commits: git calls the copy clean, and the
        // commits themselves are only in there.
        if let index = await git(["ls-files", "--stage", "-z"], limit: indexLimit), index.utf8.count < indexLimit {
            for entry in index.split(separator: "\0") where entry.hasPrefix("160000 ") {
                let path = entry.drop { $0 != "\t" }.dropFirst()
                let folder = copy.appendingPathComponent(String(path))
                if fm.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                    found.isOwnProject = true
                } else if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == false {
                    found.isKnown = false  // (git doesn't look at files there)
                }
                // (An empty folder: a submodule nobody fetched here.)
                found.mark += "\n\(entry)"
            }
        } else {
            found.isKnown = false
        }
        let branch = await AgentWorktrees.branch(of: copy)
        found.isOffBranch = branch == nil
        found.branch = branch
        let head = await git(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
        found.mark += "\n\(branch ?? "")\n\(head ?? "")"
        guard head != nil,
              let gitFolder = await git(["rev-parse", "--path-format=absolute", "--git-dir"]), gitFolder.hasPrefix("/"),
              let common = await git(["rev-parse", "--path-format=absolute", "--git-common-dir"]), common.hasPrefix("/") else {
            found.isKnown = false
            return found
        }
        let own = URL(fileURLWithPath: gitFolder, isDirectory: true)
        // The project's git folder is inside the copy: it goes with it, whatever the copy's `.git` file looks like.
        let inside = copy.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        if (URL(fileURLWithPath: common, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path + "/").hasPrefix(inside) {
            found.isOwnProject = true
        }
        // Commits made in a submodule of a worktree are only in the worktree's own git folder.
        if fm.fileExists(atPath: own.appendingPathComponent("modules").path) { found.isKnown = false }
        return found
    }
}
