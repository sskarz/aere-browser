//
//  ArtifactSpec.swift
//  Aere Browser
//
//  (Artifact standards Phase 2) Optional, domain-agnostic per-project, per-kind Artifact Specs
//  (`artifact-spec.json` in Project Kit, with read-only `.aere/artifacts.json` repo fallback).
//
//  Nothing here is ever added to a chat's system prompt (0 tokens in non-artifact chats).
//  Specs are evaluated strictly on save/list/view using static metadata, forward-only HTML
//  tokenization (skipping comments, script, and style bodies), and CommonMark ATX headings.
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
        let cleanedBase: String?
        if let rawBase {
            let trimmed = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                cleanedBase = nil
            } else {
                guard let parsed = Self.cleanHandle(trimmed) else {
                    throw DecodingError.dataCorruptedError(forKey: .base, in: box, debugDescription: "Invalid base artifact handle")
                }
                cleanedBase = parsed
            }
        } else {
            cleanedBase = nil
        }

        let parsedMode: Mode
        if let rawMode = try box.decodeIfPresent(String.self, forKey: .mode) {
            guard let exact = Mode(rawValue: rawMode) else {
                throw DecodingError.dataCorruptedError(forKey: .mode, in: box, debugDescription: "Invalid spec mode")
            }
            parsedMode = exact
        } else {
            parsedMode = .factual
        }

        let surfaces = try box.decodeIfPresent([String].self, forKey: .surfaces) ?? []
        let modes = try box.decodeIfPresent([String].self, forKey: .modes) ?? []
        let states = try box.decodeIfPresent([String].self, forKey: .states) ?? []
        let sections = try box.decodeIfPresent([String].self, forKey: .sections) ?? []
        self.init(base: cleanedBase, mode: parsedMode, surfaces: surfaces, modes: modes, states: states, sections: sections)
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

    /// Cleans, deduplicates, bounds, and rejects items whose normalized form is empty (e.g. punctuation-only strings).
    static func cleanList(_ items: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in items {
            let cleaned = cleanItem(raw)
            let normalized = ArtifactSpecEvaluator.normalize(cleaned)
            guard !cleaned.isEmpty, !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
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
        let raw = try box.decode([String: ArtifactKindSpec].self)
        let allowed = Set(ArtifactSpecKind.allCases.map(\.rawValue))
        for key in raw.keys where !allowed.contains(key) {
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "Unknown artifact spec kind: \(key)")
        }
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
    var hasRequireOverride: Bool { specs.values.contains { $0.mode == .requireOverride } }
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

    func remote(version: Int? = nil, stamp: String? = nil) -> RemoteArtifactCoverage {
        RemoteArtifactCoverage(kind: kind.rawValue, matched: matched, total: total, items: items, version: version, stamp: stamp)
    }

    func items(in group: String) -> [RemoteArtifactCoverage.Item] {
        items.filter { $0.group == group }
    }

    private static func safeToken(_ text: String) -> String {
        AgentAttentionCaption.singleLine(text, limit: ArtifactKindSpec.maxNameLength)
    }

    /// Terse factual coverage summary (caller wraps in `AgentBridgeFormat.untrusted`).
    func factualLine(basedOnHandle: String? = nil, pinnedBase: String? = nil) -> String {
        var clauses: [String] = []
        for group in ["surfaces", "modes", "states", "sections"] {
            let groupItems = items(in: group)
            guard !groupItems.isEmpty else { continue }
            let hit = groupItems.filter(\.matched).map { Self.safeToken($0.name) }
            let miss = groupItems.filter { !$0.matched }.map { Self.safeToken($0.name) }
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
            if let base, basedOnHandle == nil { return "Spec base: \(Self.safeToken(base)) (not based_on)." }
            if let pinnedBase, basedOnHandle == nil { return "Pinned base: \(Self.safeToken(pinnedBase)) (not based_on)." }
            return nil
        }()
        return [body, baseNote].compactMap { $0.flatMap { $0.isEmpty ? nil : $0 } }.joined(separator: " ")
    }

    /// Factual refusal for opt-in `require_override` mode. Fixed instruction text stays outside the
    /// nonce-marked untrusted fence; checklist-derived names are scrubbed and placed inside it.
    func refusalText() -> String {
        var missingLines: [String] = []
        for group in ["surfaces", "modes", "states", "sections"] {
            let miss = items(in: group).filter { !$0.matched }.map { Self.safeToken($0.name) }
            guard !miss.isEmpty else { continue }
            missingLines.append("\(group): \(miss.prefix(12).joined(separator: ", "))")
        }
        return "Project spec (\(kind.rawValue), require_override) is missing \(missing.count)/\(total) items. "
            + "Add them or pass skip_spec_reason to save intentionally anyway.\n"
            + "Missing items (from project spec):\n"
            + AgentBridgeFormat.untrusted(missingLines.joined(separator: "\n"))
    }
}

