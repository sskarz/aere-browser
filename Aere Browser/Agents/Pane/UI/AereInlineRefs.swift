//
//  AereInlineRefs.swift
//  Aere Browser
//
//  The threads and GitHub pull requests that an agent's words name ("[Fix export](thread:t3)", "t3", "PR 157"). Pure: the Mac draws
//  them with `AgentPaneInlineLinks`, the iPhone app with `PhoneRefs` (it compiles this same file).
//

import Foundation

nonisolated enum AereInlineRefs {
    struct Repo: Hashable, Sendable {
        var owner: String
        var name: String
        var slug: String { "\(owner)/\(name)" }
    }

    struct Pull: Hashable, Sendable {
        var repo: Repo
        var number: Int
        var key: String { "\(repo.slug.lowercased())#\(number)" }
        var url: URL { URL(string: "https://github.com/\(repo.owner)/\(repo.name)/pull/\(number)")! }
    }

    enum Found: Equatable {
        /// A pull request by its address.
        case pullLink(Pull)
        /// "PR 157" / "PR #157" / "pull request 157": a PR of the chat's repository.
        case pullNumber(Int)
        /// "#157": a PR only once GitHub says so.
        case hashNumber(Int)
        /// "t3".
        case thread(String)
        /// "a23".
        case artifact(String)
    }

    struct Match: Equatable {
        var range: NSRange
        var found: Found
    }

    /// The scheme of a thread link Aere draws ("aere-thread:<thread key>").
    static let threadScheme = "aere-thread"
    /// The scheme of an artifact handle link Aere draws ("aere-artifact-ref:a23"),
    /// distinct from `aere-artifact://kit/...` web asset URLs so there is zero scheme collision.
    static let artifactScheme = "aere-artifact-ref"

    private static let pullLink = try! NSRegularExpression(
        pattern: #"https?://(?:www\.)?github\.com/([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100})/pull/(\d{1,7})(?:/[A-Za-z0-9/_-]*)?(?:[?#][^\s)\]]*)?"#)
    private static let pullWords = try! NSRegularExpression(
        pattern: #"(?<![\w#/])(?:PRs?|[Pp]ull [Rr]equest)\s?#?(\d{1,7})\b"#)
    private static let hash = try! NSRegularExpression(pattern: #"(?<![\w#/&])#(\d{1,7})\b(?![-/]\w)"#)
    private static let plainURL = try! NSRegularExpression(pattern: #"(?i)\b(?:https?|ftp|file)://[^\s<>\)\]\"]+"#)
    private static let threadID = try! NSRegularExpression(pattern: #"(?<![\w#/.@=&?-])t(\d{1,4})\b(?![.\-/@=]\w|/|@)"#)
    private static let artifactID: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![\w#/.@=&?-])#?a([0-9]{1,4})\b(?![.\-/@=]\w|/|@)"#)

    /// "t3" when the project's thread t3 sent the message ("thread t3").
    static func threadLabel(from: String?) -> String? {
        guard let from, from.hasPrefix("thread t"), case let number = from.dropFirst("thread t".count), !number.isEmpty,
              number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return "t" + number
    }

    private static func isShortID(_ id: String, prefix: Character) -> Bool {
        let digits = id.dropFirst()
        return id.first == prefix && digits.count >= 1 && digits.count <= 4
            && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func shortID(inLink link: URL, prefix: Character, schemes: [String]) -> String? {
        let scheme = link.scheme?.lowercased()
        let rest: String
        if let scheme, schemes.contains(scheme) {
            rest = String(link.absoluteString.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if scheme == nil, let fragment = link.fragment, link.path.isEmpty {
            rest = fragment
        } else {
            return nil
        }
        let id = rest.lowercased()
        return isShortID(id, prefix: prefix) ? id : nil
    }

    /// The thread id a link's address names ("thread:t3", "aere-thread:t3", "#t3"), nil for any other address.
    static func threadID(inLink link: URL) -> String? {
        shortID(inLink: link, prefix: "t", schemes: ["thread", threadScheme])
    }

    /// The artifact handle a link's address names ("artifact:a23", "aere-artifact-ref:a23", "#a23"), nil for any other address.
    static func artifactID(inLink link: URL) -> String? {
        shortID(inLink: link, prefix: "a", schemes: ["artifact", artifactScheme])
    }

    /// The address of an artifact handle link ("aere-artifact-ref:a23"); `artifactRef(inPress:)` reads it.
    static func address(ofArtifact handle: String) -> URL? {
        let id = handle.lowercased()
        guard isShortID(id, prefix: "a") else { return nil }
        return URL(string: "\(artifactScheme):\(id)")
    }

    /// The artifact handle in a link that `address(ofArtifact:)` made.
    static func artifactRef(inPress url: URL) -> String? {
        guard url.scheme?.lowercased() == artifactScheme else { return nil }
        return artifactID(inLink: url)
    }

    /// Returns the display title for a thread pill: never cryptic bare `"t78"`, always the thread's real title
    /// when the link text is empty or only repeats the thread id.
    static func displayTitle(forWords words: String, threadTitle: String, threadID: String) -> String {
        let trimmedWords = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return trimmedWords.isEmpty ? threadID : trimmedWords }
        if trimmedWords.isEmpty || trimmedWords.caseInsensitiveCompare(threadID) == .orderedSame {
            return trimmedTitle
        }
        return trimmedWords
    }

    // MARK: Files

    /// The scheme of a file's link as Aere draws it. Not "file": nothing in macOS opens this one by itself.
    static let fileScheme = "aere-file"

    /// The file a link's address names: "/Users/me/a b.md", "~/a.md" or "file:///Users/me/a.md", without the line agents put behind it
    /// (":12", ":12:3", ":12-20", "#L12"). Nil for any other address. Only the words are looked at, never the disk.
    static func filePath(inLink link: URL) -> String? {
        var text = link.absoluteString
        if link.scheme?.lowercased() == "file" {
            guard ["", "localhost"].contains(link.host()?.lowercased() ?? "") else { return nil }
            text = String(text.dropFirst("file:".count))
            if text.hasPrefix("//") { text = String(text.dropFirst(2).drop { $0 != "/" }) }
        } else if link.scheme != nil {
            return nil
        }
        guard text.hasPrefix("/") && !text.hasPrefix("//") || text.hasPrefix("~/") else { return nil }
        if let mark = text.firstIndex(where: { "#?".contains($0) }) { text = String(text[..<mark]) }
        guard var path = text.removingPercentEncoding, !path.contains(where: \.isNewline), !path.contains("\0") else { return nil }
        if let line = path.range(of: #"(:\d{1,7}){1,2}(-\d{1,7})?$"#, options: .regularExpression) { path = String(path[..<line.lowerBound]) }
        return path.count > 1 ? path : nil
    }

    /// The address of `path`'s link; `file(inPress:)` reads it.
    static func address(ofFile path: String) -> URL? {
        path.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "\(fileScheme):\($0)") }
    }

    /// The path in a link that `address(ofFile:)` made.
    static func file(inPress url: URL) -> String? {
        guard url.scheme?.lowercased() == fileScheme else { return nil }
        return String(url.absoluteString.dropFirst(fileScheme.count + 1)).removingPercentEncoding
    }

    /// The artifact whose kept file `path` is ("…/Artifacts/<id>/v2/index.html"). Agents that read an artifact's file name it like this.
    static func artifact(inPath path: String) -> (id: UUID, version: Int)? {
        let parts = path.split(separator: "/")
        guard !parts.contains(".."), let at = parts.lastIndex(of: "Artifacts"), parts.count > at + 2, let id = UUID(uuidString: String(parts[at + 1])),
              parts[at + 2].first == "v", let version = Int(parts[at + 2].dropFirst()), version > 0 else { return nil }
        return (id, version)
    }

    /// The pull request a github.com address names (nil: not a PR address).
    static func pull(in url: URL) -> Pull? {
        let text = url.absoluteString
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = pullLink.firstMatch(in: text, range: range), match.range.location == 0,
              let number = Int((text as NSString).substring(with: match.range(at: 3))) else { return nil }
        let ns = text as NSString
        return Pull(repo: Repo(owner: ns.substring(with: match.range(at: 1)), name: trimmedRepoName(ns.substring(with: match.range(at: 2)))),
                    number: number)
    }

    /// At most this many references are drawn in one block (an answer can't make Aere ask GitHub about thousands).
    static let maxPerBlock = 40

    /// Every reference in `text`, in order, never overlapping (a PR link wins over the "#157" inside it), at most
    /// `maxPerBlock`.
    static func scan(_ text: String, threads: Bool, artifacts: Bool = false) -> [Match] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var found: [Match] = []
        var taken = IndexSet()
        func free(_ range: NSRange) -> Bool { !taken.intersects(integersIn: range.location..<(range.location + range.length)) }
        func take(_ match: Match) {
            found.append(match)
            taken.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }
        if text.contains("github.com/") {
            for match in pullLink.matches(in: text, range: all) {
                guard let number = Int(ns.substring(with: match.range(at: 3))) else { continue }
                let repo = Repo(owner: ns.substring(with: match.range(at: 1)), name: trimmedRepoName(ns.substring(with: match.range(at: 2))))
                take(Match(range: match.range, found: .pullLink(Pull(repo: repo, number: number))))
            }
        }
        if text.range(of: "pr", options: .caseInsensitive) != nil || text.range(of: "pull", options: .caseInsensitive) != nil {
            for match in pullWords.matches(in: text, range: all) where free(match.range) {
                if let number = Int(ns.substring(with: match.range(at: 1))) {
                    take(Match(range: match.range, found: .pullNumber(number)))
                }
            }
        }
        if text.contains("#") {
            for match in hash.matches(in: text, range: all) where free(match.range) {
                if let number = Int(ns.substring(with: match.range(at: 1))) {
                    take(Match(range: match.range, found: .hashNumber(number)))
                }
            }
        }
        let scanThreads = threads && text.contains("t")
        let scanArtifacts = artifacts && text.contains("a")
        if scanThreads || scanArtifacts {
            var excluded = IndexSet()
            if text.contains("://") {
                for urlMatch in plainURL.matches(in: text, range: all) {
                    excluded.insert(integersIn: urlMatch.range.location..<(urlMatch.range.location + urlMatch.range.length))
                }
            }
            func available(_ range: NSRange) -> Bool {
                free(range) && !excluded.intersects(integersIn: range.location..<(range.location + range.length))
            }
            if scanThreads {
                for match in threadID.matches(in: text, range: all) where available(match.range) {
                    take(Match(range: match.range, found: .thread("t" + ns.substring(with: match.range(at: 1)))))
                }
            }
            if scanArtifacts, let artifactID {
                for match in artifactID.matches(in: text, range: all) where available(match.range) {
                    take(Match(range: match.range, found: .artifact("a" + ns.substring(with: match.range(at: 1)))))
                }
            }
        }
        return Array(found.sorted { $0.range.location < $1.range.location }.prefix(maxPerBlock))
    }

    /// The GitHub repository of a git remote address (https, ssh or scp-like), nil for anything else.
    static func repo(fromRemote remote: String) -> Repo? {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "ssh://", "git://", "git+ssh://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) {
            text = String(text[text.index(after: at)...])
        }
        let lower = text.lowercased()
        let rest: Substring
        if lower.hasPrefix("github.com:") || lower.hasPrefix("github.com/") {
            rest = text.dropFirst("github.com/".count)
        } else if lower.hasPrefix("www.github.com/") {
            rest = text.dropFirst("www.github.com/".count)
        } else {
            return nil
        }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]), name = trimmedRepoName(String(parts[1]))
        guard !owner.isEmpty, !name.isEmpty, owner.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              name.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else { return nil }
        return Repo(owner: owner, name: name)
    }

    private static func trimmedRepoName(_ name: String) -> String {
        var name = name
        if name.lowercased().hasSuffix(".git") { name = String(name.dropLast(4)) }
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }
}
