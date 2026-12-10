//
//  ForceDarkScript.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The page script of forced dark (isolated "aere" world, main frame, document start).
//  `window.__aereDark.set(true|false)` starts / stops it, `.mode` is "off" | "pending" | "native" | "filter".
//  See ForceDark.swift for the two paths.
//

import Foundation

nonisolated enum ForceDarkScript {
    static func source(forced: Bool) -> String {
        template.replacingOccurrences(of: "__FORCED__", with: forced ? "true" : "false")
    }

    private static let template = #"""
    (() => {
      const FORCED = __FORCED__;
      if (window.__aereDark) { window.__aereDark.set(FORCED); return; }
      if (!FORCED) { return; }
      const contentType = document.contentType;
      if (contentType && contentType !== 'text/html' && contentType !== 'application/xhtml+xml') { return; }
      const MEDIA = 'img,video,canvas,picture,iframe,embed,object,svg image,[data-aere-dm]';
      const NESTED = 'picture img,[data-aere-dm] :is(img,video,canvas,picture,iframe,embed,object,svg image,[data-aere-dm])';
      const INVERT = 'invert(1) hue-rotate(180deg)';
      const UNDO = 'hue-rotate(180deg) invert(1)';
      const PENDING = 'html{background:#121212!important}body{visibility:hidden!important}';
      const FILTER = 'html{filter:' + INVERT + '!important}' + MEDIA + '{filter:' + UNDO + '!important}' +
        NESTED + '{filter:none!important}@media print{html,' + MEDIA + '{filter:none!important}}';
      let mode = 'off', active = false, style = null, timer = 0, observer = null, flushTimer = 0;
      const queue = new Set();
      const setCSS = (css) => {
        const root = document.documentElement;
        if (!root) { return; }
        if (!style || !style.isConnected) {
          style = document.createElement('style');
          style.id = 'aere-force-dark';
          root.appendChild(style);
        }
        style.textContent = css;
      };
      const parse = (value) => {
        const m = /^(rgba?|color)\(([^)]*)\)/.exec(value || '');
        if (!m) { return null; }
        const n = m[2].replace('srgb', '').split(/[\s,\/]+/).filter(Boolean).map(Number);
        if (n.length < 3 || n.some(Number.isNaN)) { return null; }
        const k = m[1] === 'color' ? 255 : 1;
        return { r: n[0] * k, g: n[1] * k, b: n[2] * k, a: n.length > 3 ? n[3] : 1 };
      };
      const paint = (el) => {
        const c = el && parse(getComputedStyle(el).backgroundColor);
        return c && c.a > 0.5 ? c : null;
      };
      const pageIsDark = () => {
        const root = document.documentElement;
        const c = paint(root) || paint(document.body);
        if (c) { return (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 255 < 0.45; }
        // No painted background: the canvas follows the declared scheme (CSS or <meta name="color-scheme">), and
        // this web view prefers dark, so "dark light" and "dark" both give a dark canvas.
        const meta = document.querySelector('meta[name="color-scheme" i]');
        const declared = (getComputedStyle(root).colorScheme || '') + ' ' + (meta ? meta.content || '' : '');
        return /\bdark\b/i.test(declared) && matchMedia('(prefers-color-scheme: dark)').matches;
      };
      const tag = (el) => {
        let budget = 3000;
        const mark = (node) => {
          if (node.hasAttribute('data-aere-dm')) { return; }
          const bg = getComputedStyle(node).backgroundImage;
          if (bg && bg.indexOf('url(') >= 0) { node.setAttribute('data-aere-dm', ''); }
        };
        mark(el);
        for (const node of el.querySelectorAll('*')) { if (--budget < 0) { break; } mark(node); }
      };
      const flush = () => {
        flushTimer = 0;
        if (mode !== 'filter') { queue.clear(); return; }
        for (const el of queue) { if (el.isConnected) { tag(el); } }
        queue.clear();
      };
      const decide = () => {
        if (!active) { return; }
        setCSS('');
        if (pageIsDark()) {
          mode = 'native';
          if (observer) { observer.disconnect(); observer = null; }
          return;
        }
        const needsRoot = !paint(document.documentElement) && !paint(document.body);
        mode = 'filter';
        setCSS(FILTER + (needsRoot ? 'html{background:#f0f0f0}' : ''));
        if (document.body) { tag(document.body); }
        if (!observer) {
          observer = new MutationObserver((records) => {
            for (const r of records) { for (const n of r.addedNodes) { if (n.nodeType === 1) { queue.add(n); } } }
            if (queue.size && !flushTimer) { flushTimer = setTimeout(flush, 250); }
          });
          observer.observe(document.documentElement, { childList: true, subtree: true });
        }
      };
      const start = () => {
        if (active) { return; }
        active = true;
        mode = 'pending';
        setCSS(PENDING);
        if (document.readyState === 'loading') {
          document.addEventListener('DOMContentLoaded', decide, { once: true });
          timer = setTimeout(decide, 1200);
        } else {
          decide();
        }
        window.addEventListener('load', decide, { once: true });
      };
      const stop = () => {
        active = false;
        mode = 'off';
        clearTimeout(timer);
        clearTimeout(flushTimer);
        if (observer) { observer.disconnect(); observer = null; }
        if (style) { style.remove(); style = null; }
        for (const el of document.querySelectorAll('[data-aere-dm]')) { el.removeAttribute('data-aere-dm'); }
      };
      window.__aereDark = {
        set(on) { if (on) { start(); } else { stop(); } },
        get mode() { return mode; },
      };
      if (document.documentElement) {
        start();
      } else {
        const wait = new MutationObserver(() => { if (document.documentElement) { wait.disconnect(); start(); } });
        wait.observe(document, { childList: true });
      }
    })();
    """#
}