/// Static, domain-agnostic spec coverage evaluator (zero WebKit, forward-only scanning).
///
/// Complexity bounds:
/// - File path sorting is `O(F log F)`, bounded by `ArtifactLimits.filesPerVersion` (200).
/// - Text extraction is strictly forward-only `O(N)` per file, bounded by `maxScanBytesPerFile` (200 KB)
///   and `maxTotalScanBytes` (1 MB). Comments, `<script>`, and `<style>` bodies are skipped during HTML
///   attribute/control tokenization.
/// - Matching runs `O(K * S)` across extracted signal pools, bounded by `ArtifactKindSpec.maxItems` (32)
///   per checklist group (at most 128 items total).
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

    private struct SignalPool {
        var exact = Set<String>()
        var list: [String] = []

        mutating func add(_ raw: String) {
            let norm = ArtifactSpecEvaluator.normalize(raw)
            guard !norm.isEmpty, exact.insert(norm).inserted else { return }
            list.append(norm)
        }

        func matches(needle: String) -> Bool {
            if exact.contains(needle) { return true }
            let paddedNeedle = " " + needle + " "
            for candidate in list {
                let paddedHay = " " + candidate + " "
                if paddedHay.contains(paddedNeedle) { return true }
            }
            return false
        }
    }

    private struct Signals {
        var covers = SignalPool()
        var frameMeta = SignalPool()
        var dials = SignalPool()
        var dataSurfaces = SignalPool()
        var dataModes = SignalPool()
        var dataStates = SignalPool()
        var colorSchemes = SignalPool()
        var controls = SignalPool()
        var headings = SignalPool()

        func matches(_ target: String, group: String) -> Bool {
            let needle = ArtifactSpecEvaluator.normalize(target)
            guard !needle.isEmpty else { return false }
            let pools: [SignalPool] = switch group {
            case "surfaces": [covers, frameMeta, dataSurfaces, controls]
            case "modes": [covers, dials, dataModes, colorSchemes, controls, frameMeta]
            case "states": [covers, dials, dataStates, controls, frameMeta]
            case "sections": [headings, covers, frameMeta]
            default: [covers, frameMeta, dials, dataSurfaces, dataModes, dataStates, colorSchemes, controls, headings]
            }
            return pools.contains { $0.matches(needle: needle) }
        }

        static func extract(from files: [String: Data], kind: ArtifactKind) -> Signals {
            var signals = Signals()
            if let designData = files[ArtifactDesign.file] {
                let design = ArtifactDesign(reading: designData)
                for frame in design.frames {
                    if let covers = frame.covers {
                        for item in covers { signals.covers.add(item) }
                    }
                    signals.frameMeta.add(frame.name)
                    if let page = frame.page { signals.frameMeta.add(page) }
                    let stem = (frame.file as NSString).lastPathComponent
                    let base = (stem as NSString).deletingPathExtension
                    signals.frameMeta.add(base)
                }
                for dial in design.dials {
                    signals.dials.add(dial.id)
                    signals.dials.add(dial.name)
                    switch dial.kind {
                    case .choice(_, let options), .color(_, let options):
                        for option in options { signals.dials.add(option) }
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
                let isMarkdown = low.hasSuffix(".md") || low.hasSuffix(".markdown") || (kind == .doc && low.hasSuffix(".txt"))
                guard isHTML || isCSS || isMarkdown else { continue }
                let take = min(data.count, min(maxScanBytesPerFile, maxTotalScanBytes - scannedBytes))
                scannedBytes += take
                let text = String(decoding: data.prefix(take), as: UTF8.self)
                if isMarkdown {
                    extractMarkdown(text, into: &signals)
                }
                if isCSS {
                    extractColorSchemes(strippingCSSComments(text).lowercased(), into: &signals)
                }
                if isHTML {
                    extractHTMLSignals(text, into: &signals)
                }
            }
            return signals
        }

        private static func extractMarkdown(_ text: String, into signals: inout Signals) {
            var fenceMarker: Character?
            var fenceLength = 0
            for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                // CommonMark allows at most 3 leading ASCII spaces for fences and ATX headings (4 spaces or tab = code block).
                var idx = rawLine.startIndex
                var leadingSpaces = 0
                while idx < rawLine.endIndex, rawLine[idx] == " ", leadingSpaces < 4 {
                    leadingSpaces += 1
                    idx = rawLine.index(after: idx)
                }
                let isIndentedCode = leadingSpaces >= 4 || (idx < rawLine.endIndex && rawLine[idx] == "\t")
                let line = rawLine[idx...]

                if !isIndentedCode, let first = line.first, first == "`" || first == "~" {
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
                            if info == "mermaid" { signals.headings.add("mermaid") }
                        }
                        continue
                    }
                }
                guard fenceMarker == nil, !isIndentedCode else { continue }
                let hashes = line.prefix(while: { $0 == "#" }).count
                if (1...6).contains(hashes) {
                    let rest = line.dropFirst(hashes)
                    if rest.first == " " || rest.first == "\t" {
                        let title = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleaned = title.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        signals.headings.add(cleaned)
                    }
                }
            }
        }

        private static func extractColorSchemes(_ lower: String, into signals: inout Signals) {
            var cursor = lower.startIndex
            while let hit = lower.range(of: "prefers-color-scheme", range: cursor..<lower.endIndex) {
                let tailEnd = lower.index(hit.upperBound, offsetBy: 24, limitedBy: lower.endIndex) ?? lower.endIndex
                let slice = lower[hit.upperBound..<tailEnd]
                if slice.contains("dark") { signals.colorSchemes.add("dark") }
                if slice.contains("light") { signals.colorSchemes.add("light") }
                cursor = tailEnd
            }
            cursor = lower.startIndex
            while let hit = lower.range(of: "color-scheme", range: cursor..<lower.endIndex) {
                var idx = hit.upperBound
                while idx < lower.endIndex, lower[idx] == " " || lower[idx] == "\t" {
                    idx = lower.index(after: idx)
                }
                guard idx < lower.endIndex, lower[idx] == ":" else {
                    cursor = idx
                    continue
                }
                let start = lower.index(after: idx)
                let limit = lower.index(start, offsetBy: 32, limitedBy: lower.endIndex) ?? lower.endIndex
                var end = start
                while end < limit, !";}\n\"'".contains(lower[end]) {
                    end = lower.index(after: end)
                }
                let value = lower[start..<end]
                if value.contains("dark") { signals.colorSchemes.add("dark") }
                if value.contains("light") { signals.colorSchemes.add("light") }
                cursor = end
            }
        }

        /// Removes CSS `/* ... */` comments in one forward pass so commented schemes are ignored.
        private static func strippingCSSComments(_ css: String) -> String {
            let bytes = Array(css.utf8)
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var i = 0
            while i < bytes.count {
                if bytes[i] == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2A { // '/*'
                    i += 2
                    while i < bytes.count {
                        if bytes[i] == 0x2A, i + 1 < bytes.count, bytes[i + 1] == 0x2F { // '*/'
                            i += 2
                            break
                        }
                        i += 1
                    }
                    continue
                }
                out.append(bytes[i])
                i += 1
            }
            return String(decoding: out, as: UTF8.self)
        }

        /// Strictly forward-only O(n) HTML tokenizer over UTF-8 bytes.
        /// - Skips HTML comments (`<!-- ... -->`) and `<script>` bodies completely.
        /// - Extracts `prefers-color-scheme` / `color-scheme:` strictly from `<style>` bodies (with CSS comments stripped)
        ///   and inline `style` attributes.
        /// - Commits opening-tag attributes only after the closing `>` is observed.
        /// - Bounds active control-label captures (`maxActiveCaptures`) so deeply nested tags stay strictly O(n).
        private static func extractHTMLSignals(_ html: String, into signals: inout Signals) {
            let bytes = Array(html.utf8)
            let count = bytes.count
            var i = 0
            var skippingRawTag: [UInt8]? = nil // "script" or "style"
            var currentStyleBytes: [UInt8] = []

            struct TextCapture {
                let tag: [UInt8]
                var depth: Int
                var text: [UInt8]
            }
            var captures: [TextCapture] = []
            var captureCountByTag: [[UInt8]: Int] = [:]
            let maxActiveCaptures = 8
            let maxCaptureBytes = 160

            func isASCIIAlpha(_ b: UInt8) -> Bool { (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) }
            func isNameChar(_ b: UInt8) -> Bool { isASCIIAlpha(b) || (0x30...0x39).contains(b) || b == 0x2D || b == 0x5F || b == 0x3A }
            func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C }
            func toLower(_ b: UInt8) -> UInt8 { (0x41...0x5A).contains(b) ? (b + 32) : b }

            func matchesBytes(_ pos: Int, _ literal: [UInt8]) -> Bool {
                guard pos + literal.count <= count else { return false }
                for k in 0..<literal.count where toLower(bytes[pos + k]) != literal[k] { return false }
                return true
            }

            let commentOpen = Array("<!--".utf8)
            let commentClose = Array("-->".utf8)
            let scriptTag = Array("script".utf8)
            let styleTag = Array("style".utf8)
            let buttonTag = Array("button".utf8)

            func appendCaptureText(_ chunk: UInt8) {
                for idx in captures.indices where captures[idx].text.count < maxCaptureBytes {
                    captures[idx].text.append(chunk)
                }
            }

            while i < count {
                // Inside <script> or <style>: ignore everything except closing tag (buffer <style> for scheme scan).
                if let rawTag = skippingRawTag {
                    if bytes[i] == 0x3C, i + 2 + rawTag.count < count, bytes[i + 1] == 0x2F, matchesBytes(i + 2, rawTag) {
                        var j = i + 2 + rawTag.count
                        if j < count, bytes[j] == 0x3E || isSpace(bytes[j]) {
                            while j < count, bytes[j] != 0x3E { j += 1 }
                            i = j < count ? j + 1 : count
                            if rawTag == styleTag, !currentStyleBytes.isEmpty {
                                let styleText = String(decoding: currentStyleBytes, as: UTF8.self)
                                extractColorSchemes(strippingCSSComments(styleText).lowercased(), into: &signals)
                                currentStyleBytes.removeAll(keepingCapacity: true)
                            }
                            skippingRawTag = nil
                            continue
                        }
                    }
                    if rawTag == styleTag, currentStyleBytes.count < maxScanBytesPerFile {
                        currentStyleBytes.append(bytes[i])
                    }
                    i += 1
                    continue
                }

                if bytes[i] != 0x3C { // '<'
                    if !captures.isEmpty {
                        appendCaptureText(bytes[i])
                    }
                    i += 1
                    continue
                }

                // HTML comment <!-- ... -->
                if matchesBytes(i, commentOpen) {
                    i += commentOpen.count
                    while i < count {
                        if matchesBytes(i, commentClose) {
                            i += commentClose.count
                            break
                        }
                        i += 1
                    }
                    continue
                }

                // Other declaration / processing instruction (e.g. <!doctype ...>, <?xml ...>)
                if i + 1 < count, bytes[i + 1] == 0x21 || bytes[i + 1] == 0x3F {
                    i += 2
                    while i < count, bytes[i] != 0x3E { i += 1 }
                    if i < count { i += 1 }
                    continue
                }

                // Closing tag </name>
                if i + 1 < count, bytes[i + 1] == 0x2F {
                    var j = i + 2
                    var tagName: [UInt8] = []
                    while j < count, isNameChar(bytes[j]) {
                        tagName.append(toLower(bytes[j]))
                        j += 1
                    }
                    while j < count, bytes[j] != 0x3E { j += 1 }
                    i = j < count ? j + 1 : count
                    if !captures.isEmpty {
                        if let active = captureCountByTag[tagName], active > 0 {
                            for idx in captures.indices.reversed() where captures[idx].tag == tagName {
                                captures[idx].depth -= 1
                                if captures[idx].depth <= 0 {
                                    let finished = captures.remove(at: idx)
                                    let next = active - 1
                                    captureCountByTag[tagName] = next > 0 ? next : nil
                                    signals.controls.add(String(decoding: finished.text, as: UTF8.self))
                                }
                                break
                            }
                        }
                        appendCaptureText(0x20)
                    }
                    continue
                }

                // Opening tag <name attr=val ...>
                guard i + 1 < count, isASCIIAlpha(bytes[i + 1]) else {
                    i += 1
                    continue
                }
                var j = i + 1
                var tagName: [UInt8] = []
                while j < count, isNameChar(bytes[j]) {
                    tagName.append(toLower(bytes[j]))
                    j += 1
                }

                var isTabRole = false
                var isSelfClosing = false
                var sawTagEnd = false
                var pendingSurfaces: [String] = []
                var pendingStates: [String] = []
                var pendingModes: [String] = []
                var pendingInlineStyles: [String] = []

                // Parse attributes forward strictly once; commit only if `sawTagEnd` is true.
                while j < count {
                    while j < count, isSpace(bytes[j]) { j += 1 }
                    guard j < count else { break }
                    if bytes[j] == 0x3E { // '>'
                        j += 1
                        sawTagEnd = true
                        break
                    }
                    if bytes[j] == 0x2F { // '/>'
                        j += 1
                        if j < count, bytes[j] == 0x3E {
                            isSelfClosing = true
                            j += 1
                            sawTagEnd = true
                            break
                        }
                        continue
                    }

                    var attrName: [UInt8] = []
                    while j < count, isNameChar(bytes[j]) {
                        attrName.append(toLower(bytes[j]))
                        j += 1
                    }
                    if attrName.isEmpty {
                        j += 1
                        continue
                    }
                    while j < count, isSpace(bytes[j]) { j += 1 }
                    var attrValStart = j
                    var attrValEnd = j
                    if j < count, bytes[j] == 0x3D { // '='
                        j += 1
                        while j < count, isSpace(bytes[j]) { j += 1 }
                        if j < count, bytes[j] == 0x22 || bytes[j] == 0x27 {
                            let quote = bytes[j]
                            j += 1
                            attrValStart = j
                            while j < count, bytes[j] != quote { j += 1 }
                            attrValEnd = j
                            if j < count { j += 1 }
                        } else {
                            attrValStart = j
                            while j < count, !isSpace(bytes[j]), bytes[j] != 0x3E { j += 1 }
                            attrValEnd = j
                        }
                    }

                    if attrValEnd > attrValStart {
                        let key = String(decoding: attrName, as: UTF8.self)
                        if key == "style" {
                            // Keep full inline style declarations within the file scan budget so color-scheme past byte 160 isn't dropped.
                            let boundedEnd = min(attrValEnd, attrValStart + maxScanBytesPerFile)
                            pendingInlineStyles.append(String(decoding: bytes[attrValStart..<boundedEnd], as: UTF8.self))
                        } else {
                            let boundedEnd = min(attrValEnd, attrValStart + maxCaptureBytes)
                            let value = String(decoding: bytes[attrValStart..<boundedEnd], as: UTF8.self)
                            switch key {
                            case "data-surface": pendingSurfaces.append(value)
                            case "data-state": pendingStates.append(value)
                            case "data-mode", "data-theme", "data-appearance", "data-scheme", "data-color-scheme":
                                pendingModes.append(value)
                            case "role":
                                if value.trimmingCharacters(in: .whitespaces).lowercased() == "tab" {
                                    isTabRole = true
                                }
                            default: break
                            }
                        }
                    }
                }

                i = j
                guard sawTagEnd else { break }

                for v in pendingSurfaces { signals.dataSurfaces.add(v) }
                for v in pendingStates { signals.dataStates.add(v) }
                for v in pendingModes { signals.dataModes.add(v) }
                for v in pendingInlineStyles { extractColorSchemes(strippingCSSComments(v).lowercased(), into: &signals) }

                if !isSelfClosing {
                    if tagName == scriptTag || tagName == styleTag {
                        skippingRawTag = tagName
                        currentStyleBytes.removeAll(keepingCapacity: true)
                        continue
                    }
                    if tagName == buttonTag || isTabRole {
                        if let active = captureCountByTag[tagName], active > 0,
                           let existing = captures.lastIndex(where: { $0.tag == tagName }) {
                            captures[existing].depth += 1
                        } else if captures.count < maxActiveCaptures {
                            captures.append(TextCapture(tag: tagName, depth: 1, text: []))
                            captureCountByTag[tagName, default: 0] += 1
                        }
                    } else if !captures.isEmpty {
                        appendCaptureText(0x20)
                    }
                }
            }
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
        let kitDir = ProjectKit.folder(for: projectID)
        if let data = readRelativeBoundedFile(base: kitDir, components: [fileName]),
           let decoded = decodeSpec(data) {
            return (decoded, .projectKit)
        }
        if let primary = AereProjects.project(projectID)?.folders.first?.url {
            if let data = readRelativeBoundedFile(base: primary, components: [".aere", "artifacts.json"]),
               let decoded = decodeSpec(data) {
                return (decoded, .repoFallback)
            }
        }
        return (ArtifactProjectSpec(), .none)
    }

    static func spec(for projectID: UUID?, kind: ArtifactKind) -> ArtifactKindSpec? {
        guard let projectID else { return nil }
        return load(for: projectID).spec.spec(for: kind)
    }

    /// Saves `spec` into Project Kit (`artifact-spec.json`). Deletes the override file when `spec.isEmpty`.
    /// Returns false on write/delete failure so callers never show unsaved state.
    @discardableResult
    static func save(_ spec: ArtifactProjectSpec, for projectID: UUID) -> Bool {
        let url = fileURL(for: projectID)
        let fm = FileManager.default
        if spec.isEmpty {
            do {
                try fm.removeItem(at: url)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                // Already absent.
            } catch {
                return false
            }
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
        let pinnedHandles = items.filter(\.pinned).map { AgentAttentionCaption.singleLine($0.handle, limit: 20) }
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
                if let base = kindSpec.base {
                    detail.insert("base \(AgentAttentionCaption.singleLine(base, limit: 20))", at: 0)
                }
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

    /// Directory-descriptor anchored, bounded read that rejects symlinks at the configured root
    /// directory and every relative path component (`.aere`, `artifacts.json`), plus hard links or oversized files.
    nonisolated static func readRelativeBoundedFile(base: URL, components: [String], limit: Int = maxFileBytes) -> Data? {
        guard !components.isEmpty else { return nil }
        var currentFD = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard currentFD >= 0 else { return nil }
        var baseStat = stat()
        guard fstat(currentFD, &baseStat) == 0, baseStat.st_mode & S_IFMT == S_IFDIR else {
            close(currentFD)
            return nil
        }

        for (index, component) in components.enumerated() {
            guard !component.isEmpty, component != ".", component != "..", !component.contains("/") else {
                close(currentFD)
                return nil
            }
            let isLast = index == components.count - 1
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (isLast ? 0 : O_DIRECTORY)
            let nextFD = component.withCString { openat(currentFD, $0, flags) }
            close(currentFD)
            guard nextFD >= 0 else { return nil }
            currentFD = nextFD

            var info = stat()
            guard fstat(currentFD, &info) == 0 else {
                close(currentFD)
                return nil
            }
            if isLast {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink <= 1, info.st_size >= 0, info.st_size <= limit else {
                    close(currentFD)
                    return nil
                }
            } else {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    close(currentFD)
                    return nil
                }
            }
        }

        defer { close(currentFD) }
        let handle = FileHandle(fileDescriptor: currentFD, closeOnDealloc: false)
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
