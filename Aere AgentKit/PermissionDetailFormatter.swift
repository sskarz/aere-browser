//
//  PermissionDetailFormatter.swift
//  AereAgentKit
//
//  Shared, strict, Linux-compatible formatter for permission prompt details across Mac and iOS:
//  - Aere MCP tools (`aere`, `aere_chat`, `aere_<hex>`, `MCP Tool <name>`) and generic MCP envelopes
//  - Arbitrary JSON objects/arrays (pure-Swift parser: no CFBoolean bridging, preserves duplicate keys,
//    bounded depth/nodes/keys/strings/bytes, explicit truncation notices)
//  - Bash / shell commands (quote-, escape-, and heredoc-aware pipeline splitting + token kinds)
//  - File paths (bidi-safe sanitization, optional cwd resolution and ~ abbreviation)
//
//  Display-only: never use this to grant permissions or match standing auto-allow rules.
//  Every key, argument, flag, and path stays visible, or an explicit truncation notice is emitted.
//

import Foundation

nonisolated public enum PermissionDetailFormatter {
    // MARK: - Limits

    public struct Limits: Equatable, Sendable {
        public var maxInputBytes: Int
        public var maxDepth: Int
        public var maxNodes: Int
        public var maxKeys: Int
        public var maxArrayItems: Int
        public var maxStringChars: Int
        public var maxOutputChars: Int
        public var shellWrapColumn: Int

        public static let `default` = Limits(
            maxInputBytes: 64 * 1024,
            maxDepth: 16,
            maxNodes: 512,
            maxKeys: 64,
            maxArrayItems: 64,
            maxStringChars: 4_000,
            maxOutputChars: 16_000,
            shellWrapColumn: 72
        )

        public init(
            maxInputBytes: Int = 64 * 1024,
            maxDepth: Int = 16,
            maxNodes: Int = 512,
            maxKeys: Int = 64,
            maxArrayItems: Int = 64,
            maxStringChars: Int = 4_000,
            maxOutputChars: Int = 16_000,
            shellWrapColumn: Int = 72
        ) {
            self.maxInputBytes = max(16, maxInputBytes)
            self.maxDepth = max(1, maxDepth)
            self.maxNodes = max(1, maxNodes)
            self.maxKeys = max(1, maxKeys)
            self.maxArrayItems = max(1, maxArrayItems)
            self.maxStringChars = max(16, maxStringChars)
            self.maxOutputChars = max(64, maxOutputChars)
            self.shellWrapColumn = max(24, shellWrapColumn)
        }
    }

    // MARK: - Output Models

    public enum FormatKind: Equatable, Sendable {
        case empty
        case aereMCP(tool: String, server: String?)
        case mcpEnvelope(server: String, tool: String)
        case json
        case shell
        case plain
    }

    public struct Field: Equatable, Sendable {
        public var label: String
        public var rawKey: String?
        public var value: String
        public var isMultiline: Bool
        public var isDuplicate: Bool
        public var isExtra: Bool

        public init(
            label: String,
            rawKey: String? = nil,
            value: String,
            isMultiline: Bool = false,
            isDuplicate: Bool = false,
            isExtra: Bool = false
        ) {
            self.label = label
            self.rawKey = rawKey
            self.value = value
            self.isMultiline = isMultiline
            self.isDuplicate = isDuplicate
            self.isExtra = isExtra
        }
    }

    public struct FormattedDetail: Equatable, Sendable {
        public var kind: FormatKind
        public var verb: String?
        public var fields: [Field]
        public var shell: FormattedShell?
        public var warnings: [String]
        public var isTruncated: Bool
        public var isMalformed: Bool
        public var hasDuplicateKeys: Bool

        public init(
            kind: FormatKind,
            verb: String? = nil,
            fields: [Field] = [],
            shell: FormattedShell? = nil,
            warnings: [String] = [],
            isTruncated: Bool = false,
            isMalformed: Bool = false,
            hasDuplicateKeys: Bool = false
        ) {
            self.kind = kind
            self.verb = verb
            self.fields = fields
            self.shell = shell
            self.warnings = warnings
            self.isTruncated = isTruncated
            self.isMalformed = isMalformed
            self.hasDuplicateKeys = hasDuplicateKeys
        }

        public struct RenderResult: Equatable, Sendable {
            public var text: String
            public var wasTruncated: Bool
            public var isComplete: Bool { !wasTruncated }

            public init(text: String, wasTruncated: Bool) {
                self.text = text
                self.wasTruncated = wasTruncated
            }
        }

        public var isEmpty: Bool {
            fields.isEmpty && (shell?.lines.isEmpty ?? true) && warnings.isEmpty
        }

        /// True only when nothing was truncated, malformed, or ambiguous from duplicate keys.
        public var isComplete: Bool {
            !isTruncated && !isMalformed && !hasDuplicateKeys && !(shell?.isTruncated ?? false)
        }

        /// Renders multi-line text together with whether the aggregate output fit within `maxChars`.
        /// Always includes BOTH `shell` and sibling `fields` so nothing is exempted from display or the cap.
        public func rendered(maxChars: Int = Limits.default.maxOutputChars) -> RenderResult {
            var lines: [String] = []
            if let shell {
                lines.append(shell.renderedText())
            }
            let quotesKeys: Bool
            switch kind {
            case .json, .mcpEnvelope: quotesKeys = true
            default: quotesKeys = false
            }
            for field in fields {
                let prefix = formattedLabel(for: field, quotesRegularKeys: quotesKeys)
                if field.isMultiline || field.value.contains("\n") {
                    lines.append("\(prefix):")
                    for line in field.value.split(separator: "\n", omittingEmptySubsequences: false) {
                        lines.append(line.isEmpty ? "" : "  " + line)
                    }
                } else if field.value.isEmpty {
                    lines.append("\(prefix): (empty)")
                } else {
                    lines.append("\(prefix): \(field.value)")
                }
            }
            for warning in warnings {
                lines.append(warning)
            }
            let joined = lines.joined(separator: "\n")
            let cap = max(0, maxChars)
            var out = ""
            var count = 0
            for scalar in joined.unicodeScalars {
                if count >= cap {
                    let remaining = joined.unicodeScalars.count - cap
                    let notice = "\n\u{26A0} Truncated (+\(remaining) more chars not shown)"
                    return RenderResult(text: out + notice, wasTruncated: true)
                }
                out.unicodeScalars.append(scalar)
                count += 1
            }
            return RenderResult(text: out, wasTruncated: false)
        }

        /// Human-readable multi-line text representation suitable for both Mac and iOS.
        public func renderedText(maxChars: Int = Limits.default.maxOutputChars) -> String {
            rendered(maxChars: maxChars).text
        }
    }

    /// Formats a field label so curated metadata labels can never collide with untrusted extra or raw keys.
    public static func formattedLabel(for field: Field, quotesRegularKeys: Bool) -> String {
        let escapedRaw = escapedQuotedString(field.rawKey ?? field.label)
        if field.isExtra && field.isDuplicate {
            return "Extra \(escapedRaw) (duplicate)"
        }
        if field.isExtra {
            return "Extra \(escapedRaw)"
        }
        if field.isDuplicate {
            return quotesRegularKeys ? "\(escapedRaw) (duplicate)" : "\(field.label) (duplicate \(escapedRaw))"
        }
        if quotesRegularKeys && field.rawKey != nil && field.rawKey != "ServerName" && field.rawKey != "ToolName" {
            return escapedRaw
        }
        return field.label
    }

    /// Escapes backslashes, quotes, and line breaks for unambiguous quoted display.
    public static func escapedQuotedString(_ text: String) -> String {
        var out = "\""
        out.reserveCapacity(text.utf8.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x27E8: out += "\u{27E8}U+27E8\u{27E9}"
            default:
                if shouldEscape(scalar) {
                    out += "\u{27E8}U+" + hex4(scalar.value) + "\u{27E9}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out.append("\"")
        return out
    }

    public enum ShellTokenKind: Equatable, Sendable {
        case plain
        case command
        case envVar
        case flag
        case string
        case variable
        case path
        case `operator`
        case redirect
        case comment
        case heredoc
    }

    public struct ShellToken: Equatable, Sendable {
        public var kind: ShellTokenKind
        public var text: String

        public init(kind: ShellTokenKind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public struct ShellLine: Equatable, Sendable {
        public var indent: Int
        public var tokens: [ShellToken]

        public init(indent: Int, tokens: [ShellToken]) {
            self.indent = indent
            self.tokens = tokens
        }

        public var text: String {
            String(repeating: " ", count: indent) + tokens.map(\.text).joined()
        }
    }

    public struct FormattedShell: Equatable, Sendable {
        public var lines: [ShellLine]
        public var isTruncated: Bool
        /// True when quoting/subshells/backticks spanned lines ambiguously; views must render neutrally without reflow.
        public var isUncertain: Bool
        public var warnings: [String]

        public init(lines: [ShellLine], isTruncated: Bool = false, isUncertain: Bool = false, warnings: [String] = []) {
            self.lines = lines
            self.isTruncated = isTruncated
            self.isUncertain = isUncertain
            self.warnings = warnings
        }

        public func renderedText() -> String {
            var out = lines.map(\.text)
            out.append(contentsOf: warnings)
            return out.joined(separator: "\n")
        }
    }

    // MARK: - Security Sanitization

    /// Streams scalar sanitization with explicit byte and output-scalar budgets (never materializes grapheme arrays).
    /// Escapes bidi overrides/isolates, zero-width/format chars, ANSI/control chars, `\r`, `\t`, odd spaces,
    /// private-use, unassigned, surrogates, and literal `⟨` (`U+27E8`) so markers can never be forged.
    /// Emoji ZWJ/VS-16 joiners are also escaped by default unless `preserveEmojiJoiners` is true.
    public static func sanitizeBounded(
        _ text: String,
        preserveNewlines: Bool = true,
        preserveEmojiJoiners: Bool = false,
        maxOutputScalars: Int = Limits.default.maxOutputChars,
        maxInputBytes: Int? = nil
    ) -> (text: String, wasTruncated: Bool) {
        var byteTruncated = false
        var source = text
        if let maxInputBytes, text.utf8.count > maxInputBytes {
            byteTruncated = true
            let prefix = text.utf8.prefix(max(0, maxInputBytes))
            source = String(decoding: prefix, as: UTF8.self)
        }
        if !byteTruncated && source.utf8.count <= maxOutputScalars {
            if preserveNewlines && source.utf8.allSatisfy({ ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x0A }) && !source.contains("\u{27E8}") {
                return (source, false)
            }
            if !preserveNewlines && source.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) && !source.contains("\u{27E8}") {
                return (source, false)
            }
        }
        var out = ""
        out.reserveCapacity(min(source.utf8.count, max(0, maxOutputScalars)))
        var emitted = 0
        var truncated = byteTruncated
        let cap = max(0, maxOutputScalars)
        var prevEmoji = false

        for scalar in source.unicodeScalars {
            let value = scalar.value
            let keepEmoji = preserveEmojiJoiners && prevEmoji && (value == 0x200D || value == 0xFE0F)
            let piece: String?
            if preserveNewlines && value == 0x0A {
                piece = nil
            } else if value == 0x27E8 {
                // Injective marker escaping: literal `⟨` can never imitate `⟨U+XXXX⟩`.
                piece = "\u{27E8}U+27E8\u{27E9}"
            } else if !keepEmoji && shouldEscape(scalar) {
                piece = "\u{27E8}U+" + hex4(value) + "\u{27E9}"
            } else {
                piece = nil
            }
            let addition = piece.map { $0.unicodeScalars.count } ?? 1
            if emitted + addition > cap {
                truncated = true
                break
            }
            if let piece {
                out += piece
            } else {
                out.unicodeScalars.append(scalar)
            }
            emitted += addition
            if value == 0x200D || value == 0xFE0F {
                // Keep emoji chain state across joiners.
            } else {
                prevEmoji = scalar.properties.isEmoji && !scalar.isASCII
            }
        }
        return (out, truncated)
    }

    /// Convenience wrapper around `sanitizeBounded` with no input byte truncation for short strings.
    public static func sanitize(_ text: String, preserveNewlines: Bool = true, preserveEmojiJoiners: Bool = false) -> String {
        sanitizeBounded(text, preserveNewlines: preserveNewlines, preserveEmojiJoiners: preserveEmojiJoiners, maxOutputScalars: max(text.utf8.count * 12, 64), maxInputBytes: nil).text
    }

    /// Streams raw bytes into sanitized text, rendering invalid UTF-8 sequences as reversible `⟨0xXX⟩` byte escapes.
    public static func sanitizeUTF8Bytes(
        _ data: Data,
        preserveNewlines: Bool = true,
        maxOutputScalars: Int = Limits.default.maxOutputChars
    ) -> (text: String, wasTruncated: Bool, hadInvalidUTF8: Bool) {
        let bytes = Array(data)
        var out = ""
        out.reserveCapacity(min(bytes.count, max(0, maxOutputScalars)))
        var i = 0
        var emitted = 0
        var truncated = false
        var hadInvalid = false
        let cap = max(0, maxOutputScalars)

        func emit(_ s: String) -> Bool {
            let count = s.unicodeScalars.count
            if emitted + count > cap {
                truncated = true
                return false
            }
            out += s
            emitted += count
            return true
        }

        while i < bytes.count {
            let b0 = bytes[i]
            if b0 < 0x80 {
                let scalar = Unicode.Scalar(b0)
                if preserveNewlines && b0 == 0x0A {
                    if !emit("\n") { break }
                } else if shouldEscape(scalar) {
                    if !emit("\u{27E8}U+" + hex4(UInt32(b0)) + "\u{27E9}") { break }
                } else {
                    if !emit(String(scalar)) { break }
                }
                i += 1
                continue
            }
            let expectedLength: Int
            if (0xC2...0xDF).contains(b0) { expectedLength = 2 }
            else if (0xE0...0xEF).contains(b0) { expectedLength = 3 }
            else if (0xF0...0xF4).contains(b0) { expectedLength = 4 }
            else { expectedLength = 0 }

            if expectedLength > 0, i + expectedLength <= bytes.count,
               let decoded = String(bytes: bytes[i..<(i + expectedLength)], encoding: .utf8),
               decoded.unicodeScalars.count == 1,
               let scalar = decoded.unicodeScalars.first {
                if scalar.value == 0x27E8 {
                    if !emit("\u{27E8}U+27E8\u{27E9}") { break }
                } else if shouldEscape(scalar) {
                    if !emit("\u{27E8}U+" + hex4(scalar.value) + "\u{27E9}") { break }
                } else {
                    if !emit(decoded) { break }
                }
                i += expectedLength
            } else {
                hadInvalid = true
                let hex = String(b0, radix: 16, uppercase: true)
                let padded = hex.count == 1 ? "0" + hex : hex
                if !emit("\u{27E8}0x\(padded)\u{27E9}") { break }
                i += 1
            }
        }
        return (out, truncated, hadInvalid)
    }

    private static func shouldEscape(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        // Explicit bidi controls, marks, isolates, CR/tab, literal escape opener, and invisible blanks.
        switch value {
        case 0x0009, 0x000D, 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4, 0x17B5,
             0x180E, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F,
             0x2028, 0x2029, 0x202A...0x202E, 0x2060...0x206F,
             0x27E8, 0x2800, 0x3164, 0xFE00...0xFE0F, 0xFEFF, 0xFFA0,
             0xE0000...0xE007F, 0xE0100...0xE01EF:
            return true
        default:
            break
        }
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
            return true
        case .spaceSeparator:
            return scalar != " "
        default:
            return false
        }
    }

    private static func hex4(_ value: UInt32) -> String {
        let raw = String(value, radix: 16, uppercase: true)
        return raw.count >= 4 ? raw : String(repeating: "0", count: 4 - raw.count) + raw
    }

    // MARK: - File Path Formatting

    /// Returns the exact sanitized path without silently rewriting symlinks or remote home prefixes.
    public static func formatPath(_ path: String, home: String? = nil, cwd: String? = nil) -> String {
        sanitizeBounded(path, preserveNewlines: false, maxOutputScalars: max(path.utf8.count * 12, 64), maxInputBytes: nil).text
    }

    /// Returns both the authoritative exact sanitized path and an optional display hint (never substituting for exact).
    public static func displayPath(_ path: String, home: String? = nil, cwd: String? = nil) -> (exact: String, hint: String?) {
        let exact = formatPath(path)
        var candidate = exact
        if let cwd, cwd.hasPrefix("/"), hasLeadingClimb(candidate) {
            let base = URL(fileURLWithPath: cwd, isDirectory: true)
            candidate = URL(fileURLWithPath: candidate, relativeTo: base).absoluteURL.standardized.path
        }
        if let home, !home.isEmpty, home != "/" {
            let normalizedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
            if candidate == normalizedHome {
                candidate = "~"
            } else if candidate.hasPrefix(normalizedHome + "/") {
                candidate = "~" + candidate.dropFirst(normalizedHome.count)
            }
        }
        return (exact, candidate == exact ? nil : candidate)
    }

    private static func hasLeadingClimb(_ text: String) -> Bool {
        text.hasPrefix("../") || text == ".."
    }

    // MARK: - High-level Tool Call Entry Point

    /// Formats a permission request's tool call (`title`, `kind`, `detail`, `input`) into a structured, safe view model.
    public static func formatToolCall(
        title: String,
        kind: String,
        detail: String?,
        input: String? = nil,
        cwd: String? = nil,
        home: String? = nil,
        limits: Limits = .default
    ) -> FormattedDetail {
        // Enforce byte budgets independently on title, input, and detail BEFORE trimming, parsing, or sanitizing.
        if title.utf8.count > limits.maxInputBytes {
            let bounded = sanitizeBounded(title, preserveNewlines: false, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            let extra = title.utf8.count - limits.maxInputBytes
            return FormattedDetail(
                kind: .plain,
                fields: bounded.text.isEmpty ? [] : [Field(label: "Title", value: bounded.text)],
                warnings: ["\u{26A0} Truncated (+\(extra) more bytes not shown)"],
                isTruncated: true,
                isMalformed: true
            )
        }
        if let input, input.utf8.count > limits.maxInputBytes {
            let bounded = sanitizeBounded(input, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            let extra = input.utf8.count - limits.maxInputBytes
            return FormattedDetail(
                kind: .plain,
                fields: bounded.text.isEmpty ? [] : [Field(label: "Raw", value: bounded.text, isMultiline: bounded.text.contains("\n"))],
                warnings: ["\u{26A0} Truncated (+\(extra) more bytes not shown)"],
                isTruncated: true,
                isMalformed: true
            )
        }
        if let detail, detail.utf8.count > limits.maxInputBytes {
            let bounded = sanitizeBounded(detail, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            let extra = detail.utf8.count - limits.maxInputBytes
            return FormattedDetail(
                kind: .plain,
                fields: bounded.text.isEmpty ? [] : [Field(label: "Raw", value: bounded.text, isMultiline: bounded.text.contains("\n"))],
                warnings: ["\u{26A0} Truncated (+\(extra) more bytes not shown)"],
                isTruncated: true,
                isMalformed: true
            )
        }
        let sourceRaw = input ?? detail ?? ""
        // Trimmed copies are used ONLY for syntax/tool recognition, never to replace exact source whitespace in display.
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = sourceRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerKind = kind.lowercased()

        // 1. Aere's own MCP tools (Antigravity envelope, prefixed title, or bare tool name).
        if let aere = parseAereMCPCall(title: trimmedTitle, kind: lowerKind, raw: raw, limits: limits) {
            return formatAereTool(
                tool: aere.tool,
                server: aere.server,
                arguments: aere.arguments,
                extraWarnings: aere.warnings,
                isTruncated: aere.isTruncated,
                isMalformed: aere.isMalformed,
                hasDuplicateKeys: aere.hasDuplicateKeys,
                limits: limits
            )
        }

        // 2. Non-Aere MCP envelopes (`ServerName`, `ToolName`, `Arguments`).
        if let envelope = parseMCPEnvelope(title: trimmedTitle, raw: raw, limits: limits) {
            return formatGenericMCPEnvelope(envelope, limits: limits)
        }

        // 3. Shell / bash commands.
        if lowerKind == "execute" {
            let trimmedRaw = raw
            if trimmedRaw.hasPrefix("{") {
                let parsed = parseJSON(trimmedRaw, limits: limits)
                if case .object(let entries)? = parsed.value, !parsed.isMalformed, !parsed.hasDuplicateKeys {
                    let commandKeys = ["command", "cmd", "CommandLine"]
                    let matching = entries.filter { commandKeys.contains($0.key) }
                    if matching.count == 1 {
                        let cmdValue = matching[0].value
                        if case .string(let cmd) = cmdValue, !cmd.isEmpty {
                            let shell = formatShell(cmd, limits: limits)
                            var warnings = parsed.warnings + shell.warnings
                            var truncated = parsed.isTruncated || shell.isTruncated
                            var extraFields: [Field] = []
                            var seen = Set<String>()
                            for entry in entries where !commandKeys.contains(entry.key) {
                                if entry.key == "cwd", let cwd, !cwd.isEmpty, case .string(let entryCwd) = entry.value,
                                   entryCwd.utf8.elementsEqual(cwd.utf8) {
                                    continue
                                }
                                let isDup = !seen.insert(entry.key).inserted
                                extraFields.append(field(forKey: entry.key, value: entry.value, label: entry.key, isDuplicate: isDup, isExtra: true, limits: limits, wasTruncated: &truncated))
                            }
                            if truncated && !warnings.contains(where: { $0.contains("Truncated") || $0.contains("deeper") }) {
                                warnings.append(truncationWarning)
                            }
                            return FormattedDetail(
                                kind: .shell,
                                verb: "run this",
                                fields: extraFields,
                                shell: shell,
                                warnings: warnings,
                                isTruncated: truncated,
                                isMalformed: parsed.isMalformed,
                                hasDuplicateKeys: parsed.hasDuplicateKeys
                            )
                        }
                        if case .array(let argv) = cmdValue, !argv.isEmpty, argv.allSatisfy({ if case .string = $0 { true } else { false } }) {
                            var warnings = parsed.warnings
                            var truncated = parsed.isTruncated
                            let argvLines = argv.enumerated().compactMap { index, item -> String? in
                                guard case .string(let part) = item else { return nil }
                                let escaped = escapedQuotedString(part)
                                return "argv[\(index)]: \(escaped)"
                            }
                            var fields: [Field] = [Field(label: "Command", rawKey: matching[0].key, value: argvLines.joined(separator: "\n"), isMultiline: true)]
                            var seen = Set<String>()
                            for entry in entries where !commandKeys.contains(entry.key) {
                                if entry.key == "cwd", let cwd, !cwd.isEmpty, case .string(let entryCwd) = entry.value,
                                   entryCwd.utf8.elementsEqual(cwd.utf8) {
                                    continue
                                }
                                let isDup = !seen.insert(entry.key).inserted
                                fields.append(field(forKey: entry.key, value: entry.value, label: entry.key, isDuplicate: isDup, isExtra: true, limits: limits, wasTruncated: &truncated))
                            }
                            if truncated && !warnings.contains(where: { $0.contains("Truncated") || $0.contains("deeper") }) {
                                warnings.append(truncationWarning)
                            }
                            return FormattedDetail(
                                kind: .json,
                                verb: "run this",
                                fields: fields,
                                warnings: warnings,
                                isTruncated: truncated,
                                isMalformed: parsed.isMalformed,
                                hasDuplicateKeys: parsed.hasDuplicateKeys
                            )
                        }
                    }
                }
                return formatParsedJSON(parsed, kind: .json, limits: limits)
            }
            // Preserve exact untrimmed source whitespace/newlines/tabs for non-JSON shell commands.
            // Fall back to title only when the original source itself is absent/empty.
            let commandText = sourceRaw.isEmpty ? title : sourceRaw
            if commandText.isEmpty {
                return FormattedDetail(kind: .empty)
            }
            let shell = formatShell(commandText, limits: limits)
            return FormattedDetail(
                kind: .shell,
                verb: "run this",
                shell: shell,
                warnings: shell.warnings,
                isTruncated: shell.isTruncated
            )
        }

        // 4. Empty / trivial arguments.
        if isEmptyJSONLiteral(raw) {
            return FormattedDetail(kind: .empty)
        }

        // 5. Arbitrary JSON objects / arrays.
        if raw.hasPrefix("{") || raw.hasPrefix("[") {
            let parsed = parseJSON(raw, limits: limits)
            return formatParsedJSON(parsed, kind: .json, limits: limits)
        }

        // 6. Plain text / file path fallback (preserve exact untrimmed source bytes/whitespace).
        if isFileKind(lowerKind) {
            let pathSource = sourceRaw.isEmpty ? title : sourceRaw
            let boundedPath = sanitizeBounded(pathSource, preserveNewlines: false, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            return FormattedDetail(
                kind: .plain,
                fields: [Field(label: "Path", value: boundedPath.text)],
                warnings: boundedPath.wasTruncated ? [truncationWarning] : [],
                isTruncated: boundedPath.wasTruncated
            )
        }
        let bounded = sanitizeBounded(sourceRaw, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
        return FormattedDetail(
            kind: .plain,
            fields: bounded.text.isEmpty ? [] : [Field(label: "Detail", value: bounded.text, isMultiline: bounded.text.contains("\n"))],
            warnings: bounded.wasTruncated ? [truncationWarning] : [],
            isTruncated: bounded.wasTruncated
        )
    }

    /// Formats raw UTF-8 JSON bytes (renders invalid UTF-8 bytes as reversible `⟨0xXX⟩` escapes).
    public static func formatJSON(data: Data, limits: Limits = .default) -> FormattedDetail {
        if let text = String(data: data, encoding: .utf8) {
            return formatJSON(text, limits: limits)
        }
        let bounded = sanitizeUTF8Bytes(data, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars)
        var warnings = ["\u{26A0} Non-UTF-8 bytes present"]
        if bounded.wasTruncated {
            warnings.append(truncationWarning)
        }
        return FormattedDetail(
            kind: .json,
            fields: bounded.text.isEmpty ? [] : [Field(label: "Raw", value: bounded.text, isMultiline: bounded.text.contains("\n"))],
            warnings: warnings,
            isTruncated: bounded.wasTruncated,
            isMalformed: true
        )
    }

    /// Formats an arbitrary JSON string (object, array, scalar, malformed, or truncated).
    /// Enforces `maxInputBytes` BEFORE trimming or scanning.
    public static func formatJSON(_ raw: String, limits: Limits = .default) -> FormattedDetail {
        if raw.utf8.count > limits.maxInputBytes {
            let bounded = sanitizeBounded(raw, preserveNewlines: true, maxOutputScalars: limits.maxOutputChars, maxInputBytes: limits.maxInputBytes)
            let extra = raw.utf8.count - limits.maxInputBytes
            return FormattedDetail(
                kind: .json,
                fields: bounded.text.isEmpty ? [] : [Field(label: "Raw", value: bounded.text, isMultiline: bounded.text.contains("\n"))],
                warnings: ["\u{26A0} Truncated (+\(extra) more bytes not shown)"],
                isTruncated: true,
                isMalformed: true
            )
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEmptyJSONLiteral(trimmed) {
            return FormattedDetail(kind: .empty)
        }
        let parsed = parseJSON(trimmed, limits: limits)
        return formatParsedJSON(parsed, kind: .json, limits: limits)
    }

    // MARK: - Aere MCP Tool Recognition

    public static let knownAereTools: Set<String> = [
        // Project & coordinator tools
        "list_threads", "read_thread", "start_thread", "message_thread", "read_reports",
        "propose_threads", "resolve_thread", "ask_coordinator", "report", "ask_person",
        "project_setup", "memory", "list_chats", "search_chats", "earlier_chat",
        // Artifact tools ("update_status" removed; kept here so older Mac hosts' requests still format cleanly)
        "create_artifact", "update_artifact", "edit_artifact", "list_artifacts", "read_artifact", "update_status",
        // Browser tools
        "browser_act", "browser_script", "navigate", "read", "page", "inspect", "console", "network",
        "find", "screenshot", "click", "hover", "drag", "type", "fill", "select", "key", "scroll",
        "wait", "tabs", "handoff", "run", "browser", "history", "batch",
    ]

    private static let aereCallKinds: Set<String> = ["", "other", "mcp", "think"]

    private static let aereTitlePrefixes = [
        "mcp__aere_chat__", "mcp_aere_chat_", "aere_chat.", "aere_chat/", "aere_chat: ", "aere_chat:",
        "mcp__aere__", "mcp_aere_", "aere.", "aere/", "aere: ", "aere:",
    ]

    public static func isAereServerName(_ server: String) -> Bool {
        if server == "aere" || server == "aere_chat" { return true }
        guard server.hasPrefix("aere_") else { return false }
        let suffix = server.dropFirst(5)
        return suffix.count >= 4 && suffix.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private struct ParsedAereCall {
        var tool: String
        var server: String?
        var arguments: [(key: String, value: JSONValue)]
        var warnings: [String]
        var isTruncated: Bool
        var isMalformed: Bool
        var hasDuplicateKeys: Bool
    }

    private struct ParsedMCPEnvelope {
        var server: String
        var tool: String
        var arguments: JSONValue?
        var argumentsRawString: String?
        var warnings: [String]
        var isTruncated: Bool
        var isMalformed: Bool
        var hasDuplicateKeys: Bool
    }

    private static func isSimpleToolName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLowercase || $0 == "_") }
    }

    private static func isEnvelopeTitle(_ title: String, matching tool: String) -> Bool {
        let lower = title.lowercased()
        let lowerTool = tool.lowercased()
        return lower == lowerTool || lower == "mcp tool \(lowerTool)"
    }

    private static func parseMCPEnvelope(title: String, raw: String, limits: Limits) -> ParsedMCPEnvelope? {
        guard raw.hasPrefix("{") else { return nil }
        let parsed = parseJSON(raw, limits: limits)
        guard case .object(let entries)? = parsed.value, !parsed.hasDuplicateKeys else { return nil }
        let keys = Set(entries.map(\.key))
        let allowed: Set<String> = ["Arguments", "ServerName", "ToolName"]
        guard keys.isSubset(of: allowed), keys.contains("ServerName"), keys.contains("ToolName") else { return nil }
        guard case .string(let server)? = entries.first(where: { $0.key == "ServerName" })?.value,
              !server.isEmpty,
              case .string(let toolRaw)? = entries.first(where: { $0.key == "ToolName" })?.value,
              !toolRaw.isEmpty else { return nil }
        guard isEnvelopeTitle(title, matching: toolRaw) else { return nil }

        let argValue = entries.first(where: { $0.key == "Arguments" })?.value
        var warnings = parsed.warnings
        var isTruncated = parsed.isTruncated
        var isMalformed = parsed.isMalformed
        var hasDup = parsed.hasDuplicateKeys
        var resolvedArgs: JSONValue? = argValue
        var rawArgString: String?

        if case .string(let text)? = argValue {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                resolvedArgs = .object([])
            } else {
                let inner = parseJSON(trimmed, limits: limits)
                if let value = inner.value, !inner.isMalformed {
                    resolvedArgs = value
                    warnings.append(contentsOf: inner.warnings)
                    isTruncated = isTruncated || inner.isTruncated
                    hasDup = hasDup || inner.hasDuplicateKeys
                } else {
                    resolvedArgs = nil
                    rawArgString = text
                    warnings.append(contentsOf: inner.warnings)
                    isTruncated = isTruncated || inner.isTruncated || looksTruncatedJSON(trimmed)
                    isMalformed = true
                }
            }
        } else if case .null? = argValue {
            resolvedArgs = .object([])
        }

        return ParsedMCPEnvelope(
            server: server,
            tool: toolRaw,
            arguments: resolvedArgs,
            argumentsRawString: rawArgString,
            warnings: warnings,
            isTruncated: isTruncated,
            isMalformed: isMalformed,
            hasDuplicateKeys: hasDup
        )
    }

    private static func parseAereMCPCall(title: String, kind: String, raw: String, limits: Limits) -> ParsedAereCall? {
        // Antigravity tags MCP calls with kind "execute" and wraps them in ServerName/ToolName/Arguments.
        if let envelope = parseMCPEnvelope(title: title, raw: raw, limits: limits) {
            let tool = envelope.tool.lowercased()
            guard isAereServerName(envelope.server), isSimpleToolName(tool), knownAereTools.contains(tool) else {
                return nil
            }
            if kind == "execute", !title.lowercased().hasPrefix("mcp tool ") {
                return nil
            }
            if case .object(let entries)? = envelope.arguments {
                return ParsedAereCall(
                    tool: tool,
                    server: envelope.server,
                    arguments: entries,
                    warnings: envelope.warnings,
                    isTruncated: envelope.isTruncated,
                    isMalformed: envelope.isMalformed,
                    hasDuplicateKeys: envelope.hasDuplicateKeys
                )
            }
            if envelope.arguments == nil, envelope.argumentsRawString == nil {
                return ParsedAereCall(
                    tool: tool,
                    server: envelope.server,
                    arguments: [],
                    warnings: envelope.warnings,
                    isTruncated: envelope.isTruncated,
                    isMalformed: envelope.isMalformed,
                    hasDuplicateKeys: envelope.hasDuplicateKeys
                )
            }
            // Arguments was a malformed JSON string or non-object: fall back to raw display with explicit warnings.
            return nil
        }

        guard aereCallKinds.contains(kind) else { return nil }
        guard let extracted = extractAereToolNameAndInlineArgs(from: title) else { return nil }
        let tool = extracted.tool
        guard knownAereTools.contains(tool) else { return nil }

        let argSource: String
        if !raw.isEmpty {
            argSource = raw
        } else if let inline = extracted.inlineArgs {
            argSource = inline
        } else {
            return ParsedAereCall(tool: tool, server: nil, arguments: [], warnings: [], isTruncated: false, isMalformed: false, hasDuplicateKeys: false)
        }

        if isEmptyJSONLiteral(argSource) {
            return ParsedAereCall(tool: tool, server: nil, arguments: [], warnings: [], isTruncated: false, isMalformed: false, hasDuplicateKeys: false)
        }
        let parsed = parseJSON(argSource, limits: limits)
        guard case .object(let entries)? = parsed.value else { return nil }
        return ParsedAereCall(
            tool: tool,
            server: nil,
            arguments: entries,
            warnings: parsed.warnings,
            isTruncated: parsed.isTruncated,
            isMalformed: parsed.isMalformed,
            hasDuplicateKeys: parsed.hasDuplicateKeys
        )
    }

    private static func extractAereToolNameAndInlineArgs(from title: String) -> (tool: String, inlineArgs: String?)? {
        let lower = title.lowercased()
        let rest: Substring
        if let prefix = aereTitlePrefixes.first(where: { lower.hasPrefix($0) }) {
            rest = title.dropFirst(prefix.count)
        } else {
            rest = title[...]
        }
        let namePart = rest.prefix { $0.isASCII && ($0.isLetter || $0 == "_") }
        let name = namePart.lowercased()
        guard !name.isEmpty, isSimpleToolName(name) else { return nil }
        let tail = rest.dropFirst(namePart.count).trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.isEmpty { return (name, nil) }
        if tail.hasPrefix("("), tail.hasSuffix(")") {
            let inner = String(tail.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            return (name, inner.isEmpty ? nil : inner)
        }
        if tail.hasPrefix("{"), tail.hasSuffix("}") {
            return (name, tail)
        }
        return nil
    }

    // MARK: - Formatting Aere Tools & Envelopes

    private static func formatAereTool(
        tool: String,
        server: String?,
        arguments: [(key: String, value: JSONValue)],
        extraWarnings: [String],
        isTruncated: Bool,
        isMalformed: Bool,
        hasDuplicateKeys: Bool,
        limits: Limits
    ) -> FormattedDetail {
        var warnings = extraWarnings
        var truncated = isTruncated
        let spec = aereToolSpec(for: tool, arguments: arguments)
        var fields: [Field] = []
        var consumedIndices = Set<Int>()
        var seenKeys = Set<String>()
        var duplicateKeys = Set<String>()

        // Track duplicates across the whole argument list.
        for entry in arguments {
            if !seenKeys.insert(entry.key).inserted {
                duplicateKeys.insert(entry.key)
            }
        }

        // First render known keys in curated logical order (first occurrence only; duplicates go explicitly after).
        for (key, label) in spec.orderedFields {
            guard let idx = arguments.firstIndex(where: { $0.key == key }), !consumedIndices.contains(idx) else { continue }
            consumedIndices.insert(idx)
            let entry = arguments[idx]
            let formatted = formatAereFieldValue(tool: tool, key: key, label: label, value: entry.value, limits: limits, wasTruncated: &truncated)
            fields.append(formatted)
        }

        // Then append EVERY remaining or duplicate key so nothing is ever hidden or silently dropped.
        for (idx, entry) in arguments.enumerated() where !consumedIndices.contains(idx) {
            let isDup = duplicateKeys.contains(entry.key)
            let isExtra = !spec.orderedFields.contains(where: { $0.key == entry.key })
            fields.append(field(forKey: entry.key, value: entry.value, label: entry.key, isDuplicate: isDup, isExtra: isExtra, limits: limits, wasTruncated: &truncated))
        }

        if !duplicateKeys.isEmpty && !warnings.contains(where: { $0.contains("Duplicate") }) {
            let list = duplicateKeys.sorted().map { sanitize($0, preserveNewlines: false) }.joined(separator: ", ")
            warnings.append("\u{26A0} Duplicate key(s): \(list)")
        }
        if truncated && !warnings.contains(where: { $0.contains("Truncated") || $0.contains("deeper") }) {
            warnings.append(truncationWarning)
        }

        return FormattedDetail(
            kind: .aereMCP(tool: tool, server: server),
            verb: spec.verb,
            fields: fields,
            warnings: warnings,
            isTruncated: truncated,
            isMalformed: isMalformed,
            hasDuplicateKeys: hasDuplicateKeys || !duplicateKeys.isEmpty
        )
    }

    private struct AereToolSpec {
        var verb: String
        var orderedFields: [(key: String, label: String)]
    }

    private static func aereToolSpec(for tool: String, arguments: [(key: String, value: JSONValue)]) -> AereToolSpec {
        func str(_ key: String) -> String? {
            guard case .string(let s)? = arguments.first(where: { $0.key == key })?.value else { return nil }
            let clean = sanitize(s, preserveNewlines: false).trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : String(clean.prefix(60))
        }
        func bool(_ key: String) -> Bool? {
            guard case .bool(let b)? = arguments.first(where: { $0.key == key })?.value else { return nil }
            return b
        }

        switch tool {
        case "message_thread":
            let verb: String
            if let project = str("project") {
                verb = "message project \u{201C}\(project)\u{201D}"
            } else if let thread = str("thread") {
                verb = "message thread \(thread)"
            } else {
                verb = "message a thread"
            }
            return AereToolSpec(verb: verb, orderedFields: [
                ("thread", "To"),
                ("project", "Project"),
                ("pass_on", "Forward"),
                ("text", "Message"),
            ])
        case "start_thread":
            return AereToolSpec(verb: "start a thread", orderedFields: [
                ("title", "Title"),
                ("agent", "Agent"),
                ("workplace", "Workplace"),
                ("pass_on", "Forward"),
                ("task", "Task"),
            ])
        case "report":
            let verb = bool("done") == true ? "report back and finish" : "report back"
            return AereToolSpec(verb: verb, orderedFields: [
                ("done", "Done"),
                ("text", "Report"),
            ])
        case "ask_coordinator":
            return AereToolSpec(verb: "ask the coordinator", orderedFields: [
                ("question", "Question"),
            ])
        case "ask_person":
            return AereToolSpec(verb: "ask you something", orderedFields: [
                ("question", "Question"),
                ("options", "Choices"),
            ])
        case "update_status":
            return AereToolSpec(verb: "update its status", orderedFields: [
                ("text", "Status"),
            ])
        case "read_thread":
            let thread = str("thread").map { "thread \($0)" } ?? "a thread"
            return AereToolSpec(verb: "read \(thread)", orderedFields: [
                ("thread", "Thread"),
                ("last", "Last"),
            ])
        case "list_threads":
            return AereToolSpec(verb: "list threads", orderedFields: [])
        case "read_reports":
            return AereToolSpec(verb: "read reports", orderedFields: [])
        case "propose_threads":
            return AereToolSpec(verb: "suggest threads", orderedFields: [
                ("threads", "Threads"),
            ])
        case "resolve_thread":
            let thread = str("thread").map { "thread \($0)" } ?? "a thread"
            let action = bool("reopen") == true ? "reopen" : "resolve"
            return AereToolSpec(verb: "\(action) \(thread)", orderedFields: [
                ("thread", "Thread"),
                ("reopen", "Reopen"),
            ])
        case "memory":
            let verb: String
            switch (str("command") ?? "").lowercased() {
            case "create": verb = "save a note in memory"
            case "str_replace": verb = "update memory"
            case "delete": verb = "delete from memory"
            default: verb = "read memory"
            }
            return AereToolSpec(verb: verb, orderedFields: [
                ("command", "Command"),
                ("path", "Path"),
                ("old_str", "Find"),
                ("new_str", "Replace"),
                ("file_text", "Content"),
            ])
        case "create_artifact":
            return AereToolSpec(verb: "save an artifact", orderedFields: [
                ("title", "Title"),
                ("kind", "Kind"),
                ("path", "Path"),
                ("summary", "Summary"),
                ("content", "Content"),
                ("open", "Open"),
            ])
        case "update_artifact":
            let art = str("artifact") ?? "an artifact"
            return AereToolSpec(verb: "update \(art)", orderedFields: [
                ("artifact", "Artifact"),
                ("file", "File"),
                ("title", "Title"),
                ("path", "Path"),
                ("summary", "Summary"),
                ("note", "Note"),
                ("content", "Content"),
            ])
        case "edit_artifact":
            let art = str("artifact") ?? "an artifact"
            return AereToolSpec(verb: "edit \(art)", orderedFields: [
                ("artifact", "Artifact"),
                ("file", "File"),
                ("note", "Note"),
                ("edits", "Edits"),
            ])
        case "read_artifact":
            let art = str("artifact") ?? "an artifact"
            return AereToolSpec(verb: "read \(art)", orderedFields: [
                ("artifact", "Artifact"),
                ("file", "File"),
                ("version", "Version"),
                ("picture", "Picture"),
            ])
        case "list_artifacts":
            return AereToolSpec(verb: "list artifacts", orderedFields: [
                ("query", "Query"),
                ("made_by", "Made by"),
                ("last", "Last"),
            ])
        case "project_setup":
            let verb = arguments.isEmpty ? "view project setup" : "change project setup"
            return AereToolSpec(verb: verb, orderedFields: [
                ("kind", "Kind"),
                ("action", "Action"),
                ("with", "With"),
            ])
        case "earlier_chat":
            return AereToolSpec(verb: "search earlier chats", orderedFields: [
                ("query", "Query"),
            ])
        case "list_chats":
            return AereToolSpec(verb: "list chats", orderedFields: [
                ("last", "Last"),
            ])
        case "search_chats":
            return AereToolSpec(verb: "search chats", orderedFields: [
                ("query", "Query"),
                ("last", "Last"),
            ])
        case "browser_act":
            return AereToolSpec(verb: "use Aere\u{2019}s browser", orderedFields: [
                ("action", "Action"),
                ("on", "On"),
            ])
        case "browser_script":
            return AereToolSpec(verb: "run a script in Aere", orderedFields: [
                ("on", "On"),
                ("code", "Script"),
            ])
        case "navigate":
            return AereToolSpec(verb: "open a page in Aere", orderedFields: [
                ("url", "URL"),
            ])
        default:
            return AereToolSpec(verb: "use Aere\u{2019}s \(tool) tool", orderedFields: [])
        }
    }

    private static func formatAereFieldValue(tool: String, key: String, label: String, value: JSONValue, limits: Limits, wasTruncated: inout Bool) -> Field {
        if tool == "ask_person", key == "options", case .array(let items) = value {
            let formatted = items.enumerated().map { idx, item in
                "\(idx + 1). \(prettyValue(item, indent: 0, limits: limits, wasTruncated: &wasTruncated))"
            }.joined(separator: "\n")
            return Field(label: label, rawKey: key, value: formatted, isMultiline: items.count > 1 || formatted.contains("\n"))
        }
        if case .bool(let flag) = value, ["done", "reopen", "open", "picture"].contains(key) {
            return Field(label: label, rawKey: key, value: flag ? "Yes" : "No")
        }
        return field(forKey: key, value: value, label: label, isDuplicate: false, isExtra: false, limits: limits, wasTruncated: &wasTruncated)
    }

    private static func formatGenericMCPEnvelope(_ envelope: ParsedMCPEnvelope, limits: Limits) -> FormattedDetail {
        var fields: [Field] = [
            Field(label: "Server", rawKey: "ServerName", value: sanitize(envelope.server, preserveNewlines: false)),
            Field(label: "Tool", rawKey: "ToolName", value: sanitize(envelope.tool, preserveNewlines: false)),
        ]
        var warnings = envelope.warnings
        var truncated = envelope.isTruncated
        if let args = envelope.arguments {
            switch args {
            case .object(let entries):
                var seen = Set<String>()
                var dups = Set<String>()
                for entry in entries {
                    let isDup = !seen.insert(entry.key).inserted
                    if isDup { dups.insert(entry.key) }
                    fields.append(field(forKey: entry.key, value: entry.value, label: entry.key, isDuplicate: isDup, isExtra: false, limits: limits, wasTruncated: &truncated))
                }
                if !dups.isEmpty && !warnings.contains(where: { $0.contains("Duplicate") }) {
                    warnings.append("\u{26A0} Duplicate key(s): \(dups.sorted().map { sanitize($0, preserveNewlines: false) }.joined(separator: ", "))")
                }
            default:
                let formatted = prettyValue(args, indent: 0, limits: limits, wasTruncated: &truncated)
                if !formatted.isEmpty && formatted != "[]" && formatted != "null" {
                    fields.append(Field(label: "Arguments", rawKey: "Arguments", value: formatted, isMultiline: formatted.contains("\n")))
                }
            }
        } else if let rawArgs = envelope.argumentsRawString {
            let cleaned = sanitize(rawArgs, preserveNewlines: true)
            let clipped = clipString(cleaned, maxChars: limits.maxStringChars)
            fields.append(Field(label: "Arguments", rawKey: "Arguments", value: clipped.text, isMultiline: true))
            if clipped.wasTruncated {
                truncated = true
            }
        }
        if truncated && !warnings.contains(where: { $0.contains("Truncated") || $0.contains("deeper") }) {
            warnings.append(truncationWarning)
        }
        return FormattedDetail(
            kind: .mcpEnvelope(server: envelope.server, tool: envelope.tool),
            fields: fields,
            warnings: warnings,
            isTruncated: truncated,
            isMalformed: envelope.isMalformed,
            hasDuplicateKeys: envelope.hasDuplicateKeys
        )
    }

    // MARK: - Formatting Parsed JSON

    private static let truncationWarning = "\u{26A0} Truncated \u{2014} not all arguments are shown"

    private static func formatParsedJSON(_ parsed: JSONParseResult, kind: FormatKind, limits: Limits) -> FormattedDetail {
        if parsed.isMalformed && parsed.value == nil {
            let cleaned = sanitize(parsed.rawFallback, preserveNewlines: true)
            let clipped = clipString(cleaned, maxChars: limits.maxStringChars)
            var warnings = parsed.warnings
            if clipped.wasTruncated && !warnings.contains(where: { $0.contains("Truncated") }) {
                warnings.append(truncationWarning)
            }
            return FormattedDetail(
                kind: kind,
                fields: clipped.text.isEmpty ? [] : [Field(label: "Raw", value: clipped.text, isMultiline: clipped.text.contains("\n"))],
                warnings: warnings,
                isTruncated: parsed.isTruncated || clipped.wasTruncated,
                isMalformed: true,
                hasDuplicateKeys: parsed.hasDuplicateKeys
            )
        }
        guard let value = parsed.value else {
            return FormattedDetail(kind: .empty, warnings: parsed.warnings, isTruncated: parsed.isTruncated, isMalformed: parsed.isMalformed)
        }
        var fields: [Field] = []
        var truncated = parsed.isTruncated
        switch value {
        case .object(let entries):
            var seen = Set<String>()
            for entry in entries {
                let isDup = !seen.insert(entry.key).inserted
                fields.append(field(forKey: entry.key, value: entry.value, label: entry.key, isDuplicate: isDup, isExtra: false, limits: limits, wasTruncated: &truncated))
            }
        case .array(let items):
            let formatted = prettyArray(items, indent: 0, limits: limits, wasTruncated: &truncated)
            fields.append(Field(label: "Items", value: formatted, isMultiline: formatted.contains("\n")))
        default:
            let formatted = prettyValue(value, indent: 0, limits: limits, wasTruncated: &truncated)
            fields.append(Field(label: "Value", value: formatted, isMultiline: formatted.contains("\n")))
        }
        var warnings = parsed.warnings
        if truncated && !warnings.contains(where: { $0.contains("Truncated") || $0.contains("deeper") }) {
            warnings.append(truncationWarning)
        }
        return FormattedDetail(
            kind: kind,
            fields: fields,
            warnings: warnings,
            isTruncated: truncated,
            isMalformed: parsed.isMalformed,
            hasDuplicateKeys: parsed.hasDuplicateKeys
        )
    }

    private static func field(
        forKey rawKey: String,
        value: JSONValue,
        label: String,
        isDuplicate: Bool,
        isExtra: Bool,
        limits: Limits,
        wasTruncated: inout Bool
    ) -> Field {
        let safeLabel = sanitize(label, preserveNewlines: false)
        let safeRawKey = sanitize(rawKey, preserveNewlines: false)
        let rendered = prettyValue(value, indent: 0, limits: limits, wasTruncated: &wasTruncated)
        return Field(
            label: safeLabel,
            rawKey: safeRawKey,
            value: rendered,
            isMultiline: rendered.contains("\n"),
            isDuplicate: isDuplicate,
            isExtra: isExtra
        )
    }

        private static func prettyValue(_ value: JSONValue, indent: Int, limits: Limits, wasTruncated: inout Bool) -> String {
        switch value {
        case .string(let text):
            let bounded = sanitizeBounded(text, preserveNewlines: true, maxOutputScalars: limits.maxStringChars)
            if bounded.wasTruncated {
                wasTruncated = true
                let extra = max(0, text.unicodeScalars.count - limits.maxStringChars)
                return bounded.text + "\u{2026} (+\(extra) more chars not shown)"
            }
            return bounded.text
        case .escapedParts(let parts):
            return renderEscapedParts(parts, maxOutputScalars: limits.maxStringChars, wasTruncated: &wasTruncated)
        case .number(let raw):
            return sanitize(raw, preserveNewlines: false)
        case .bool(let flag):
            return flag ? "true" : "false"
        case .null:
            return "null"
        case .truncatedRaw(let snippet):
            wasTruncated = true
            return sanitizeBounded(snippet, preserveNewlines: true, maxOutputScalars: limits.maxStringChars).text
        case .object(let entries):
            if entries.isEmpty { return "{}" }
            if entries.count == 1, isScalar(entries[0].value), indent < 2 {
                let k = escapedQuotedString(entries[0].key)
                let v = inlineScalar(entries[0].value, limits: limits, wasTruncated: &wasTruncated)
                if k.count + v.count <= 48 && !v.contains("\n") {
                    return "{\(k): \(v)}"
                }
            }
            let pad = String(repeating: "  ", count: indent + 1)
            let closePad = String(repeating: "  ", count: indent)
            var lines: [String] = ["{"]
            for (idx, entry) in entries.enumerated() {
                let k = escapedQuotedString(entry.key)
                let v = prettyNestedValue(entry.value, indent: indent + 1, limits: limits, wasTruncated: &wasTruncated)
                let comma = idx + 1 < entries.count ? "," : ""
                lines.append("\(pad)\(k): \(v)\(comma)")
            }
            lines.append("\(closePad)}")
            return lines.joined(separator: "\n")
        case .array(let items):
            return prettyArray(items, indent: indent, limits: limits, wasTruncated: &wasTruncated)
        }
    }

    private static func prettyNestedValue(_ value: JSONValue, indent: Int, limits: Limits, wasTruncated: inout Bool) -> String {
        switch value {
        case .string(let text):
            let bounded = sanitizeBounded(text, preserveNewlines: true, maxOutputScalars: limits.maxStringChars)
            if bounded.wasTruncated { wasTruncated = true }
            if bounded.text.contains("\n") {
                let pad = String(repeating: "  ", count: indent + 1)
                let extra = max(0, text.unicodeScalars.count - limits.maxStringChars)
                let suffix = bounded.wasTruncated ? "\n\(pad)\u{2026} (+\(extra) more chars not shown)" : ""
                return "\n" + bounded.text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n") + suffix
            }
            let quoted = escapedQuotedString(text)
            if quoted.count > limits.maxStringChars + 2 {
                wasTruncated = true
                return String(quoted.prefix(limits.maxStringChars)) + "\u{2026} (truncated)"
            }
            return quoted
        case .escapedParts(let parts):
            let rendered = renderEscapedParts(parts, maxOutputScalars: limits.maxStringChars, wasTruncated: &wasTruncated)
            return "\"\(rendered)\""
        default:
            return prettyValue(value, indent: indent, limits: limits, wasTruncated: &wasTruncated)
        }
    }

    private static func prettyArray(_ items: [JSONValue], indent: Int, limits: Limits, wasTruncated: inout Bool) -> String {
        if items.isEmpty { return "[]" }
        if items.allSatisfy(isScalar) {
            let parts = items.map { inlineScalar($0, limits: limits, wasTruncated: &wasTruncated) }
            let inline = "[" + parts.joined(separator: ", ") + "]"
            if inline.count <= 60 && !inline.contains("\n") {
                return inline
            }
        }
        let pad = String(repeating: "  ", count: indent + 1)
        let closePad = String(repeating: "  ", count: indent)
        var lines: [String] = ["["]
        for (idx, item) in items.enumerated() {
            let rendered = prettyNestedValue(item, indent: indent + 1, limits: limits, wasTruncated: &wasTruncated)
            let comma = idx + 1 < items.count ? "," : ""
            lines.append("\(pad)\(rendered)\(comma)")
        }
        lines.append("\(closePad)]")
        return lines.joined(separator: "\n")
    }

    private static func isScalar(_ value: JSONValue) -> Bool {
        switch value {
        case .string, .escapedParts, .number, .bool, .null: true
        case .object, .array, .truncatedRaw: false
        }
    }

    private static func inlineScalar(_ value: JSONValue, limits: Limits, wasTruncated: inout Bool) -> String {
        switch value {
        case .string(let text):
            let quoted = escapedQuotedString(text)
            if quoted.count > limits.maxStringChars + 2 {
                wasTruncated = true
                return String(quoted.prefix(limits.maxStringChars)) + "\u{2026} (truncated)"
            }
            return quoted
        case .number(let raw):
            return sanitize(raw, preserveNewlines: false)
        case .bool(let flag):
            return flag ? "true" : "false"
        case .null:
            return "null"
        case .truncatedRaw(let snippet):
            wasTruncated = true
            return sanitizeBounded(snippet, preserveNewlines: true, maxOutputScalars: limits.maxStringChars).text
        case .object, .array:
            return prettyValue(value, indent: 0, limits: limits, wasTruncated: &wasTruncated)
        case .escapedParts(let parts):
            let rendered = renderEscapedParts(parts, maxOutputScalars: limits.maxStringChars, wasTruncated: &wasTruncated)
            return "\"\(rendered)\""
        }
    }

    private static func renderEscapedParts(_ parts: [(isPreEscaped: Bool, text: String)], maxOutputScalars: Int, wasTruncated: inout Bool) -> String {
        var out = ""
        var emitted = 0
        for part in parts {
            let remaining = max(0, maxOutputScalars - emitted)
            if part.isPreEscaped {
                let count = part.text.unicodeScalars.count
                if count > remaining { wasTruncated = true; break }
                out += part.text
                emitted += count
            } else {
                let bounded = sanitizeBounded(part.text, preserveNewlines: true, maxOutputScalars: remaining)
                out += bounded.text
                emitted += bounded.text.unicodeScalars.count
                if bounded.wasTruncated { wasTruncated = true; break }
            }
        }
        return out
    }

    private static func clipString(_ text: String, maxChars: Int) -> (text: String, wasTruncated: Bool) {
        guard text.count > maxChars else { return (text, false) }
        let extra = text.count - maxChars
        return (String(text.prefix(maxChars)) + "\u{2026} (+\(extra) more chars not shown)", true)
    }

    private static func isEmptyJSONLiteral(_ text: String) -> Bool {
        let stripped = text.filter { !$0.isWhitespace }
        return stripped.isEmpty || ["{}", "[]", "null", "\"\""].contains(stripped)
    }

    private static func looksTruncatedJSON(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{") || t.hasPrefix("[") else { return false }
        return !(t.hasSuffix("}") || t.hasSuffix("]"))
    }

    private static func isFileKind(_ lowerKind: String) -> Bool {
        ["read", "edit", "delete", "move", "search"].contains(lowerKind)
    }

    // MARK: - Pure-Swift Bounded JSON Parser

    private enum JSONValue: Equatable {
        case object([(key: String, value: JSONValue)])
        case array([JSONValue])
        case string(String)
        /// A JSON string containing unpaired UTF-16 surrogate escapes rendered as pre-escaped tokens
        /// without double-escaping the escape opener `⟨`.
        case escapedParts([(isPreEscaped: Bool, text: String)])
        case number(String)
        case bool(Bool)
        case null
        case truncatedRaw(String)

        static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
            switch (lhs, rhs) {
            case (.object(let a), .object(let b)):
                return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
            case (.array(let a), .array(let b)):
                return a == b
            case (.string(let a), .string(let b)):
                return a == b
            case (.escapedParts(let a), .escapedParts(let b)):
                return a.count == b.count && zip(a, b).allSatisfy { $0.isPreEscaped == $1.isPreEscaped && $0.text == $1.text }
            case (.number(let a), .number(let b)):
                return a == b
            case (.bool(let a), .bool(let b)):
                return a == b
            case (.null, .null):
                return true
            case (.truncatedRaw(let a), .truncatedRaw(let b)):
                return a == b
            default:
                return false
            }
        }
    }

    private struct JSONParseResult {
        var value: JSONValue?
        var rawFallback: String
        var warnings: [String]
        var isTruncated: Bool
        var isMalformed: Bool
        var hasDuplicateKeys: Bool
    }

    private static func parseJSON(_ text: String, limits: Limits) -> JSONParseResult {
        let byteCount = text.utf8.count
        if byteCount > limits.maxInputBytes {
            let extra = byteCount - limits.maxInputBytes
            let prefixBytes = text.utf8.prefix(limits.maxInputBytes)
            let prefix = String(decoding: prefixBytes, as: UTF8.self)
            return JSONParseResult(
                value: nil,
                rawFallback: prefix,
                warnings: ["\u{26A0} Truncated (+\(extra) more bytes not shown)"],
                isTruncated: true,
                isMalformed: true,
                hasDuplicateKeys: false
            )
        }
        var parser = JSONParser(text: text, limits: limits)
        return parser.parse()
    }

    private struct JSONParser {
        let bytes: [UInt8]
        let raw: String
        let limits: Limits
        var index = 0
        var nodeCount = 0
        var warnings: [String] = []
        var isTruncated = false
        var isMalformed = false
        var hasDuplicateKeys = false
        var duplicateKeyNames = Set<String>()
        private var addedDepthWarning = false
        private var addedNodeWarning = false

        init(text: String, limits: Limits) {
            self.raw = text
            self.bytes = Array(text.utf8)
            self.limits = limits
        }

        mutating func parse() -> JSONParseResult {
            skipWhitespace()
            guard index < bytes.count else {
                return JSONParseResult(value: nil, rawFallback: raw, warnings: [], isTruncated: false, isMalformed: false, hasDuplicateKeys: false)
            }
            guard let root = parseValue(depth: 0) else {
                let truncated = isTruncated || looksTruncatedJSON(raw)
                let warning = truncated
                    ? "\u{26A0} Incomplete or malformed JSON \u{2014} showing raw arguments"
                    : "\u{26A0} Malformed JSON \u{2014} showing raw arguments"
                if !warnings.contains(warning) { warnings.append(warning) }
                return JSONParseResult(
                    value: nil,
                    rawFallback: raw,
                    warnings: warnings,
                    isTruncated: truncated,
                    isMalformed: true,
                    hasDuplicateKeys: hasDuplicateKeys
                )
            }
            skipWhitespace()
            if index < bytes.count {
                isMalformed = true
                warnings.append("\u{26A0} Trailing characters after JSON \u{2014} showing raw arguments")
                return JSONParseResult(
                    value: nil,
                    rawFallback: raw,
                    warnings: warnings,
                    isTruncated: isTruncated,
                    isMalformed: true,
                    hasDuplicateKeys: hasDuplicateKeys
                )
            }
            if !duplicateKeyNames.isEmpty {
                let names = duplicateKeyNames.sorted().map { sanitize($0, preserveNewlines: false) }.joined(separator: ", ")
                warnings.append("\u{26A0} Duplicate key(s): \(names)")
            }
            return JSONParseResult(
                value: root,
                rawFallback: raw,
                warnings: warnings,
                isTruncated: isTruncated,
                isMalformed: isMalformed,
                hasDuplicateKeys: hasDuplicateKeys
            )
        }

        private mutating func parseValue(depth: Int) -> JSONValue? {
            skipWhitespace()
            guard index < bytes.count else {
                isTruncated = true
                isMalformed = true
                return nil
            }
            nodeCount += 1
            if nodeCount > limits.maxNodes {
                isTruncated = true
                if !addedNodeWarning {
                    addedNodeWarning = true
                    warnings.append(truncationWarning)
                }
                let snippet = consumeRawContainerPreview()
                return .truncatedRaw("\u{2026} \(snippet)")
            }
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "{"):
                if depth >= limits.maxDepth {
                    return handleTooDeep()
                }
                return parseObject(depth: depth + 1)
            case UInt8(ascii: "["):
                if depth >= limits.maxDepth {
                    return handleTooDeep()
                }
                return parseArray(depth: depth + 1)
            case UInt8(ascii: "\""):
                return parseStringValue()
            case UInt8(ascii: "t"):
                return matchLiteral("true") ? .bool(true) : fail()
            case UInt8(ascii: "f"):
                return matchLiteral("false") ? .bool(false) : fail()
            case UInt8(ascii: "n"):
                return matchLiteral("null") ? .null : fail()
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                return parseNumber().map(JSONValue.number)
            default:
                return fail()
            }
        }

        private mutating func handleTooDeep() -> JSONValue {
            isTruncated = true
            if !addedDepthWarning {
                addedDepthWarning = true
                warnings.append("\u{26A0} Nested deeper than \(limits.maxDepth) levels \u{2014} showing raw slice")
            }
            return .truncatedRaw(consumeRawContainerPreview())
        }

        /// Iteratively skips a balanced `{...}` / `[...]` container or a scalar value without recursion,
        /// returning a bounded sanitized slice without consuming the parent's closing delimiter.
        private mutating func consumeRawContainerPreview() -> String {
            let start = index
            guard start < bytes.count else { return "" }
            let first = bytes[start]
            let isContainer = first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
            var depth = 0
            var inString = false
            var escaped = false
            while index < bytes.count {
                let b = bytes[index]
                if inString {
                    index += 1
                    if escaped { escaped = false }
                    else if b == UInt8(ascii: "\\") { escaped = true }
                    else if b == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                if !isContainer {
                    if b == UInt8(ascii: ",") || b == UInt8(ascii: "}") || b == UInt8(ascii: "]") {
                        let slice = String(decoding: bytes[start..<index], as: UTF8.self)
                        return clipString(slice, maxChars: limits.maxStringChars).text
                    }
                    if b == UInt8(ascii: "\"") { inString = true }
                    index += 1
                    continue
                }
                index += 1
                switch b {
                case UInt8(ascii: "\""):
                    inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth <= 0 {
                        let slice = String(decoding: bytes[start..<index], as: UTF8.self)
                        return clipString(slice, maxChars: limits.maxStringChars).text
                    }
                default:
                    break
                }
            }
            if isContainer { isMalformed = true }
            let slice = String(decoding: bytes[start..<index], as: UTF8.self)
            return clipString(slice, maxChars: limits.maxStringChars).text
        }

        private mutating func parseObject(depth: Int) -> JSONValue? {
            index += 1 // '{'
            skipWhitespace()
            var entries: [(key: String, value: JSONValue)] = []
            var seen = Set<String>()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(entries)
            }
            var omittedKeys = 0
            while index < bytes.count {
                skipWhitespace()
                guard let key = parseString() else { return fail() }
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return fail() }
                index += 1
                guard let value = parseValue(depth: depth) else { return nil }
                if !seen.insert(key).inserted {
                    hasDuplicateKeys = true
                    duplicateKeyNames.insert(key)
                }
                if entries.count < limits.maxKeys {
                    entries.append((key: key, value: value))
                } else {
                    omittedKeys += 1
                    isTruncated = true
                }
                skipWhitespace()
                guard index < bytes.count else {
                    isTruncated = true
                    return fail()
                }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                if bytes[index] == UInt8(ascii: "}") {
                    index += 1
                    if omittedKeys > 0 {
                        warnings.append("\u{26A0} Truncated (+\(omittedKeys) more keys not shown)")
                    }
                    return .object(entries)
                }
                return fail()
            }
            isTruncated = true
            return fail()
        }

        private mutating func parseArray(depth: Int) -> JSONValue? {
            index += 1 // '['
            skipWhitespace()
            var items: [JSONValue] = []
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            }
            var omittedItems = 0
            while index < bytes.count {
                guard let item = parseValue(depth: depth) else { return nil }
                if items.count < limits.maxArrayItems {
                    items.append(item)
                } else {
                    omittedItems += 1
                    isTruncated = true
                }
                skipWhitespace()
                guard index < bytes.count else {
                    isTruncated = true
                    return fail()
                }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                    continue
                }
                if bytes[index] == UInt8(ascii: "]") {
                    index += 1
                    if omittedItems > 0 {
                        warnings.append("\u{26A0} Truncated (+\(omittedItems) more items not shown)")
                    }
                    return .array(items)
                }
                return fail()
            }
            isTruncated = true
            return fail()
        }

        private mutating func parseString() -> String? {
            guard let parsed = parseStringParts() else { return nil }
            return parsed.parts.map(\.text).joined()
        }

        private mutating func parseStringValue() -> JSONValue? {
            guard let parsed = parseStringParts() else { return nil }
            if parsed.hasPreEscaped {
                return .escapedParts(parsed.parts)
            }
            return .string(parsed.parts.map(\.text).joined())
        }

        private mutating func parseStringParts() -> (parts: [(isPreEscaped: Bool, text: String)], hasPreEscaped: Bool)? {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { return nil }
            index += 1
            var parts: [(isPreEscaped: Bool, text: String)] = []
            var current = ""
            var hasPreEscaped = false
            var chunkStart = index
            func flushChunk(end: Int) {
                if end > chunkStart {
                    current += String(decoding: bytes[chunkStart..<end], as: UTF8.self)
                }
            }
            func pushPreEscaped(_ token: String) {
                if !current.isEmpty {
                    parts.append((false, current))
                    current = ""
                }
                parts.append((true, token))
                hasPreEscaped = true
            }
            while index < bytes.count {
                let b = bytes[index]
                if b == UInt8(ascii: "\"") {
                    flushChunk(end: index)
                    index += 1
                    if !current.isEmpty { parts.append((false, current)) }
                    return (parts, hasPreEscaped)
                }
                if b == UInt8(ascii: "\\") {
                    flushChunk(end: index)
                    index += 1
                    guard index < bytes.count else { isTruncated = true; isMalformed = true; return nil }
                    let esc = bytes[index]
                    index += 1
                    switch esc {
                    case UInt8(ascii: "\""): current.append("\"")
                    case UInt8(ascii: "\\"): current.append("\\")
                    case UInt8(ascii: "/"): current.append("/")
                    case UInt8(ascii: "b"): current.unicodeScalars.append(Unicode.Scalar(0x0008))
                    case UInt8(ascii: "f"): current.unicodeScalars.append(Unicode.Scalar(0x000C))
                    case UInt8(ascii: "n"): current.append("\n")
                    case UInt8(ascii: "r"): current.append("\r")
                    case UInt8(ascii: "t"): current.append("\t")
                    case UInt8(ascii: "u"):
                        guard let unit = parseHex4() else { return failStringParts() }
                        if (0xD800...0xDBFF).contains(unit) {
                            // Surrogate pair?
                            if index + 6 <= bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                                let saved = index
                                index += 2
                                if let low = parseHex4(), (0xDC00...0xDFFF).contains(low) {
                                    let combined = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                                    if let scalar = Unicode.Scalar(combined) {
                                        current.unicodeScalars.append(scalar)
                                    } else {
                                        pushPreEscaped("\u{27E8}U+\(hex4(unit))\u{27E9}\u{27E8}U+\(hex4(low))\u{27E9}")
                                    }
                                } else {
                                    index = saved
                                    pushPreEscaped("\u{27E8}U+\(hex4(unit))\u{27E9}")
                                }
                            } else {
                                pushPreEscaped("\u{27E8}U+\(hex4(unit))\u{27E9}")
                            }
                        } else if (0xDC00...0xDFFF).contains(unit) {
                            pushPreEscaped("\u{27E8}U+\(hex4(unit))\u{27E9}")
                        } else if let scalar = Unicode.Scalar(unit) {
                            current.unicodeScalars.append(scalar)
                        } else {
                            pushPreEscaped("\u{27E8}U+\(hex4(unit))\u{27E9}")
                        }
                    default:
                        return failStringParts()
                    }
                    chunkStart = index
                    continue
                }
                if b < 0x20 {
                    return failStringParts()
                }
                index += 1
            }
            isTruncated = true
            isMalformed = true
            return nil
        }

        private mutating func failStringParts() -> (parts: [(isPreEscaped: Bool, text: String)], hasPreEscaped: Bool)? {
            isMalformed = true
            return nil
        }

        private mutating func parseHex4() -> UInt32? {
            guard index + 4 <= bytes.count else { isTruncated = true; return nil }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let b = bytes[index]
                index += 1
                value <<= 4
                switch b {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): value |= UInt32(b - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): value |= UInt32(b - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): value |= UInt32(b - UInt8(ascii: "A") + 10)
                default: return nil
                }
            }
            return value
        }

        private mutating func parseNumber() -> String? {
            let start = index
            if bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard index < bytes.count else { return nil }
            if bytes[index] == UInt8(ascii: "0") {
                index += 1
            } else if (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(bytes[index]) {
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
            } else {
                return nil
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                let digitsStart = index
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
                guard index > digitsStart else { return nil }
            }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                index += 1
                if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
                let expStart = index
                while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
                guard index > expStart else { return nil }
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        private mutating func matchLiteral(_ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard index + count <= bytes.count else { return false }
            let matched = literal.withUTF8Buffer { buf -> Bool in
                for i in 0..<count where bytes[index + i] != buf[i] { return false }
                return true
            }
            if matched { index += count }
            return matched
        }

        private mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0A, 0x0D: index += 1
                default: return
                }
            }
        }

        private mutating func fail() -> JSONValue? {
            isMalformed = true
            return nil
        }

        private mutating func failString() -> String? {
            isMalformed = true
            return nil
        }
    }

    // MARK: - Bash / Shell Formatter

    private struct HeredocDelimiter {
        var name: String
        var stripTabs: Bool
    }

    private struct ShellLexerState {
        var inSingleQuote = false
        var inDoubleQuote = false
        var inBacktick = false
        var subshellDepth = 0
        var escapedNext = false

        var isInsideQuotedOrSubshell: Bool {
            inSingleQuote || inDoubleQuote || inBacktick || subshellDepth > 0 || escapedNext
        }
    }

    /// Formats a shell command into exact, lossless, syntax-tagged physical lines without dropping, reordering,
    /// inserting newlines, or altering any whitespace. Syntax (including `<<-` tab-stripped heredoc terminators,
    /// quotes, subshells, and word-start `#` comments) is recognized from the original code units BEFORE escaping
    /// each token for display.
    public static func formatShell(_ command: String, limits: Limits = .default) -> FormattedShell {
        let byteTruncated = command.utf8.count > limits.maxInputBytes
        let boundedSource = byteTruncated
            ? String(decoding: command.utf8.prefix(limits.maxInputBytes), as: UTF8.self)
            : command
        var wasTruncated = byteTruncated
        var emittedScalars = 0

        let rawLines = boundedSource.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var outLines: [ShellLine] = []
        var pendingHeredocs: [HeredocDelimiter] = []
        var state = ShellLexerState()
        var isUncertain = false

        func escapeToken(_ text: String) -> String {
            let remaining = max(0, limits.maxOutputChars - emittedScalars)
            if remaining == 0 {
                wasTruncated = true
                return ""
            }
            let bounded = sanitizeBounded(text, preserveNewlines: true, maxOutputScalars: remaining)
            emittedScalars += bounded.text.unicodeScalars.count
            if bounded.wasTruncated { wasTruncated = true }
            return bounded.text
        }

        for (lineIndex, rawLine) in rawLines.enumerated() {
            if lineIndex > 0 {
                emittedScalars += 1
                if emittedScalars > limits.maxOutputChars {
                    wasTruncated = true
                    break
                }
            }
            if let active = pendingHeredocs.first {
                // Recognize `<<-` tab stripping on the ORIGINAL unescaped line before escaping for display.
                let candidate = active.stripTabs ? String(rawLine.drop(while: { $0 == "\t" })) : rawLine
                let escaped = escapeToken(rawLine)
                outLines.append(ShellLine(indent: 0, tokens: escaped.isEmpty ? [] : [ShellToken(kind: .heredoc, text: escaped)]))
                if candidate == active.name {
                    pendingHeredocs.removeFirst()
                }
                if wasTruncated && emittedScalars >= limits.maxOutputChars { break }
                continue
            }

            let wasMidConstruct = state.isInsideQuotedOrSubshell
            let parsed = tokenizeShellLineLossless(rawLine, state: &state)
            if wasMidConstruct || state.isInsideQuotedOrSubshell {
                isUncertain = true
            }
            let escapedTokens = parsed.tokens.compactMap { token -> ShellToken? in
                let escaped = escapeToken(token.text)
                return escaped.isEmpty && !token.text.isEmpty ? nil : ShellToken(kind: token.kind, text: escaped)
            }
            outLines.append(ShellLine(indent: 0, tokens: escapedTokens))
            pendingHeredocs.append(contentsOf: parsed.heredocs)
            if wasTruncated && emittedScalars >= limits.maxOutputChars { break }
        }

        var warnings: [String] = []
        if wasTruncated {
            warnings.append(truncationWarning)
        }
        if state.isInsideQuotedOrSubshell || !pendingHeredocs.isEmpty {
            isUncertain = true
        }
        if isUncertain {
            // Preserve exact original lines with neutral styling whenever quoting/backticks/subshells span lines or stay open.
            let neutralLines = outLines.map { line -> ShellLine in
                let merged = line.tokens.map(\.text).joined()
                return ShellLine(indent: 0, tokens: merged.isEmpty ? [] : [ShellToken(kind: .plain, text: merged)])
            }
            return FormattedShell(lines: neutralLines, isTruncated: wasTruncated, isUncertain: true, warnings: warnings)
        }

        return FormattedShell(lines: outLines, isTruncated: wasTruncated, isUncertain: false, warnings: warnings)
    }

    private static func tokenizeShellLineLossless(_ line: String, state: inout ShellLexerState) -> (tokens: [ShellToken], heredocs: [HeredocDelimiter]) {
        if line.isEmpty { return ([], []) }
        let hadOpenConstruct = state.isInsideQuotedOrSubshell
        let rawTokens = lexShellLine(line, state: &state)
        if hadOpenConstruct || state.isInsideQuotedOrSubshell {
            return ([ShellToken(kind: .plain, text: line)], [])
        }
        var heredocs: [HeredocDelimiter] = []
        var tokens: [ShellToken] = []
        var expectsCommand = true
        var subshellDepth = 0

        var idx = 0
        while idx < rawTokens.count {
            let raw = rawTokens[idx]
            let text = raw.text

            if raw.kind == .plain {
                for ch in text {
                    if ch == "(" { subshellDepth += 1 }
                    else if ch == ")" && subshellDepth > 0 { subshellDepth -= 1 }
                }
            }

            // Track heredoc declarations (`<<EOF`, `<<-EOF`, `<<'EOF'`, `<<"EOF"`) from original code units.
            if raw.kind == .redirect, text == "<<" || text == "<<-" {
                let stripTabs = text == "<<-"
                var look = idx + 1
                while look < rawTokens.count, rawTokens[look].kind == .plain, rawTokens[look].text.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    look += 1
                }
                if look < rawTokens.count {
                    let delim = unquoteHeredocDelimiter(rawTokens[look].text)
                    if !delim.isEmpty {
                        heredocs.append(HeredocDelimiter(name: delim, stripTabs: stripTabs))
                    }
                }
            }

            if subshellDepth == 0, raw.kind == .operator, ["&&", "||", "|", "|&", ";"].contains(text) {
                tokens.append(raw)
                expectsCommand = true
                idx += 1
                continue
            }

            var classified = raw
            if raw.kind == .plain, !text.allSatisfy({ $0 == " " || $0 == "\t" }) {
                if expectsCommand {
                    if isEnvAssignment(text) {
                        classified.kind = .envVar
                    } else {
                        classified.kind = .command
                        expectsCommand = false
                    }
                } else if text.hasPrefix("-"), text.count > 1 {
                    classified.kind = .flag
                } else if text.hasPrefix("$") {
                    classified.kind = .variable
                } else if looksLikePath(text) {
                    classified.kind = .path
                }
            }
            tokens.append(classified)
            idx += 1
        }
        return (tokens, heredocs)
    }

    private static func lexShellLine(_ line: String, state: inout ShellLexerState) -> [ShellToken] {
        var tokens: [ShellToken] = []
        let chars = Array(line)
        var i = 0
        var atWordStart = true

        // If entering mid-quote/subshell/backtick from an earlier physical line, advance state neutrally.
        if state.isInsideQuotedOrSubshell {
            while i < chars.count {
                let c = chars[i]
                i += 1
                if state.escapedNext {
                    state.escapedNext = false
                    continue
                }
                if state.inSingleQuote {
                    if c == "'" { state.inSingleQuote = false }
                    continue
                }
                if state.inDoubleQuote {
                    if c == "\\" { state.escapedNext = true }
                    else if c == "\"" { state.inDoubleQuote = false }
                    continue
                }
                if state.inBacktick {
                    if c == "\\" { state.escapedNext = true }
                    else if c == "`" { state.inBacktick = false }
                    continue
                }
                if c == "\\" { state.escapedNext = true }
                else if c == "'" { state.inSingleQuote = true }
                else if c == "\"" { state.inDoubleQuote = true }
                else if c == "`" { state.inBacktick = true }
                else if c == "(" { state.subshellDepth += 1 }
                else if c == ")" && state.subshellDepth > 0 { state.subshellDepth -= 1 }
                if !state.isInsideQuotedOrSubshell { break }
            }
            return [ShellToken(kind: .plain, text: line)]
        }

        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" {
                let start = i
                while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 }
                tokens.append(ShellToken(kind: .plain, text: String(chars[start..<i])))
                atWordStart = true
                continue
            }
            if c == "#", atWordStart, state.subshellDepth == 0 {
                tokens.append(ShellToken(kind: .comment, text: String(chars[i...])))
                break
            }
            if c == "`" {
                state.inBacktick = true
                tokens.append(ShellToken(kind: .plain, text: String(chars[i...])))
                return tokens
            }
            if c == "'" {
                let start = i
                i += 1
                var closed = false
                while i < chars.count {
                    if chars[i] == "'" { i += 1; closed = true; break }
                    i += 1
                }
                if !closed { state.inSingleQuote = true }
                tokens.append(ShellToken(kind: closed ? .string : .plain, text: String(chars[start..<i])))
                atWordStart = false
                continue
            }
            if c == "\"" {
                let start = i
                i += 1
                var closed = false
                while i < chars.count {
                    if chars[i] == "\\" {
                        if i + 1 < chars.count { i += 2; continue }
                        state.escapedNext = true
                        i += 1
                        break
                    }
                    if chars[i] == "`" {
                        state.inBacktick = true
                        tokens.append(ShellToken(kind: .plain, text: String(chars[start...])))
                        return tokens
                    }
                    if chars[i] == "\"" { i += 1; closed = true; break }
                    i += 1
                }
                if !closed { state.inDoubleQuote = true }
                tokens.append(ShellToken(kind: closed ? .string : .plain, text: String(chars[start..<i])))
                atWordStart = false
                continue
            }
            // Operators: &&, ||, |&, |, ;, &
            if c == "&" {
                atWordStart = true
                if i + 1 < chars.count, chars[i + 1] == "&" {
                    tokens.append(ShellToken(kind: .operator, text: "&&")); i += 2; continue
                }
                tokens.append(ShellToken(kind: .operator, text: "&")); i += 1; continue
            }
            if c == "|" {
                atWordStart = true
                if i + 1 < chars.count, chars[i + 1] == "|" {
                    tokens.append(ShellToken(kind: .operator, text: "||")); i += 2; continue
                }
                if i + 1 < chars.count, chars[i + 1] == "&" {
                    tokens.append(ShellToken(kind: .operator, text: "|&")); i += 2; continue
                }
                tokens.append(ShellToken(kind: .operator, text: "|")); i += 1; continue
            }
            if c == ";" {
                atWordStart = true
                tokens.append(ShellToken(kind: .operator, text: ";")); i += 1; continue
            }
            // Redirections: 2>&1, 2>>, 2>, >>, <<-, <<<, <<, >, <
            if (c == "1" || c == "2"), i + 1 < chars.count, chars[i + 1] == ">" {
                let start = i
                i += 2
                if i < chars.count, chars[i] == ">" { i += 1 }
                else if i + 1 < chars.count, chars[i] == "&", chars[i + 1].isNumber { i += 2 }
                tokens.append(ShellToken(kind: .redirect, text: String(chars[start..<i])))
                atWordStart = true
                continue
            }
            if c == ">" {
                atWordStart = true
                if i + 1 < chars.count, chars[i + 1] == ">" {
                    tokens.append(ShellToken(kind: .redirect, text: ">>")); i += 2; continue
                }
                if i + 1 < chars.count, chars[i + 1] == "&" {
                    var end = i + 2
                    while end < chars.count, chars[end].isNumber { end += 1 }
                    tokens.append(ShellToken(kind: .redirect, text: String(chars[i..<end]))); i = end; continue
                }
                tokens.append(ShellToken(kind: .redirect, text: ">")); i += 1; continue
            }
            if c == "<" {
                atWordStart = true
                if i + 2 < chars.count, chars[i + 1] == "<", chars[i + 2] == "<" {
                    tokens.append(ShellToken(kind: .redirect, text: "<<<")); i += 3; continue
                }
                if i + 2 < chars.count, chars[i + 1] == "<", chars[i + 2] == "-" {
                    tokens.append(ShellToken(kind: .redirect, text: "<<-")); i += 3; continue
                }
                if i + 1 < chars.count, chars[i + 1] == "<" {
                    tokens.append(ShellToken(kind: .redirect, text: "<<")); i += 2; continue
                }
                tokens.append(ShellToken(kind: .redirect, text: "<")); i += 1; continue
            }
            // Ordinary word (may contain backslash escapes and inline quotes).
            let start = i
            while i < chars.count {
                let ch = chars[i]
                if ch == " " || ch == "\t" || ch == "|" || ch == "&" || ch == ";" || ch == ">" || ch == "<" {
                    break
                }
                if ch == "`" {
                    state.inBacktick = true
                    i += 1
                    continue
                }
                if ch == "(" { state.subshellDepth += 1; i += 1; continue }
                if ch == ")" && state.subshellDepth > 0 { state.subshellDepth -= 1; i += 1; continue }
                if ch == "\\" {
                    if i + 1 < chars.count { i += 2; continue }
                    state.escapedNext = true
                    i += 1
                    break
                }
                if ch == "'" {
                    i += 1
                    var closed = false
                    while i < chars.count {
                        if chars[i] == "'" { i += 1; closed = true; break }
                        i += 1
                    }
                    if !closed { state.inSingleQuote = true }
                    continue
                }
                if ch == "\"" {
                    i += 1
                    var closed = false
                    while i < chars.count {
                        if chars[i] == "\\" {
                            if i + 1 < chars.count { i += 2; continue }
                            state.escapedNext = true
                            i += 1
                            break
                        }
                        if chars[i] == "\"" { i += 1; closed = true; break }
                        i += 1
                    }
                    if !closed { state.inDoubleQuote = true }
                    continue
                }
                i += 1
            }
            if i > start {
                tokens.append(ShellToken(kind: .plain, text: String(chars[start..<i])))
                atWordStart = false
            } else {
                tokens.append(ShellToken(kind: .plain, text: String(c)))
                i += 1
                atWordStart = false
            }
        }
        return tokens
    }

    private static func unquoteHeredocDelimiter(_ raw: String) -> String {
        var s = raw
        if s.hasPrefix("\\") { s.removeFirst() }
        if (s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2) || (s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2) {
            return String(s.dropFirst().dropLast())
        }
        return s.filter { $0 != "'" && $0 != "\"" }
    }

    private static func isEnvAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq > word.startIndex else { return false }
        let name = word[..<eq]
        guard let first = name.first, first.isASCII && (first.isLetter || first == "_") else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func looksLikePath(_ word: String) -> Bool {
        word.hasPrefix("/") || word.hasPrefix("./") || word.hasPrefix("../") || word.hasPrefix("~/") || word.contains("/")
    }
}
