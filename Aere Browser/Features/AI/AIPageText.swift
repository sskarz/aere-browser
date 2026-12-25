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
//      (`AITextCleaning.swift`.)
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
}

nonisolated extension AIPageTextExtraction {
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
