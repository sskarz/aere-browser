//
//  PhoneRefs.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-26) The threads and pull requests of a project that an agent's words name: "t3", "[Fix export](thread:t3)", "PR 157",
//  and the artifacts whose files on the Mac it links to. Found as on the Mac (`AereInlineRefs`). Nothing is made up: only a thread or an
//  artifact the project has, and a number that is one of its threads' pull requests.
//

import AereAgentKit
import Foundation

public struct PhoneRefs: Equatable, Sendable {
    public struct ThreadInfo: Equatable, Sendable {
        public var id: UUID
        public var label: String
        public var title: String
        /// "working", "needsYou", "review", "idle", "resolved".
        public var group: String

        public init(id: UUID, label: String, title: String, group: String) {
            self.id = id
            self.label = label
            self.title = title
            self.group = group
        }

        public var isResolved: Bool { group == "resolved" }
        public var isWorking: Bool { group == "working" }
        public var needsAttention: Bool { group == "needsYou" }

        public var stateName: String {
            switch group {
            case "working": "Working"
            case "needsYou": "Needs you"
            case "review": "Ready for review"
            case "resolved": "Resolved"
            default: "Idle"
            }
        }
    }

    public enum Segment: Equatable, Sendable {
        case text(AttributedString)
        case thread(ThreadInfo, title: String)
    }

    /// By their label ("t3").
    var threads: [String: UUID] = [:]
    /// Live metadata for rendering hairline thread tags with real titles & state marks.
    private var threadInfoByLabel: [String: ThreadInfo] = [:]
    private var threadInfoByID: [UUID: ThreadInfo] = [:]
    /// Those without a label too.
    private var all: Set<UUID> = []
    /// By their number. Two repositories can have the same one: then it is nobody's.
    var pulls: [Int: URL] = [:]
    private var artifacts: Set<UUID> = []
    /// By their handle ("a23").
    var artifactsByHandle: [String: RemoteArtifactItem] = [:]

    public init(_ project: RemoteProject?, artifacts: [RemoteArtifactItem] = [], chat: UUID? = nil, profileID: UUID? = nil) {
        self.artifacts = Set(artifacts.map(\.id))
        let isStandalone = project == nil || project?.id == RemoteWire.noProject
        var twiceArtifacts: Set<String> = []
        for item in artifacts where item.number > 0 {
            if isStandalone {
                if let profileID {
                    if let itemProfile = item.profileID {
                        guard itemProfile == profileID else { continue }
                    } else {
                        guard let chat, item.chat == chat else { continue }
                    }
                } else if let chat {
                    guard item.chat == chat else { continue }
                }
            }
            let handle = "a\(item.number)"
            if let known = artifactsByHandle[handle], known.id != item.id {
                twiceArtifacts.insert(handle)
            }
            artifactsByHandle[handle] = item
        }
        twiceArtifacts.forEach { artifactsByHandle[$0] = nil }
        guard let project else { return }
        var twice: Set<Int> = []
        all = Set(project.threads.map(\.id))
        for thread in project.threads {
            if let label = thread.label {
                let normalized = label.lowercased()
                threads[normalized] = thread.id
                let info = ThreadInfo(id: thread.id, label: normalized, title: thread.title, group: thread.group)
                threadInfoByLabel[normalized] = info
                threadInfoByID[thread.id] = info
            }
            for case let url? in (thread.pulls ?? []).map(URL.init(string:)) {
                guard let pull = AereInlineRefs.pull(in: url) else { continue }
                if let known = pulls[pull.number], known != pull.url { twice.insert(pull.number) }
                pulls[pull.number] = pull.url
            }
        }
        twice.forEach { pulls[$0] = nil }
    }

    public var isEmpty: Bool { threads.isEmpty && pulls.isEmpty && artifactsByHandle.isEmpty }

    /// Its thread, for a link the app made (`address(of:)`).
    public static func thread(in url: URL) -> UUID? {
        guard url.scheme == AereInlineRefs.threadScheme else { return nil }
        return UUID(uuidString: String(url.absoluteString.dropFirst(AereInlineRefs.threadScheme.count + 1)))
    }

    /// What `thread(in:)` reads.
    public static func address(of thread: UUID) -> URL? { URL(string: "\(AereInlineRefs.threadScheme):\(thread.uuidString)") }

    public func has(_ thread: UUID) -> Bool { all.contains(thread) }

    /// The one called "t3".
    public func thread(_ label: String) -> UUID? { threads[label.lowercased()] }

