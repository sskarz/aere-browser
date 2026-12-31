//
//  ArtifactSpec.swift
//  Aere Browser
//
//  (Artifact standards Phase 2) Optional, domain-agnostic per-project, per-kind Artifact Specs
//  (`artifact-spec.json` in Project Kit, with read-only `.aere/artifacts.json` repo fallback).
//
//  Nothing here is ever added to a chat's system prompt (0 tokens in non-artifact chats).
//  Specs are evaluated strictly on save/list/view using static metadata, safe HTML markers,
//  and Markdown headings (<5 ms, no WebKit).
//

import AereAgentKit
import Darwin
import Foundation

/// Artifact kinds that support optional per-project specs.
nonisolated enum ArtifactSpecKind: String, CaseIterable, Codable, Sendable {
    case design, doc, slides, page, diagram

    var label: String {
        switch self {
        case .design: "Design"
        case .doc: "Doc"
        case .slides: "Slides"
        case .page: "Page"
        case .diagram: "Diagram"
        }
    }

    init?(kind: ArtifactKind) {
        self.init(rawValue: kind.rawValue)
    }

    var artifactKind: ArtifactKind {
        ArtifactKind(rawValue: rawValue) ?? .design
    }

    /// True for kinds whose spec uses `surfaces`, `modes`, and `states` rather than `sections`.
    var usesVisualGroups: Bool { self != .doc }
}

/// Optional per-kind expectations inside a project's Artifact Spec.
nonisolated struct ArtifactKindSpec: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable {
        case factual
        case requireOverride = "require_override"
    }

    static let maxItems = 32
    static let maxNameLength = 80

    /// Optional base artifact handle (e.g. `"a13"`).
    var base: String?
    /// `"factual"` (default) or opt-in `"require_override"`.
    var mode: Mode
    var surfaces: [String]
    var modes: [String]
    var states: [String]
    var sections: [String]

    init(base: String? = nil, mode: Mode = .factual, surfaces: [String] = [], modes: [String] = [], states: [String] = [], sections: [String] = []) {
        self.base = Self.cleanHandle(base)
        self.mode = mode
        self.surfaces = Self.cleanList(surfaces)
        self.modes = Self.cleanList(modes)
        self.states = Self.cleanList(states)
        self.sections = Self.cleanList(sections)
    }

    private enum CodingKeys: String, CodingKey {
        case base, mode, surfaces, modes, states, sections
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let rawBase = try box.decodeIfPresent(String.self, forKey: .base)
        let rawMode = try box.decodeIfPresent(String.self, forKey: .mode)
        let parsedMode: Mode = rawMode == Mode.requireOverride.rawValue ? .requireOverride : .factual
        self.init(
            base: rawBase,
            mode: parsedMode,
            surfaces: (try? box.decodeIfPresent([String].self, forKey: .surfaces)) ?? [],
            modes: (try? box.decodeIfPresent([String].self, forKey: .modes)) ?? [],
            states: (try? box.decodeIfPresent([String].self, forKey: .states)) ?? [],
            sections: (try? box.decodeIfPresent([String].self, forKey: .sections)) ?? []
        )
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        if let base, !base.isEmpty { try box.encode(base, forKey: .base) }
        if mode != .factual { try box.encode(mode.rawValue, forKey: .mode) }
        if !surfaces.isEmpty { try box.encode(surfaces, forKey: .surfaces) }
        if !modes.isEmpty { try box.encode(modes, forKey: .modes) }
        if !states.isEmpty { try box.encode(states, forKey: .states) }
        if !sections.isEmpty { try box.encode(sections, forKey: .sections) }
    }

    var isEmpty: Bool {
        base == nil && mode == .factual && surfaces.isEmpty && modes.isEmpty && states.isEmpty && sections.isEmpty
    }

    var hasChecklist: Bool {
        !surfaces.isEmpty || !modes.isEmpty || !states.isEmpty || !sections.isEmpty
    }

    var totalItems: Int { surfaces.count + modes.count + states.count + sections.count }

    /// Short factual descriptor, e.g. `"7 surfaces, 2 modes, 3 states"`.
    var summaryParts: [String] {
        var parts: [String] = []
        if !surfaces.isEmpty { parts.append("\(surfaces.count) \(surfaces.count == 1 ? "surface" : "surfaces")") }
        if !modes.isEmpty { parts.append("\(modes.count) \(modes.count == 1 ? "mode" : "modes")") }
        if !states.isEmpty { parts.append("\(states.count) \(states.count == 1 ? "state" : "states")") }
        if !sections.isEmpty { parts.append("\(sections.count) \(sections.count == 1 ? "section" : "sections")") }
        return parts
    }

    static func cleanHandle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        guard let match = trimmed.wholeMatch(of: #/^[aA]?([1-9][0-9]*)$/#), let number = Int(match.1), number > 0 else { return nil }
        return "a\(number)"
    }

    static func cleanItem(_ raw: String) -> String {
        let oneLine = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        let collapsed = String(oneLine).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(maxNameLength))
    }

    static func cleanList(_ items: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in items {
            let cleaned = cleanItem(raw)
            let key = cleaned.lowercased()
            guard !cleaned.isEmpty, seen.insert(key).inserted else { continue }
            out.append(cleaned)
            if out.count >= maxItems { break }
        }
        return out
    }
}

