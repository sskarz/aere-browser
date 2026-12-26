//
//  PhoneQuoteScript.swift
//  AereBrowserKit
//
//  (iPhone browser) Goes to the words of an answer on the page and underlines them, without changing the page: with WebKit's own highlights.
//

import Foundation

public nonisolated enum PhoneQuoteScript {
    /// Arguments: `quote` (empty: only the old line goes), `calm`, `red` (the pen's: "201 42 42"). Answers whether the words are there.
    public static let source = #"""
    const name = "aere-quote";
    CSS.highlights?.delete(name);
    if (window.aereQuoteSheet) { document.adoptedStyleSheets = document.adoptedStyleSheets.filter(one => one !== window.aereQuoteSheet); }
    // (Spaces don't count: a line break between two paragraphs is one for the reader only.)
    const plain = text => text.toLowerCase().replace(/[\u2018\u2019\u201B]/g, "'").replace(/[\u201C\u201D\u201F]/g, '"').replace(/[\u2013\u2014\u2212]/g, "-");
    const isBlank = letter => /[\s\u00A0\u00AD\u200B-\u200F\u2028-\u202F\u2060-\u2069\uFEFF]/.test(letter);
    const wanted = quote.split("").filter(letter => !isBlank(letter)).map(plain).join("");
    if (!wanted) { return false; }
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, node => /^(script|style|noscript|template|textarea|title)$/i.test(node.parentElement?.localName ?? "") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
    const nodes = [], places = [];
    let all = "";
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const text = node.nodeValue;
      for (let i = 0; i < text.length; i++) {
        if (isBlank(text[i])) { continue; }
        for (const letter of plain(text[i])) { all += letter; places.push(nodes.length, i); }
      }
      nodes.push(node);
    }
    const isShown = range => { const box = range.getBoundingClientRect(); return box.width > 0 && box.height > 0; };
    for (let at = all.indexOf(wanted); at >= 0; at = all.indexOf(wanted, at + 1)) {
      const last = at + wanted.length - 1, range = document.createRange();
      range.setStart(nodes[places[at * 2]], places[at * 2 + 1]);
      range.setEnd(nodes[places[last * 2]], places[last * 2 + 1] + 1);
      // (A hidden copy of it for another screen width.)
      if (!isShown(range)) { continue; }
      if (CSS.highlights) {
        // (Not a <style>: a strict page allows only its own.)
        const sheet = window.aereQuoteSheet ??= new CSSStyleSheet();
        sheet.replaceSync("::highlight(" + name + ") { text-decoration: underline 3px rgb(" + red + "); background-color: rgb(" + red + " / .1); }");
        document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
        CSS.highlights.set(name, new Highlight(range));
      }
      // What scrolls inside the page goes to them first, then the page itself: not to the middle of a long paragraph.
      const y = window.scrollY;
      range.startContainer.parentElement.scrollIntoView({ block: "nearest", behavior: "instant" });
      window.scrollTo({ top: y, behavior: "instant" });
      window.scrollTo({ top: y + range.getBoundingClientRect().top - innerHeight * 0.35, behavior: calm ? "instant" : "smooth" });
      return true;
    }
    return false;
    """#
}
