//
//  HighlightsScript.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) The Highlights page script of the Mac: `HighlightsPageScript`, which finds and draws them, and here
//  what the person does with the mouse and the keyboard.
//
//  • The small Scribble button near a selection lives in a closed shadow root on a plain <div> (a custom element name
//    could be defined by the page first); it ignores untrusted events and keeps the selection on mouse down.
//

import Foundation

enum HighlightsScript {
    static let handlerName = HighlightsPageScript.handlerName

    static var source: String {
        HighlightsPageScript.source(tail: tail)
            .replacingOccurrences(of: "__AGENT_MARK__", with: CuePeek.svg)
            .replacingOccurrences(of: "__ACCENT__", with: cssHex(AereTheme.Swatch.accent.hex(dark: false)))
            .replacingOccurrences(of: "__ACCENT_DARK__", with: cssHex(AereTheme.Swatch.accent.hex(dark: true)))
    }

    private static func cssHex(_ value: UInt32) -> String { String(format: "#%06x", value) }

    private static let tail = #"""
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
"""#
}