    /// Metadata for a thread in the current project.
    public func info(for label: String) -> ThreadInfo? { threadInfoByLabel[label.lowercased()] }
    public func info(for id: UUID) -> ThreadInfo? { threadInfoByID[id] }

    private func link(to thread: String) -> URL? { threads[thread.lowercased()].flatMap(Self.address(of:)) }

    /// The scheme of an artifact link ("aere-artifact-ref:<uuid>"), distinct from `aere-artifact://` web assets.
    public static let artifactScheme = AereInlineRefs.artifactScheme

    /// What `artifactUUID(in:)` reads.
    public static func address(ofArtifactID id: UUID) -> URL? {
        URL(string: "\(artifactScheme):\(id.uuidString)")
    }

    /// The artifact UUID, for a link the app made (`address(ofArtifactID:)`).
    public static func artifactUUID(in url: URL) -> UUID? {
        guard url.scheme?.lowercased() == artifactScheme else { return nil }
        return UUID(uuidString: String(url.absoluteString.dropFirst(artifactScheme.count + 1)))
    }

    /// The artifact called "a23" in the current project or standalone chat.
    public func artifact(_ handle: String) -> RemoteArtifactItem? { artifactsByHandle[handle.lowercased()] }

    private func link(toArtifact handle: String) -> URL? {
        artifactsByHandle[handle.lowercased()].flatMap { Self.address(ofArtifactID: $0.id) }
    }

    private static let fileArtifactScheme = "aere-artifact"

    /// The artifact, for a link the app made from a Mac file path.
    public static func artifact(in url: URL) -> UUID? {
        guard url.scheme == fileArtifactScheme else { return nil }
        return UUID(uuidString: String(url.absoluteString.dropFirst(fileArtifactScheme.count + 1)))
    }

    /// The Mac's other files can't be opened here.
    private func link(toFile url: URL) -> URL? {
        guard let path = AereInlineRefs.filePath(inLink: url), let id = AereInlineRefs.artifact(inPath: path)?.id, artifacts.contains(id) else { return nil }
        return URL(string: "\(Self.fileArtifactScheme):\(id.uuidString)")
    }

    private static func isInlineCode(_ run: AttributedString.Runs.Element) -> Bool {
        #if canImport(Darwin)
        run.inlinePresentationIntent?.contains(.code) == true
        #else
        false
        #endif
    }

    /// Splits a parsed Markdown line into plain text runs and inline thread pills (`[title](thread:tN)` and bare `tN`
    /// outside code blocks), always substituting the thread's real title instead of cryptic bare `"tN"`.
    public func segments(in line: AttributedString, code: [Range<AttributedString.Index>] = []) -> [Segment] {
        var result: [Segment] = []
        var buffer = AttributedString()
        func flushBuffer() {
            if !buffer.characters.isEmpty {
                result.append(.text(buffer))
                buffer = AttributedString()
            }
        }
        for run in line.runs {
            let isCode = Self.isInlineCode(run)
                || (!code.isEmpty && code.contains(where: { $0.overlaps(run.range) }))
            if let url = run.link {
                if let label = AereInlineRefs.threadID(inLink: url) {
                    if isCode {
                        var plain = AttributedString(line[run.range])
                        plain.link = nil
                        buffer.append(plain)
                    } else if let info = info(for: label) {
                        flushBuffer()
                        let words = String(line[run.range].characters)
                        let shown = AereInlineRefs.displayTitle(forWords: words, threadTitle: info.title, threadID: info.label)
                        result.append(.thread(info, title: shown))
                    } else {
                        var plain = AttributedString(line[run.range])
                        plain.link = nil
                        buffer.append(plain)
                    }
                    continue
                }
                if let handle = AereInlineRefs.artifactID(inLink: url) {
                    var copy = AttributedString(line[run.range])
                    copy.link = isCode ? nil : link(toArtifact: handle)
                    buffer.append(copy)
                    continue
                }
                var copy = AttributedString(line[run.range])
                if !PhoneText.mayOpen(url) { copy.link = link(toFile: url) }
                buffer.append(copy)
                continue
            }
            if isCode || isEmpty {
                buffer.append(AttributedString(line[run.range]))
                continue
            }
            let slice = AttributedString(line[run.range])
            let words = String(slice.characters)
            let matches = AereInlineRefs.scan(words, threads: !threads.isEmpty, artifacts: !artifactsByHandle.isEmpty)
            if matches.isEmpty {
                buffer.append(slice)
                continue
            }
            var strPos = words.startIndex
            var attrPos = slice.startIndex
            for match in matches {
                guard let range = Range(match.range, in: words), range.lowerBound >= strPos else { continue }
                let prefixLen = words.distance(from: strPos, to: range.lowerBound)
                let matchLen = words.distance(from: range.lowerBound, to: range.upperBound)
                let matchStart = slice.characters.index(attrPos, offsetBy: prefixLen)
                let matchEnd = slice.characters.index(matchStart, offsetBy: matchLen)
                if prefixLen > 0 {
                    buffer.append(AttributedString(slice[attrPos..<matchStart]))
                }
                switch match.found {
                case .thread(let label):
                    if let info = info(for: label) {
                        flushBuffer()
                        let raw = String(words[range])
                        let shown = AereInlineRefs.displayTitle(forWords: raw, threadTitle: info.title, threadID: info.label)
                        result.append(.thread(info, title: shown))
                    } else {
                        buffer.append(AttributedString(slice[matchStart..<matchEnd]))
                    }
                case .artifact(let handle):
                    var part = AttributedString(slice[matchStart..<matchEnd])
                    if let url = link(toArtifact: handle) { part.link = url }
                    buffer.append(part)
                case .pullNumber(let number), .hashNumber(let number):
                    var part = AttributedString(slice[matchStart..<matchEnd])
                    if let url = pulls[number] { part.link = url }
                    buffer.append(part)
                case .pullLink(let pull):
                    var part = AttributedString(slice[matchStart..<matchEnd])
                    part.link = pull.url
                    buffer.append(part)
                }
                strPos = range.upperBound
                attrPos = matchEnd
            }
            if attrPos < slice.endIndex {
                buffer.append(AttributedString(slice[attrPos..<slice.endIndex]))
            }
        }
        flushBuffer()
        return result
    }

