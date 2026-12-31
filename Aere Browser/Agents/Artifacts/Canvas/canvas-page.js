//
//  canvas-page.js
//  Aere's design canvas: one frame's page.
//
//  The page is an agent's, so it is drawn in an iframe that is sandboxed without `allow-scripts`: nothing in it runs, no
//  link is followed, no form is sent, and the canvas may still read and change what is in it. It is written into the empty
//  iframe instead of loaded, because the artifacts' rules allow no frame an address (`frame-src 'none'`). WebKit calls no
//  listener on a document whose scripts are off, not even ours: so all pointers and keys are the canvas's own.
//

/// Before the next picture on the screen. A canvas that isn't on one (Aere draws the small picture of a design in a view nobody sees) has none:
/// there it is soon.
const soon = (body) => {
  let isDone = false;
  const once = () => { if (!isDone) { isDone = true; body(); } };
  requestAnimationFrame(once);
  setTimeout(once, 150);
};

const Page = (() => {
  const inline = new Set(['B', 'I', 'EM', 'STRONG', 'SPAN', 'BR', 'SMALL', 'SUB', 'SUP', 'U', 'S', 'MARK', 'CODE', 'ABBR', 'TIME', 'Q', 'CITE', 'KBD', 'WBR', 'FONT', 'INS', 'DEL']);
  const silent = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'HEAD', 'META', 'LINK', 'TITLE']);
  const pictures = new Set(['IMG', 'PICTURE', 'VIDEO', 'CANVAS', 'svg']);
  const own = 'data-aere-own';

  const docAll = (doc, sel) => Document.prototype.querySelectorAll.call(doc, sel);
  const docOne = (doc, sel) => Document.prototype.querySelector.call(doc, sel);
  const elAll = (el, sel) => Element.prototype.querySelectorAll.call(el, sel);
  const elOne = (el, sel) => Element.prototype.querySelector.call(el, sel);
  const hasWords = (el) => [...el.childNodes].some((node) => node.nodeType === 3 && node.data.trim());
  const isControl = (el) => el.tagName === 'BUTTON' || el.tagName === 'A' || el.getAttribute('role') === 'button';

  /// The thing a person means when they press `el`: a whole drawing, the paragraph around a bold word, the button around its words.
  const unit = (el) => {
    for (let up = el; up; up = up.parentElement) if (up.localName === 'svg') el = up;
    if (el.tagName === 'SOURCE' || el.parentElement?.tagName === 'PICTURE') el = el.closest('picture') ?? el;
    while (inline.has(el.tagName) && el.parentElement && el.parentElement.tagName !== 'BODY' && hasWords(el.parentElement)) el = el.parentElement;
    const control = el.parentElement?.closest('button, a, [role="button"]');
    if (control && elAll(control, '*').length <= 6) el = control;
    return el;
  };

  /// Whether a person can see the words in `node`: what an agent reads as theirs must be what they picked.
  const isSeen = (node) => {
    const doc = node.ownerDocument, view = doc.defaultView, range = doc.createRange(), page = doc.documentElement;
    range.selectNodeContents(node);
    const box = range.getBoundingClientRect();
    if (box.width < 2 || box.height < 2 || box.right <= 0 || box.bottom <= 0 || box.left >= Math.max(page.clientWidth, page.scrollWidth)) return false;
    const clear = (colour) => /^rgba\(.*, 0(\.0\d*)?\)$/.test(colour);
    const own = view.getComputedStyle(node.parentElement);
    if (own.visibility !== 'visible' || parseFloat(own.fontSize) < 6) return false;
    const isInk = own.webkitBackgroundClip === 'text' || own.backgroundClip === 'text';
    if (!isInk && clear(own.color)) return false;
    let isOnPaper = isInk;
    for (let at = node.parentElement; at; at = at.parentElement) {
      const style = view.getComputedStyle(at);
      if (parseFloat(style.opacity) < 0.1 || (style.clip !== 'auto' && style.position === 'absolute') || /^inset\((50|100)%/.test(style.clipPath)) return false;
      if (style.overflowX !== 'visible' || style.overflowY !== 'visible') { const r = at.getBoundingClientRect(); if (r.width < 2 || r.height < 2 || (at !== page && at !== doc.body && (box.right <= r.left || box.left >= r.right || box.bottom <= r.top || box.top >= r.bottom))) return false; }
      // Ink in the very colour of its paper.
      if (!isOnPaper && style.backgroundImage !== 'none') isOnPaper = true;
      if (!isOnPaper && !clear(style.backgroundColor)) { if (style.backgroundColor === own.color) return false; isOnPaper = true; }
    }
    return true;
  };
  /// The words of `el` that can be seen, in one line.
  const seenWords = (el, limit = 80) => {
    const walker = el.ownerDocument.createTreeWalker(el, 4);
    let found = '', count = 0;
    for (let node = walker.nextNode(), last = null; node && found.length < limit * 4 && count < 400; node = walker.nextNode()) {
      if (!node.data.trim() || silent.has(node.parentElement.tagName)) { if (node.data) found += ' '; continue; }
      count++;
      if (!isSeen(node)) continue;
      const home = node.parentElement.closest('p, li, div, h1, h2, h3, h4, h5, h6, td, th, button, section, label, a');
      found += (last && last !== home ? ' ' : '') + node.data;
      last = home;
    }
    return line(found, limit);
  };

  const line = (text, limit) => text.replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ').trim().slice(0, limit);
  const words = (el, limit = 80) => line(el.innerText ?? el.textContent ?? '', limit);

  const kind = (el) => {
    const tag = el.tagName, given = Design.line(el.getAttribute('data-name') ?? '', 40);
    if (given) return given;
    if (/^H[1-6]$/.test(tag)) return 'Heading';
    if (tag === 'BUTTON' || el.getAttribute('role') === 'button') return 'Button';
    if (tag === 'A') {
      const style = el.ownerDocument.defaultView.getComputedStyle(el);
      return parseFloat(style.paddingLeft) >= 6 && (style.backgroundColor !== 'rgba(0, 0, 0, 0)' || parseFloat(style.borderTopWidth) > 0) ? 'Button' : 'Link';
    }
    if (pictures.has(tag)) return 'Picture';
    if (['INPUT', 'TEXTAREA', 'SELECT', 'LABEL'].includes(tag)) return tag === 'LABEL' ? 'Label' : 'Field';
    if (tag === 'NAV') return 'Menu';
    if (tag === 'HEADER') return 'Header';
    if (tag === 'FOOTER') return 'Footer';
    if (tag === 'UL' || tag === 'OL') return 'List';
    if (tag === 'TABLE') return 'Table';
    if (tag === 'HR') return 'Line';
    return hasWords(el) ? 'Text' : 'Group';
  };

  const escape = (text) => CSS.escape(text);

  /// How to find `el` again: its id when that is the only one, else the way down to it.
  const selector = (el) => {
    const doc = el.ownerDocument, steps = [];
    for (let at = el; at && at !== doc.body && at !== doc.documentElement; at = at.parentElement) {
      if (at.id && at.id.length <= 40 && docAll(doc, '#' + escape(at.id)).length === 1) { steps.unshift('#' + escape(at.id)); return steps.join(' > '); }
      const same = [...at.parentElement.children].filter((child) => child.localName === at.localName);
      steps.unshift(escape(at.localName) + (same.length > 1 ? `:nth-of-type(${same.indexOf(at) + 1})` : ''));
    }
    return ['body', ...steps].join(' > ');
  };

  // MARK: Words. What is typed goes into the text nodes that are there, so a bold word in a line stays bold.

  /// The text nodes and line breaks of `el`, with where each begins in its words.
  const runs = (el) => {
    const found = [];
    let at = 0;
    const walk = (node) => {
      for (const child of node.childNodes) {
        if (child.nodeType === 3) { found.push({ node: child, at, length: child.data.length }); at += child.data.length; }
        else if (child.nodeType === 1 && child.tagName === 'BR') { found.push({ node: child, at, length: 1, isBreak: true }); at += 1; }
        else if (child.nodeType === 1 && !silent.has(child.tagName) && child.localName !== 'svg') walk(child);
      }
    };
    walk(el);
    return found;
  };

  /// The page's line breaks and indents between words don't show: take them out, so that what is typed over is what is seen.
  const tidy = (el) => {
    if (/^pre/.test(el.ownerDocument.defaultView.getComputedStyle(el).whiteSpace)) return;
    let open = true;  // at the start of a line, where a space doesn't show
    let last = null;
    for (const run of runs(el)) {
      if (run.isBreak) { if (last) last.data = last.data.replace(/ $/, ''); open = true; last = null; continue; }
      let text = run.node.data.replace(/[ \t\n\r\f]+/g, ' ');
      if (open) text = text.replace(/^ /, '');
      if (text !== run.node.data) run.node.data = text;
      if (text) { open = text.endsWith(' '); last = run.node; }
    }
    if (last) last.data = last.data.replace(/ $/, '');
  };

  const text = (el) => runs(el).map((run) => run.isBreak ? '\n' : run.node.data).join('');

  /// Makes `el` say `next`, changing only what is different.
  const setText = (el, next) => {
    const now = text(el);
    if (now === next) return;
    let from = 0;
    while (from < now.length && from < next.length && now[from] === next[from]) from++;
    let end = 0;
    while (end < now.length - from && end < next.length - from && now[now.length - 1 - end] === next[next.length - 1 - end]) end++;
    const upTo = now.length - end, added = next.slice(from, next.length - end), doc = el.ownerDocument;
    const all = runs(el);
    // New words belong to the run they stand in or right after ("bold|" goes on in bold), else to the one before which they stand.
    let home = all.find((run) => !run.isBreak && run.at < from && from <= run.at + run.length) ?? all.find((run) => !run.isBreak && run.at === from) ?? null;
    let offset = home ? from - home.at : 0;
    for (const run of all) {
      const low = Math.max(from, run.at), high = Math.min(upTo, run.at + run.length);
      if (low >= high) continue;
      if (run.isBreak) run.node.remove(); else run.node.data = run.node.data.slice(0, low - run.at) + run.node.data.slice(high - run.at);
    }
    if (!added) return;
    if (!home) {
      const node = doc.createTextNode(''), after = all.find((run) => run.isBreak && run.at >= from && run.node.isConnected), before = all.findLast((run) => run.isBreak && run.at < from && run.node.isConnected);
      if (after) after.node.before(node); else if (before) before.node.after(node); else el.append(node);
      home = { node }; offset = 0;
    }
    const lines = added.split('\n'), rest = home.node.data.slice(offset);
    home.node.data = home.node.data.slice(0, offset) + lines[0] + (lines.length === 1 ? rest : '');
    let last = home.node;
    lines.slice(1).forEach((piece, index) => {
      const br = doc.createElement('br'), node = doc.createTextNode(piece + (index === lines.length - 2 ? rest : ''));
      last.after(br, node);
      last = node;
    });
  };

  /// The place in the text node (or beside the break) at `offset` of `el`'s words.
  const point = (el, offset) => {
    const all = runs(el);
    for (const run of all) if (!run.isBreak && offset <= run.at + run.length && offset >= run.at) return [run.node, offset - run.at];
    const last = all.findLast((run) => run.at <= offset);
    if (last) return [last.node.parentNode, [...last.node.parentNode.childNodes].indexOf(last.node) + 1];
    return [el, 0];
  };

  /// Where `el`'s words are at `x`, `y` of the page (nil: not on them).
  const offset = (el, x, y) => {
    const doc = el.ownerDocument;
    let node, at;
    const place = doc.caretPositionFromPoint?.(x, y);
    if (place) [node, at] = [place.offsetNode, place.offset];
    else { const range = doc.caretRangeFromPoint?.(x, y); if (!range) return null; [node, at] = [range.startContainer, range.startOffset]; }
    if (!el.contains(node)) return null;
    const all = runs(el);
    if (node.nodeType === 3) { const run = all.find((item) => item.node === node); return run ? run.at + at : null; }
    const next = node.childNodes[at], after = next && all.find((run) => run.node === next || next.contains?.(run.node));
    if (after) return after.at;
    const inside = all.filter((run) => node.contains(run.node)).pop();
    return inside ? inside.at + (inside.isBreak ? 0 : inside.length) : null;
  };

  // MARK: The page

  class Page {
    constructor(name) {
      this.name = name;
      this.view = null;
      this.source = '';
      this.dials = [];
      this.file = '';
      this.isInteractive = false;
    }

    get doc() {
      if (this.isInteractive) return null;
      try { return this.view?.contentDocument ?? null; } catch { return null; }
    }
    get body() { return this.doc?.body ?? null; }

    /// Computes this artifact version's origin and the board's own file URL so nested relative assets
    /// (`screens/app.css`, `../shared.js`, `#anchor`) resolve against the board's directory instead of `/`.
    static baseURL(file) {
      let origin = '';
      try {
        if (typeof location !== 'undefined' && location.protocol === 'aere-artifact:' && location.host) {
          origin = `${location.protocol}//${location.host}`;
        }
      } catch {}
      const clean = typeof file === 'string' && Design.isFile(file) ? file : '';
      if (!origin || !clean) return { origin, href: '' };
      const encoded = clean.split('/').map(encodeURIComponent).join('/');
      return { origin, href: `${origin}/${encoded}` };
    }

    static insertHead(html, guard) {
      const trimmed = html.replace(/^\uFEFF/, '');
      const doctype = /^\s*(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>/i.exec(trimmed);
      if (doctype) return trimmed.slice(0, doctype[0].length) + guard + trimmed.slice(doctype[0].length);
      return guard + trimmed;
    }

    /// Strict local-only CSP for isolated opaque-origin `srcdoc` boards (no external CDN/network requests).
    static interactiveCSP(origin) {
      const srcOrigin = origin || "'self'";
      const baseRule = origin ? `base-uri ${origin}` : "base-uri 'none'";
      return `default-src 'none'; script-src ${srcOrigin} 'unsafe-inline'; style-src ${srcOrigin} 'unsafe-inline'; font-src ${srcOrigin} data:; img-src ${srcOrigin} data: blob:; media-src ${srcOrigin} data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; ${baseRule}`;
    }

    /// Wraps untrusted board HTML for an opaque-origin `sandbox="allow-scripts"` iframe (NO `allow-same-origin`).
    static wrapInteractive(html, dials, file = '') {
      const { origin, href } = Page.baseURL(file);
      const { css, attributes } = Design.dialled(dials ?? []);
      const attrs = Object.entries(attributes).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0).map(([k, v]) => ` ${k}="${v}"`).join('');
      const dialHTML = (attrs ? `<html${attrs}>` : '') + `<style ${own}>noscript{display:none!important}${css}</style>`;
      const baseTag = href ? `<base href="${href}">` : '';
      const csp = Page.interactiveCSP(origin);
      const guard = `<meta http-equiv="Content-Security-Policy" content="${csp}">${baseTag}<script>for(const n of['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']){try{delete window[n]}catch{}}</script>${dialHTML}`;
      return Page.insertHead(html, guard);
    }

    /// Draws `html` in `place`. The page before stays on top until this one stands, so nothing blinks.
    /// `interactive`: runs live JS in an opaque-origin `sandbox="allow-scripts"` iframe (strictly NO `allow-same-origin`).
    show(html, place, { width, height, ready, failed, interactive = false, file = '' }) {
      const before = this.view, wasInteractive = this.isInteractive, wasFile = this.file, wasSource = this.source;
      const view = document.createElement('iframe');
      view.setAttribute('sandbox', interactive ? 'allow-scripts' : 'allow-same-origin');
      view.setAttribute('tabindex', interactive ? '0' : '-1');
      view.setAttribute('scrolling', interactive ? 'auto' : 'no');
      view.title = this.name;
      view.style.width = width + 'px';
      view.style.height = height + 'px';
      place.prepend(view);
      this.view = view;
      this.source = html;
      this.file = file;
      this.isInteractive = interactive;
      let isDone = false;
      const done = () => {
        if (isDone) return;
        isDone = true;
        before?.remove();
        if (this.view === view) ready?.();
      };
      const fail = () => {
        if (isDone) return;
        isDone = true;
        view.remove();
        if (this.view === view) {
          this.view = before;
          this.source = wasSource;
          this.file = wasFile;
          this.isInteractive = wasInteractive;
        }
        failed?.();
      };
      if (interactive) {
        view.addEventListener('load', () => { view.dataset.aereLoaded = '1'; soon(done); }, { once: true });
        setTimeout(done, 800);
        view.srcdoc = Page.wrapInteractive(html, this.dials, file);
        return;
      }
      const { href } = Page.baseURL(file);
      const editHTML = href ? Page.insertHead(html, `<base href="${href}" ${own}>`) : html;
      const doc = view.contentDocument;
      if (!doc) { fail(); return; }
      try {
        doc.open();
        doc.write(editHTML);
        doc.close();
      } catch {
        fail();
        return;
      }
      this.dial(this.dials);
      const waits = [...docAll(doc, 'link[rel~="stylesheet"], img')].filter((item) => item.localName === 'link' ? !item.sheet : !item.complete);
      if (!waits.length) { soon(done); return; }
      let left = waits.length;
      const one = () => { if (--left <= 0) soon(done); };
      // (WebKit calls no listener in there, so it is also looked at.)
      for (const item of waits) { item.addEventListener('load', one, { once: true }); item.addEventListener('error', one, { once: true }); }
      const began = performance.now();
      const look = () => {
        if (isDone || this.view !== view) return;
        const open = waits.some((item) => item.localName === 'link' ? !item.sheet : !item.complete);
        if (!open || performance.now() - began > 2500) done(); else setTimeout(look, 40);
      };
      setTimeout(look, 40);
    }

    /// Nothing in it moves any more: what ends is at its end, the rest stands where it is. For a page that is only looked at, and small.
    rest() {
      const { doc } = this;
      for (const move of doc?.getAnimations?.() ?? []) { try { if (move.effect.getComputedTiming().endTime === Infinity) move.pause(); else move.finish(); } catch { move.cancel(); } }
      // (An SVG's own are at their end after a minute, or go on for ever.)
      for (const drawing of doc ? docAll(doc, 'svg') : []) { drawing.setCurrentTime?.(60); drawing.pauseAnimations?.(); }
    }

    /// The dials as they stand, in a style and attributes of Aere's own: `html` leaves them out.
    dial(dials) {
      this.dials = dials;
      const doc = this.doc, root = doc?.documentElement;
      if (!root) return;
      const { css, attributes } = Design.dialled(dials);
      let style = doc.head ? elOne(doc.head, `style[${own}]`) : null;
      if (!style) { style = doc.createElement('style'); style.setAttribute(own, ''); (doc.head ?? root).prepend(style); }
      const all = 'noscript{display:none!important}' + css;
      if (style.textContent !== all) style.textContent = all;
      for (const name of this.dialled ?? []) if (!(name in attributes)) root.removeAttribute(name);
      for (const [name, value] of Object.entries(attributes)) root.setAttribute(name, value);
      this.dialled = Object.keys(attributes);
    }

    /// The page as it is now, as the text of its file.
    get html() {
      const doc = this.doc;
      if (!doc?.documentElement) return this.source;
      const root = doc.documentElement.cloneNode(true);
      for (const item of elAll(root, `[${own}]`)) item.remove();
      for (const name of this.dialled ?? []) root.removeAttribute(name);
      for (const item of elAll(root, '[style=""]')) item.removeAttribute('style');
      return (doc.doctype || /^\s*<!doctype/i.test(this.source) ? '<!doctype html>\n' : '') + root.outerHTML + '\n';
    }

    /// There is nothing at all in it.
    get isEmpty() { return !!this.body && !this.body.children.length && !this.body.textContent.trim(); }
    /// Nothing that shows: an empty page, or one that its scripts would have to draw.
    get isBlank() {
      if (this.isInteractive) return false;
      const body = this.body;
      if (!body) return true;
      if (words(body, 1)) return false;
      const plain = (style) => style.backgroundImage === 'none' && /^(?:rgba\(0, 0, 0, 0\)|transparent)$/.test(style.backgroundColor) && !parseFloat(style.borderTopWidth) && style.boxShadow === 'none';
      const view = this.doc.defaultView;
      return ![...elAll(body, '*')].slice(0, 400).some((el) => {
        if (silent.has(el.tagName)) return false;
        const box = el.getBoundingClientRect();
        if (box.width < 2 || box.height < 2) return false;
        return pictures.has(el.localName === 'svg' ? 'svg' : el.tagName) && el.tagName !== 'CANVAS' || ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName) || !plain(view.getComputedStyle(el));
      });
    }

    /// How tall the page is by itself.
    get tall() {
      const doc = this.doc;
      if (!doc?.body) return 0;
      const kept = this.view.style.height;
      this.view.style.height = '10px';
      const tall = Math.max(doc.documentElement.scrollHeight, doc.body.scrollHeight);
      this.view.style.height = kept;
      return tall;
    }

    /// Whether `el` is the whole page rather than something on it.
    isGround(el) {
      const doc = this.doc;
      if (el === doc.body || el === doc.documentElement) return true;
      const box = el.getBoundingClientRect(), view = doc.defaultView;
      return box.left <= 1 && box.top <= 1 && box.width >= view.innerWidth - 2 && box.height >= view.innerHeight - 2 && !pictures.has(el.localName === 'svg' ? 'svg' : el.tagName);
    }

    /// What is at `x`, `y` of the page. `inside`: one step further in than this (a double click).
    pick(x, y, inside = null) {
      const doc = this.doc;
      let deep = doc?.elementFromPoint(x, y);
      if (!deep || deep.ownerDocument !== doc) return null;
      let el = unit(deep);
      if (inside && inside !== deep && inside.contains(deep) && (el === inside || !inside.contains(el))) {
        for (el = deep; el.parentElement !== inside; el = el.parentElement);
      }
      return this.isGround(el) ? null : el;
    }

    /// What may be picked above `el` (nil: the frame itself).
    above(el) {
      const up = el.parentElement;
      return !up || this.isGround(up) ? null : up;
    }

    find(way) {
      try { const el = this.doc ? docOne(this.doc, way) : null; return el && !silent.has(el.tagName) ? el : null; } catch { return null; }
    }

    /// The way down to `el` by places, which still holds after the same page was drawn again.
    path(el) {
      const steps = [];
      for (let at = el; at && at !== this.body; at = at.parentElement) steps.unshift([...at.parentElement.children].indexOf(at));
      return steps;
    }

    at(steps) {
      let el = this.body;
      for (const step of steps) { el = el?.children[step]; if (!el) return null; }
      return el === this.body ? null : el;
    }

    /// The page's things for the list of layers: a group with one thing in it is that thing.
    layers(limit = 300) {
      const rows = [];
      const walk = (parent, depth) => {
        for (const el of parent.children) {
          if (rows.length >= limit) return;
          if (silent.has(el.tagName) || el.hasAttribute(own)) continue;
          const isLeaf = pictures.has(el.localName === 'svg' ? 'svg' : el.tagName) || hasWords(el) || isControl(el) || ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName);
          if (isLeaf) { rows.push({ el, depth, name: words(el, 40) || kind(el) }); continue; }
          const inner = [...el.children].filter((child) => !silent.has(child.tagName));
          if (inner.length === 1 && !el.getAttribute('data-name')) { walk(el, depth); continue; }
          if (!inner.length && el.getBoundingClientRect().height < 1) continue;
          rows.push({ el, depth, name: kind(el) });
          walk(el, depth + 1);
        }
      };
      if (this.body) walk(this.body, 0);
      return rows;
    }

    /// The colours it is made of, the most used first.
    colours(limit = 5) {
      const body = this.body, view = this.doc?.defaultView, count = new Map();
      if (!body) return [];
      const add = (value, weight) => {
        const parts = value.match(/^rgba?\((\d+), (\d+), (\d+)(?:, ([\d.]+))?\)$/);
        if (!parts || (parts[4] !== undefined && Number(parts[4]) < 1)) return;
        const hex = '#' + parts.slice(1, 4).map((part) => Number(part).toString(16).padStart(2, '0')).join('');
        count.set(hex, (count.get(hex) ?? 0) + weight);
      };
      for (const el of [body, ...elAll(body, '*')].slice(0, 400)) {
        if (silent.has(el.tagName)) continue;
        const style = view.getComputedStyle(el);
        add(style.backgroundColor, 3);
        if (hasWords(el)) add(style.color, 2);
      }
      return [...count].sort((a, b) => b[1] - a[1]).slice(0, limit).map(([hex]) => hex);
    }
  }

  return Object.assign(Page, { unit, kind, words, seenWords, selector, hasWords, isControl, tidy, text, setText, point, offset, runs, pictures, silent, own });
})();
