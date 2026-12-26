//
//  PhoneRefs.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-26) The threads and pull requests of a project that an agent's words name: "t3", "[Fix export](thread:t3)", "PR 157".
//  Found as on the Mac (`AereInlineRefs`). Nothing is made up: only a thread the project has, and a number that is one of its threads' pull
//  requests.
//

import AereAgentKit
import Foundation

public struct PhoneRefs: Equatable, Sendable {
    /// By their label ("t3").
    var threads: [String: UUID] = [:]
    /// Those without a label too.
    private var all: Set<UUID> = []
    /// By their number. Two repositories can have the same one: then it is nobody's.
    var pulls: [Int: URL] = [:]

    public init(_ project: RemoteProject?) {
        guard let project else { return }
        var twice: Set<Int> = []
        all = Set(project.threads.map(\.id))
        for thread in project.threads {
            if let label = thread.label { threads[label] = thread.id }
            for case let url? in (thread.pulls ?? []).map(URL.init(string:)) {
                guard let pull = AereInlineRefs.pull(in: url) else { continue }
                if let known = pulls[pull.number], known != pull.url { twice.insert(pull.number) }
                pulls[pull.number] = pull.url
            }
        }
        twice.forEach { pulls[$0] = nil }
    }

    public var isEmpty: Bool { threads.isEmpty && pulls.isEmpty }

    /// Its thread, for a link the app made (`address(of:)`).
    public static func thread(in url: URL) -> UUID? {
        guard url.scheme == AereInlineRefs.threadScheme else { return nil }
        return UUID(uuidString: String(url.absoluteString.dropFirst(AereInlineRefs.threadScheme.count + 1)))
    }

    /// What `thread(in:)` reads.
    public static func address(of thread: UUID) -> URL? { URL(string: "\(AereInlineRefs.threadScheme):\(thread.uuidString)") }

    public func has(_ thread: UUID) -> Bool { all.contains(thread) }

    private func link(to thread: String) -> URL? { threads[thread].flatMap(Self.address) }

    /// A line of an answer with its links as the app opens them: web and mail, and what this project has. The rest is only words, and so is
    /// all of its code.
    public func linked(_ line: AttributedString, code: [Range<AttributedString.Index>] = []) -> AttributedString {
        var line = line
        for run in line.runs {
            guard let url = run.link else { continue }
            if let thread = AereInlineRefs.threadID(inLink: url) { line[run.range].link = link(to: thread) } else if !PhoneText.mayOpen(url) { line[run.range].link = nil }
        }
        guard !isEmpty else { return line }
        var found: [(Range<AttributedString.Index>, URL)] = []
        for run in line.runs where run.link == nil {
            guard !code.contains(where: { $0.overlaps(run.range) }) else { continue }
            let words = String(line[run.range].characters)
            for match in AereInlineRefs.scan(words, threads: !threads.isEmpty) {
                let url: URL? = switch match.found {
                case .thread(let label): link(to: label)
                case .pullNumber(let number), .hashNumber(let number): pulls[number]
                case .pullLink(let pull): pull.url
                }
                guard let url, let range = Range(match.range, in: words) else { continue }
                let start = line.characters.index(run.range.lowerBound, offsetBy: words.distance(from: words.startIndex, to: range.lowerBound))
                found.append((start..<line.characters.index(start, offsetBy: words.distance(from: range.lowerBound, to: range.upperBound)), url))
            }
        }
        for (range, url) in found { line[range].link = url }
        return line
    }
}
