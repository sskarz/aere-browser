//
//  ExtendedCssEngine.swift
//  Aere Browser
//
//  ExtendedCss & CSS-injection runtime executing in an isolated WKContentWorld ("aere-adblock-css"), never in
//  the page world. Supports :has-text, :upward, :style, :-abp-has, :-abp-contains, #$#, #$?#, and cosmetic
//  exceptions while rejecting external-loading or scriptable CSS constructs (url(, image-set(, @import, expression().
//

import ContentBlockerConverter
import Foundation
import WebKit

nonisolated struct ExtendedCssRule: CosmeticRuleScope, Sendable, Equatable, Hashable, Codable {
    let rawContent: String
    let selector: String
    let style: String?
    let isException: Bool
    let isExtended: Bool
    let permittedDomains: [String]
    let restrictedDomains: [String]
    let pathRegex: String?

    var isGeneric: Bool { permittedDomains.isEmpty }
}

nonisolated enum ExtendedCssEngine {
    static let worldName = "aere-adblock-css"

    @MainActor static var world: WKContentWorld { WKContentWorld.world(name: worldName) }

    /// Rejects CSS functions and at-rules that can load external resources or execute expressions (`url(`,
    /// `image-set(`, `-webkit-image-set(`, `@import`, `expression(`), including CSS hex/backslash escapes
    /// and `/* ... */` comments inserted inside identifiers or before `(`.
    static func isSafeStyleContent(_ content: String) -> Bool {
        let bytes = Array(content.utf8)
        // Check raw bytes (catches keywords even across quote/comment boundaries), quote-aware
        // comment-stripped bytes, and quote-agnostic comment-stripped bytes.
        return scanForbiddenTokens(in: bytes)
            && scanForbiddenTokens(in: stripComments(from: bytes, quoteAware: true))
            && scanForbiddenTokens(in: stripComments(from: bytes, quoteAware: false))
    }

    private static func stripComments(from bytes: [UInt8], quoteAware: Bool) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        var inQuote: UInt8?
        var escaped = false

        while index < bytes.count {
            let b = bytes[index]
            if quoteAware {
                if let q = inQuote {
                    out.append(b)
                    if escaped {
                        escaped = false
                    } else if b == UInt8(ascii: "\\") {
                        escaped = true
                    } else if b == q || b == 0x0A || b == 0x0C || b == 0x0D {
                        inQuote = nil
                    }
                    index += 1
                    continue
                }
                if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") {
                    inQuote = b
                    out.append(b)
                    index += 1
                    continue
                }
            }
            if b == UInt8(ascii: "/"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "*") {
                index += 2
                while index < bytes.count {
                    if bytes[index] == UInt8(ascii: "*"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "/") {
                        index += 2
                        break
                    }
                    index += 1
                }
                continue
            }
            out.append(b)
            index += 1
        }
        return out
    }

    private static func scanForbiddenTokens(in bytes: [UInt8]) -> Bool {
        let forbiddenFunctions: Set<String> = ["url", "image-set", "-webkit-image-set", "expression"]
        let forbiddenAtRules: Set<String> = ["import"]

        func hexValue(_ b: UInt8) -> UInt32? {
            switch b {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return UInt32(b - UInt8(ascii: "0"))
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return UInt32(b - UInt8(ascii: "A") + 10)
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return UInt32(b - UInt8(ascii: "a") + 10)
            default: return nil
            }
        }

        func isCssWhitespace(_ b: UInt8) -> Bool {
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D
        }

        func isNameChar(_ b: UInt8) -> Bool {
            (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                || b == UInt8(ascii: "-")
                || b == UInt8(ascii: "_")
                || b >= 128
        }

        var index = 0
        var name = ""
        var atName = false

        while index < bytes.count {
            let b = bytes[index]
            if b == UInt8(ascii: "\\") {
                var pos = index + 1
                var codePoint: UInt32 = 0
                var digits = 0
                while digits < 6, pos < bytes.count, let d = hexValue(bytes[pos]) {
                    codePoint = codePoint * 16 + d
                    digits += 1
                    pos += 1
                }
                if digits > 0 {
                    if pos < bytes.count, isCssWhitespace(bytes[pos]) {
                        if bytes[pos] == 0x0D, pos + 1 < bytes.count, bytes[pos + 1] == 0x0A {
                            pos += 2
                        } else {
                            pos += 1
                        }
                    }
                    if codePoint >= 65 && codePoint <= 90 { codePoint += 32 }
                    if codePoint != 0, codePoint <= 0x10FFFF, !(codePoint >= 0xD800 && codePoint <= 0xDFFF),
                       let scalar = UnicodeScalar(codePoint) {
                        name.append(Character(scalar))
                    } else {
                        name.append("\u{FFFD}")
                    }
                    index = pos
                } else if pos < bytes.count {
                    let next = bytes[pos]
                    let lowered = (next >= 65 && next <= 90) ? next + 32 : next
                    name.append(Character(UnicodeScalar(lowered)))
                    index = pos + 1
                } else {
                    name.append("\u{FFFD}")
                    index = pos
                }
            } else if isNameChar(b) {
                let lowered = (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z")) ? b + 32 : b
                name.append(Character(UnicodeScalar(lowered)))
                index += 1
            } else {
                if b == UInt8(ascii: "(") && forbiddenFunctions.contains(name) {
                    return false
                }
                if atName && forbiddenAtRules.contains(name) {
                    return false
                }
                name = ""
                atName = (b == UInt8(ascii: "@"))
                index += 1
            }
        }
        return !(atName && forbiddenAtRules.contains(name))
    }

    static func parse(_ rule: CosmeticRule) -> ExtendedCssRule? {
        guard rule.isExtendedCss || rule.isInjectCss else { return nil }
        let content = rule.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        guard rule.isWhiteList || isSafeStyleContent(content) else { return nil }

        // `#$#selector { style }`, or a `#?#` selector ending in `:style(...)`; the style is checked on its own too.
        var selector = content
        var style: String?
        if rule.isInjectCss || content.range(of: ":style(", options: .caseInsensitive) != nil {
            guard let split = rule.isInjectCss ? splitSelectorAndStyle(content) : splitTrailingStylePseudo(content),
                  rule.isWhiteList || isSafeStyleContent(split.style) else { return nil }
            (selector, style) = (split.selector, split.style)
        }

        return ExtendedCssRule(
            rawContent: content,
            selector: selector,
            style: style,
            isException: rule.isWhiteList,
            isExtended: rule.isExtendedCss || containsExtendedSyntax(selector),
            permittedDomains: rule.permittedDomains.map { $0.lowercased() },
            restrictedDomains: rule.restrictedDomains.map { $0.lowercased() },
            pathRegex: rule.pathRegExpSource
        )
    }

    /// Walks `content` outside quotes (`"` / `'`), backslash escapes and (with `skipsComments`) `/* */` comments,
    /// handing every other character to `visit`, which returns false to stop. True only if the walk reached the end
    /// outside a quote, an escape and a comment without being stopped.
    private static func scanUnquoted(_ content: String, skipsComments: Bool = false,
                                     _ visit: (String.Index, Character) -> Bool) -> Bool {
        var inQuote: Character?
        var escaped = false
        var idx = content.startIndex
        while idx < content.endIndex {
            let ch = content[idx]
            let next = content.index(after: idx)
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if let q = inQuote {
                if ch == q { inQuote = nil }
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
            } else if skipsComments, ch == "/", next < content.endIndex, content[next] == "*" {
                guard let end = content[content.index(after: next)...].range(of: "*/") else { return false }
                idx = end.upperBound
                continue
            } else if !visit(idx, ch) {
                return false
            }
            idx = next
        }
        return inQuote == nil && !escaped
    }

    /// Requires a single top-level `selector { declarations }` block with no closing-brace breakout,
    /// nested unquoted braces, or trailing content after `}`.
    private static func splitSelectorAndStyle(_ content: String) -> (selector: String, style: String)? {
        var openBrace: String.Index?
        var closeBrace: String.Index?
        let clean = scanUnquoted(content, skipsComments: true) { idx, ch in
            if ch == "{" {
                // Reject multiple or nested blocks (prevents `#$#div { ... } body { ... }`).
                if openBrace != nil || closeBrace != nil { return false }
                openBrace = idx
            } else if ch == "}" {
                guard openBrace != nil, closeBrace == nil else { return false }
                closeBrace = idx
            } else if ch == ";" && openBrace == nil {
                // Unquoted semicolon before `{` indicates a top-level at-rule or breakout.
                return false
            } else if closeBrace != nil && !ch.isWhitespace {
                // Reject any trailing tokens after the closing `}`.
                return false
            }
            return true
        }
        guard clean, let open = openBrace, let close = closeBrace else { return nil }
        let sel = String(content[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        let decls = String(content[content.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty, !decls.isEmpty else { return nil }
        return (sel, decls)
    }

    /// Extracts a trailing `:style(declarations)` pseudo-class from `#?#` rules (which `RuleConverter`
    /// leaves unconverted), rejecting unquoted braces or unbalanced parentheses.
    private static func splitTrailingStylePseudo(_ content: String) -> (selector: String, style: String)? {
        guard content.hasSuffix(")") else { return nil }
        var depthParen = 0
        var depthBracket = 0
        var styleStart: String.Index?
        var openParen: String.Index?
        let clean = scanUnquoted(content) { idx, ch in
            if ch == "[" {
                depthBracket += 1
            } else if ch == "]" {
                depthBracket = max(0, depthBracket - 1)
            } else if ch == "(" {
                depthParen += 1
            } else if ch == ")" {
                depthParen -= 1
                if depthParen < 0 { return false }
                // Must end right at the closing `)` of `:style(...)`.
                if depthParen == 0, openParen != nil, content.index(after: idx) != content.endIndex { return false }
            } else if (ch == "{" || ch == "}") && openParen != nil {
                return false
            } else if ch == ":", depthParen == 0, depthBracket == 0, content[idx...].lowercased().hasPrefix(":style(") {
                styleStart = idx
                openParen = content.index(idx, offsetBy: 6)
            }
            return true
        }
        guard clean, depthParen == 0, let sStart = styleStart, let pOpen = openParen else { return nil }
        let sel = String(content[..<sStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        let declStart = content.index(after: pOpen)
        let declEnd = content.index(before: content.endIndex)
        guard declStart < declEnd else { return nil }
        let decls = String(content[declStart..<declEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sel.isEmpty, !decls.isEmpty else { return nil }
        return (sel, decls)
    }

    private static func containsExtendedSyntax(_ selector: String) -> Bool {
        let lower = selector.lowercased()
        let markers = [
            ":has-text(", ":contains(", ":-abp-contains(", ":-abp-has(",
            ":upward(", ":nth-ancestor(", ":if(", ":if-not(",
            ":matches-css(", ":matches-attr(", ":matches-property(",
            ":remove(", "[-ext-",
        ]
        return markers.contains { lower.contains($0) }
    }

    static func matchingRules(
        from rules: [ExtendedCssRule],
        for url: URL,
        disableGeneric: Bool,
        disableSpecific: Bool
    ) -> [ExtendedCssRule] {
        let (applying, exceptions) = ScriptletCatalog.applying(rules, to: url)
        return applying.filter { rule in
            !(rule.isGeneric ? disableGeneric : disableSpecific)
                && !exceptions.contains { exc in exc.rawContent == rule.rawContent || exc.selector == rule.selector }
        }
    }

    @MainActor
    static func userScript(for rules: [ExtendedCssRule]) -> WKUserScript? {
        guard !rules.isEmpty else { return nil }
        let payload: [[String: Any]] = rules.compactMap { rule in
            guard !rule.isException else { return nil }
            if let style = rule.style, !isSafeStyleContent(style) { return nil }
            guard isSafeStyleContent(rule.rawContent), isSafeStyleContent(rule.selector) else { return nil }
            var obj: [String: Any] = [
                "selector": rule.selector,
                "extended": rule.isExtended,
                "permitted": rule.permittedDomains,
                "restricted": rule.restrictedDomains,
            ]
            if let style = rule.style { obj["style"] = style }
            return obj
        }
        guard !payload.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return WKUserScript(source: scriptSource(payloadJSON: json),
                            injectionTime: .atDocumentStart,
                            forMainFrameOnly: true,
                            in: world)
    }

    private static func scriptSource(payloadJSON: String) -> String {
        """
        (() => {
          'use strict';
          const rules = \(payloadJSON);
          const currentHost = (location.hostname || '').toLowerCase();
          const hostMatches = (d) => {
            if (!d) return false;
            if (d.startsWith('/') && d.endsWith('/') && d.length > 2) {
              try { return new RegExp(d.slice(1, -1), 'i').test(currentHost); } catch (e) { return false; }
            }
            if (d.endsWith('.*')) {
              const prefix = d.slice(0, -1);
              return currentHost === prefix.slice(0, -1) || currentHost.startsWith(prefix) || currentHost.includes('.' + prefix);
            }
            return currentHost === d || currentHost.endsWith('.' + d);
          };
          const matchesRule = (r) => {
            for (let i = 0; i < r.restricted.length; i++) {
              if (hostMatches(r.restricted[i])) return false;
            }
            if (!r.permitted || r.permitted.length === 0) return true;
            for (let i = 0; i < r.permitted.length; i++) {
              if (hostMatches(r.permitted[i])) return true;
            }
            return false;
          };

          const activeRules = rules.filter(matchesRule);
          if (activeRules.length === 0) return;

          const plainCss = [];
          const procRules = [];
          for (const r of activeRules) {
            if (!r.extended && r.style) {
              plainCss.push(r.selector + ' { ' + r.style + ' }');
            } else {
              procRules.push(r);
            }
          }

          const injectPlainStyle = () => {
            if (plainCss.length === 0) return;
            const parent = document.head || document.documentElement;
            if (!parent) return;
            let el = document.getElementById('aere-extcss-style');
            if (!el) {
              el = document.createElement('style');
              el.id = 'aere-extcss-style';
              parent.appendChild(el);
            }
            const cssText = plainCss.join('\\n');
            if (el.textContent !== cssText) el.textContent = cssText;
          };

          // Procedural selector evaluator
          const splitTopLevel = (str, sepChar) => {
            const parts = [];
            let depthParen = 0, depthBracket = 0, quote = null, esc = false, start = 0;
            for (let i = 0; i < str.length; i++) {
              const ch = str[i];
              if (esc) { esc = false; continue; }
              if (ch === '\\\\') { esc = true; continue; }
              if (quote) { if (ch === quote) quote = null; continue; }
              if (ch === '"' || ch === "'") { quote = ch; continue; }
              if (ch === '(') depthParen++;
              else if (ch === ')') depthParen = Math.max(0, depthParen - 1);
              else if (ch === '[') depthBracket++;
              else if (ch === ']') depthBracket = Math.max(0, depthBracket - 1);
              else if (ch === sepChar && depthParen === 0 && depthBracket === 0) {
                parts.push(str.slice(start, i).trim());
                start = i + 1;
              }
            }
            const tail = str.slice(start).trim();
            if (tail) parts.push(tail);
            return parts;
          };

          const parseRegexOrSubstring = (raw) => {
            let s = raw.trim();
            if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'"))) {
              if (s.length >= 2) s = s.slice(1, -1);
            }
            if (s.startsWith('/')) {
              const last = s.lastIndexOf('/');
              if (last > 0) {
                try {
                  const re = new RegExp(s.slice(1, last), s.slice(last + 1));
                  return (txt) => re.test(txt);
                } catch (e) {}
              }
            }
            return (txt) => txt.includes(s);
          };

          const PROCEDURAL = new Set([
            'has-text', 'contains', '-abp-contains',
            '-abp-has', 'has', 'if', 'if-not',
            'upward', 'nth-ancestor', 'matches-css', 'remove'
          ]);

          const findMatchingParen = (str, openIdx) => {
            let depth = 0, quote = null, esc = false;
            for (let i = openIdx; i < str.length; i++) {
              const ch = str[i];
              if (esc) { esc = false; continue; }
              if (ch === '\\\\') { esc = true; continue; }
              if (quote) { if (ch === quote) quote = null; continue; }
              if (ch === '"' || ch === "'") { quote = ch; continue; }
              if (ch === '(') depth++;
              else if (ch === ')') {
                depth--;
                if (depth === 0) return i;
              }
            }
            return -1;
          };

          const parseTokens = (sel) => {
            // Splits into base CSS prefix + ordered procedural steps + optional trailing CSS combinator
            const steps = [];
            let i = 0, baseEnd = sel.length;
            let quote = null, esc = false, depthBracket = 0, depthParen = 0;
            let firstProcStart = -1;

            while (i < sel.length) {
              const ch = sel[i];
              if (esc) { esc = false; i++; continue; }
              if (ch === '\\\\') { esc = true; i++; continue; }
              if (quote) { if (ch === quote) quote = null; i++; continue; }
              if (ch === '"' || ch === "'") { quote = ch; i++; continue; }
              if (ch === '[') { depthBracket++; i++; continue; }
              if (ch === ']') { depthBracket = Math.max(0, depthBracket - 1); i++; continue; }
              if (ch === '(') { depthParen++; i++; continue; }
              if (ch === ')') { depthParen = Math.max(0, depthParen - 1); i++; continue; }

              if (ch === ':' && depthBracket === 0 && depthParen === 0) {
                const rest = sel.slice(i + 1);
                const m = /^([a-zA-Z-]+)\\(/.exec(rest);
                if (m) {
                  const name = m[1].toLowerCase();
                  const openIdx = i + 1 + m[1].length;
                  const closeIdx = findMatchingParen(sel, openIdx);
                  if (closeIdx !== -1) {
                    const arg = sel.slice(openIdx + 1, closeIdx);
                    const isExtHas = (name === 'has') && hasProcedural(arg);
                    if ((PROCEDURAL.has(name) && name !== 'has') || isExtHas) {
                      if (firstProcStart === -1) firstProcStart = i;
                      if (steps.length > 0 || i > firstProcStart) {
                        const rawBetween = sel.slice(baseEnd, i);
                        if (rawBetween.trim()) steps.push({ type: 'segment', selector: rawBetween });
                      }
                      steps.push({ type: 'pseudo', name, arg });
                      i = closeIdx + 1;
                      baseEnd = i;
                      continue;
                    }
                  }
                }
              }
              i++;
            }

            if (firstProcStart === -1) {
              return { base: sel, steps: [], tail: '' };
            }
            const base = sel.slice(0, firstProcStart).trim() || '*';
            const tail = sel.slice(baseEnd);
            return { base, steps, tail };
          };

          const hasProcedural = (sel) => {
            const lower = sel.toLowerCase();
            for (const p of PROCEDURAL) {
              if (p === 'has') continue;
              if (lower.includes(':' + p + '(')) return true;
            }
            return false;
          };

          const queryScope = (root, selector) => {
            if (!root) return [];
            const s = selector.trim();
            if (!s) return [];
            if (s.startsWith('>') || s.startsWith('+') || s.startsWith('~')) {
              const scopeSel = ':scope ' + s;
              try { return Array.from(root.querySelectorAll(scopeSel)); } catch (e) { return []; }
            }
            try { return Array.from(root.querySelectorAll(s)); } catch (e) { return []; }
          };

          const applySegment = (elements, rawSeg) => {
            const trimmed = rawSeg.trim();
            if (!trimmed) return elements;
            const hasLeadingSpace = /^\\s/.test(rawSeg);
            if (hasLeadingSpace || trimmed.startsWith('>') || trimmed.startsWith('+') || trimmed.startsWith('~')) {
              const next = [];
              const seen = new Set();
              if (trimmed.startsWith('+') || trimmed.startsWith('~')) {
                const rest = trimmed.slice(1).trim();
                for (const el of elements) {
                  let sib = el.nextElementSibling;
                  while (sib) {
                    try { if (sib.matches(rest) && !seen.has(sib)) { seen.add(sib); next.push(sib); } } catch (e) {}
                    if (trimmed.startsWith('+')) break;
                    sib = sib.nextElementSibling;
                  }
                }
              } else {
                const subSel = trimmed.startsWith('>') ? ':scope ' + trimmed : trimmed;
                for (const el of elements) {
                  for (const hit of queryScope(el, subSel)) {
                    if (!seen.has(hit)) { seen.add(hit); next.push(hit); }
                  }
                }
              }
              return next;
            }
            return elements.filter((el) => {
              try { return el.matches(trimmed); } catch (e) { return false; }
            });
          };

          const evalSingleSelector = (sel, scopeRoot) => {
            const parsed = parseTokens(sel);
            if (parsed.steps.length === 0) {
              return { elements: queryScope(scopeRoot, parsed.base), remove: false };
            }
            let current = queryScope(scopeRoot, parsed.base);
            let shouldRemove = false;

            for (const step of parsed.steps) {
              if (current.length === 0) break;
              if (step.type === 'segment') {
                current = applySegment(current, step.selector);
                continue;
              }
              const { name, arg } = step;
              if (name === 'has-text' || name === 'contains' || name === '-abp-contains') {
                const matcher = parseRegexOrSubstring(arg);
                current = current.filter((el) => matcher(el.textContent || ''));
              } else if (name === '-abp-has' || name === 'has' || name === 'if') {
                const subs = splitTopLevel(arg, ',');
                current = current.filter((el) => subs.some((sub) => evalSingleSelector(sub, el).elements.length > 0));
              } else if (name === 'if-not') {
                const subs = splitTopLevel(arg, ',');
                current = current.filter((el) => !subs.some((sub) => evalSingleSelector(sub, el).elements.length > 0));
              } else if (name === 'upward' || name === 'nth-ancestor') {
                const trimmed = arg.trim();
                const out = [];
                const seen = new Set();
                if (/^\\d+$/.test(trimmed)) {
                  const stepsUp = parseInt(trimmed, 10);
                  for (const el of current) {
                    let node = el;
                    for (let k = 0; k < stepsUp && node; k++) node = node.parentElement;
                    if (node && !seen.has(node)) { seen.add(node); out.push(node); }
                  }
                } else {
                  for (const el of current) {
                    let node = el.parentElement;
                    while (node) {
                      try { if (node.matches(trimmed)) break; } catch (e) { node = null; break; }
                      node = node.parentElement;
                    }
                    if (node && !seen.has(node)) { seen.add(node); out.push(node); }
                  }
                }
                current = out;
              } else if (name === 'matches-css') {
                const colon = arg.indexOf(':');
                if (colon !== -1) {
                  const prop = arg.slice(0, colon).trim().toLowerCase();
                  const matcher = parseRegexOrSubstring(arg.slice(colon + 1));
                  current = current.filter((el) => {
                    const val = getComputedStyle(el).getPropertyValue(prop) || '';
                    return matcher(val.trim());
                  });
                }
              } else if (name === 'remove') {
                shouldRemove = true;
              }
            }

            if (parsed.tail && current.length > 0) {
              current = applySegment(current, parsed.tail);
            }

            return { elements: current, remove: shouldRemove };
          };

          const applyStyleDecls = (el, declText) => {
            const decls = splitTopLevel(declText, ';');
            for (const decl of decls) {
              const colon = decl.indexOf(':');
              if (colon === -1) continue;
              const prop = decl.slice(0, colon).trim();
              let val = decl.slice(colon + 1).trim();
              if (!prop || !val) continue;
              let priority = '';
              if (/!important\\s*$/i.test(val)) {
                val = val.replace(/!important\\s*$/i, '').trim();
                priority = 'important';
              }
              try { el.style.setProperty(prop, val, priority); } catch (e) {}
            }
          };

          const applyProcedural = () => {
            const root = document.documentElement || document;
            if (!root) return;
            for (const rule of procRules) {
              const selectors = splitTopLevel(rule.selector, ',');
              for (const sel of selectors) {
                const res = evalSingleSelector(sel, root);
                for (const el of res.elements) {
                  if (res.remove) {
                    el.remove();
                  } else if (rule.style) {
                    applyStyleDecls(el, rule.style);
                  } else {
                    try { el.style.setProperty('display', 'none', 'important'); } catch (e) {}
                  }
                }
              }
            }
          };

          const runAll = () => {
            injectPlainStyle();
            applyProcedural();
          };

          runAll();
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', runAll, { once: true });
          }
          const target = document.documentElement || document;
          if (target && typeof MutationObserver !== 'undefined') {
            // (Page speed 2026-12-18) Re-running every procedural selector over the whole document after each mutation
            // batch kept busy pages (maps, feeds) re-querying all the time. Now:
            // • only style rules: the observer just puts the style element back if the page removed or emptied it, from
            //   a timer (a page that removes it again from its own observer would otherwise never leave this turn);
            // • procedural rules: at most one run per animation frame, spaced by 8x the last run's cost (a run costing
            //   4 ms waits >= 32 ms), 1 s at most, and none in a hidden tab (no frames) until it is shown, except once
            //   when it has loaded so that its first view is clean;
            // • text changes are watched only when a rule looks at text (:has-text / :contains).
            if (procRules.length === 0) {
              if (plainCss.length === 0) return;
              let restoring = false;
              const keep = new MutationObserver(() => {
                if (restoring) return;
                restoring = true;
                setTimeout(() => { restoring = false; try { injectPlainStyle(); } catch (e) {} }, 50);
              });
              keep.observe(target, { childList: true, subtree: true });
              return;
            }
            const watchesText = procRules.some((r) => /:(has-text|contains|-abp-contains)\\(/i.test(r.selector));
            const obsOpts = { childList: true, subtree: true, characterData: watchesText };
            const raf = typeof requestAnimationFrame === 'function' ? requestAnimationFrame : (f) => setTimeout(f, 16);
            let pending = false, lastEnd = 0, lastCost = 0;
            let obs = null;
            const run = () => {
              pending = false;
              if (obs) { obs.disconnect(); }
              const began = performance.now();
              try { runAll(); } catch (e) {}
              lastEnd = performance.now();
              lastCost = lastEnd - began;
              try { obs.observe(document.documentElement || document, obsOpts); } catch (e) {}
            };
            const schedule = () => {
              if (pending) return;
              pending = true;
              const wait = lastEnd + Math.min(1000, lastCost * 8) - performance.now();
              if (wait > 1) { setTimeout(() => raf(run), wait); } else { raf(run); }
            };
            obs = new MutationObserver(schedule);
            obs.observe(target, obsOpts);
            window.addEventListener('load', () => { if (document.hidden) run(); }, { once: true });
          }
        })();
        """
    }
}
