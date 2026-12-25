//
//  ReaderPage.swift
//  Aere Browser
//
//  (Reader, M5) A script in Aere's content world finds the page's article (an <article>/<main>, else the element
//  holding the most paragraph text), drops navigation, asides, footers, forms and scripts, and returns title,
//  byline and blocks (headings, paragraphs, list items). The iPhone browser has this file by link.
//

import Foundation

nonisolated enum ReaderExtraction {
    /// (M16c QA) What a person can see, node by node: an element is hidden when it or an ancestor is not displayed,
    /// `visibility: hidden`, fully transparent, `font-size: 0` or a clipped box of no size (the "screen reader only"
    /// pattern); a text node is hidden when none of its boxes is on the page (pushed off the left or top edge,
    /// `text-indent: -9999px`). Shared by Reader and the AI page text, so neither reads what the page hides.
    static let visibilityHelpers = #"""
    const visibleCache = new WeakMap();
    const visible = (el) => {
      if (!el || el === document.documentElement) { return true; }
      const known = visibleCache.get(el);
      if (known !== undefined) { return known; }
      let ok = visible(el.parentElement);
      if (ok) {
        const style = getComputedStyle(el);
        const parent = el.parentElement;
        if ((parent && parent.tagName === 'DETAILS' && !parent.open && el.tagName !== 'SUMMARY') || style.contentVisibility === 'hidden') {
          ok = false;
        } else if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0 || parseFloat(style.fontSize) === 0) {
          ok = false;
        } else if ((style.overflowX !== 'visible' || style.overflowY !== 'visible') && style.display !== 'inline' &&
                   (el.clientWidth <= 1 || el.clientHeight <= 1)) {
          ok = false;
        }
      }
      visibleCache.set(el, ok);
      return ok;
    };
    const textShown = (node) => {
      const parent = node.parentElement;
      if (!parent || !visible(parent)) { return false; }
      const range = document.createRange();
      range.selectNodeContents(node);
      const x = window.scrollX, y = window.scrollY;
      for (const r of range.getClientRects()) {
        if (r.width > 0 && r.height > 0 && r.right + x > 0 && r.bottom + y > 0) { return true; }
      }
      return false;
    };
    const visibleText = (el) => {
      const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      let out = '';
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (/\S/.test(node.nodeValue) && textShown(node)) { out += ' ' + node.nodeValue; }
      }
      return out.replace(/\s+/g, ' ').trim();
    };
    """#

    /// Shared helpers: the article root and its prose length.
    private static let helpers = visibilityHelpers + #"""
    // (M10) Only what the page actually shows counts: `innerText` of an element that isn't rendered (a closed
    // dropdown, a collapsed menu) is its whole text content, so hidden lists would otherwise fill Reader.
    const shown = (el) => el.getClientRects().length > 0 && visible(el);
    const textLength = (el) => Array.from(el.querySelectorAll('p')).reduce((n, p) => n + (shown(p) ? p.innerText.trim().length : 0), 0);
    const findRoot = () => {
      const candidates = Array.from(document.querySelectorAll('article, main, [role="main"]'));
      let best = candidates.sort((a, b) => textLength(b) - textLength(a))[0] || null;
      if (!best || textLength(best) < 400) {
        const parents = new Map();
        for (const p of document.querySelectorAll('p')) {
          if (!shown(p)) { continue; }
          const parent = p.parentElement;
          if (parent) { parents.set(parent, (parents.get(parent) || 0) + p.innerText.trim().length); }
        }
        let top = null, size = 0;
        for (const [el, n] of parents) { if (n > size) { top = el; size = n; } }
        if (top && size >= 400) { best = top; }
      }
      return best && textLength(best) >= 400 ? best : null;
    };
    """#

    static let availabilityScript = helpers + "return !!findRoot();"

    static let extractionScript = helpers + #"""
    const root = findRoot();
    if (!root) { return null; }
    const skip = 'nav, aside, footer, header nav, form, script, style, noscript, iframe, button, [aria-hidden="true"], ' +
      '[role="navigation"], [role="complementary"], [role="menu"], [role="dialog"]';
    // Page furniture inside the article root (navigation boxes, menus, share bars…), by class or id, unless the
    // same name also says it is content — the usual reader heuristic.
    const unlikely = /-ad-|banner|breadcrumb|comment|community|disqus|footer|gdpr|menu|navbox|related|remark|replies|share|shoutbox|sidebar|skyscraper|social|sponsor|supplemental|pagination|pager|popup|dropdown|noprint|metadata|catlinks|infobox|hatnote|mw-editsection/i;
    const maybe = /and|article|body|column|content|main|shadow/i;
    const furniture = (el) => {
      for (let node = el; node && node !== root; node = node.parentElement) {
        const name = (typeof node.className === 'string' ? node.className : '') + ' ' + (node.id || '');
        if (unlikely.test(name) && !maybe.test(name)) { return true; }
      }
      return false;
    };
    // (Reading round 2026-12-10, #1350) A breadcrumb / link row: a short block of two or more links with nothing
    // but separators between them ("NPR > Economy", "Home | World"), whatever its class is called.
    const linkRow = (el, text) => {
      if (text.length > 160) { return false; }
      const links = Array.from(el.querySelectorAll('a')).filter((a) => visibleText(a));
      if (links.length < 2) { return false; }
      let rest = text;
      for (const a of links) { rest = rest.replace(visibleText(a), ''); }
      return /^[\s>›»\/|·•:,-]*$/.test(rest);
    };
    const blocks = [];
    for (const el of root.querySelectorAll('h1, h2, h3, h4, p, li, blockquote, pre')) {
      if (el.closest(skip) || !shown(el) || furniture(el)) { continue; }
      if (el.tagName === 'P' && el.closest('li, blockquote')) { continue; }
      const text = visibleText(el);
      if (!text || (el.tagName === 'P' && linkRow(el, text))) { continue; }
      const kind = /^H[1-4]$/.test(el.tagName) ? 'heading' : (el.tagName === 'LI' ? 'item' : 'text');
      blocks.push({ kind, text });
    }
    const heading = blocks.find((b) => b.kind === 'heading');
    const title = (heading && heading.text) || document.title || '';
    const bylineEl = root.querySelector('.byline, [rel="author"], [itemprop="author"]');
    const byline = bylineEl ? bylineEl.innerText.trim() : '';
    return {
      title,
      byline,
      blocks: blocks.filter((b, i) => !(b === heading) && b.text !== byline)
    };
    """#
}

/// What Reader shows.
nonisolated struct ReaderContent: Equatable, Sendable {
    enum Kind: String, Sendable { case heading, text, item }
    struct Block: Equatable, Sendable {
        var kind: Kind
        var text: String
    }

    var title: String
    var byline: String
    var blocks: [Block]

    init?(json: [String: Any]) {
        guard let title = json["title"] as? String, let raw = json["blocks"] as? [[String: Any]] else { return nil }
        self.title = title
        byline = json["byline"] as? String ?? ""
        blocks = raw.compactMap { block in
            guard let text = block["text"] as? String,
                  let kind = (block["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
            return Block(kind: kind, text: text)
        }
    }

    /// (Listen to Page) Where each block's own text sits in `attributedBody` (UTF-16), so a sentence being read
    /// aloud can be marked: the byline line comes first, an item's text follows its "–  " prefix, every block ends
    /// with a line break.
    func blockRanges() -> [NSRange] {
        var offset = byline.isEmpty ? 0 : (byline as NSString).length + 1
        var ranges: [NSRange] = []
        for block in blocks {
            let prefix = block.kind == .item ? ("–  " as NSString).length : 0
            let length = (block.text as NSString).length
            ranges.append(NSRange(location: offset + prefix, length: length))
            offset += prefix + length + 1
        }
        return ranges
    }
}
