//
//  HighlightsPageScript.swift
//  Aere Browser
//
//  (Highlights) The part of the page script that the Mac (`HighlightsScript`) and the iPhone (`PhoneMarkScript`) share: how
//  marked words are found on a page, found again and drawn. So a highlight made on one is found by the other. It runs in an isolated
//  world, main frame only, at document end; the page can't call it, read its state or reach its message handler ("aereHighlights").
//
//  • Visible text: a walk over the document's text nodes that skips script / style / noscript / template / form
//    fields / iframes / editable regions / aria-hidden subtrees / anything `checkVisibility` says isn't drawn, puts a
//    line break between blocks, then folds every run of white space to one space. A highlight is the folded text, 32
//    characters before it and 32 after it (a text-quote anchor).
//  • Finding one again: every exact occurrence of the text in the folded page text; one is it, several are told
//    apart by how much of the stored prefix / suffix they share. No occurrence = "missing" (never a guess).
//  • Drawing: the CSS Custom Highlight API (`CSS.highlights`, one `Highlight` per colour, styled through one
//    constructed style sheet in `document.adoptedStyleSheets`), so the page's DOM is never changed. The registry
//    belongs to the document, so the page's own scripts can see these ranges (lesson #1374).
//  • Again after load: when the native side answers the handshake ("hello"), on lazy content (a MutationObserver,
//    at most every 500 ms, for 30 s or until everything is found), and after a same-document navigation (popstate /
//    hashchange / the Navigation API's `navigatesuccess`, and the native side's `check()` when the tab's address
//    changes: pushState from the page world can't be hooked from this world).
//

import Foundation

