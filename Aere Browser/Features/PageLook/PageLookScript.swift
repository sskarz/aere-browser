//
//  PageLookScript.swift
//  Aere Browser
//
//  The page script of PageLook: turns a page that was made in one look into the other, with WebKit's own colour filter.
//  In the isolated "aere" world, in every frame, from document start. `window.__aereLook.set(true|false)` starts / stops
//  it, `.mode` is "off" | "pending" | "native" (the page has the look by itself) | "scheme" (its colours follow
//  `color-scheme`) | "turned".
//
//  `-apple-color-filter: apple-invert-lightness()` is inherited and changes each colour as WebKit draws it: dark and light
//  swap, hues stay, pictures aren't touched. One rule on the root turns the page. What must not turn (a dark header on a
//  light page, a brand's button, words on a photo) is marked `data-aere-look`; what a page adds or recolours later turns by
//  itself. The second function in the chain keeps text pasted into an editor from being stored in turned colours (WebKit
//  only rewrites it for the bare filter).
//

import Foundation

nonisolated enum PageLookScript {
    /// `makesDark`: this WebKit has no Adaptive Dark Mode, so the script makes the dark look too.
    static func source(on: Bool, makesDark: Bool) -> String {
        template.replacingOccurrences(of: "__ON__", with: on ? "true" : "false")
            .replacingOccurrences(of: "__MAKES__", with: makesDark ? "dark light" : "light")
    }

    private static let template = #"""
    (() => {
      const ON = __ON__;
      if (window.__aereLook) { window.__aereLook.set(ON); return; }
      if (!ON) { return; }
      const type = document.contentType;
      if (type && type !== 'text/html' && type !== 'application/xhtml+xml') { return; }
      /// The looks this script makes (WebKit makes the others): "dark", "light".
      const MAKES = '__MAKES__'.split(' ');
      const MARK = 'data-aere-look';
      const prefersDark = matchMedia('(prefers-color-scheme: dark)');
      const TURN = { dark: 'apple-invert-lightness() contrast(1.25)', light: 'apple-invert-lightness() contrast(1.1)' };
      const HALO = { dark: 'drop-shadow(0 0 1px #fff) drop-shadow(0 0 1px #fffa)', light: 'drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000a)' };
      const SLICE = 6;
      let target = 'off', mode = 'off', sheet = null, markSheet = null, watcher = null, watched = '', frame = 0, rescan = false;
      let shadows = new Set();
      const logos = new Map(), grounds = new Map(), inks = new Map();
      let stack = [], switches = 0;
      const queue = new Set(), restyled = new Set();
      const isElement = (node) => node && node.nodeType === 1;
      // ---- Colours
      const parse = (value) => {
        const m = /^(rgba?|color)\(([^)]*)\)/.exec(value || '');
        if (!m) { return null; }
        const n = m[2].replace(/^\s*(srgb-linear|srgb|display-p3)/, '').split(/[\s,\/]+/).filter(Boolean).map(Number);
        if (n.length < 3 || n.some(Number.isNaN)) { return null; }
        const k = m[1] === 'color' ? 1 : 1 / 255;
        return { r: n[0] * k, g: n[1] * k, b: n[2] * k, a: n.length > 3 ? n[3] : 1 };
      };
      const linear = (v) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
      /// Perceived lightness, 0...1 (L* of CIELAB).
      const lightness = (c) => {
        const y = 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
        return (y <= 0.008856 ? y * 903.3 : 116 * Math.cbrt(y) - 16) / 100;
      };
      const chroma = (c) => Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b);
      /// Whether a painted ground can stay as it is: dark enough (or light enough), or a strong colour in between (a button).
      const groundFits = (c) => {
        const l = lightness(c);
        if (target === 'dark') { return l < 0.42 || (l < 0.72 && chroma(c) > 0.35); }
        return l > 0.62 || (l > 0.4 && chroma(c) > 0.35);
      };
      const inkFits = (c) => (target === 'dark' ? lightness(c) > 0.8 : lightness(c) < 0.3);
      const ground = (style) => { const c = parse(style.backgroundColor); return c && c.a > 0.5 ? c : null; };
      /// true / false: a painted ground that fits / doesn't; null: none. Pages use few colours, so each is worked out once.
      const cached = (map, value, make) => {
        let r = map.get(value);
        if (r === undefined) { if (map.size > 400) { map.clear(); } r = make(); map.set(value, r); }
        return r;
      };
      const groundState = (value) => cached(grounds, value, () => { const c = parse(value); return c && c.a > 0.5 ? groundFits(c) : null; });
      const inkState = (value) => cached(inks, value, () => { const c = parse(value); return !!c && c.a > 0.5 && inkFits(c); });
      // ---- What the page is
      /// The page says itself that it comes in `target`, or that it wants to be left alone ("only"). Read before a sheet
      /// of ours is worn.
      const declares = () => {
        const own = getComputedStyle(document.documentElement).colorScheme;
        const meta = document.querySelector('meta[name="color-scheme" i]');
        const words = own && own !== 'normal' ? own : (meta && meta.content) || '';
        return new RegExp('\\b(only|' + target + ')\\b', 'i').test(words);
      };
      /// Whether the page as its makers drew it already is in `target`.
      const pageFits = () => {
        const root = document.documentElement, body = document.body;
        let fits = 0, not = 0;
        const vote = (c) => { if (c && (chroma(c) < 0.35 || !groundFits(c))) { groundFits(c) ? fits += 1 : not += 1; } };
        const w = innerWidth, h = innerHeight;
        if (body && w && h) {
          for (const x of [0.08, 0.5, 0.92]) {
            for (const y of [0.15, 0.5, 0.85]) {
              let el = document.elementFromPoint(w * x, h * y);
              while (el) {
                const c = ground(getComputedStyle(el));
                if (c) { vote(c); break; }
                el = el.parentElement;
              }
            }
          }
        }
        if (fits + not) { return fits > not; }
        const own = ground(getComputedStyle(root)) || (body && ground(getComputedStyle(body)));
        if (own) { return groundFits(own); }
        // Nothing painted: the ink tells (light words: a frame made for a dark page).
        const ink = body && parse(getComputedStyle(body).color);
        return (ink && lightness(ink) > 0.65 ? 'dark' : 'light') === target;
      };
      // ---- The sheet
      const css = () => '@media screen{' +
        ':root{color-scheme:' + target + '!important;-apple-color-filter:' + TURN[target] + '!important}' +
        ':where(:any-link){color:' + (target === 'dark' ? '#1a0dab' : '#a8b8ff') + '}' + marks() + '}';
      const marks = () =>
        '[' + MARK + '=turn]{-apple-color-filter:' + TURN[target] + '!important}' +
        '[' + MARK + '=keep]{-apple-color-filter:none!important}' +
        '[' + MARK + '=halo]{filter:' + HALO[target] + '!important}' +
        '[' + MARK + '=invert]{filter:invert(1) hue-rotate(180deg)!important}';
      /// Constructed sheets: a page's Content-Security-Policy blocks a <style> element, not these.
      const make = (text) => { const s = new CSSStyleSheet(); s.replaceSync(text); return s; };
      const wear = (root, s) => { if (!root.adoptedStyleSheets.includes(s)) { root.adoptedStyleSheets = [...root.adoptedStyleSheets, s]; } };
      const shed = (root, s) => { root.adoptedStyleSheets = root.adoptedStyleSheets.filter((x) => x !== s); };
      // ---- Marking what differs from the ground around it
      /// Written together at the end: a mark between two readings would have WebKit work out the page's styles again each time.
      const marked = new Map();
      const markOf = (el) => (marked.has(el) ? marked.get(el) : el.getAttribute(MARK));
      const mark = (el, value) => { if (markOf(el) !== value) { marked.set(el, value); } };
      const writeMarks = () => {
        for (const [el, value] of marked) { if (value) { el.setAttribute(MARK, value); } else { el.removeAttribute(MARK); } }
        marked.clear();
      };
      const PICTURE = /^(IMG|VIDEO|CANVAS|PICTURE|IFRAME|EMBED|OBJECT)$/;
      const SKIP = /^(SCRIPT|STYLE|LINK|META|HEAD|TITLE|TEMPLATE|NOSCRIPT|SOURCE|BR|WBR|TRACK)$/;
      /// A logo or an icon in ink that vanishes on the turned ground: turned too when its pixels can be read, else outlined.
      const logoMark = (img) => {
        const src = img.currentSrc || img.src || '';
        const w = img.clientWidth, h = img.clientHeight;
        if (!w || !h || h > 120 || w > 400 || !img.complete || !img.naturalWidth || /\.(jpe?g|avif)([?#]|$)/i.test(src)) { return null; }
        if (logos.has(src)) { return logos.get(src); }
        let result = null;
        try {
          const canvas = document.createElement('canvas');
          canvas.width = canvas.height = 24;
          const ctx = canvas.getContext('2d', { willReadFrequently: true });
          ctx.drawImage(img, 0, 0, 24, 24);
          const data = ctx.getImageData(0, 0, 24, 24).data;
          let clear = 0, drawn = 0, lost = 0, strong = 0;
          for (let i = 0; i < data.length; i += 4) {
            if (data[i + 3] < 40) { clear += 1; continue; }
            const c = { r: data[i] / 255, g: data[i + 1] / 255, b: data[i + 2] / 255 };
            drawn += 1;
            if (chroma(c) > 0.3) { strong += 1; }
            if (target === 'dark' ? lightness(c) < 0.4 : lightness(c) > 0.75) { lost += 1; }
          }
          if (clear > 40 && drawn && lost / drawn > 0.5) { result = strong / drawn < 0.25 ? 'invert' : 'halo'; }
        } catch (e) { result = /svg|png|logo|icon/i.test(src) ? 'halo' : null; }
        if (logos.size > 500) { logos.clear(); }
        logos.set(src, result);
        return result;
      };
      /// Marks what is on the stack and in it, until `until`. An entry: the element, whether it inherits "keep", its
      /// parent's text colour.
      const walk = (until) => {
        let n = 0;
        while (stack.length) {
          if ((++n & 15) === 0 && performance.now() > until) { return; }
          const [el, kept, ink] = stack.pop();
          queue.delete(el);
          if (SKIP.test(el.tagName)) { continue; }
          if (PICTURE.test(el.tagName)) {
            if (el.tagName === 'IMG') { mark(el, kept ? null : logoMark(el)); }
            if (el.tagName !== 'PICTURE') { continue; }
          }
          const style = getComputedStyle(el), color = style.color;
          const keep = keeps(el, style, color, kept, ink);
          mark(el, keep === kept ? null : keep ? 'keep' : 'turn');
          const root = el.shadowRoot;
          if (root) { adopt(root); for (const child of root.children) { stack.push([child, keep, color]); } }
          // An svg is one drawing: it takes the state of what it stands on.
          if (el instanceof SVGElement) { continue; }
          for (let child = el.lastElementChild; child; child = child.previousElementSibling) { stack.push([child, keep, color]); }
        }
      };
      /// Whether `el` stays as its makers coloured it: by its own ground, else as what it stands on (`kept`).
      const keeps = (el, style, color, kept, ink) => {
        if (el === document.body) { return kept; }
        const fits = groundState(style.backgroundColor);
        if (fits !== null) { return fits; }
        // Light words on a ground that turns dark stand on something we can't see: a picture behind them.
        return kept || hasPhoto(style) || (color !== ink && inkState(color)) || overPicture(el, style);
      };
      /// A caption laid over a picture beside it.
      const overPicture = (el, style) => {
        if (style.position !== 'absolute' || !el.parentElement) { return false; }
        const box = el.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2;
        return [...el.parentElement.children].slice(0, 8).some((other) => {
          const picture = other === el ? null : /^(IMG|VIDEO|CANVAS)$/.test(other.tagName) ? other : other.querySelector('img,video,canvas');
          const r = picture && picture.getBoundingClientRect();
          return r && r.width > 80 && r.height > 60 && r.left <= x && r.right >= x && r.top <= y && r.bottom >= y;
        });
      };
      const hasPhoto = (style) => {
        const image = style.backgroundImage;
        return image !== 'none' && image.includes('url(') && (style.backgroundRepeat !== 'no-repeat' || style.backgroundSize === 'cover');
      };
      const entry = (el) => {
        const up = el.parentElement || (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);
        return [el, up ? closestMark(up) === 'keep' : false, up ? getComputedStyle(up).color : ''];
      };
      /// A style="" that changed (often every frame, by an animation): what is inside is looked at only when this flips.
      const recheck = (el) => {
        const [, kept, ink] = entry(el), style = getComputedStyle(el);
        const value = keeps(el, style, style.color, kept, ink) === kept ? null : kept ? 'turn' : 'keep';
        if (markOf(el) !== value) { queue.add(el); }
      };
      const closestMark = (el) => {
        while (el) {
          const value = markOf(el);
          if (value === 'keep' || value === 'turn') { return value; }
          el = el.parentElement || (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);
        }
        return null;
      };
      const adopt = (root) => {
        if (!shadows.has(root)) { shadows.add(root); watcher.observe(root, WATCH); }
        wear(root, markSheet);
      };
      // ---- Work, once per frame, before it is drawn
      const WATCH = { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'src', 'bgcolor', 'data-theme'] };
      const plan = () => { if (!frame) { frame = requestAnimationFrame(work); } };
      const work = () => {
        frame = 0;
        if (target === 'off') { return; }
        if (rescan || mode === 'pending') { rescan = false; decide(); }
        if (mode === 'pending') { plan(); return; }
        watch();
        if (mode !== 'turned') { return; }
        const until = performance.now() + SLICE;
        for (const el of restyled) {
          if (performance.now() > until) { break; }
          restyled.delete(el);
          if (el.isConnected && !queue.has(el)) { recheck(el); }
        }
        walk(until);
        while (!stack.length && queue.size && performance.now() < until) {
          const el = queue.values().next().value;
          queue.delete(el);
          if (el.isConnected) { stack.push(entry(el)); walk(until); }
        }
        writeMarks();
        if (stack.length || queue.size || restyled.size) { plan(); }
      };
      const note = (r) => {
        if (r.type === 'childList') {
          for (const n of r.addedNodes) { if (isElement(n)) { queue.add(n); } }
        } else if (r.target === document.documentElement || r.target === document.body) {
          // A theme switch of the page's own.
          if (r.oldValue !== r.target.getAttribute(r.attributeName)) { rescan = true; }
        } else if (r.attributeName === 'style' && !PICTURE.test(r.target.tagName)) { restyled.add(r.target); }
        else { queue.add(r.target); }
      };
      /// Three steps, each only when the one before isn't enough: the page as it is; its own other version, when its colours
      /// follow `color-scheme` (light-dark()); its colours turned.
      const decide = () => {
        if (!document.body || (mode === 'pending' && styling())) { return; }
        if (mode === 'turned') {
          // Its makers' switch was used: start over. (Not for ever: a page may go back and forth on its own.)
          if (switches < 6 && pageFits()) { switches += 1; clear(); mode = 'native'; again(); }
          else { wear(document, sheet); }
          return;
        }
        if (mode !== 'scheme') {
          if (declares() || pageFits()) { mode = 'native'; return; }
          sheet = make('@media screen{:root{color-scheme:' + target + '!important}}');
          wear(document, sheet);
        }
        if (paints() && pageFits()) { mode = 'scheme'; return; }
        mode = 'turned';
        sheet.replaceSync(css());
        markSheet = make('@media screen{' + marks() + '}');
        queue.add(document.body);
        plan();
      };
      const clear = () => {
        queue.clear();
        restyled.clear();
        marked.clear();
        stack = [];
        if (!sheet) { return; }
        shed(document, sheet);
        for (const root of [document, ...shadows]) {
          if (root !== document && markSheet) { shed(root, markSheet); }
          for (const el of root.querySelectorAll('[' + MARK + ']')) { el.removeAttribute(MARK); }
        }
        sheet = markSheet = null;
        shadows = new Set();
      };
      /// Whether a style sheet is still on its way (nothing is drawn meanwhile): a page judged without it is judged wrong.
      const styling = () => document.readyState === 'loading' && performance.now() < 3000 &&
        [...document.querySelectorAll('link[rel~="stylesheet" i]')].some((l) => !l.sheet && !l.disabled && matchMedia(l.media || 'all').matches);
      /// Whether the page paints a ground of its own (without one, `color-scheme` alone gives it the right canvas, but its
      /// own inks may not go with it).
      const paints = () => [document.documentElement, document.body].some((el) => ground(getComputedStyle(el)));
      const loaded = (event) => {
        if (event.target.tagName === 'LINK') { again(); }
        else if (mode === 'turned' && event.target.tagName === 'IMG') { queue.add(event.target); plan(); }
      };
      const again = () => { if (target !== 'off') { rescan = true; plan(); } };
      /// A page that needs nothing is only watched for its makers' own switch (a class or style on html or body).
      const watch = () => {
        const wants = mode === 'turned' ? 'all' : 'roots';
        if (wants === watched) { return; }
        watched = wants;
        watcher.disconnect();
        if (wants === 'all') { watcher.observe(document, { ...WATCH, attributeOldValue: true }); return; }
        for (const el of [document.documentElement, document.body]) {
          if (el) { watcher.observe(el, { attributes: true, attributeFilter: ['class', 'style', 'data-theme'], attributeOldValue: true }); }
        }
      };
      const start = () => {
        mode = 'pending';
        watched = '';
        watcher = new MutationObserver((records) => {
          records.forEach(note);
          if (queue.size || restyled.size || rescan) { plan(); }
        });
        document.addEventListener('load', loaded, true);
        if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', again, { once: true }); }
        if (document.readyState !== 'complete') { addEventListener('load', () => { again(); setTimeout(again, 800); }, { once: true }); }
        // Before the first frame is drawn (style sheets in the head hold it back until they are here).
        plan();
      };
      const stop = () => {
        mode = 'off';
        if (watcher) { watcher.disconnect(); watcher = null; }
        document.removeEventListener('load', loaded, true);
        if (frame) { cancelAnimationFrame(frame); frame = 0; }
        clear();
        for (const map of [logos, grounds, inks]) { map.clear(); }
        switches = 0;
      };
      let on = false;
      /// The web view's appearance is the look the page should have, so `prefers-color-scheme` tells it, in every frame.
      const follow = () => {
        const look = prefersDark.matches ? 'dark' : 'light';
        const next = on && MAKES.includes(look) ? look : 'off';
        if (next === target) { return; }
        if (target !== 'off') { stop(); }
        target = next;
        if (next !== 'off') { start(); }
      };
      prefersDark.addEventListener('change', follow);
      window.__aereLook = {
        set(value) { on = value; follow(); },
        get mode() { return mode; },
        get target() { return target; },
      };
      window.__aereLook.set(ON);
    })();
    """#
}