/// Complete per-project Artifact Spec keyed by `ArtifactSpecKind.rawValue`.
nonisolated struct ArtifactProjectSpec: Codable, Equatable, Sendable {
    var specs: [String: ArtifactKindSpec]

    init(specs: [String: ArtifactKindSpec] = [:]) {
        var clean: [String: ArtifactKindSpec] = [:]
        for kind in ArtifactSpecKind.allCases {
            if let value = specs[kind.rawValue], !value.isEmpty {
                clean[kind.rawValue] = value
            }
        }
        self.specs = clean
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        let raw = (try? box.decode([String: ArtifactKindSpec].self)) ?? [:]
        self.init(specs: raw)
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(specs)
    }

    subscript(kind: ArtifactSpecKind) -> ArtifactKindSpec? {
        get { specs[kind.rawValue] }
        set {
            if let newValue, !newValue.isEmpty {
                specs[kind.rawValue] = newValue
            } else {
                specs.removeValue(forKey: kind.rawValue)
            }
        }
    }

    func spec(for kind: ArtifactKind) -> ArtifactKindSpec? {
        guard let specKind = ArtifactSpecKind(kind: kind) else { return nil }
        return specs[specKind.rawValue]
    }

    var isEmpty: Bool { specs.isEmpty }
}

/// Where a project's active Artifact Spec came from.
nonisolated enum ArtifactSpecSource: Equatable, Sendable {
    case projectKit
    case repoFallback
    case none
}

/// Evaluated coverage of an artifact against its project's `ArtifactKindSpec`.
nonisolated struct ArtifactSpecCoverage: Equatable, Sendable {
    let kind: ArtifactKind
    let mode: ArtifactKindSpec.Mode
    let base: String?
    let items: [RemoteArtifactCoverage.Item]

    var matched: Int { items.reduce(0) { $0 + ($1.matched ? 1 : 0) } }
    var total: Int { items.count }
    var isComplete: Bool { total == 0 || matched >= total }
    var missing: [RemoteArtifactCoverage.Item] { items.filter { !$0.matched } }

    var remote: RemoteArtifactCoverage {
        RemoteArtifactCoverage(kind: kind.rawValue, matched: matched, total: total, items: items)
    }

    func items(in group: String) -> [RemoteArtifactCoverage.Item] {
        items.filter { $0.group == group }
    }

    /// Terse factual coverage summary appended to MCP save results.
    func factualLine(basedOnHandle: String? = nil, pinnedBase: String? = nil) -> String {
        var clauses: [String] = []
        for group in ["surfaces", "modes", "states", "sections"] {
            let groupItems = items(in: group)
            guard !groupItems.isEmpty else { continue }
            let hit = groupItems.filter(\.matched).map(\.name)
            let miss = groupItems.filter { !$0.matched }.map(\.name)
            var part = "\(groupItems.count - miss.count)/\(groupItems.count) \(group)"
            if !hit.isEmpty {
                let shown = hit.prefix(8).joined(separator: ", ") + (hit.count > 8 ? ", …" : "")
                part += " matched (\(shown))"
            }
            if !miss.isEmpty {
                let shown = miss.prefix(8).joined(separator: ", ") + (miss.count > 8 ? ", …" : "")
                part += "; not detected: \(shown)"
            }
            clauses.append(part)
        }
        let body = clauses.isEmpty ? "" : "Spec coverage (\(kind.rawValue)): " + clauses.joined(separator: ". ") + "."
        let baseNote: String? = {
            if let base, basedOnHandle == nil { return "Spec base: \(base) (not based_on)." }
            if let pinnedBase, basedOnHandle == nil { return "Pinned base: \(pinnedBase) (not based_on)." }
            return nil
        }()
        return [body, baseNote].compactMap { $0.flatMap { $0.isEmpty ? nil : $0 } }.joined(separator: " ")
    }

    /// Factual refusal for opt-in `require_override` mode when items are missing and no `skip_spec_reason` was supplied.
    func refusalText() -> String {
        var missingParts: [String] = []
        for group in ["surfaces", "modes", "states", "sections"] {
            let miss = items(in: group).filter { !$0.matched }.map(\.name)
            guard !miss.isEmpty else { continue }
            missingParts.append("\(group): \(miss.prefix(12).joined(separator: ", "))")
        }
        return "Project spec (\(kind.rawValue), require_override) is missing \(missing.count)/\(total) items — "
            + missingParts.joined(separator: "; ")
            + ". Add them or pass skip_spec_reason to save intentionally anyway."
    }
}

