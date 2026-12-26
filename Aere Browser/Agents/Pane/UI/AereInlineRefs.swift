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
    }

    struct Match: Equatable {
        var range: NSRange
        var found: Found
    }

    /// The scheme of a thread link Aere draws ("aere-thread:<thread key>").
    static let threadScheme = "aere-thread"

    private static let pullLink = try! NSRegularExpression(
        pattern: #"https?://(?:www\.)?github\.com/([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100})/pull/(\d{1,7})(?:/[A-Za-z0-9/_-]*)?(?:[?#][^\s)\]]*)?"#)
    private static let pullWords = try! NSRegularExpression(
        pattern: #"(?<![\w#/])(?:PRs?|[Pp]ull [Rr]equest)\s?#?(\d{1,7})\b"#)
    private static let hash = try! NSRegularExpression(pattern: #"(?<![\w#/&])#(\d{1,7})\b(?![-/]\w)"#)
    private static let threadID = try! NSRegularExpression(pattern: #"(?<![\w#/.@-])t(\d{1,3})\b(?![.\-/@]\w)"#)

    /// The thread id a link's address names ("thread:t3", "aere-thread:t3", "#t3"), nil for any other address.
    static func threadID(inLink link: URL) -> String? {
        let scheme = link.scheme?.lowercased()
        let rest: String
        if scheme == "thread" || scheme == "aere-thread" {
            rest = String(link.absoluteString.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if scheme == nil, let fragment = link.fragment, link.path.isEmpty {
            rest = fragment
        } else {
            return nil
        }
        let id = rest.lowercased()
        guard id.count >= 2, id.count <= 4, id.hasPrefix("t"), Int(id.dropFirst()) != nil else { return nil }
        return id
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
    static func scan(_ text: String, threads: Bool) -> [Match] {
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
        if threads, text.contains("t") {
            for match in threadID.matches(in: text, range: all) where free(match.range) {
                take(Match(range: match.range, found: .thread("t" + ns.substring(with: match.range(at: 1)))))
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
