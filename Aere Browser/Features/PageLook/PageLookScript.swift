//
//  PageLookScript.swift
//  Aere Browser
//
//  The page script of PageLook: turns a page that was made in one look into the other, with WebKit's own colour filter.
//  In the isolated "aere" world, in every frame, from document start; a frame reports itself, so that `PageLook` can reach
//  it later. `window.__aereLook.set(true|false)` starts / stops it, `.mode` is "off" | "pending" | "native" (the page has
//  the look by itself) | "scheme" (its colours follow `color-scheme`) | "turned" | "lifted" (WebKit makes it dark, its
//  links are helped).
//
//  `-apple-color-filter: apple-invert-lightness()` is inherited and changes each colour as WebKit draws it: dark and light
//  swap, hues stay, pictures aren't touched. One rule on the root turns the page. What must not turn (a dark header on a
//  light page, a brand's button, words on a photo) is marked `data-aere-look`; what a page adds or recolours later turns by
//  itself. The second function in the chain keeps text pasted into an editor from being stored in turned colours (WebKit
//  only rewrites it for the bare filter).
//

import Foundation

nonisolated enum PageLookScript {
    /// `makesDark`: this WebKit has no Adaptive Dark Mode, so the script makes the dark look too. Off is only the few lines
    /// that stop it, and that let a frame report itself.
    static func source(on: Bool, makesDark: Bool) -> String {
        guard on else { return parts[0].replacingOccurrences(of: "__ON__", with: "false") + "})();" }
        return parts.joined().replacingOccurrences(of: "__ON__", with: "true")
            .replacingOccurrences(of: "__MAKES__", with: makesDark ? "dark light" : "light")
    }

    private static let parts = AerePageScript.compact(template).components(separatedBy: "/* on */\n")

    private static let template = #"""
    (() => {
      const ON = __ON__;
      if (window !== top && !window.__aereLookFrame) {
        window.__aereLookFrame = true;
        const tell = (on) => { try { window.webkit.messageHandlers.aere.postMessage({ kind: 'look', on }); } catch (e) {} };
        tell(ON);
        addEventListener('pageshow', (event) => { if (event.persisted) { tell(!!(window.__aereLook && window.__aereLook.on)); } });
      }
      if (window.__aereLook) { window.__aereLook.set(ON); return; }
      /* on */
      const type = document.contentType;
      if (type && type !== 'text/html' && type !== 'application/xhtml+xml') { return; }
      /// The looks this script makes: "dark", "light". Where WebKit makes the dark one, only its links are helped (`lift`).
      const MAKES = '__MAKES__'.split(' ');
      const MARK = 'data-aere-look';
      const prefersDark = matchMedia('(prefers-color-scheme: dark)');
      const TURN = { dark: 'apple-invert-lightness() contrast(1.25)', light: 'apple-invert-lightness() contrast(1.1)' };
      const HALO = { dark: 'drop-shadow(0 0 1px #fff) drop-shadow(0 0 1px #fff) drop-shadow(0 0 1px #fff)', light: 'drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000)' };
      const SLICE = 6;
      let target = 'off', mode = 'off', sheet = null, markSheet = null, watcher = null, watched = '', frame = 0, rescan = false;
      let shadows = new Set(), roomFor = 200;
      const logos = new Map(), grounds = new Map(), inks = new Map(), others = new Map();
      let pen = null;
      let stack = [], switches = 0, settled = false;
      const queue = new Set(), restyled = new Set();
      const isElement = (node) => node && node.nodeType === 1;
      // ---- Colours
      const parse = (value) => {
        const m = /^rgba?\(([^)]*)\)/.exec(value || '');
        if (!m) { return value ? cached(others, value, () => drawn(value)) : null; }
        const n = m[1].split(/[\s,\/]+/).filter(Boolean).map(Number);
        return { r: n[0] / 255, g: n[1] / 255, b: n[2] / 255, a: n.length > 3 ? n[3] : 1 };
      };
      /// A colour written another way (`oklch()`, `lab()`, `color()`) is reported that way: drawn once to read it.
      const drawn = (value) => {
        try {
          pen = pen || new OffscreenCanvas(1, 1).getContext('2d', { willReadFrequently: true });
          pen.clearRect(0, 0, 1, 1);
          pen.fillStyle = 'transparent';
          pen.fillStyle = value;
          pen.fillRect(0, 0, 1, 1);
          const [r, g, b, a] = pen.getImageData(0, 0, 1, 1).data;
          return { r: r / 255, g: g / 255, b: b / 255, a: a / 255 };
        } catch (e) { return null; }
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
      /// The blocks in `el` that hold content, through wrappers without a box of their own (`display: contents`).
      const blocks = (el) => [...el.children].slice(0, 60).filter((x) => !SKIP.test(x.tagName))
        .flatMap((x) => { const style = getComputedStyle(x); return style.display === 'contents' ? blocks(x) : [{ el: x, style, box: x.getBoundingClientRect() }]; });
      /// The colour the page is painted on: body's, the root's, else that of what fills the whole page (one block, or
      /// several of the same look). What lies over the page (a dialog, a menu) or fills only its first screen doesn't say.
      const pageGround = () => {
        const root = ground(getComputedStyle(document.documentElement)), body = ground(getComputedStyle(document.body));
        const full = Math.max(innerHeight, document.documentElement.scrollHeight) * 0.9, wide = innerWidth * 0.9;
        if (root && body) { return document.body.getBoundingClientRect().height >= full ? body : root; }
        if (root || body) { return root || body; }
        let el = document.body;
        for (let depth = 0; depth < 8; depth += 1) {
          const all = blocks(el), flow = all.filter((b) => !/fixed|absolute/.test(b.style.position) && b.box.height > 0);
          // An app that is one positioned block has nothing else on its page.
          const wideOnes = (flow.length ? flow : all).filter((b) => b.box.width >= wide);
          const grounds = wideOnes.map((b) => ground(b.style)), painted = grounds.filter(Boolean);
          const height = wideOnes.reduce((sum, b, k) => sum + (grounds[k] ? b.box.height : 0), 0);
          if (height >= full && painted.every((c) => groundFits(c) === groundFits(painted[0]))) { return painted[0]; }
          const next = wideOnes.find((b) => b.box.height >= full);
          if (!next || ground(next.style)) { return null; }
          el = next.el;
        }
        return null;
      };
      /// A page in a frame that is a player or a picture: its black isn't a look.
      const isStage = (c) => {
        if (window === top) { return false; }
        if (document.querySelector('video') || (c && c.r + c.g + c.b < 0.03)) { return true; }
        return [...document.querySelectorAll('canvas,img')].slice(0, 20).some((el) => {
          const box = el.getBoundingClientRect();
          return box.width * box.height > innerWidth * innerHeight * 0.5;
        });
      };
      /// Whether the page as its makers drew it already is in `target` (or has to stay as it is). null: it paints no
      /// ground, and its words don't say it either.
      const pageFits = () => {
        const c = pageGround();
        if (isStage(c)) { return true; }
        if (c) { return groundFits(c); }
        // Words on a picture that fills the page: turning only the words would lose them. (With a colour under the
        // picture there is something to turn: `veil`.)
        if ([document.documentElement, document.body].some((el) => hasPhoto(getComputedStyle(el)))) { return true; }
        // The canvas is light; light words are for a frame on a dark page. With a sheet of ours on, they may be ours.
        if (sheet) { return null; }
        const ink = parse(getComputedStyle(document.body).color);
        return (ink && lightness(ink) > 0.65 ? 'dark' : 'light') === target;
      };
      // ---- The sheet
      /// Links without a colour of their own get WebKit's blue for the look they are turned from, so it turns readable.
      const css = () => '@media screen{' +
        ':root{color-scheme:' + target + '!important;-apple-color-filter:' + TURN[target] + '!important}' +
        ':where(:any-link){color-scheme:' + (target === 'dark' ? 'light' : 'dark') + '}' + marks() + '}';
      const marks = () =>
        '[' + MARK + '=turn]{-apple-color-filter:' + TURN[target] + '!important}' +
        '[' + MARK + '=keep]{-apple-color-filter:none!important}' +
        ':where([' + MARK + '=link]){color:#1a0dab}' +
        '[' + MARK + '=faint]{opacity:.1!important}' +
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
      /// Light drawn over the page's ground (YouTube's ambient mode): wide, takes no clicks. It turns with the ground it lies on.
      const isGlow = (canvas) => getComputedStyle(canvas).pointerEvents === 'none' && canvas.getBoundingClientRect().width >= innerWidth * 0.9;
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
            if (el.tagName === 'CANVAS') { mark(el, !kept && isGlow(el) ? 'invert' : null); }
            if (el.tagName !== 'PICTURE') { continue; }
          }
          const style = getComputedStyle(el), color = style.color;
          if (!kept && isBackdrop(el, style)) { mark(el, 'faint'); continue; }
          const keep = keeps(el, style, color, kept, ink);
          mark(el, keep !== kept ? (keep ? 'keep' : 'turn') : !keep && isPlainLink(el, color) ? 'link' : null);
          // What a person writes: marks in it would be saved or sent with it.
          if (edits(style)) { continue; }
          const root = el.shadowRoot;
          if (root) { adopt(root); for (const child of root.children) { stack.push([child, keep, color]); } }
          // An svg is one drawing: it takes the state of what it stands on.
          if (el instanceof SVGElement) { continue; }
          for (let child = el.lastElementChild; child; child = child.previousElementSibling) { stack.push([child, keep, color]); }
        }
      };
      /// Whether `el` stays as its makers coloured it: by its own ground, else as what it stands on (`kept`).
      const keeps = (el, style, color, kept, ink) => {
        // Body's ground is the page's, unless the root has one of its own.
        if (el === document.body && !ground(getComputedStyle(document.documentElement))) { return kept; }
        // What stands on a picture of its own stays as it was made, whatever colour is under the picture.
        if (isCovered(style)) { return true; }
        const fits = groundState(style.backgroundColor);
        if (fits !== null) { return fits; }
        // Light words on a ground that turns dark stand on something we can't see: a picture behind them. (Not a button's
        // black that nobody chose: on a dark page there is only an icon in it.)
        const odd = color !== ink && inkState(color) && !(target === 'light' && el.localName === 'button');
        return kept || hasPhoto(style) || odd || overPicture(el, style) || standsOnKept(el, style);
      };
      /// The first picture in an element; looked up once until the page adds something.
      let pictures = new WeakMap();
      const pictureIn = (el) => {
        let picture = pictures.get(el);
        if (picture === undefined || (picture && !picture.isConnected)) {
          picture = /^(IMG|VIDEO|CANVAS)$/.test(el.tagName) ? el : el.querySelector('img,video,canvas');
          pictures.set(el, picture);
        }
        return picture;
      };
      /// Words laid over a picture beside them (a caption, a page's first screen).
      const overPicture = (el, style) => {
        // A flex item can have a layer of its own (a z-index) without being positioned.
        if ((style.position === 'static' && style.zIndex === 'auto') || !el.parentElement) { return false; }
        let box = null;
        for (const other of [...el.parentElement.children].slice(0, 8)) {
          const picture = other === el ? null : pictureIn(other);
          if (!picture) { continue; }
          const r = picture.getBoundingClientRect();
          if (r.width <= 80 || r.height <= 60 || (picture.tagName === 'CANVAS' && isGlow(picture))) { continue; }
          box = box || el.getBoundingClientRect();
          const x = box.x + box.width / 2, y = box.y + box.height / 2;
          if (r.left <= x && r.right >= x && r.top <= y && r.bottom >= y) { return true; }
        }
        return false;
      };
      /// See-through blocks that stay on screen while the page moves under them: looked at again when it did.
      const floating = new Set();
      let scrolling = 0;
      const scrolled = () => {
        if (scrolling || !floating.size) { return; }
        scrolling = setTimeout(() => {
          scrolling = 0;
          for (const el of floating) { if (el.isConnected) { restyled.add(el); } else { floating.delete(el); } }
          plan();
        }, 150);
      };
      /// What a see-through block lies on when that isn't its parent: a page's header over its first picture.
      const standsOnKept = (el, style) => {
        if ((style.position === 'static' && style.zIndex === 'auto') || el.childElementCount === 0) { return false; }
        if (/fixed|sticky/.test(style.position)) { floating.add(el); }
        const box = el.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2;
        if (box.width < 40 || box.height < 16 || x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) { return false; }
        const below = el.getRootNode().elementsFromPoint(x, y);
        for (const other of below.slice(below.findLastIndex((e) => e === el || el.contains(e)) + 1)) {
          // Its own parents: they have said already what it stands on.
          if (other.contains(el)) { return false; }
          if (/^(IMG|VIDEO|CANVAS)$/.test(other.tagName)) { return !(other.tagName === 'CANVAS' && isGlow(other)); }
          const css = getComputedStyle(other);
          if (isBackdrop(other, css)) { continue; }
          if (isCovered(css)) { return true; }
          const fits = groundState(css.backgroundColor);
          if (fits !== null) { return fits; }
        }
        return false;
      };
      /// An empty block with a picture that lies under the page's content and ends before it does: decoration, not a
      /// ground for the words on it. It stays as a faint pattern (as `veil` does with the page's own picture).
      const isBackdrop = (el, style) => {
        if (el.childElementCount || !/absolute|fixed/.test(style.position) || !style.backgroundImage.includes('url(') || el.textContent.trim()) { return false; }
        const box = el.getBoundingClientRect();
        return box.width >= innerWidth * 0.9 && !!el.offsetParent && el.offsetParent.scrollHeight > Math.max(box.height * 1.5, innerHeight);
      };
      /// A picture that fills its block.
      const isCovered = (style) => style.backgroundImage.includes('url(') && /cover|100%/.test(style.backgroundSize);
      const hasPhoto = (style) => {
        const image = style.backgroundImage;
        return image !== 'none' && image.includes('url(') && (style.backgroundRepeat !== 'no-repeat' || style.backgroundSize === 'cover');
      };
      /// WebKit's own link blue turns into one that is hard to read on a dark ground. (`color` is ours once it is marked.)
      const isPlainLink = (el, color) => target === 'dark' && el.localName === 'a' &&
        (color === 'rgb(0, 0, 238)' || (color === 'rgb(26, 13, 171)' && markOf(el) === 'link'));
      const edits = (style) => /write/.test(style.webkitUserModify);
      const inEditor = (el) => { const up = el.parentElement; return !!up && edits(getComputedStyle(up)); };
      const entry = (el) => {
        const up = el.parentElement || (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);
        return [el, up ? closestMark(up) === 'keep' : false, up ? getComputedStyle(up).color : ''];
      };
      /// A style="" that changed (often every frame, by an animation): what is inside is looked at only when this flips.
      const recheck = (el) => {
        const [, kept, ink] = entry(el), style = getComputedStyle(el);
        const value = !kept && isBackdrop(el, style) ? 'faint' : keeps(el, style, style.color, kept, ink) === kept ? null : kept ? 'turn' : 'keep';
        const now = markOf(el);
        if ((now === 'link' ? null : now) !== value) { queue.add(el); }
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
        if (!shadows.has(root)) {
          if (shadows.size >= roomFor) {
            for (const old of shadows) { if (!old.host.isConnected) { shed(old, markSheet); shadows.delete(old); } }
            roomFor = Math.max(200, shadows.size * 2);
          }
          shadows.add(root);
          watcher.observe(root, WATCH);
        }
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
        if (mode === 'lifted') { lift(performance.now() + SLICE); }
        if (mode !== 'turned') { return; }
        // A page that sets its own list of sheets drops ours.
        wear(document, sheet);
        const until = performance.now() + SLICE;
        for (const el of restyled) {
          if (performance.now() > until) { break; }
          restyled.delete(el);
          if (el.isConnected && !queue.has(el) && !inEditor(el)) { recheck(el); }
        }
        walk(until);
        while (!stack.length && queue.size && performance.now() < until) {
          const el = queue.values().next().value;
          queue.delete(el);
          if (el.isConnected && !inEditor(el)) { stack.push(entry(el)); walk(until); }
        }
        writeMarks();
        if (stack.length || queue.size || restyled.size) { plan(); }
      };
      const note = (r) => {
        if (r.type === 'childList') {
          if (r.addedNodes.length) { pictures = new WeakMap(); }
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
        if (!document.body || settled || (mode === 'pending' && styling())) { return; }
        if (!MAKES.includes(target)) { help(); return; }
        if (mode === 'turned') {
          // Its makers' switch was used: start over. (A page that goes back and forth on its own is left alone in the end.)
          if (pageFits()) { switches += 1; settled = switches > 6; clear(); mode = 'native'; again(); }
          return;
        }
        if (mode !== 'scheme') {
          if (declares() || pageFits()) { mode = 'native'; return; }
          sheet = make('@media screen{:root{color-scheme:' + target + '!important}}');
          wear(document, sheet);
        }
        if (pageFits()) { mode = 'scheme'; return; }
        if (!CSS.supports('-apple-color-filter', 'apple-invert-lightness()')) { clear(); mode = 'native'; return; }
        mode = 'turned';
        sheet.replaceSync(css() + veil());
        markSheet = make('@media screen{' + marks() + '}');
        // A root that shows around body and has the look already.
        const root = ground(getComputedStyle(document.documentElement));
        if (root && groundFits(root)) { mark(document.documentElement, 'keep'); }
        queue.add(document.body);
        plan();
      };
      // ---- WebKit's Adaptive Dark Mode
      /// It makes words bright enough only for a ground painted inside body. A blue link right on the page's own ground
      /// stays hard to read (#22e: 2.9 to 1 instead of 5.1), so such a link gets that same ground itself.
      const help = () => {
        const text = declares() || pageFits() ? '' : liftCSS();
        if (text && text === lifted) { return; }
        clear();
        lifted = text;
        mode = text ? 'lifted' : 'native';
        if (!text) { return; }
        sheet = make(text);
        wear(document, sheet);
        queue.add(document.body);
        plan();
      };
      /// Nothing for a page on a picture, or on a colour that isn't its own (a clear frame).
      const liftCSS = () => {
        const styles = [document.body, document.documentElement].map((el) => getComputedStyle(el));
        if (styles.some((style) => style.backgroundImage !== 'none')) { return ''; }
        const own = styles.map((style) => style.backgroundColor).find((value) => { const c = parse(value); return !c || c.a > 0; });
        const c = own ? parse(own) : null;
        if (own ? !c || c.a < 1 : window !== top) { return ''; }
        return '@media screen{[' + MARK + '=ground]{background-color:' + (own || '#fff') + '}}';
      };
      let links = [], lifted = '';
      const lift = (until) => {
        wear(document, sheet);
        for (const el of queue) {
          if (!el.isConnected) { continue; }
          if (el.matches('a[href]')) { links.push(el); }
          links.push(...el.querySelectorAll('a[href]'));
        }
        queue.clear();
        const known = new Map();
        for (let n = 0; links.length && ((n & 15) !== 0 || performance.now() < until); n += 1) {
          const el = links.shift();
          if (el.isConnected && !el.hasAttribute(MARK) && isWeakLink(el) && isOnPage(el.parentElement, known)) { mark(el, 'ground'); }
        }
        writeMarks();
        if (links.length) { plan(); }
      };
      /// Blue words in the text. (A clear link laid over a whole card would hide it.)
      const isWeakLink = (el) => {
        const style = getComputedStyle(el), c = parse(style.color);
        return !!c && c.b > 0.7 && c.b - c.g > 0.25 && c.b - c.r > 0.25 && style.backgroundImage === 'none' && groundState(style.backgroundColor) === null &&
          /static|relative/.test(style.position) && style.zIndex === 'auto' && !!el.textContent.trim() && !el.isContentEditable;
      };
      /// Whether there is nothing painted between an element and the page's own ground. `known`: answers of this round.
      const isOnPage = (el, known) => {
        if (el === document.body) { return true; }
        if (!el) { return false; }
        let answer = known.get(el);
        if (answer === undefined) {
          const style = getComputedStyle(el), c = parse(style.backgroundColor);
          answer = !!c && c.a === 0 && style.backgroundImage === 'none' && /static|relative/.test(style.position) && isOnPage(el.parentElement, known);
          known.set(el, answer);
        }
        return answer;
      };
      /// The picture under the whole page would stay as it is behind turned words. A veil in the page's own ground colour,
      /// which turns with it, leaves it as a faint pattern.
      const veil = () => {
        let text = '';
        for (const [name, el] of [['html', document.documentElement], ['body', document.body]]) {
          const style = getComputedStyle(el), image = style.backgroundImage;
          const c = image.includes('url(') && (ground(style) || pageGround());
          if (!c || groundFits(c)) { continue; }
          const color = 'rgba(' + [c.r, c.g, c.b].map((v) => Math.round(v * 255)).join(',') + ',.9)';
          const first = (value, layer) => layer + ',' + value + '!important;';
          text += name + '{background-image:' + first(image, 'linear-gradient(' + color + ',' + color + ')') +
            'background-size:' + first(style.backgroundSize, 'auto') + 'background-repeat:' + first(style.backgroundRepeat, 'repeat') +
            'background-position:' + first(style.backgroundPosition, '0 0') + 'background-attachment:' + first(style.backgroundAttachment, 'scroll') + '}';
        }
        return text && '@media screen{' + text + '}';
      };
      const clear = () => {
        queue.clear();
        restyled.clear();
        marked.clear();
        stack = [];
        links = [];
        lifted = '';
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
      const loaded = (event) => {
        if (event.target.tagName === 'LINK') { again(); }
        else if (mode === 'turned' && event.target.tagName === 'IMG') {
          const img = event.target, holder = (img.offsetParent || img).parentElement;
          queue.add(img);
          // Words beside it may lie on it now.
          if (img.clientWidth > 300 && img.clientHeight > 150 && holder && !holder.contains(document.body)) { queue.add(holder); }
          plan();
        }
      };
      const again = () => { if (target !== 'off') { rescan = true; plan(); } };
      /// A page that needs nothing is only watched for its makers' own switch (a class or style on html or body).
      const watch = () => {
        const wants = mode === 'turned' ? 'all' : mode === 'lifted' ? 'added' : 'roots';
        if (wants === watched) { return; }
        watched = wants;
        watcher.disconnect();
        if (wants === 'all') { watcher.observe(document, { ...WATCH, attributeOldValue: true }); return; }
        if (wants === 'added') { watcher.observe(document, { childList: true, subtree: true }); }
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
        document.addEventListener('scroll', scrolled, { capture: true, passive: true });
        if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', again, { once: true }); }
        if (document.readyState !== 'complete') { addEventListener('load', () => { again(); for (const wait of [800, 3000]) { setTimeout(again, wait); } }, { once: true }); }
        // Before the first frame is drawn (style sheets in the head hold it back until they are here).
        plan();
      };
      const stop = () => {
        mode = 'off';
        if (watcher) { watcher.disconnect(); watcher = null; }
        document.removeEventListener('load', loaded, true);
        document.removeEventListener('scroll', scrolled, { capture: true });
        clearTimeout(scrolling);
        scrolling = 0;
        floating.clear();
        if (frame) { cancelAnimationFrame(frame); frame = 0; }
        clear();
        for (const map of [logos, grounds, inks, others]) { map.clear(); }
        switches = 0;
        settled = false;
      };
      let on = false;
      /// The web view's appearance is the look the page should have, so `prefers-color-scheme` tells it, in every frame.
      const follow = () => {
        const look = prefersDark.matches ? 'dark' : 'light';
        const next = on ? look : 'off';
        if (next === target) { return; }
        if (target !== 'off') { stop(); }
        target = next;
        if (next !== 'off') { start(); }
      };
      prefersDark.addEventListener('change', follow);
      window.__aereLook = {
        set(value) { on = value; follow(); },
        get on() { return on; },
        get mode() { return mode; },
        get target() { return target; },
      };
      window.__aereLook.set(ON);
    })();
    """#
}
