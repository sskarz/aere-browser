//
//  HighlightsScript.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) The Highlights page script. It runs in the isolated "aere" content world
//  (`AerePageScript.world`), main frame only, at document end; the page can't call it, read its state or reach its
//  message handler ("aereHighlights").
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
//  • The small Scribble button near a selection lives in a closed shadow root on a plain <div> (a custom element name
//    could be defined by the page first); it ignores untrusted events and keeps the selection on mouse down.
//

import Foundation

enum HighlightsScript {
    static let handlerName = "aereHighlights"

    static var source: String {
        let colours = HighlightColor.allCases.map { "\($0.rawValue): '\($0.css)'" }.joined(separator: ", ")
        return script
            .replacingOccurrences(of: "__COLOURS__", with: colours)
            .replacingOccurrences(of: "__MAX_TEXT__", with: String(HighlightLimits.maxTextLength))
            .replacingOccurrences(of: "__CONTEXT__", with: String(HighlightLimits.contextLength))
            .replacingOccurrences(of: "__AGENT_MARK__", with: CuePeek.svg)
            .replacingOccurrences(of: "__ACCENT__", with: cssHex(AereTheme.Swatch.accent.hex(dark: false)))
            .replacingOccurrences(of: "__ACCENT_DARK__", with: cssHex(AereTheme.Swatch.accent.hex(dark: true)))
    }