    /// A line of an answer with its links as the app opens them: web and mail, and what this project has. The rest is only words, and so is
    /// all of its code.
    public func linked(_ line: AttributedString, code: [Range<AttributedString.Index>] = []) -> AttributedString {
        var line = line
        var linkEdits: [(Range<AttributedString.Index>, URL?)] = []
        var skippedRanges: [Range<AttributedString.Index>] = []
        for run in line.runs {
            guard let url = run.link else { continue }
            let isCode = Self.isInlineCode(run) || (!code.isEmpty && code.contains(where: { $0.overlaps(run.range) }))
            if let thread = AereInlineRefs.threadID(inLink: url) {
                skippedRanges.append(run.range)
                linkEdits.append((run.range, isCode ? nil : link(to: thread)))
            } else if let handle = AereInlineRefs.artifactID(inLink: url) {
                skippedRanges.append(run.range)
                linkEdits.append((run.range, isCode ? nil : link(toArtifact: handle)))
            } else if !PhoneText.mayOpen(url) {
                skippedRanges.append(run.range)
                linkEdits.append((run.range, link(toFile: url)))
            }
        }
        for (range, url) in linkEdits { line[range].link = url }
        guard !isEmpty else { return line }
        var found: [(Range<AttributedString.Index>, URL)] = []
        for run in line.runs {
            guard run.link == nil else { continue }
            if Self.isInlineCode(run) { continue }
            guard code.isEmpty || !code.contains(where: { $0.overlaps(run.range) }) else { continue }
            let words = String(line[run.range].characters)
            for match in AereInlineRefs.scan(words, threads: !threads.isEmpty, artifacts: !artifactsByHandle.isEmpty) {
                let url: URL? = switch match.found {
                case .thread(let label): link(to: label)
                case .artifact(let handle): link(toArtifact: handle)
                case .pullNumber(let number), .hashNumber(let number): pulls[number]
                case .pullLink(let pull): pull.url
                }
                guard let url, let range = Range(match.range, in: words) else { continue }
                let start = line.characters.index(run.range.lowerBound, offsetBy: words.distance(from: words.startIndex, to: range.lowerBound))
                let matchRange = start..<line.characters.index(start, offsetBy: words.distance(from: range.lowerBound, to: range.upperBound))
                guard skippedRanges.isEmpty || !skippedRanges.contains(where: { $0.overlaps(matchRange) }) else { continue }
                found.append((matchRange, url))
            }
        }
        for (range, url) in found { line[range].link = url }
        return line
    }
}