/// Static, domain-agnostic spec coverage evaluator (<5 ms, zero WebKit, non-backtracking scans).
nonisolated enum ArtifactSpecEvaluator {
    private static let maxScanBytesPerFile = 200_000
    private static let maxTotalScanBytes = 1_000_000

    static func evaluate(_ spec: ArtifactKindSpec, kind: ArtifactKind, payload: ArtifactPayload) -> ArtifactSpecCoverage {
        evaluate(spec, kind: kind, files: payload.files)
    }

    static func evaluate(_ spec: ArtifactKindSpec, kind: ArtifactKind, files: [String: Data]) -> ArtifactSpecCoverage {
        guard spec.hasChecklist else {
            return ArtifactSpecCoverage(kind: kind, mode: spec.mode, base: spec.base, items: [])
        }
        let signals = Signals.extract(from: files, kind: kind)
        var items: [RemoteArtifactCoverage.Item] = []
        func append(_ group: String, _ names: [String]) {
            for name in names {
                let hit = signals.matches(name, group: group)
                items.append(RemoteArtifactCoverage.Item(group: group, name: name, matched: hit))
            }
        }
        append("surfaces", spec.surfaces)
        append("modes", spec.modes)
        append("states", spec.states)
        append("sections", spec.sections)
        return ArtifactSpecCoverage(kind: kind, mode: spec.mode, base: spec.base, items: items)
    }

    private struct Signals {
        var covers: [String] = []
        var frameMeta: [String] = []
        var dials: [String] = []
        var dataSurfaces: [String] = []
        var dataModes: [String] = []
        var dataStates: [String] = []
        var colorSchemes: [String] = []
        var controls: [String] = []
        var headings: [String] = []

        func matches(_ target: String, group: String) -> Bool {
            let needle = normalize(target)
            guard !needle.isEmpty else { return true }
            let pools: [[String]] = switch group {
            case "surfaces": [covers, frameMeta, dataSurfaces, controls]
            case "modes": [covers, dials, dataModes, colorSchemes, controls, frameMeta]
            case "states": [covers, dials, dataStates, controls, frameMeta]
            case "sections": [headings, covers, frameMeta]
            default: [covers, frameMeta, dials, dataSurfaces, dataModes, dataStates, colorSchemes, controls, headings]
            }
            for pool in pools {
                if pool.contains(where: { matchesToken($0, needle: needle) }) { return true }
            }
            return false
        }

        private func matchesToken(_ candidate: String, needle: String) -> Bool {
            guard !candidate.isEmpty else { return false }
            if candidate == needle { return true }
            // Word-boundary containment so "dark" matches "dark mode" / "prefers color scheme dark" but not "bookmark".
            let paddedHay = " " + candidate + " "
            let paddedNeedle = " " + needle + " "
            return paddedHay.contains(paddedNeedle)
        }

        static func extract(from files: [String: Data], kind: ArtifactKind) -> Signals {
            var signals = Signals()
            if let designData = files[ArtifactDesign.file] {
                let design = ArtifactDesign(reading: designData)
                for frame in design.frames {
                    if let covers = frame.covers {
                        for item in covers { signals.covers.append(normalize(item)) }
                    }
                    signals.frameMeta.append(normalize(frame.name))
                    if let page = frame.page { signals.frameMeta.append(normalize(page)) }
                    let stem = (frame.file as NSString).lastPathComponent
                    let base = (stem as NSString).deletingPathExtension
                    signals.frameMeta.append(normalize(base))
                }
                for dial in design.dials {
                    signals.dials.append(normalize(dial.id))
                    signals.dials.append(normalize(dial.name))
                    switch dial.kind {
                    case .choice(_, let options), .color(_, let options):
                        for option in options { signals.dials.append(normalize(option)) }
                    case .toggle, .range:
                        break
                    }
                }
            }

            var scannedBytes = 0
            for path in files.keys.sorted() {
                guard scannedBytes < maxTotalScanBytes else { break }
                guard let data = files[path] else { continue }
                let low = path.lowercased()
                let isHTML = low.hasSuffix(".html") || low.hasSuffix(".htm")
                let isCSS = low.hasSuffix(".css")
                let isJS = low.hasSuffix(".js")
                let isMarkdown = low.hasSuffix(".md") || low.hasSuffix(".markdown") || (kind == .doc && low.hasSuffix(".txt"))
                guard isHTML || isCSS || isJS || isMarkdown else { continue }
                let take = min(data.count, min(maxScanBytesPerFile, maxTotalScanBytes - scannedBytes))
                scannedBytes += take
                let text = String(decoding: data.prefix(take), as: UTF8.self)
                if isMarkdown {
                    extractMarkdown(text, into: &signals)
                }
                if isHTML || isCSS || isJS {
                    extractColorSchemes(text.lowercased(), into: &signals)
                }
                if isHTML {
                    extractHTMLMarkers(text, into: &signals)
                }
            }
            return signals
        }

        private static func extractMarkdown(_ text: String, into signals: inout Signals) {
            var fenceMarker: Character?
            var fenceLength = 0
            for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = rawLine.drop { $0 == " " || $0 == "\t" }
                if let first = line.first, first == "`" || first == "~" {
                    let count = line.prefix(while: { $0 == first }).count
                    if count >= 3 {
                        if let current = fenceMarker {
                            if first == current && count >= fenceLength {
                                fenceMarker = nil
                                fenceLength = 0
                            }
                        } else {
                            fenceMarker = first
                            fenceLength = count
                            let info = line.dropFirst(count).trimmingCharacters(in: .whitespaces).lowercased()
                            if info == "mermaid" { signals.headings.append("mermaid") }
                        }
                        continue
                    }
                }
                guard fenceMarker == nil else { continue }
                // Match #, ##, ### ... headings.
                let hashes = line.prefix(while: { $0 == "#" }).count
                if (1...6).contains(hashes) {
                    let rest = line.dropFirst(hashes)
                    if rest.first == " " || rest.first == "\t" {
                        let title = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleaned = normalize(title.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
                        if !cleaned.isEmpty { signals.headings.append(cleaned) }
                    }
                }
            }
        }

        private static func extractColorSchemes(_ lower: String, into signals: inout Signals) {
            var cursor = lower.startIndex
            while let hit = lower.range(of: "prefers-color-scheme", range: cursor..<lower.endIndex) {
                let tail = lower[hit.upperBound...]
                let slice = tail.prefix(24)
                if slice.contains("dark") { signals.colorSchemes.append("dark") }
                if slice.contains("light") { signals.colorSchemes.append("light") }
                cursor = hit.upperBound
            }
            cursor = lower.startIndex
            while let hit = lower.range(of: "color-scheme", range: cursor..<lower.endIndex) {
                let after = lower[hit.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
                if after.first == ":" {
                    let value = after.dropFirst().prefix(32).prefix(while: { $0 != ";" && $0 != "}" && $0 != "\n" && $0 != "\"" && $0 != "'" })
                    if value.contains("dark") { signals.colorSchemes.append("dark") }
                    if value.contains("light") { signals.colorSchemes.append("light") }
                }
                cursor = hit.upperBound
            }
        }

        private static func extractHTMLMarkers(_ html: String, into signals: inout Signals) {
            let lower = html.lowercased()
            func collectAttribute(_ name: String, into target: inout [String]) {
                var cursor = lower.startIndex
                let key = name + "="
                while let hit = lower.range(of: key, range: cursor..<lower.endIndex) {
                    // Check preceding char is whitespace so we don't match e.g. "x-data-mode=".
                    if hit.lowerBound > lower.startIndex {
                        let prev = lower[lower.index(before: hit.lowerBound)]
                        if !prev.isWhitespace && prev != "<" { cursor = hit.upperBound; continue }
                    }
                    let after = lower[hit.upperBound...]
                    guard let quote = after.first, quote == "\"" || quote == "'" else { cursor = hit.upperBound; continue }
                    let valueStart = lower.index(after: hit.upperBound)
                    guard let valueEnd = lower[valueStart...].firstIndex(of: quote) else { break }
                    let value = normalize(String(lower[valueStart..<valueEnd]))
                    if !value.isEmpty { target.append(value) }
                    cursor = lower.index(after: valueEnd)
                }
            }
            collectAttribute("data-surface", into: &signals.dataSurfaces)
            collectAttribute("data-state", into: &signals.dataStates)
            collectAttribute("data-mode", into: &signals.dataModes)
            collectAttribute("data-theme", into: &signals.dataModes)
            collectAttribute("data-appearance", into: &signals.dataModes)
            collectAttribute("data-scheme", into: &signals.dataModes)
            collectAttribute("data-color-scheme", into: &signals.dataModes)

            // Collect <button ...>label</button> labels in one pass.
            extractTagLabels(lower: lower, tag: "button", into: &signals.controls)
            // Collect elements carrying role="tab" labels in one pass.
            var cursor = lower.startIndex
            while let roleHit = lower.range(of: "role=", range: cursor..<lower.endIndex) {
                let after = lower[roleHit.upperBound...]
                guard let quote = after.first, quote == "\"" || quote == "'" else { cursor = roleHit.upperBound; continue }
                let valStart = lower.index(after: roleHit.upperBound)
                guard let valEnd = lower[valStart...].firstIndex(of: quote) else { break }
                let val = lower[valStart..<valEnd].trimmingCharacters(in: .whitespaces)
                if val == "tab", let closeBracket = lower[valEnd...].firstIndex(of: ">") {
                    let textStart = lower.index(after: closeBracket)
                    let textEnd = findClosingTextEnd(in: lower, from: textStart, limit: 160)
                    let label = normalize(stripTags(String(lower[textStart..<textEnd])))
                    if !label.isEmpty { signals.controls.append(label) }
                }
                cursor = lower.index(after: valEnd)
            }
        }

        private static func extractTagLabels(lower: String, tag: String, into target: inout [String]) {
            var cursor = lower.startIndex
            let open = "<" + tag
            let close = "</" + tag
            while let start = lower.range(of: open, range: cursor..<lower.endIndex) {
                guard start.upperBound < lower.endIndex else { break }
                let nextChar = lower[start.upperBound]
                guard nextChar == ">" || nextChar.isWhitespace else { cursor = start.upperBound; continue }
                guard let openEnd = lower[start.upperBound...].firstIndex(of: ">") else { break }
                let bodyStart = lower.index(after: openEnd)
                guard let closeStart = lower.range(of: close, range: bodyStart..<lower.endIndex) else { break }
                let chunk = lower[bodyStart..<closeStart.lowerBound].prefix(240)
                let label = normalize(stripTags(String(chunk)))
                if !label.isEmpty { target.append(label) }
                cursor = closeStart.upperBound
            }
        }

        private static func findClosingTextEnd(in text: String, from start: String.Index, limit: Int) -> String.Index {
            var idx = start
            var steps = 0
            var depth = 0
            while idx < text.endIndex && steps < limit {
                if text[idx] == "<" {
                    let nextIdx = text.index(after: idx)
                    if nextIdx < text.endIndex && text[nextIdx] == "/" {
                        if depth == 0 { return idx }
                        depth -= 1
                    } else {
                        depth += 1
                    }
                }
                idx = text.index(after: idx)
                steps += 1
            }
            return idx
        }

        private static func stripTags(_ text: String) -> String {
            var out = String.UnicodeScalarView()
            var insideTag = false
            for scalar in text.unicodeScalars {
                if scalar == "<" {
                    insideTag = true
                } else if scalar == ">" {
                    insideTag = false
                    out.append(" ")
                } else if !insideTag {
                    out.append(scalar)
                }
            }
            return String(out)
        }

        static func normalize(_ raw: String) -> String {
            let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            var out = String.UnicodeScalarView()
            var lastWasSpace = true
            for scalar in folded.unicodeScalars {
                if CharacterSet.alphanumerics.contains(scalar) {
                    out.append(scalar)
                    lastWasSpace = false
                } else if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
            }
            if lastWasSpace, !out.isEmpty { out.removeLast() }
            return String(out)
        }
    }
}

/// Persists optional Project Artifact Specs in Project Kit (`artifact-spec.json`)
/// with read-only fallback to `<primary folder>/.aere/artifacts.json`.
@MainActor
enum ArtifactSpecStore {
    static let changed = Notification.Name("AereArtifactSpecChanged")
    static let fileName = "artifact-spec.json"
    static let repoRelativePath = ".aere/artifacts.json"
    nonisolated static let maxFileBytes = 64 * 1_024

    private static var revisionCounter = 0
    private(set) static var revision = 0

    static func fileURL(for projectID: UUID) -> URL {
        ProjectKit.folder(for: projectID).appendingPathComponent(fileName)
    }

    static func load(for projectID: UUID) -> (spec: ArtifactProjectSpec, source: ArtifactSpecSource) {
        let kitURL = fileURL(for: projectID)
        if let data = readBoundedFile(kitURL), let decoded = decodeSpec(data) {
            return (decoded, .projectKit)
        }
        if let primary = AereProjects.project(projectID)?.folders.first?.url {
            let repoURL = primary.appendingPathComponent(repoRelativePath)
            if let data = readBoundedFile(repoURL), let decoded = decodeSpec(data) {
                return (decoded, .repoFallback)
            }
        }
        return (ArtifactProjectSpec(), .none)
    }

    static func spec(for projectID: UUID?, kind: ArtifactKind) -> ArtifactKindSpec? {
        guard let projectID else { return nil }
        return load(for: projectID).spec.spec(for: kind)
    }

    /// Saves `spec` into Project Kit (`artifact-spec.json`). Deletes the file when `spec.isEmpty`.
    @discardableResult
    static func save(_ spec: ArtifactProjectSpec, for projectID: UUID) -> Bool {
        let url = fileURL(for: projectID)
        let fm = FileManager.default
        if spec.isEmpty {
            try? fm.removeItem(at: url)
            bumpRevision(projectID)
            return true
        }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(spec)
            guard data.count <= maxFileBytes else { return false }
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            bumpRevision(projectID)
            return true
        } catch {
            return false
        }
    }

    /// Terse 1–2 line factual header for `list_artifacts` when a project has a spec or pinned artifact(s).
    /// Returns nil when neither exists (0 extra tokens).
    static func summaryLine(for projectID: UUID?, profileID: UUID) -> String? {
        guard let projectID else { return nil }
        let items = AereArtifacts.list(projectID: projectID, profileID: profileID)
        let pinnedHandles = items.filter(\.pinned).map(\.handle)
        let (projectSpec, _) = load(for: projectID)
        var lines: [String] = []
        if !pinnedHandles.isEmpty {
            let label = pinnedHandles.count == 1 ? "Pinned base" : "Pinned bases"
            lines.append("\(label): \(pinnedHandles.prefix(5).joined(separator: ", "))")
        }
        if !projectSpec.isEmpty {
            var specParts: [String] = []
            for kind in ArtifactSpecKind.allCases {
                guard let kindSpec = projectSpec[kind] else { continue }
                var detail = kindSpec.summaryParts
                if let base = kindSpec.base { detail.insert("base \(base)", at: 0) }
                if kindSpec.mode == .requireOverride { detail.append("require_override") }
                guard !detail.isEmpty else { continue }
                specParts.append("\(kind.rawValue): \(detail.joined(separator: ", "))")
            }
            if !specParts.isEmpty {
                lines.append("Project spec — " + specParts.joined(separator: " · "))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Safe, bounded read for optional JSON config files (no symlink follow, regular file only, <= 64 KB).
    nonisolated static func readBoundedFile(_ url: URL, limit: Int = maxFileBytes) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_size <= limit else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data()
        while data.count <= limit, let chunk = try? handle.read(upToCount: min(16_384, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
        }
        guard data.count <= limit else { return nil }
        return data
    }

    nonisolated static func decodeSpec(_ data: Data) -> ArtifactProjectSpec? {
        guard data.count <= maxFileBytes else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data), object is [String: Any] else { return nil }
        return try? JSONDecoder().decode(ArtifactProjectSpec.self, from: data)
    }

    static func resetForTests() {
        revisionCounter = 0
        revision = 0
    }

    private static func bumpRevision(_ projectID: UUID) {
        revisionCounter += 1
        revision = revisionCounter
        NotificationCenter.default.post(name: changed, object: projectID)
    }
}