    private static func cssHex(_ value: UInt32) -> String { String(format: "#%06x", value) }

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
      suffix: model.norm.slice(e, e + CONTEXT), range: toRange(model, span) };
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
    redraw();
    report(false);
    return 'ok';
  }

  // MARK: The floating button

  // Built through the CSSOM and constructed style sheets only: a page's Content-Security-Policy blocks inline <style>
  // elements and `style` attributes written as markup, which would leave the button unstyled.
  const TOOL_CSS = `
      .bar { display: flex; align-items: center; gap: 5px; padding: 4px 7px 4px 8px; background: #fffdf8; color: #151515;
        border: 1.6px solid #151515; border-radius: 9px 11px 8px 10px; box-shadow: 3px 3px 0 0 rgba(21,21,21,0.55);
        font: 600 12px -apple-system, system-ui, sans-serif; cursor: default; user-select: none; -webkit-user-select: none; }
      .mark { width: 16px; height: 16px; margin-right: 2px; }
      .dot { width: 15px; height: 15px; border-radius: 50%; border: 1.4px solid #151515; padding: 0; margin: 0;
        background: linear-gradient(var(--tint), var(--tint)), #fffdf8; cursor: pointer; }
      .dot:hover { transform: scale(1.15); }
      .sep { width: 1px; height: 16px; background: currentColor; opacity: 0.35; margin: 0 2px; }
      .agent { display: flex; align-items: center; gap: 3px; border: 0; background: none; color: inherit; padding: 1px 3px;
        font: 600 12px -apple-system, system-ui, sans-serif; cursor: pointer; border-radius: 6px; }
      .agent:hover { background: rgba(127,127,127,0.18); }
      .agent .peek { display: block; width: 20px; height: 18.5px; margin: -1px 0; }
      .agent .face { fill: #fffdf8; }
      .agent .eye { fill: currentColor; }
      .agent .ink { stroke: currentColor; }
      .agent .tip { stroke: __ACCENT__; }
      .agent .cue { transform-origin: 17px 20px; transition: transform 0.34s cubic-bezier(0.3, 1.9, 0.5, 1); }
      .agent:hover .cue { transform: translateY(-3.8px) rotate(10deg); }
      .agent:active .cue { transform: translateY(3px) rotate(6deg); }
      @media (prefers-reduced-motion: reduce) { .agent .cue { transition: none; } }
      @media (prefers-color-scheme: dark) { .bar { background: #1d1d1b; color: #f2f0e8; border-color: #f2f0e8; box-shadow: 3px 3px 0 0 rgba(242,240,232,0.4); } .dot { border-color: #f2f0e8; } .agent .face { fill: #1d1d1b; } .agent .tip { stroke: __ACCENT_DARK__; } }`;

  function ensureTools() {
    if (tools && tools.host.isConnected) { return tools; }
    const host = document.createElement('div');
    for (const [name, value] of [['all', 'initial'], ['position', 'fixed'], ['z-index', '2147483647'], ['display', 'none'],
                                 ['left', '0'], ['top', '0']]) { host.style.setProperty(name, value, 'important'); }
    const root = host.attachShadow({ mode: 'closed' });
    const style = new CSSStyleSheet();
    style.replaceSync(TOOL_CSS);
    root.adoptedStyleSheets = [style];
    const bar = document.createElement('div');
    bar.className = 'bar';
    bar.setAttribute('role', 'toolbar');
    bar.setAttribute('aria-label', 'Highlight');
    const mark = document.createElement('span');
    mark.innerHTML = '<svg class="mark" viewBox="0 0 16 16" aria-hidden="true" width="16" height="16">'
      + '<path d="M3 12.5 L10.5 5 L12.4 6.9 L4.9 14.4 L2.6 14.6 Z M10.5 5 L11.8 3.6 L13.8 5.6 L12.4 6.9" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/>'
      + '<path d="M2 15.2 C 5 14.6, 9 15.6, 14 14.8" fill="none" stroke="#c92a2a" stroke-width="1.3" stroke-linecap="round"/></svg>';
    bar.appendChild(mark.firstChild);
    for (const c of Object.keys(COLOURS)) {
      const dot = document.createElement('button');
      dot.className = 'dot';
      dot.setAttribute('data-color', c);
      dot.setAttribute('aria-label', `Highlight ${c}`);
      dot.style.setProperty('--tint', COLOURS[c]);
      bar.appendChild(dot);
    }
    // (2026-12-12) Send the selection to the Agent pane (only while agents are on).
    const sep = document.createElement('span');
    sep.className = 'sep';
    const agent = document.createElement('button');
    agent.className = 'agent';
    agent.setAttribute('data-agent', '1');
    agent.setAttribute('aria-label', 'Ask your agent about this');
    agent.title = 'Ask your agent about this';
    // (2026-12-13) The same mark as the sidebar's Agents button: Cue looking over an edge (`CuePeek.svg`).
    const cue = document.createElement('span');
    cue.innerHTML = '__AGENT_MARK__';
    agent.appendChild(cue.firstChild);
    const word = document.createElement('span');
    word.textContent = 'Ask';
    agent.appendChild(word);
    bar.appendChild(sep);
    bar.appendChild(agent);
    root.appendChild(bar);
    root.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation(); }, true);
    root.addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!e.isTrusted) { return; }
      const target = e.target && e.target.closest ? e.target.closest('button[data-color]') : null;
      if (target) { create(target.getAttribute('data-color')); return; }
      const ask = e.target && e.target.closest ? e.target.closest('button[data-agent]') : null;
      if (ask) {
        const sel = getSelection();
        const text = sel && !sel.isCollapsed && !editableFocus() ? String(sel).slice(0, 8000) : '';
        if (text.trim()) { post({ kind: 'agent', text, url: location.href, title: String(document.title || '').slice(0, 300) }); }
        hideTools();
      }
    }, true);
    (document.documentElement || document.body).appendChild(host);
    tools = { host, root };
    return tools;
  }

  function hideTools() {
    if (tools && tools.host.isConnected) { tools.host.style.setProperty('display', 'none', 'important'); }
  }

  function showTools() {
    const sel = getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed || editableFocus() || !String(sel).trim()) { hideTools(); return; }
    const rects = sel.getRangeAt(0).getClientRects();
    const last = rects.length ? rects[rects.length - 1] : sel.getRangeAt(0).getBoundingClientRect();
    if (!last || (last.width === 0 && last.height === 0)) { hideTools(); return; }
    const t = ensureTools();
    for (const el of t.root.querySelectorAll('.sep, .agent')) {
      el.style.setProperty('display', state.agent ? '' : 'none');
    }
    const width = state.agent ? 170 : 120, height = 28;
    let left = Math.min(Math.max(4, last.right - width / 2), innerWidth - width - 4);
    let top = last.bottom + 8;
    if (top + height > innerHeight - 4) { top = Math.max(4, last.top - height - 8); }
    t.host.style.setProperty('left', `${Math.round(left)}px`, 'important');
    t.host.style.setProperty('top', `${Math.round(top)}px`, 'important');
    t.host.style.setProperty('display', 'block', 'important');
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

  // MARK: Events

  let selectionTimer = null;
  document.addEventListener('selectionchange', () => {
    if (selectionTimer) { return; }
    selectionTimer = setTimeout(() => {
      selectionTimer = null;
      const sel = getSelection();
      const has = !!(sel && sel.rangeCount && !sel.isCollapsed && String(sel).trim()) && !editableFocus();
      if (!has) { hideTools(); }
      if (has !== state.hasSelection) {
        state.hasSelection = has;
        post({ kind: 'selection', has }).then((reply) => { if (reply && typeof reply.agent === 'boolean') { state.agent = reply.agent; } });
      }
    }, 120);
  });
  document.addEventListener('mouseup', (e) => {
    if (!e.isTrusted || e.button !== 0) { return; }
    reassert();
    if (tools && e.composedPath().includes(tools.host)) { return; }
    setTimeout(showTools, 0);
  }, true);
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape') { hideTools(); } }, true);
  document.addEventListener('keyup', (e) => { if (e.isTrusted && e.shiftKey) { setTimeout(showTools, 0); } }, true);
  document.addEventListener('mousedown', (e) => {
    if (tools && e.composedPath().includes(tools.host)) { return; }
    hideTools();
  }, true);
  window.addEventListener('scroll', () => { hideTools(); reassert(); }, { capture: true, passive: true });
  window.addEventListener('focus', reassert);
  document.addEventListener('visibilitychange', reassert);
  document.addEventListener('contextmenu', (e) => {
    if (!e.isTrusted) { return; }
    const sel = getSelection();
    const has = !!(sel && sel.rangeCount && !sel.isCollapsed && String(sel).trim()) && !editableFocus();
    state.hasSelection = has;
    post({ kind: 'context', id: highlightAt(e.clientX, e.clientY), has });
  }, true);
  document.addEventListener('click', (e) => {
    if (!e.isTrusted || e.button !== 0) { return; }
    const sel = getSelection();
    if (sel && !sel.isCollapsed) { return; }
    const target = e.target;
    if (target && target.closest && target.closest('a[href], button, input, textarea, select, label, [contenteditable]')) { return; }
    // A second click of a double / triple click is selecting text, not asking for the card.
    const token = ++state.clickToken;
    if (e.detail > 1) { return; }
    const id = highlightAt(e.clientX, e.clientY);
    if (!id) { return; }
    setTimeout(() => {
      const now = getSelection();
      if (token === state.clickToken && state.items.has(id) && !(now && !now.isCollapsed)) { post({ kind: 'click', id }); }
    }, 350);
  }, true);
  window.addEventListener('popstate', () => { setTimeout(check, 0); });
  window.addEventListener('hashchange', () => { setTimeout(check, 0); });
  window.addEventListener('pageshow', (e) => { if (e.persisted) { state.url = null; check(); } });
  try { if (window.navigation) { window.navigation.addEventListener('navigatesuccess', () => { setTimeout(check, 0); }); } } catch (e) {}

  // MARK: Native entry points

  window.__aereHL = {
    create,
    check,
    set: (key, list) => { if (key === state.key || state.key === null) { setList(key, list); } return true; },
    reload: () => { state.url = null; return check(); },
    scrollTo: (id) => { state.scrollTo = { id, until: Date.now() + 20000 }; return tryScroll(); },
    contextAt: (x, y) => {
      const sel = getSelection();
      const has = !!(sel && sel.rangeCount && !sel.isCollapsed && String(sel).trim()) && !editableFocus();
      state.hasSelection = has;
      const id = highlightAt(x, y);
      post({ kind: 'context', id, has });
      return id;
    },
    status: () => {
      const found = [], missing = [];
      for (const [id, x] of state.items) { (live(x) ? found : missing).push(id); }
      let drawn = 0;
      if (typeof CSS !== 'undefined' && CSS.highlights) {
        for (const c of Object.keys(COLOURS)) { const h = CSS.highlights.get(`aere-hl-${c}`); if (h) { drawn += h.size; } }
      }
      return { key: state.key, found, missing, drawn, observing: !!state.observer, anchorMs: state.lastAnchorMs,
        builds: state.builds, buildMs: state.buildMs, truncated: state.truncated,
        tools: !!(tools && tools.host.isConnected && tools.host.style.getPropertyValue('display') === 'block') };
    },
    rects: (id) => {
      const x = state.items.get(id);
      if (!x || !live(x)) { return []; }
      return [...x.range.getClientRects()].map((r) => [r.left, r.top, r.width, r.height]);
    },
    text: (id) => { const x = state.items.get(id); return x && live(x) ? x.range.toString() : null; },
    colourOf: (id) => { const x = state.items.get(id); return x ? x.h.color : null; },
    toolStyle: () => {
      if (!tools || !tools.host.isConnected) { return null; }
      const bar = tools.root.querySelector('.bar');
      return bar ? getComputedStyle(bar).display : null;
    },
    toolRect: (colour) => {
      if (!tools || !tools.host.isConnected) { return null; }
      const b = tools.root.querySelector(colour === 'agent' ? 'button[data-agent]' : `button[data-color="${colour}"]`);
      if (!b) { return null; }
      const r = b.getBoundingClientRect();
      return [r.left, r.top, r.width, r.height];
    },
  };

  hello();
})();
"""#
}
