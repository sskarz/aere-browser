//
//  AIPageText.swift
//  Aere Browser
//
//  (M16c) The page text the AI features read (Summarise Page, Ask in the find bar). One place, so every feature
//  reads the same, safe text:
//    • Only what the page shows. An article page goes through Reader's extraction (`ReaderExtraction`: the article
//      root, no navigation / asides / forms / furniture); every other page goes through `fallbackScript`, a walk
//      over the page's rendered text nodes. Both run in Aere's "aere" content world.
//    • Never form controls: `input`, `textarea`, `select`, `option`, buttons and editable regions are skipped, so
//      typed values and passwords can't reach the model (design rule P5). Attributes (`aria-label`, `alt`, `title`)
//      are never read. Hidden text is skipped (`ReaderExtraction.visibilityHelpers`: not displayed, `visibility: hidden`,
//      transparent, `font-size: 0`, clipped to nothing, pushed off the page, `aria-hidden`).
//    • Cleaned: control, format and bidi characters dropped, spaces collapsed, blank lines removed, at most
//      `maxCharacters` (200,000) characters; `wasCapped` says when the page was longer.
//  The text is still untrusted: it only ever goes to the model inside an `AIUntrustedBlock`.
//

import CryptoKit
import Foundation
import NaturalLanguage

nonisolated struct AIPageText: Sendable, Equatable {
    /// The cleaned text, one block per line.
    var text: String
    var title: String
    /// BCP 47 code of the dominant language (`NLLanguageRecognizer`), nil when unsure.
    var language: String?
    /// SHA-256 of `text` (hex): the cache key.
    var hash: String
    /// The page had more than `maxCharacters` characters and the rest was dropped.
    var wasCapped: Bool

    var isEmpty: Bool { text.isEmpty }
}

nonisolated enum AIPageTextExtraction {
    /// The most characters of a page the AI features keep.
    static let maxCharacters = 200_000
    /// A page with less text than this has nothing to summarise or ask about.
    static let minimumCharacters = 40

    /// Rendered text for a page Reader's extraction doesn't recognise as an article. Returns one string: blocks
    /// separated by newlines. Runs in the "aere" world, so the page's own scripts can't change it.
    static let fallbackScript = ReaderExtraction.visibilityHelpers + #"""
    const skip = 'nav, aside, footer, form, script, style, noscript, template, iframe, svg, math, button, select, option, ' +
      'textarea, input, [aria-hidden="true"], [role="navigation"], [role="menu"], [role="dialog"], [hidden], ' +
      '[contenteditable=""], [contenteditable="true"]';
    const root = document.body;
    if (!root) { return ''; }
    const lines = [];
    let total = 0, nodes = 0, current = null, line = '', lineBlock = null;
    const blockOf = (el) => {
      for (let node = el; node && node !== root; node = node.parentElement) {
        const display = getComputedStyle(node).display;
        if (display !== 'inline' && display !== 'contents') { return node; }
      }
      return root;
    };
    const flush = () => { const t = line.replace(/\s+/g, ' ').trim(); if (t) { lines.push(t); total += t.length; } line = ''; };
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (total > 420000 || ++nodes > 60000) { break; }
      const value = node.nodeValue;
      if (!value || !/\S/.test(value)) { continue; }
      const parent = node.parentElement;
      if (!parent || parent.closest(skip) || !textShown(node)) { continue; }
      const block = blockOf(parent);
      if (block !== lineBlock) { flush(); lineBlock = block; }
      line += ' ' + value;
    }
    flush();
    return lines.join('\n');
    """#

    /// What a page contributes, built from Reader's content (an article) or the fallback walk's string.
    static func make(reader: ReaderContent?, fallback: String?, pageTitle: String) -> AIPageText? {
        var title = pageTitle
        var raw = ""
        if let reader, !reader.blocks.isEmpty {
            if !reader.title.isEmpty { title = reader.title }
            raw = ([reader.title] + reader.blocks.map(\.text)).joined(separator: "\n")
        } else if let fallback {
            raw = fallback
        }
        let (text, capped) = clean(raw)
        guard !text.isEmpty else { return nil }
        return AIPageText(text: text, title: cleanLine(title, maxLength: 300), language: language(of: text),
                          hash: hash(of: text), wasCapped: capped)
    }

    // MARK: Cleaning

    /// `raw` without control / format / bidi characters, with each line's spaces collapsed and blank lines removed,
    /// cut at `maxCharacters` (at a line end when it can).
    static func clean(_ raw: String, maxCharacters: Int = AIPageTextExtraction.maxCharacters) -> (text: String, capped: Bool) {
        var lines: [String] = []
        var total = 0
        var capped = false
        for piece in raw.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = cleanLine(String(piece), maxLength: Int.max)
            guard !line.isEmpty else { continue }
            if total + line.count + 1 > maxCharacters {
                capped = true
                let room = maxCharacters - total - 1
                if room > 200 { line = String(line.prefix(room)); lines.append(line) }
                break
            }
            lines.append(line)
            total += line.count + 1
        }
        return (lines.joined(separator: "\n"), capped)
    }

    /// One line: no control, format (zero-width, bidi), line or paragraph separators; runs of spaces become one.
    static func cleanLine(_ text: String, maxLength: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for original in text.unicodeScalars {
            let scalar: Unicode.Scalar = (original == "\t" || original == "\n" || original == "\r") ? " " : original
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                continue
            case .spaceSeparator:
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            default:
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        var result = String(scalars).trimmingCharacters(in: .whitespaces)
        if result.count > maxLength { result = String(result.prefix(maxLength)).trimmingCharacters(in: .whitespaces) }
        return result
    }

    /// Text as the grounding check compares it: lower case, spaces collapsed, curly quotes and dashes straightened.
    static func normalizedForMatching(_ text: String) -> String {
        let straightened = text.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "\u{2018}", "\u{2019}", "\u{201B}": "'"
            case "\u{201C}", "\u{201D}", "\u{201F}": "\""
            case "\u{2013}", "\u{2014}", "\u{2212}": "-"
            case "\u{00A0}", "\t", "\n", "\r": " "
            default: Character(scalar)
            }
        }
        let collapsed = String(straightened).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return collapsed.lowercased()
    }

    // MARK: Language and hash

    /// The text's dominant language as a BCP 47 code, when the recognizer is at least half sure.
    static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4_000)))
        guard let language = recognizer.dominantLanguage, language != .undetermined,
              (recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0) >= 0.5 else { return nil }
        return language.rawValue
    }

    static func hash(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Reading a tab

extension WebKitTab {
    /// The page's text for the AI features, nil when the page has none worth reading (or isn't loaded). Reader's
    /// extraction first (articles), else the rendered-text walk.
    func extractAIPageText() async -> AIPageText? {
        guard isLoaded, !isClosed else { return nil }
        let reader: ReaderContent? = await withCheckedContinuation { continuation in
            extractReaderContent { continuation.resume(returning: $0) }
        }
        var fallback: String?
        if reader == nil || (reader?.blocks.isEmpty ?? true) {
            fallback = await evaluateInAereWorld(AIPageTextExtraction.fallbackScript) as? String
        }
        let title = state.title
        return await Task.detached { AIPageTextExtraction.make(reader: reader, fallback: fallback, pageTitle: title) }.value
    }
}