nonisolated enum HighlightsPageScript {
    static let handlerName = "aereHighlights"

    /// `tail`: what the person does on the page, and `window.__aereHL` for the app. It has to have a `hideTools()`.
    static func source(tail: String) -> String {
        let colours = HighlightColor.allCases.map { "\($0.rawValue): '\($0.css)'" }.joined(separator: ", ")
        return (script + "\n" + tail + "\n  hello();\n})();\n")
            .replacingOccurrences(of: "__COLOURS__", with: colours)
            .replacingOccurrences(of: "__MAX_TEXT__", with: String(HighlightLimits.maxTextLength))
            .replacingOccurrences(of: "__CONTEXT__", with: String(HighlightLimits.contextLength))
    }

    private static let script = #"""
(() => {
  if (window.__aereHL) { return; }
  if (location.protocol !== 'http:' && location.protocol !== 'https:') { return; }
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereHighlights;
  if (!handler) { return; }
  const post = (message) => { try { return handler.postMessage(message); } catch (e) { return Promise.resolve(null); } };
  const COLOURS = { __COLOURS__ };
  const MAX_TEXT = __MAX_TEXT__;
  const CONTEXT = __CONTEXT__;
  const MAX_MODEL = 4000000;
  const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA', 'INPUT', 'SELECT', 'OPTION', 'IFRAME',
    'FRAME', 'OBJECT', 'EMBED', 'CANVAS', 'VIDEO', 'AUDIO', 'HEAD', 'TITLE', 'SVG']);
  const BLOCK = new Set(['P', 'DIV', 'LI', 'UL', 'OL', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE', 'PRE', 'TD',
    'TH', 'TR', 'TABLE', 'SECTION', 'ARTICLE', 'HEADER', 'FOOTER', 'NAV', 'ASIDE', 'MAIN', 'FIGURE', 'FIGCAPTION',
    'DD', 'DT', 'DL', 'BODY', 'HR', 'ADDRESS', 'DETAILS', 'SUMMARY', 'FORM', 'FIELDSET', 'CAPTION', 'BUTTON']);
  // One white space set for the page text, the quote and Swift's `isWhitespace` (no \s: it also holds U+FEFF).
  const WS = /[ \n\t\r\f\v\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/g;
  const strip = (u) => { const i = u.indexOf('#'); return i < 0 ? u : u.slice(0, i); };

  const state = {
    url: null, key: null, items: new Map(), lastReport: '', observer: null, timer: null, deadline: 0,
    scrollTo: null, hasSelection: false, generation: 0, lastAnchorMs: 0, builds: 0, buildMs: 0, truncated: false,
    clickToken: 0, lastVerify: 0, agent: false,
  };
  let tools = null;
  /** How a new one comes. (`HighlightsScript` only draws it, the iPhone's lets the marker run over the words.) */
  let drawNew = () => redraw();

  // MARK: Visible text

  function buildModel() {
    const root = document.body || document.documentElement;
    if (!root) { return null; }
    const began = performance.now();
    state.builds++;
    state.truncated = false;
    const blockCache = new Map();
    const shownCache = new Map();
    const blockOf = (el) => {
      if (blockCache.has(el)) { return blockCache.get(el); }
      let e = el;
      while (e && !BLOCK.has(e.tagName)) { e = e.parentElement; }
      blockCache.set(el, e);
      return e;
    };
    const shown = (el) => {
      if (shownCache.has(el)) { return shownCache.get(el); }
      let r = true;
      if (el.checkVisibility) { r = el.checkVisibility({ visibilityProperty: true }); }
      else { const s = getComputedStyle(el); r = s.visibility === 'visible'; }
      shownCache.set(el, r);
      return r;
    };
    const filter = { acceptNode(node) {
      if (node.nodeType === 3) { return NodeFilter.FILTER_ACCEPT; }
      const el = node;
      if (SKIP.has(el.tagName.toUpperCase()) || (tools && el === tools.host)) { return NodeFilter.FILTER_REJECT; }
      if (el.getAttribute('aria-hidden') === 'true') { return NodeFilter.FILTER_REJECT; }
      if (el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable)) { return NodeFilter.FILTER_REJECT; }
      if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, contentVisibilityAuto: false })) {
        // An element with `display: contents` has no box of its own, so checkVisibility says false although its
        // children are drawn (MDN's <main>, lesson #1377): look inside it.
        return getComputedStyle(el).display === 'contents' ? NodeFilter.FILTER_SKIP : NodeFilter.FILTER_REJECT;
      }
      return NodeFilter.FILTER_ACCEPT;
    } };
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, filter);
    const segs = [];
    const parts = [];
    let length = 0;
    let lastBlock = null;
    let pendingBreak = false;
    let node;
    while ((node = walker.nextNode())) {
      if (node.nodeType === 1) {
        if (node.tagName === 'BR' || BLOCK.has(node.tagName)) { pendingBreak = true; }
        continue;
      }
      const parent = node.parentElement;
      const data = node.data;
      if (!parent || !data || !shown(parent)) { continue; }
      const block = blockOf(parent);
      if (length && (pendingBreak || block !== lastBlock)) { parts.push('\n'); length += 1; }
      pendingBreak = false;
      lastBlock = block;
      segs.push({ node, start: length, len: data.length });
      parts.push(data);
      length += data.length;
      if (length > MAX_MODEL) { state.truncated = true; break; }
    }
    const raw = parts.join('');
    // Fold white space: `map[i]` is the raw index of folded character i.
    const map = new Int32Array(raw.length + 1);
    const out = [];
    let n = 0;
    let inSpace = true;
    let runStart = -1;
    const flush = (end) => {
      if (runStart < 0) { return; }
      out.push(raw.slice(runStart, end));
      for (let k = runStart; k < end; k++) { map[n++] = k; }
      runStart = -1;
    };
    for (let i = 0; i < raw.length; i++) {
      const c = raw.charCodeAt(i);
      const space = c === 32 || c === 10 || c === 9 || c === 13 || c === 12 || c === 160 || c === 0x85 || c === 0x1680
        || (c >= 0x2000 && c <= 0x200A) || c === 0x2028 || c === 0x2029 || c === 0x202F || c === 0x205F || c === 0x3000 || c === 11;
      if (space) {
        flush(i);
        if (!inSpace) { out.push(' '); map[n++] = i; inSpace = true; }
      } else {
        if (runStart < 0) { runStart = i; }
        inSpace = false;
      }
    }
    flush(raw.length);
    state.buildMs = performance.now() - began;
    return { segs, raw, norm: out.join(''), map };
  }

  const squeeze = (text) => String(text || '').replace(WS, ' ');
  const fold = (text) => squeeze(text).trim();

  // The segment holding raw index `i` (the one before a gap for an end, the one after for a start).
  function boundary(model, i, isEnd) {
    const segs = model.segs;
    let lo = 0, hi = segs.length - 1, found = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (segs[mid].start <= i) { found = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    if (found < 0) { return segs.length ? { node: segs[0].node, offset: 0 } : null; }
    const seg = segs[found];
    if (i <= seg.start + seg.len && (isEnd || i < seg.start + seg.len)) { return { node: seg.node, offset: i - seg.start }; }
    if (isEnd) { return { node: seg.node, offset: seg.len }; }
    const next = segs[found + 1];
    return next ? { node: next.node, offset: 0 } : { node: seg.node, offset: seg.len };
  }

  function toRange(model, span) {
    const [s, e] = span;
    if (e <= s) { return null; }
    const a = boundary(model, model.map[s], false);
    const b = boundary(model, model.map[e - 1] + 1, true);
    if (!a || !b) { return null; }
    try {
      const r = document.createRange();
      r.setStart(a.node, a.offset);
      r.setEnd(b.node, b.offset);
      return r.collapsed ? null : r;
    } catch (e) { return null; }
  }

  const lowerBound = (map, length, value) => {
    let lo = 0, hi = length;
    while (lo < hi) { const mid = (lo + hi) >> 1; if (map[mid] < value) { lo = mid + 1; } else { hi = mid; } }
    return lo;
  };

  // The folded [start, end) a DOM range covers, or null.
  function spanOf(model, range) {
    const segs = model.segs;
    if (!segs.length) { return null; }
    const cmp = (seg, offset) => { try { return range.comparePoint(seg.node, offset); } catch (e) { return 2; } };
    let lo = 0, hi = segs.length - 1, first = -1;
    while (lo <= hi) { const mid = (lo + hi) >> 1; const c = cmp(segs[mid], segs[mid].len); if (c === 2) { return null; } if (c >= 0) { first = mid; hi = mid - 1; } else { lo = mid + 1; } }
    lo = 0; hi = segs.length - 1; let last = -1;
    while (lo <= hi) { const mid = (lo + hi) >> 1; const c = cmp(segs[mid], 0); if (c === 2) { return null; } if (c <= 0) { last = mid; lo = mid + 1; } else { hi = mid - 1; } }
    if (first < 0 || last < 0 || last < first) { return null; }
    const fs = segs[first], ls = segs[last];
    const rawStart = fs.start + (fs.node === range.startContainer ? Math.min(range.startOffset, fs.len) : 0);
    const rawEnd = ls.start + (ls.node === range.endContainer ? Math.min(range.endOffset, ls.len) : ls.len);
    const length = model.norm.length;
    let s = lowerBound(model.map, length, rawStart);
    let e = lowerBound(model.map, length, rawEnd);
    while (s < e && model.norm.charCodeAt(s) === 32) { s++; }
    while (e > s && model.norm.charCodeAt(e - 1) === 32) { e--; }
    return e > s ? [s, e] : null;
  }

  function commonSuffix(a, b) { let n = 0; while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) { n++; } return n; }
  function commonPrefix(a, b) { let n = 0; while (n < a.length && n < b.length && a[n] === b[n]) { n++; } return n; }

  // Exact occurrences of the folded quote; the stored context picks among repeats. Null when it isn't there.
  function find(model, h) {
    const text = fold(h.text);
    if (!text) { return null; }
    const norm = model.norm;
    let at = norm.indexOf(text);
    if (at < 0) { return null; }
    const hits = [];
    while (at >= 0 && hits.length < 2000) { hits.push(at); at = norm.indexOf(text, at + 1); }
    if (hits.length === 1) { return [hits[0], hits[0] + text.length]; }
    const prefix = squeeze(h.prefix), suffix = squeeze(h.suffix);
    let best = hits[0], score = -1;
    for (const hit of hits) {
      const before = norm.slice(Math.max(0, hit - prefix.length), hit);
      const after = norm.slice(hit + text.length, hit + text.length + suffix.length);
      const s = commonSuffix(prefix, before) + commonPrefix(suffix, after);
      if (s > score) { score = s; best = hit; }
    }
    return [best, best + text.length];
  }

  // MARK: Drawing

  let sheet = null;
  function ensureSheet() {
    if (!sheet) {
      sheet = new CSSStyleSheet();
      const rules = Object.keys(COLOURS).map((c) => `::highlight(aere-hl-${c}) { background-color: ${COLOURS[c]}; }`);
      rules.push('::highlight(aere-hl-focus) { text-decoration: underline 2px rgba(201, 42, 42, 0.9); }');
      sheet.replaceSync(rules.join('\n'));
    }
    try {
      if (!document.adoptedStyleSheets.includes(sheet)) { document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; }
    } catch (e) {}
  }

  function live(x) { return x.range && !x.range.collapsed && x.range.startContainer.isConnected && x.range.endContainer.isConnected; }

  function redraw() {
    if (typeof CSS === 'undefined' || !CSS.highlights || typeof Highlight === 'undefined') { return; }
    // A page with no highlights carries nothing of ours: no style sheet in `adoptedStyleSheets`, no registry
    // entries (#1400; also after its last highlight is removed).
    if (!state.items.size) {
      for (const c of Object.keys(COLOURS)) { CSS.highlights.delete(`aere-hl-${c}`); }
      CSS.highlights.delete('aere-hl-focus');
      if (sheet) {
        try { document.adoptedStyleSheets = document.adoptedStyleSheets.filter((s) => s !== sheet); } catch (e) {}
      }
      return;
    }
    ensureSheet();
    const byColour = {};
    for (const c of Object.keys(COLOURS)) { byColour[c] = []; }
    for (const x of state.items.values()) { if (live(x)) { (byColour[x.h.color] || byColour.yellow).push(x.range); } }
    for (const c of Object.keys(COLOURS)) {
      if (byColour[c].length) { CSS.highlights.set(`aere-hl-${c}`, new Highlight(...byColour[c])); }
      else { CSS.highlights.delete(`aere-hl-${c}`); }
    }
  }

  // A page can replace `document.adoptedStyleSheets` or clear `CSS.highlights`: put ours back (cheap; run on events).
  function reassert() {
    if (!state.items.size || typeof CSS === 'undefined' || !CSS.highlights) { return; }
    const now = Date.now();
    if (now - state.lastVerify < 250) { return; }
    state.lastVerify = now;
    let ok = !!sheet && document.adoptedStyleSheets.includes(sheet);
    if (ok) {
      for (const x of state.items.values()) { if (live(x) && !CSS.highlights.has(`aere-hl-${x.h.color}`)) { ok = false; break; } }
    }
    if (!ok) { redraw(); }
  }

  function flash(range) {
    if (typeof CSS === 'undefined' || !CSS.highlights) { return; }
    CSS.highlights.set('aere-hl-focus', new Highlight(range));
    setTimeout(() => { CSS.highlights.delete('aere-hl-focus'); }, 1600);
  }

  // MARK: Anchoring

  function report(force) {
    const found = [], missing = [];
    for (const [id, x] of state.items) { (live(x) ? found : missing).push(id); }
    const line = found.join(',') + '|' + missing.join(',');
    if (!force && line === state.lastReport) { return; }
    state.lastReport = line;
    post({ kind: 'result', url: location.href, key: state.key, found, missing });
  }

  function anchorPending() {
    const started = performance.now();
    const pending = [...state.items.values()].filter((x) => !live(x));
    if (pending.length) {
      const model = buildModel();
      for (const x of pending) {
        const span = model && find(model, x.h);
        x.range = span ? toRange(model, span) : null;
      }
    }
    redraw();
    state.lastAnchorMs = Math.max(state.lastAnchorMs, performance.now() - started);
    report(false);
    tryScroll();
    const missing = [...state.items.values()].some((x) => !live(x));
    if (missing && Date.now() < state.deadline) { observe(); } else { stopObserving(); }
  }

  function observe() {
    if (state.observer || !document.body) { return; }
    state.observer = new MutationObserver(() => {
      if (state.timer) { return; }
      // At most every 500 ms, and never more often than one build in five of the time the last one took.
      state.timer = setTimeout(() => { state.timer = null; anchorPending(); }, Math.max(500, 5 * state.buildMs));
    });
    state.observer.observe(document.body, { childList: true, subtree: true, characterData: true });
  }

  function stopObserving() {
    if (state.observer) { state.observer.disconnect(); state.observer = null; }
    if (state.timer) { clearTimeout(state.timer); state.timer = null; }
  }

  function setList(key, list) {
    const old = state.items;
    state.items = new Map();
    state.key = key;
    for (const h of (list || [])) {
      if (!h || typeof h.id !== 'string') { continue; }
      const previous = old.get(h.id);
      const keep = previous && previous.h.text === h.text && live(previous);
      state.items.set(h.id, { h: { id: h.id, text: String(h.text || ''), prefix: String(h.prefix || ''),
        suffix: String(h.suffix || ''), color: COLOURS[h.color] ? h.color : 'yellow' }, range: keep ? previous.range : null });
    }
    state.deadline = Date.now() + 30000;
    state.lastReport = '';
    state.lastAnchorMs = 0;
    anchorPending();
  }

  function clearAll() {
    state.items = new Map();
    state.key = null;
    state.lastReport = '';
    stopObserving();
    redraw();
  }

  function tryScroll() {
    if (!state.scrollTo) { return false; }
    // A jump asked for from the Library is good for 20 s: a highlight found later must not move the page.
    if (Date.now() > state.scrollTo.until) { state.scrollTo = null; return false; }
    const x = state.items.get(state.scrollTo.id);
    if (!x || !live(x)) { return false; }
    state.scrollTo = null;
    const el = x.range.startContainer.parentElement;
    if (el) { el.scrollIntoView({ block: 'center', inline: 'nearest' }); }
    flash(x.range);
    return true;
  }

  async function hello() {
    const url = location.href;
    const generation = ++state.generation;
    state.url = strip(url);
    const reply = await post({ kind: 'hello', url });
    if (generation !== state.generation || strip(location.href) !== state.url || !reply) { return; }
    if (reply.scrollTo) { state.scrollTo = { id: reply.scrollTo, until: Date.now() + 20000 }; }
    state.agent = !!reply.agent;
    setList(reply.key || null, reply.highlights || []);
  }

  function check() {
    if (strip(location.href) === state.url) { return false; }
    clearAll();
    hideTools();
    hello();
    return true;
  }

  // MARK: Making a highlight

  function editableFocus() {
    const ae = document.activeElement;
    return !!(ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.isContentEditable));
  }

  function capture() {
    if (editableFocus()) { return { error: 'editable' }; }
    const sel = getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) { return { error: 'empty' }; }
    const range = sel.getRangeAt(0);
    const model = buildModel();
    if (!model) { return { error: 'empty' }; }
    const span = spanOf(model, range);
    if (!span) { return { error: state.truncated ? 'huge' : 'empty' }; }
    const [s, e] = span;
    if (e - s > MAX_TEXT) { return { error: 'long' }; }
    return { text: model.norm.slice(s, e), prefix: model.norm.slice(Math.max(0, s - CONTEXT), s),
      suffix: model.norm.slice(e, e + CONTEXT), range: toRange(model, span), model, span };
  }

  async function create(colour) {
    const c = capture();
    if (c.error) { post({ kind: 'refused', reason: c.error }); return c.error; }
    if (state.key === null) { await hello(); }
    const reply = await post({ kind: 'create', url: location.href, title: String(document.title || '').slice(0, 300),
      text: c.text, prefix: c.prefix, suffix: c.suffix, color: colour });
    if (!reply || typeof reply.id !== 'string') { return (reply && reply.error) || 'refused'; }
    state.items.set(reply.id, { h: { id: reply.id, text: c.text, prefix: c.prefix, suffix: c.suffix,
      color: COLOURS[reply.color] ? reply.color : 'yellow' }, range: c.range });
    const sel = getSelection();
    if (sel) { sel.removeAllRanges(); }
    hideTools();
    drawNew(state.items.get(reply.id), c);
    report(false);
    return 'ok';
  }

  // MARK: Hit testing

  // The highlight under the point; of several nested ones the shortest (the innermost), the newest on a tie.
  function highlightAt(x, y) {
    let best = null, size = Infinity;
    for (const [id, item] of state.items) {
      if (!live(item) || item.h.text.length > size) { continue; }
      for (const r of item.range.getClientRects()) {
        if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) { best = id; size = item.h.text.length; break; }
      }
    }
    return best;
  }

  // MARK: Another page, or the same one again

  window.addEventListener('focus', reassert);
  document.addEventListener('visibilitychange', reassert);
  window.addEventListener('popstate', () => { setTimeout(check, 0); });
  window.addEventListener('hashchange', () => { setTimeout(check, 0); });
  window.addEventListener('pageshow', (e) => { if (e.persisted) { state.url = null; check(); } });
  try { if (window.navigation) { window.navigation.addEventListener('navigatesuccess', () => { setTimeout(check, 0); }); } } catch (e) {}
"""#
}
