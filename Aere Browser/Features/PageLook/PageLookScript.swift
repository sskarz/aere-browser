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
//  Aere Browser for iPhone shares this file (`PhoneLookScript`): it decides the same way, but paints with what Apple documents. What
//  it does in its own way stands between `//<name>` and `//</name>`; those lines never reach a page (`compact`).
//

import Foundation

nonisolated enum PageLookScript {
    /// `makesDark`: this WebKit has no Adaptive Dark Mode, so the script makes the dark look too. Off is only the few lines
    /// that stop it, and that let a frame report itself. `isChosen`: the person chose the look for this site, so it wins
    /// over a page that asks to stay as it is ("only light").
    static func source(on: Bool, isChosen: Bool, makesDark: Bool) -> String {
        guard on else { return start(parts[0], on: false, isChosen: false) + "})();" }
        return start(parts[0], on: true, isChosen: isChosen) + parts[1].replacingOccurrences(of: "__MAKES__", with: makesDark ? "dark light" : "light")
    }

    static func start(_ text: String, on: Bool, isChosen: Bool) -> String {
        text.replacingOccurrences(of: "__ON__", with: "\(on)").replacingOccurrences(of: "__CHOSEN__", with: "\(isChosen)")
    }

    private static let parts = AerePageScript.compact(template).components(separatedBy: "/* on */\n")

    /// With other lines between some of the `//<name>` and `//</name>`. A name that isn't there is a mistake in the code.
    static func template(swapping swaps: [String: String]) -> String {
        swaps.reduce(template) { text, swap in
            guard let start = text.range(of: "//<\(swap.key)>\n"), let end = text.range(of: "//</\(swap.key)>\n", range: start.upperBound..<text.endIndex) else {
                preconditionFailure("No //<\(swap.key)> in PageLookScript")
            }
            return text.replacingCharacters(in: start.upperBound..<end.lowerBound, with: swap.value + "\n")
        }
    }

    private static let template = #"""
    (() => {
      const ON = __ON__, CHOSEN = __CHOSEN__;
      if (window !== top && !window.__aereLookFrame) {
        window.__aereLookFrame = true;
        const tell = (on, chosen) => { try { window.webkit.messageHandlers.aere.postMessage({ kind: 'look', on, chosen }); } catch (e) {} };
        tell(ON, CHOSEN);
        addEventListener('pageshow', (event) => { if (event.persisted) { const look = window.__aereLook; tell(!!(look && look.on), !!(look && look.chosen)); } });
      }
      if (window.__aereLook) { window.__aereLook.set(ON, CHOSEN); return; }
      /* on */
      const type = document.contentType;
      if (type && type !== 'text/html' && type !== 'application/xhtml+xml') {
        if (window === top) { try { window.webkit.messageHandlers.aere.postMessage({ kind: 'look', keeps: '' }); } catch (e) {} }
        return;
      }
      /// The looks this script makes: "dark", "light". Where WebKit makes the dark one, only its links are helped (`lift`).
      const MAKES = '__MAKES__'.split(' ');
      const MARK = 'data-aere-look';
      const prefersDark = matchMedia('(prefers-color-scheme: dark)');
      //<filters>
      const TURN = { dark: 'apple-invert-lightness() contrast(1.25)', light: 'apple-invert-lightness() contrast(1.1)' };
      const HALO = { dark: 'drop-shadow(0 0 1px #fff) drop-shadow(0 0 1px #fff) drop-shadow(0 0 1px #fff)', light: 'drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000) drop-shadow(0 0 1px #000)' };
      const MIXED = 'halo';
      const slice = () => SLICE;
      //</filters>
      const SLICE = 6;
      let target = 'off', mode = 'off', sheet = null, markSheet = null, veiled = null, watcher = null, watched = '', frame = 0;
      /// Why the page is judged again: 1 its root was styled, 2 a sheet or a picture came, 3 its root got another class.
      let rescan = 0;
      let shadows = new Set(), roomFor = 200;
      const logos = new Map(), grounds = new Map(), inks = new Map(), pales = new Map(), others = new Map();
      let pen = null;
      let stack = [], switches = 0, settled = false;
      const queue = new Set(), restyled = new Set();
      const isElement = (node) => node && node.nodeType === 1;
      // ---- Colours
      //<parse>
      const parse = (value) => {
        const m = /^rgba?\(([^)]*)\)/.exec(value || '');
        if (!m) { return value ? cached(others, value, () => drawn(value)) : null; }
        const n = m[1].split(/[\s,\/]+/).filter(Boolean).map(Number);
        return { r: n[0] / 255, g: n[1] / 255, b: n[2] / 255, a: n.length > 3 ? n[3] : 1 };
      };
      //</parse>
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
      /// `chosen`: the person chose this look for the site. `onlyLook`: the only look the page wants to have ("only light").
      /// null: not read yet.
      let chosen = false, onlyLook = null;
      /// The app's switch for this site shows what the page really looks like, and WebKit's own dark look isn't for it.
      const tellOnlyLook = () => {
        if (window !== top) { return; }
        try { window.webkit.messageHandlers.aere.postMessage({ kind: 'look', keeps: onlyLook }); } catch (e) {}
      };
      /// The page says itself that it comes in `target`, or that it wants to be left alone ("only"), which counts for as
      /// long as the person didn't choose. Read before a sheet of ours is worn.
      const declares = () => {
        const own = getComputedStyle(document.documentElement).colorScheme;
        const meta = document.querySelector('meta[name="color-scheme" i]');
        const words = own && own !== 'normal' ? own : (meta && meta.content) || '';
        const [only, light, dark] = ['only', 'light', 'dark'].map((word) => new RegExp('\\b' + word + '\\b', 'i').test(words));
        // (With a sheet of ours on that says it too, these are its words.)
        if (!sheet || (mode === 'lifted' && !onlyLook)) {
          let its = only && light !== dark ? (light ? 'light' : 'dark') : '';
          const c = its && pageGround();
          // It says one thing and is painted another.
          if (c && (lightness(c) > 0.5 ? 'light' : 'dark') !== its) { its = ''; }
          if (its !== onlyLook) { onlyLook = its; tellOnlyLook(); }
        }
        return (target === 'dark' ? dark : light) || (only && !chosen);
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
      //<sheet>
      /// Links without a colour of their own get WebKit's blue for the look they are turned from, so it turns readable.
      const css = () => '@media screen{' +
        ':root{color-scheme:' + target + '!important;-apple-color-filter:' + TURN[target] + '!important}' +
        // (Taking the veil off to read what is under it would start a fade.)
        ':root,body{transition:none!important}' +
        ':where(:any-link){color-scheme:' + (target === 'dark' ? 'light' : 'dark') + '}' + marks() + '}';
      const marks = () =>
        '[' + MARK + '=turn]{-apple-color-filter:' + TURN[target] + '!important}' +
        '[' + MARK + '=keep]{-apple-color-filter:none!important}' +
        '[' + MARK + '=deep]{-apple-color-filter:' + TURN[target] + ' brightness(.5)!important}' +
        ':where([' + MARK + '=link]){color:#1a0dab}' +
        '[' + MARK + '=faint]{filter:opacity(.1)!important}' +
        '[' + MARK + '=halo]{filter:' + HALO[target] + '!important}' +
        '[' + MARK + '=invert]{filter:invert(1) hue-rotate(180deg)!important}';
      //</sheet>
      /// Constructed sheets: a page's Content-Security-Policy blocks a <style> element, not these.
      const make = (text) => { const s = new CSSStyleSheet(); s.replaceSync(text); return s; };
      const wear = (root, s) => { if (!root.adoptedStyleSheets.includes(s)) { root.adoptedStyleSheets = [...root.adoptedStyleSheets, s]; } };
      const shed = (root, s) => { root.adoptedStyleSheets = root.adoptedStyleSheets.filter((x) => x !== s); };
      // ---- Marking what differs from the ground around it
      //<marks>
      /// Written together at the end: a mark between two readings would have WebKit work out the page's styles again each time.
      const marked = new Map();
      const markOf = (el) => (marked.has(el) ? marked.get(el) : el.getAttribute(MARK));
      const mark = (el, value) => { if (markOf(el) !== value) { marked.set(el, value); } };
      const writeMarks = () => {
        for (const [el, value] of marked) { if (value) { el.setAttribute(MARK, value); } else { el.removeAttribute(MARK); } }
        marked.clear();
      };
      //</marks>
      const PICTURE = /^(IMG|VIDEO|CANVAS|PICTURE|IFRAME|EMBED|OBJECT)$/;
      const SKIP = /^(SCRIPT|STYLE|LINK|META|HEAD|TITLE|TEMPLATE|NOSCRIPT|SOURCE|BR|WBR|TRACK)$/;
      /// A logo or an icon in ink that vanishes on the turned ground: turned too when its pixels can be read, else outlined.
      const logoMark = (img) => {
        const src = img.currentSrc || img.src || '';
        const w = img.clientWidth, h = img.clientHeight;
        // (A site can size its logo by the letters the person chose: Wikipedia's is 464 wide on a phone with the largest.)
        const grown = Math.max(1, parseFloat(getComputedStyle(document.documentElement).fontSize) / 16 || 1);
        if (!w || !h || h > 120 * grown || w > 400 * grown || !img.complete || !img.naturalWidth || /\.(jpe?g|avif)([?#]|$)/i.test(src)) { return null; }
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
          if (clear > 40 && drawn && lost / drawn > 0.5) { result = strong / drawn < 0.25 ? 'invert' : MIXED; }
        } catch (e) { result = /svg|png|logo|icon/i.test(src) ? 'halo' : null; }
        if (logos.size > 500) { logos.clear(); }
        logos.set(src, result);
        return result;
      };
      /// Light drawn over the page's ground (YouTube's ambient mode): wide, takes no clicks. It turns with the ground it lies on.
      /// `aereShare`: VideoGlow's is wider than YouTube's.
      const isGlow = (canvas) => getComputedStyle(canvas).pointerEvents === 'none' && canvas.getBoundingClientRect().width * (canvas.aereShare || 1) >= innerWidth * 0.9;
      //<walk>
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
          const value = judge(el, style, color, kept, ink), keep = value === 'keep' || (kept && value !== 'turn');
          mark(el, value || (keep ? null : inkMark(el, style, color)));
          if (value === 'faint') { continue; }
          // What a person writes: marks in it would be saved or sent with it.
          if (edits(style)) { continue; }
          const root = el.shadowRoot;
          if (root) { adopt(root); for (const child of root.children) { stack.push([child, keep, color]); } }
          // An svg is one drawing: it takes the state of what it stands on.
          if (el instanceof SVGElement) { continue; }
          for (let child = el.lastElementChild; child; child = child.previousElementSibling) { stack.push([child, keep, color]); }
        }
      };
      const judge = (el, style, color, kept, ink) => {
        if (isMask(el, style)) { return null; }
        if (!kept && style.backgroundImage.includes('url(') && el.childElementCount === 0 && !el.textContent.trim()) {
          if (isBackdrop(el, style)) { return 'faint'; }
          if (isIcon(el, style)) { return 'halo'; }
        }
        const keep = keeps(el, style, color, kept, ink);
        return keep === kept ? null : keep ? 'keep' : 'turn';
      };
      //</walk>
      /// An icon cut out of its block by a mask: the block's ground is its ink, and turns like one.
      const isMask = (el, style) => (style.maskImage || style.webkitMaskImage || 'none') !== 'none' && style.backgroundImage === 'none' && el.childElementCount === 0 && !el.textContent.trim();
      /// The ground that `::before` or `::after` lays over an element's own, behind its words: white paper in a black frame
      /// (Sentry's menu). null: there is none.
      const paperState = (el, style) => {
        if (style.isolation !== 'isolate' && style.transform === 'none' && (style.position === 'static' || style.zIndex === 'auto')) { return null; }
        for (const part of ['::before', '::after']) {
          const own = getComputedStyle(el, part);
          if (own.position !== 'absolute' || !(parseInt(own.zIndex) < 0) || /^(none|normal)$/.test(own.content)) { continue; }
          // (One that comes in under the pointer.)
          if (own.opacity < 0.5 || own.visibility !== 'visible' || own.transform !== 'none' || own.scale !== 'none' || own.clipPath !== 'none') { continue; }
          if (parseFloat(own.width) >= el.offsetWidth * 0.9 && parseFloat(own.height) >= el.offsetHeight * 0.9) { return groundState(own.backgroundColor); }
        }
        return null;
      };
      /// Words can lie on a box beside them (a switch's black half): whether that one stays as it was made. null: there is
      /// none, or it has a picture.
      const besideState = (el, kept) => {
        const r = el.getBoundingClientRect(), x = r.x + r.width / 2, y = r.y + r.height / 2;
        for (let one = el.previousElementSibling, n = 0; one && n < 6; one = one.previousElementSibling, n += 1) {
          const css = getComputedStyle(one), isImage = css.backgroundImage !== 'none' || !!pictureIn(one);
          if (!isImage && groundState(css.backgroundColor) === null) { continue; }
          const b = one.getBoundingClientRect(), how = markOf(one);
          if (b.left <= x && b.right >= x && b.top <= y && b.bottom >= y) { return isImage ? null : how === 'keep' || (kept && how !== 'turn'); }
        }
        return null;
      };
      /// Whether `el` stays as its makers coloured it: by its own ground, else as what it stands on (`kept`).
      const keeps = (el, style, color, kept, ink) => {
        // Body's ground is the page's, unless the root has one of its own.
        if (el === document.body && (veiled || !ground(getComputedStyle(document.documentElement)))) { return kept; }
        // What stands on a picture of its own stays as it was made, whatever colour is under the picture.
        if (isCovered(style)) { return true; }
        const own = groundState(style.backgroundColor), fits = own === null ? null : paperState(el, style) ?? own;
        // A see-through box on a picture (a field on Netflix's first screen) is part of how that was made.
        if (fits !== null) { return fits || (kept && parse(style.backgroundColor).a < 0.95 && el.offsetWidth < innerWidth / 2 && el.offsetHeight < innerHeight / 2); }
        // Light words on a ground that turns dark stand on something we can't see: a picture behind them. (Not a button's
        // black that nobody chose: on a dark page there is only an icon in it.)
        const odd = color !== ink && inkState(color) && !(target === 'light' && el.localName === 'button');
        const beside = odd && !hasPhoto(style) ? besideState(el, kept) : null;
        if (beside !== null) { return beside; }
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
      /// What has to be looked at again when the page has moved, grown or got a picture: clear blocks that stay on screen
      /// or weren't on it yet, and pictures without words.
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
        const box = el.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2;
        if (box.width < 40 || box.height < 16) { return false; }
        const seen = x >= 0 && y >= 0 && x < innerWidth && y < innerHeight;
        if (/fixed|sticky/.test(style.position) || (!seen && floating.size < 200)) { floating.add(el); } else { floating.delete(el); }
        if (!seen) { return markOf(el) === 'keep'; }
        const below = el.getRootNode().elementsFromPoint(x, y), at = below.findLastIndex((e) => e === el || el.contains(e));
        // (A block that lets clicks through isn't in the list.)
        for (const other of at < 0 ? [] : below.slice(at + 1)) {
          // Its own parents: they have said already what it stands on.
          if (other.contains(el)) { break; }
          if (/^(IMG|VIDEO|CANVAS)$/.test(other.tagName)) { if (isSolid(other) && !isFaded(other, el)) { return true; } continue; }
          const css = getComputedStyle(other);
          if (isBackdrop(other, css) || (css.backgroundImage !== 'none' && isFaded(other, el))) { continue; }
          if (isCovered(css)) { return true; }
          const fits = groundState(css.backgroundColor);
          if (fits !== null) { return fits; }
        }
        // A picture that lets clicks through isn't in the list either.
        return [...el.getRootNode().querySelectorAll('img,video')].slice(0, 12).some((picture) => {
          const r = picture.getBoundingClientRect();
          return r.width >= innerWidth / 2 && r.left <= x && r.right >= x && r.top <= y && r.bottom >= y && !el.contains(picture) &&
            getComputedStyle(picture).pointerEvents === 'none' && isSolid(picture) && !isFaded(picture, el);
        });
      };
      /// Whether a picture hides what is under it: one with clear parts (a glow, a pattern) leaves the page's ground.
      const solids = new WeakMap();
      const isSolid = (picture) => {
        if (picture.tagName === 'VIDEO') { return true; }
        const src = picture.currentSrc || '', last = solids.get(picture);
        if (last && last.src === src && performance.now() - last.at < 5000) { return last.solid; }
        if (picture.tagName === 'IMG' && !picture.complete) { return true; }
        let solid = !/\.(png|svg|gif)([?#]|$)/i.test(src) && picture.naturalWidth !== 0;
        try {
          const canvas = new OffscreenCanvas(12, 12), ctx = canvas.getContext('2d', { willReadFrequently: true });
          ctx.drawImage(picture, 0, 0, 12, 12);
          const data = ctx.getImageData(0, 0, 12, 12).data;
          let clear = 0;
          for (let i = 3; i < data.length; i += 4) { if (data[i] < 200) { clear += 1; } }
          solid = clear < 30;
        } catch (e) {}
        solids.set(picture, { src, solid, at: performance.now() });
        return solid;
      };
      /// A slide or a glow that can hardly be seen isn't a ground either.
      const isFaded = (el, beside) => {
        let opacity = 1;
        for (let up = el; up && !up.contains(beside); up = up.parentElement) { opacity *= getComputedStyle(up).opacity; }
        return opacity < 0.5;
      };
      /// A picture without words of its own that the page's content lies over, and that ends before the content does or
      /// fills the window behind it: decoration, not a ground for the words. It stays as a faint pattern (as `veil` does
      /// with the page's own picture).
      const isBackdrop = (el, style) => {
        if (!/absolute|fixed/.test(style.position) || el.childElementCount || !style.backgroundImage.includes('url(')) { return false; }
        const box = el.getBoundingClientRect();
        if (box.width < innerWidth * 0.9) { return false; }
        floating.add(el);
        if (markOf(el) === 'faint') { return true; }
        const holder = style.position === 'fixed' ? document.documentElement : el.offsetParent;
        const fills = style.position === 'fixed' && box.height >= innerHeight * 0.9;
        if (!fills && !(holder && holder.scrollHeight > Math.max(box.height * 1.5, innerHeight))) { return false; }
        // One of several is a slide or a tile.
        const alike = [...(el.parentElement || el).children].slice(0, 20).filter((x) => x.localName === el.localName && !x.childElementCount && x.offsetWidth >= innerWidth * 0.9 &&
          getComputedStyle(x).backgroundImage.includes('url('));
        return alike.length < 2 && isUnderWords(el, box, fills);
      };
      /// At half of its points or more: a banner that a card reaches into isn't one. (Behind a window's whole content a
      /// column of words is enough, a caption isn't.) A strip of it says nothing: most of the points have to be on screen, or, when it is taller than the
      /// window, most of the window has to show it.
      const isUnderWords = (el, box, fills) => {
        const tall = box.height > innerHeight, top = tall ? Math.max(0, box.top) : box.top;
        const height = tall ? Math.min(innerHeight, box.bottom) - top : box.height;
        if (height < Math.min(box.height, innerHeight) * 0.6) { return false; }
        let seen = 0, under = 0;
        for (const [x, y] of [[0.5, 0.5], [0.5, 0.2], [0.5, 0.8], [0.25, 0.5], [0.75, 0.5], [0.1, 0.1], [0.1, 0.3], [0.1, 0.9]]) {
          const all = el.getRootNode().elementsFromPoint(box.x + box.width * x, top + height * y);
          if (!all.length) { continue; }
          seen += 1;
          const at = all.findIndex((other) => other.contains(el));
          if (all.slice(0, Math.max(at, 0)).some((other) => (PICTURE.test(other.tagName) || !!other.textContent.trim()) && !floats(other, el))) { under += 1; }
        }
        return under > 0 && (fills ? under > 2 : seen > 4 && under * 2 >= seen);
      };
      /// Whether `el` is in a low bar that stays on screen: it only passes over what is `beside` it (Steam's menu).
      const floats = (el, beside) => {
        for (let up = el; up && !up.contains(beside); up = up.parentElement) {
          if (/fixed|sticky/.test(getComputedStyle(up).position) && up.offsetHeight < innerHeight / 3) { return true; }
        }
        return false;
      };
      /// A button's icon drawn as a background: its pixels can't be read, so it gets an outline. Only a few alike are a
      /// button's (arrows); many are emoji or stars.
      const isIcon = (el, style) => {
        const w = el.offsetWidth, h = el.offsetHeight, button = el.parentElement;
        if (!(w >= 8 && h >= 8 && w <= 64 && h <= 64) || style.cursor !== 'pointer' || /^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)) { return false; }
        if (groundState(style.backgroundColor) !== null || isCovered(style) || /%|999/.test(style.borderTopLeftRadius)) { return false; }
        if ((style.filter !== 'none' && markOf(el) !== 'halo') || !button) { return false; }
        const like = (one) => one && one.parentElement ? [...one.parentElement.children].slice(0, 60).filter((x) => x.localName === one.localName && x.classList[0] === one.classList[0]).length : 0;
        return like(el) < 4 && like(button) < 4;
      };
      /// A picture that fills its block.
      const isCovered = (style) => style.backgroundImage.includes('url(') && /cover|^100% 100%/.test(style.backgroundSize);
      const hasPhoto = (style) => {
        const image = style.backgroundImage;
        return image !== 'none' && image.includes('url(') && (style.backgroundRepeat !== 'no-repeat' || style.backgroundSize === 'cover');
      };
      //<ink>
      /// WebKit's own link blue turns into one that is hard to read on a dark ground. (`color` is ours once it is marked.)
      const isPlainLink = (el, color) => target === 'dark' && el.localName === 'a' &&
        (color === 'rgb(0, 0, 238)' || (color === 'rgb(26, 13, 171)' && markOf(el) === 'link'));
      /// Words that need more than to be turned with the ground.
      const inkMark = (el, style, color) => (isPlainLink(el, color) ? 'link' : isPale(el, style, color) ? 'deep' : null);
      /// How light a colour is once its lightness is turned over.
      const turnedLightness = (c) => {
        const by = 1 - Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b), turned = (v) => Math.min(1, Math.max(0, v + by));
        return lightness({ r: turned(c.r), g: turned(c.g), b: turned(c.b) });
      };
      /// The ground painted nearest to an element, among its parents.
      const groundUnder = (el) => {
        for (let up = el.parentElement; up; up = up.parentElement) {
          const c = ground(getComputedStyle(up));
          if (c) { return c; }
        }
        return null;
      };
      /// Words in a glaring colour (#ff0, #cf0) are as light when their lightness is turned over: they need more than that,
      /// where their ground turns light (a strong blue one doesn't).
      const isPale = (el, style, color) => target === 'light' && el.childElementCount === 0 && groundState(style.backgroundColor) === null &&
        cached(pales, color, () => {
          const c = parse(color);
          return !!c && c.a >= 0.5 && chroma(c) > 0.35 && turnedLightness(c) > 0.52;
        }) && !!el.textContent.trim() && turnedLightness(groundUnder(el) || { r: 0, g: 0, b: 0 }) > 0.75;
      //</ink>
      const edits = (style) => /write/.test(style.webkitUserModify);
      const inEditor = (el) => { const up = el.parentElement; return !!up && edits(getComputedStyle(up)); };
      //<entry>
      const entry = (el) => {
        const up = el.parentElement || (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);
        return [el, up ? closestMark(up) === 'keep' : false, up ? getComputedStyle(up).color : ''];
      };
      /// A style="" that changed (often every frame, by an animation): what is inside is looked at only when this flips.
      const recheck = (el) => {
        const [, kept, ink] = entry(el), style = getComputedStyle(el);
        const value = judge(el, style, style.color, kept, ink) || (kept ? null : inkMark(el, style, style.color));
        if (markOf(el) !== value) { queue.add(el); }
      };
      //</entry>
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
      const LOOKED_AT = ['class', 'style', 'src', 'bgcolor', 'data-theme'];
      //<watched>
      //</watched>
      const WATCH = { childList: true, subtree: true, attributes: true, attributeFilter: LOOKED_AT };
      const plan = () => { if (!frame) { frame = requestAnimationFrame(work); } };
      const work = () => {
        frame = 0;
        if (target === 'off') { return; }
        //<judged>
        if (rescan || mode === 'pending') { const why = rescan; rescan = 0; decide(why); }
        //</judged>
        if (mode === 'pending') { plan(); return; }
        watch();
        if (mode === 'lifted') { lift(performance.now() + SLICE); }
        if (mode !== 'turned') { return; }
        // A page that sets its own list of sheets drops ours.
        wear(document, sheet);
        if (veiled) { wear(document, veiled); }
        const from = performance.now(), until = from + slice();
        for (const el of restyled) {
          // What is new on the page gets its share.
          if (performance.now() > from + SLICE / 3) { break; }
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
          if (r.addedNodes.length && isElement(r.target) && /faint|halo|deep|invert|dim|picture/.test(markOf(r.target))) { queue.add(r.target); }
          if ([...r.addedNodes, ...r.removedNodes].some((n) => /^(STYLE|LINK)$/.test(n.nodeName))) { rescan = Math.max(rescan, 2); }
          // No frame is drawn in a hidden tab: what waits must not grow without end.
          if (queue.size > 2000 && document.body) { queue.clear(); queue.add(document.body); }
        } else if (r.target === document.documentElement || r.target === document.body) {
          // A theme switch of the page's own.
          if (!r.attributeName.startsWith(MARK) && r.oldValue !== r.target.getAttribute(r.attributeName)) { rescan = Math.max(rescan, r.attributeName === 'style' ? 1 : 3); }
        } else if (r.attributeName === 'style' && mode !== 'lifted' && !PICTURE.test(r.target.tagName)) { restyled.add(r.target); }
        else { queue.add(r.target); }
      };
      /// Some pages style their root in every frame, or add sheets all the time: what is marked is looked at again only
      /// so often, at once and then after a pause.
      let looked = 0, lookWait = 0, waiting = 0;
      const isTime = (why) => {
        waiting = Math.max(waiting, why);
        if (performance.now() - looked > 400) { looked = performance.now(); waiting = 0; return true; }
        if (!lookWait) { lookWait = setTimeout(() => { lookWait = 0; again(waiting); }, 420); }
        return false;
      };
      /// Three steps, each only when the one before isn't enough: the page as it is; its own other version, when its colours
      /// follow `color-scheme` (light-dark()); its colours turned.
      const decide = (why) => {
        if (!document.body || settled || (mode === 'pending' && styling())) { return; }
        if (!MAKES.includes(target)) { help(why); return; }
        if (mode === 'turned') {
          // Its makers' switch was used: start over. (A page that goes back and forth on its own is left alone in the end.)
          if (pageFits()) { switches += 1; settled = switches > 6; clear(); mode = 'native'; again(); return; }
          if (!isTime(why)) { return; }
          wearVeil();
          if (why > 1) { for (const el of floating) { restyled.add(el); } }
          if (why > 2) { queue.add(document.body); }
          return;
        }
        if (mode !== 'scheme') {
          if (declares() || pageFits()) { mode = 'native'; return; }
          sheet = make('@media screen{:root{color-scheme:' + target + '!important}}');
          wear(document, sheet);
        }
        if (pageFits()) { mode = 'scheme'; return; }
        //<turn>
        if (!CSS.supports('-apple-color-filter', 'apple-invert-lightness()')) { clear(); mode = 'native'; return; }
        mode = 'turned';
        sheet.replaceSync(css());
        wearVeil();
        markSheet = make('@media screen{' + marks() + '}');
        // A root that shows around body and has the look already.
        const root = ground(getComputedStyle(document.documentElement));
        if (root && groundFits(root)) { mark(document.documentElement, 'keep'); }
        queue.add(document.body);
        //</turn>
        plan();
      };
      //<lift>
      // ---- WebKit's Adaptive Dark Mode
      /// It makes words bright enough only on a ground painted inside body. A strong blue link right on the page's own
      /// ground stays hard to read (#22e: 2.5 to 1), while a darker blue is turned into a lighter one (#00a: 4.7 to 1). So
      /// such a link is written in that. "check" lets its own colour be read, without a fade.
      const OVER = ['', '* '].map((inside) => ':is([' + MARK + '=shade],[' + MARK + '=dim],[' + MARK + '=dark])~' + inside + '[' + MARK + '=light]').join();
      const LIFT = '@media screen{a[' + MARK + '=ink]:link:not(:hover){color:#00a!important}a[' + MARK + ']{transition:none!important}' +
        '[' + MARK + '=shade]{background-color:rgba(0,0,0,.5)!important}' +
        ':is([' + MARK + '=invert],[' + MARK + '=dim],' + OVER + '){filter:invert(1) hue-rotate(180deg)!important}}';
      /// (WebKit leaves the colours of a page alone that says "only light". Chosen all the same: it is a plain light one.)
      const PLAIN = '@media screen{:root{color-scheme:light!important}}';
      const help = (why) => {
        const before = onlyLook;
        if (declares() || pageFits()) { clear(); mode = 'native'; return; }
        if (mode !== 'lifted') { mode = 'lifted'; sheet = make(onlyLook ? PLAIN + LIFT : LIFT); }
        // (It said so only now.)
        else if (onlyLook !== before) { sheet.replaceSync(PLAIN + LIFT); }
        else if (why < 2 || !isTime(why)) { return; }
        queue.add(document.body);
        plan();
      };
      /// Links, and what can be an icon cut out by a mask: WebKit takes its ink for a ground that is dark already.
      const ICONS = 'span:empty,i:empty,div:empty,a:empty';
      const HELPED = 'a[href],[' + MARK + '],' + ICONS;
      /// What a click, the pointer or the keyboard can restyle: an icon in it often has the colour of its words.
      const BUTTON = 'a,button,summary,[role=button],[role=tab],[role=menuitem]';
      const STATES = ['aria-pressed', 'aria-selected', 'aria-expanded', 'aria-current', 'data-state'];
      const lookAtIcons = (el) => {
        if (mode !== 'lifted' || !isElement(el)) { return; }
        if (el.matches(ICONS)) { links.add(el); }
        for (const icon of el.querySelectorAll(ICONS)) { links.add(icon); }
        if (links.size) { plan(); }
      };
      const TOUCHES = ['pointerover', 'pointerout', 'focusin', 'focusout'];
      const touched = (event) => {
        const button = mode === 'lifted' && isElement(event.target) && event.target.closest(BUTTON);
        if (button && !(event.relatedTarget instanceof Node && button.contains(event.relatedTarget))) { lookAtIcons(button); }
      };
      const links = new Set();
      const lift = (until) => {
        wear(document, sheet);
        for (const el of queue) {
          if (!el.isConnected) { continue; }
          for (const link of el.querySelectorAll(HELPED)) { links.add(link); if (shades.has(link)) { lookAfterFade(); } }
          if (shades.has(el)) { lookAfterFade(); }
          // A shade is the block itself, or in a holder of its own.
          links.add(el);
          for (const child of el === document.body || el.childElementCount < 4 ? [...el.children].slice(-40) : []) { links.add(child); }
        }
        queue.clear();
        const known = new Map();
        let icons = 0;
        do {
          const some = [];
          for (const el of links) {
            if (some.length === 200) { break; }
            links.delete(el);
            // Under the pointer it has another colour for the moment.
            if (el.isConnected && !(el.getAttribute(MARK) === 'ink' && el.matches(':hover'))) { some.push(el); }
          }
          for (const el of some) { if (/ink|shade/.test(el.getAttribute(MARK))) { el.setAttribute(MARK, 'check'); } }
          for (const el of some) {
            if (el instanceof SVGElement) { continue; }
            if (el.localName === 'a' && el.textContent.trim()) { mark(el, isWeakLink(el) && isOnPage(el.parentElement, known) ? 'ink' : null); }
            // (Some pages have thousands of empty blocks.)
            else if (++icons > 16 && performance.now() > until && el.getAttribute(MARK) !== 'check') { links.add(el); }
            else { const style = getComputedStyle(el); mark(el, isDarkIcon(el, style) ? 'invert' : shadeMark(el, style)); }
          }
          writeMarks();
        } while (links.size && performance.now() < until);
        if (links.size) { plan(); } else if (shades.size) { lightIcons(); }
      };
      /// The shade behind a dialog or an opened photo: WebKit turns a see-through black into a see-through white, a fog, but
      /// only below half (measured on macOS 27.3: 0.495 gets lighter, 0.5 stays). So it gets the half. One whose own colour
      /// fades would start over each time: that is turned back when it is empty.
      const shadeMark = (el, style) => {
        if (style.position !== 'fixed' || style.backgroundImage !== 'none') { return null; }
        const c = parse(style.backgroundColor);
        if (!c || c.a < 0.05 || lightness(c) > 0.35) { return null; }
        // Many are opened and closed by their style="".
        watcher.observe(el, { attributes: true, attributeFilter: ['class', 'style', ...STATES] });
        if (el.offsetWidth < innerWidth * 0.95 || el.offsetHeight < innerHeight * 0.95) { return null; }
        if (!shades.has(el)) { shades.add(el); lookAfterFade(); }
        if (c.a >= 0.5) { return 'dark'; }
        if (!/all|background/.test(style.transitionProperty) || !/[1-9]/.test(style.transitionDuration)) { return 'shade'; }
        const free = (style.filter === 'none' || markOf(el) === 'dim') && (style.backdropFilter || style.webkitBackdropFilter || 'none') === 'none';
        return free && el.matches(ICONS) ? 'dim' : null;
      };
      /// Light icons laid over a shade that they aren't in (a photo's close button): WebKit turns them dark, for the page's
      /// own ground. (Words it gets right.) The sheet turns them back as long as the shade is there.
      const shades = new Set();
      /// Shades open and close with a fade: looked at once more when it is over.
      let fading = 0;
      const lookAfterFade = () => {
        if (fading) { return; }
        fading = setTimeout(() => {
          fading = 0;
          for (const shade of shades) { links.add(shade); }
          if (mode === 'lifted') { plan(); }
        }, 600);
      };
      const isOpen = (shade) => {
        if (!/shade|dim|dark/.test(markOf(shade)) || !shade.checkVisibility({ opacityProperty: true, visibilityProperty: true })) { return false; }
        const box = shade.getBoundingClientRect();
        return box.left < innerWidth / 4 && box.right > innerWidth * 0.75 && box.top < innerHeight / 4 && box.bottom > innerHeight * 0.75;
      };
      const lightIcons = () => {
        for (const shade of shades) {
          if (!shade.isConnected) { shades.delete(shade); continue; }
          const icons = isOpen(shade) ? 'svg' : 'svg[' + MARK + ']';
          let left = 40;
          for (let beside = shade.nextElementSibling; beside && left > 0; beside = beside.nextElementSibling) {
            for (const icon of beside.matches(icons) ? [beside] : beside.querySelectorAll(icons)) {
              if (--left < 0) { break; }
              mark(icon, icons === 'svg' && isLightIcon(icon, beside) ? 'light' : null);
            }
          }
        }
        writeMarks();
      };
      /// All that is drawn in it is light, and so far WebKit has only the page's ground to go by.
      const isLightIcon = (icon, holder) => {
        if (icon.parentElement.closest('svg')) { return false; }
        const inks = [...icon.querySelectorAll('path,circle,ellipse,rect,line,polyline,polygon,use,text,image')]
          .filter((el) => !el.closest('defs,clipPath,mask,symbol,pattern')).slice(0, 12)
          .flatMap((el) => { const style = getComputedStyle(el); return el.localName === 'image' ? ['image'] : [style.fill, style.stroke]; })
          .filter((ink) => ink !== 'none' && parse(ink)?.a !== 0);
        if (!inks.length || !inks.every((ink) => { const c = /^(url|image)/.test(ink) ? null : parse(ink); return !!c && lightness(c) > 0.65 && chroma(c) < 0.35; })) { return false; }
        if (getComputedStyle(icon).filter !== 'none' && markOf(icon) !== 'light') { return false; }
        let above = false;
        for (let up = icon; up && up !== document.body; up = up.parentElement) {
          const style = getComputedStyle(up), c = parse(style.backgroundColor);
          if (!c || style.backgroundImage !== 'none') { return false; }
          // (Around the shade and its neighbour a light ground is as good as the page's.)
          if (c.a >= 0.2 && (!above || lightness(c) < 0.62)) { return false; }
          above = above || up === holder;
        }
        return true;
      };
      /// A dark icon on a ground that WebKit turns dark (not on a dark or a strongly coloured one).
      const isDarkIcon = (el, style) => {
        if (!isMask(el, style) || el.offsetWidth > 64 || el.offsetHeight > 64) { return false; }
        const c = parse(style.backgroundColor);
        if (!c || c.a < 0.3 || lightness(c) > 0.45 || chroma(c) > 0.35 || (style.filter !== 'none' && markOf(el) !== 'invert')) { return false; }
        const under = groundUnder(el);
        return !under || (lightness(under) > 0.62 && chroma(under) < 0.35);
      };
      const isWeakLink = (el) => {
        const style = getComputedStyle(el), c = parse(style.color);
        return !!c && c.b > 0.7 && c.b - c.g > 0.5 && c.r < 0.36 && isClear(style) && !el.isContentEditable && !!el.textContent.trim();
      };
      const isClear = (style) => { const c = parse(style.backgroundColor); return !!c && c.a === 0 && style.backgroundImage === 'none'; };
      /// Whether nothing is painted between an element and the page's own ground. `known`: the answers of this round.
      const isOnPage = (el, known) => {
        if (!el || el === document.body) { return !!el; }
        let answer = known.get(el);
        if (answer === undefined) {
          answer = isClear(getComputedStyle(el)) && isOnPage(el.parentElement, known);
          known.set(el, answer);
        }
        return answer;
      };
      //</lift>
      /// The picture under the whole page would stay as it is behind turned words. A veil in the page's own ground colour,
      /// which turns with it, leaves it as a faint pattern.
      const wearVeil = () => {
        // The page's own picture is read without the veil: it may have changed.
        if (veiled) { shed(document, veiled); }
        const text = veil(), was = veiled;
        veiled = text ? (was && was.text === text ? was : Object.assign(make(text), { text })) : null;
        if (veiled) { wear(document, veiled); }
        if (!veiled !== !was) { queue.add(document.body); }
      };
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
        links.clear();
        floating.clear();
        shades.clear();
        clearTimeout(fading);
        fading = 0;
        if (!sheet) { return; }
        shed(document, sheet);
        for (const root of [document, ...shadows]) {
          if (root !== document && markSheet) { shed(root, markSheet); }
          for (const el of root.querySelectorAll('[' + MARK + ']')) { el.removeAttribute(MARK); }
          //<cleared>
          //</cleared>
        }
        if (veiled) { shed(document, veiled); }
        sheet = markSheet = veiled = null;
        shadows = new Set();
      };
      /// Whether a style sheet is still on its way (nothing is drawn meanwhile): a page judged without it is judged wrong.
      const styling = () => document.readyState === 'loading' && performance.now() < 3000 &&
        [...document.querySelectorAll('link[rel~="stylesheet" i]')].some((l) => !l.sheet && !l.disabled && matchMedia(l.media || 'all').matches);
      const loaded = (event) => {
        if (event.target.tagName === 'LINK') { if (/stylesheet/i.test(event.target.rel)) { again(3); } }
        else if (mode === 'turned' && event.target.tagName === 'IMG') {
          const img = event.target, holder = (img.offsetParent || img).parentElement;
          queue.add(img);
          scrolled();
          // Words beside it may lie on it now.
          if (img.clientWidth > 300 && img.clientHeight > 150 && holder && !holder.contains(document.body)) { queue.add(holder); }
          plan();
        }
      };
      const again = (why) => { if (target !== 'off') { rescan = Math.max(rescan, why > 0 ? why : 2); plan(); } };
      /// The page's own ground has faded into another.
      const faded = (event) => {
        if (event.target === document.documentElement || event.target === document.body) { again(); }
        else if (/color/.test(event.propertyName)) { lookAtIcons(event.target); }
      };
      /// A page that needs nothing is only watched for its makers' own switch (an attribute of html or body, a style sheet).
      const watch = () => {
        const wants = mode === 'turned' ? 'all' : mode === 'lifted' ? 'links' : 'roots';
        if (wants === watched) { return; }
        watched = wants;
        watcher.disconnect();
        if (wants === 'all') { watcher.observe(document, { ...WATCH, attributeOldValue: true }); }
        if (wants === 'links') { watcher.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', ...STATES] }); }
        if (wants === 'roots' && document.head) { watcher.observe(document.head, { childList: true }); }
        for (const el of [document.documentElement, document.body]) {
          if (el) { watcher.observe(el, { attributes: true, attributeOldValue: true }); }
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
        document.addEventListener('transitionend', faded, true);
        for (const name of TOUCHES) { document.addEventListener(name, touched, { capture: true, passive: true }); }
        if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', again, { once: true }); }
        if (document.readyState !== 'complete') { addEventListener('load', () => { again(3); for (const wait of [800, 3000]) { setTimeout(again, wait); } }, { once: true }); }
        // Before the first frame is drawn (style sheets in the head hold it back until they are here).
        plan();
      };
      const stop = () => {
        mode = 'off';
        if (watcher) { watcher.disconnect(); watcher = null; }
        document.removeEventListener('load', loaded, true);
        document.removeEventListener('scroll', scrolled, { capture: true });
        document.removeEventListener('transitionend', faded, true);
        for (const name of TOUCHES) { document.removeEventListener(name, touched, { capture: true }); }
        clearTimeout(scrolling);
        clearTimeout(lookWait);
        scrolling = lookWait = looked = waiting = 0;
        if (frame) { cancelAnimationFrame(frame); frame = 0; }
        clear();
        //<stopped>
        //</stopped>
        for (const map of [logos, grounds, inks, pales, others]) { map.clear(); }
        switches = 0;
        settled = false;
      };
      let on = false;
      /// The web view's appearance is the look the page should have, so `prefers-color-scheme` tells it, in every frame.
      const follow = (isNew) => {
        const look = prefersDark.matches ? 'dark' : 'light';
        const next = on ? look : 'off';
        if (next === target && !isNew) { return; }
        if (target !== 'off') { stop(); }
        target = next;
        if (next !== 'off') { start(); }
      };
      prefersDark.addEventListener('change', () => follow());
      window.__aereLook = {
        set(value, isChosen) {
          // Whether it was chosen changes only a page that asks to stay as it is.
          const isNew = onlyLook && onlyLook !== target && chosen !== isChosen;
          [on, chosen] = [value, isChosen];
          follow(isNew);
          // (A page from the history.)
          if (onlyLook !== null) { tellOnlyLook(); }
        },
        get on() { return on; },
        get chosen() { return chosen; },
        get mode() { return mode; },
        get target() { return target; },
      };
      window.__aereLook.set(ON, CHOSEN);
    })();
    """#
}
