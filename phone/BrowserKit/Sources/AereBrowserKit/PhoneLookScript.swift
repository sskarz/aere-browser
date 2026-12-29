//
//  PhoneLookScript.swift
//  AereBrowserKit
//
//  (iPhone browser) Turns a page that was made in one look into the other. Which pages, and what on them stays as it is, the Mac's script says
//  (`PageLookScript`). The Mac paints with WebKit's own color filter, which only Apple's apps may switch on. Here it is what every page can do:
//
//  - The root has a filter that turns the whole page over, so nothing on it is ever left in the old look. (On the root it doesn't move what a
//    page pins to its edges, as it would anywhere else.)
//  - Pictures and videos have the same filter once more, which gives back what they were, exactly.
//  - Greys need nothing else. A color would be its opposite (blue links orange), so the script gives it the one that comes out right:
//    `data-aere-look-dye`, one word for each color. The same for a dark header on a light page, which stays as it was made.
//
//  docs/features/page-look.md, "On the iPhone".
//

import Foundation

public nonisolated enum PhoneLookScript {
    /// Who the script tells: `{ kind: "look", on }` from each frame, `{ kind: "paint", turned, soft, ground }` from the page itself. `ground`: red, green and
    /// blue behind the page, without the filter.
    public static let name = "aereLook"

    /// Off is only the few lines that stop it.
    public static func source(for look: SiteLook) -> String {
        PageLookScript.start(parts[0], on: look.isTurned, isChosen: look.isChosen) + (look.isTurned ? whole : "})();")
    }

    private static let parts = AerePageScript.compact(PageLookScript.template(swapping: swaps)).replacingOccurrences(of: "messageHandlers.aere.", with: "messageHandlers.\(name).")
        .components(separatedBy: "/* on */\n")
    private static let whole = parts[1].replacingOccurrences(of: "__MAKES__", with: "dark light")

    /// What white turns into on a dark page: not black, which is hard on the eyes beside light words. (Light: all the way.) Pictures get it too, a little less than white.
    static let soft = 0.93

    /// A color of the page as it is seen once the page is turned. What `PhoneCornerScript` and WebKit say about a page is without the filter.
    public static func seen(red: Double, green: Double, blue: Double, soft: Double) -> (red: Double, green: Double, blue: Double) {
        func turn(_ value: Double) -> Double { soft - (2 * soft - 1) * value }
        return (turn(red), turn(green), turn(blue))
    }

    /// The other way: what has to be drawn on a turned page to be seen as this.
    public static func drawn(red: Double, green: Double, blue: Double, soft: Double) -> (red: Double, green: Double, blue: Double) {
        func turn(_ value: Double) -> Double { min(1, max(0, (soft - value) / (2 * soft - 1))) }
        return (turn(red), turn(green), turn(blue))
    }

    private static let swaps = [
        "filters": #"""
              const DYE = MARK + '-dye', AWAY = MARK + '-away';
              const soft = () => (target === 'dark' ? \#(soft) : 1);
              const slope = () => 2 * soft() - 1;
              /// The page's, and the one that takes it back.
              const over = () => 'invert(' + soft() + ')';
              const back = () => (slope() < 1 ? 'contrast(' + 1 / slope() + ') ' : '') + 'invert(1)';
              /// A logo in dark ink with a color in it: the ink turns, the color stays. (The Mac's filter can't do one without the other.)
              const MIXED = 'hue';
              /// The filter is there at once, and until its colors are too they are wrong: while a page comes, few long steps are better than many short ones.
              let turnedAt = 0, wasSeen = false;
              const slice = () => (performance.now() - turnedAt < 4000 ? 45 : 10);
        """#,
        "parse": #"""
              /// What the page said before a color of ours stood there.
              const said = new Map();
              const undyed = (value) => said.get(value) ?? value;
              const parse = (dyed) => read(undyed(dyed));
              const read = (value) => {
                const m = /^rgba?\(([^)]*)\)/.exec(value || '');
                if (!m) { return value ? cached(others, value, () => drawn(value)) : null; }
                const n = m[1].split(/[\s,\/]+/).filter(Boolean).map(Number);
                return { r: n[0] / 255, g: n[1] / 255, b: n[2] / 255, a: n.length > 3 ? n[3] : 1 };
              };
        """#,
        "sheet": #"""
              const PICTURES = ':is(img,video,canvas,iframe,embed,object)';
              /// The look of its own fields and buttons, which are turned with everything else.
              let made = 'light';
              const madeIn = () => {
                shed(document, sheet);
                const own = getComputedStyle(document.documentElement).colorScheme, meta = document.querySelector('meta[name="color-scheme" i]');
                return /dark/i.test(own && own !== 'normal' ? own : (meta && meta.content) || '') ? 'dark' : 'light';
              };
              const css = () => '@media screen{' +
                ':root{color-scheme:' + made + '!important;filter:' + over() + '!important}' +
                ':root,body{transition:none!important}' + marks() + '}';
              const marks = () => {
                const is = (name) => '[' + MARK + '=' + name + ']:not(#_)', halo = target === 'dark' ? '#000' : '#fff';
                const line = ' drop-shadow(0 0 1px ' + halo + ')';
                return PICTURES + ',' + is('picture') + '{filter:' + back() + '!important}' +
                  is('picture') + ' ' + PICTURES + ',' + is('bare') + '{filter:none!important}' +
                  is('hue') + '{filter:hue-rotate(180deg)!important}' +
                  // (iOS draws these, in its blue.)
                  ':where(input[type=checkbox],input[type=radio],input[type=range],progress,meter){filter:hue-rotate(180deg)}' +
                  is('halo') + '{filter:' + back() + line + line + line + '!important}' +
                  is('faint') + '{filter:opacity(.1)!important}' +
                  // An open dialog or menu of the browser's own kind lies over the page, outside of its filter (`showModal()`, `popover`).
                  [':modal', ':popover-open'].map((open) => open + '{filter:' + over() + '!important}' + PICTURES + open + '{filter:none!important}').join('') +
                  // (A color of ours is there at once, and one of the page's can be read at once.)
                  // What it moves, it still moves: `motion`.
                  '[' + DYE + ']:not(#_){transition-property:' + MOVES + '!important}' +
                  '[' + AWAY + ']:not(#_){clip-path:inset(50%)!important}[' + AWAY + '=blink]:not(#_#_){visibility:hidden!important;transition:none!important}';
              };
        """#,
        "marks": #"""
              const marked = new Map(), dyed = new Map();
              const markOf = (el) => (marked.has(el) ? marked.get(el) : el.getAttribute(MARK));
              const mark = (el, value) => { if (markOf(el) !== value) { marked.set(el, value); } };
              const dyeOf = (el) => (dyed.has(el) ? dyed.get(el) : el.getAttribute(DYE)) || '';
              const dye = (el, words) => { if (dyeOf(el) !== words) { dyed.set(el, words); } };
              const write = (all, name) => {
                for (const [el, value] of all) { if (value) { el.setAttribute(name, value); } else { el.removeAttribute(name); } }
                all.clear();
              };
              const writeMarks = () => {
                const bars = [...dyed.keys()].filter((el) => barred.has(el));
                // (What the app knows of a header's color may be another one now.)
                if (dyed.size && window === top) { window.aereCorner?.look?.(); }
                writeRules();
                write(marked, MARK);
                write(dyed, DYE);
                bars.forEach(heirsOf);
              };
              const writeRules = () => {
                for (const rule of fresh) { for (const each of [sheet, markSheet]) { each.insertRule('@media screen{' + rule + '}', each.cssRules.length); } }
                fresh = [];
              };
              // ---- Colors that come out right
              /// `words`: a rule's text to its name. `known`: a color to what stands for it.
              const words = new Map(), known = new Map(), met = new Set();
              let fresh = [];
              const clearDyes = () => { for (const all of [undressed, dyed, words, known, met, said]) { all.clear(); } fresh = []; moving = new WeakMap(); };
              const wordFor = (kind, on, text) => {
                const rule = on + '{' + text + '}';
                let word = words.get(rule);
                if (!word) {
                  // (A page that fades through thousands of colors.)
                  if (words.size > 1500) { return ''; }
                  word = kind + words.size;
                  words.set(rule, word);
                  // (Stronger than what a site has with an id and `!important`.)
                  fresh.push('[' + DYE + '~=' + word + ']:not(#_#_)' + rule);
                }
                return word;
              };
              /// How a color should look on the turned page: its lightness turned over, its hue kept, words easy to read.
              const wanted = (c, kind) => {
                const by = 1 - Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b), clip = (v) => Math.min(1, Math.max(0, v));
                let o = { r: clip(c.r + by), g: clip(c.g + by), b: clip(c.b + by) };
                const isDark = target === 'dark', end = isDark === (kind === 'ink') ? 1 : 0, goal = kind === 'ink' ? (isDark ? 0.66 : 0.45) : isDark ? 0.32 : 0.8;
                for (let k = 0; k < 14 && kind !== 'edge' && (end ? lightness(o) < goal : lightness(o) > goal); k += 1) {
                  o = { r: o.r + (end - o.r) * 0.1, g: o.g + (end - o.g) * 0.1, b: o.b + (end - o.b) * 0.1 };
                }
                return o;
              };
              /// The way WebKit writes a color down.
              const written = (n, a) => {
                if (a >= 1) { return 'rgb(' + n.join(', ') + ')'; }
                const eight = Math.round(a * 255), two = Math.round(eight * 100 / 255) / 100;
                return 'rgba(' + n.join(', ') + ', ' + (Math.round(two * 255) === eight ? two : Math.round(eight * 1000 / 255) / 1000) + ')';
              };
              /// What has to stand there for `value` to come out right. Null: just `value`. `keep`: as it was made.
              const colorFor = (value, kind, keep) => {
                const own = undyed(value), key = kind + keep + own;
                let color = known.get(key);
                if (color !== undefined) { return color; }
                met.add(own);
                const c = parse(own);
                color = null;
                if (c && c.a > 0 && (keep || chroma(c) >= (kind === 'ink' ? 0.03 : 0.004))) {
                  const o = keep ? c : wanted(c, kind);
                  color = ours([o.r, o.g, o.b].map((v) => Math.min(1, Math.max(0, (soft() - v) / slope()))), c.a, own);
                }
                known.set(key, color);
                return color;
              };
              /// Written down, a hair beside it, so that it can't be taken for a color of the page's own.
              const ours = (parts, a, own) => {
                const n = parts.map((v) => Math.round(v * 255));
                let color = '';
                for (let k = 1; k < 60; k += 1) {
                  const m = [k % 4, (k >> 2) % 4, k >> 4].map((by, i) => (n[i] > 127 ? n[i] - by : n[i] + by));
                  color = written(m, a);
                  if (!met.has(color) && (said.get(color) ?? own) === own) { break; }
                }
                said.set(color, own);
                return color;
              };
              /// A bar from side to side that stays in its place, or a shade: WebKit goes on in its color behind the clock and the app's bar, and knows nothing of
              /// the filter there. So its color is the one that is seen, and the one to be drawn lies over it. `value`: the color to be drawn.
              const barFor = (value, own) => {
                const c = read(value), isClear = c.a < 0.95, page = isClear ? canvasDrawn() : [0, 0, 0], key = 'bar' + value + (isClear ? page : '');
                let rule = known.get(key);
                if (rule === undefined) {
                  const color = written([c.r, c.g, c.b].map((v) => Math.round(v * 255)), c.a);
                  met.add(own);
                  const seen = ours([c.r, c.g, c.b].map((v, i) => soft() - slope() * (v * c.a + page[i] * (1 - c.a))), 1, own);
                  rule = 'background:linear-gradient(' + color + ',' + color + '),' + seen + '!important';
                  // (Something shines through: the color itself isn't to be drawn, or only under the words, where nobody sees it.)
                  rule += isClear ? ';-webkit-background-clip:border-box,text!important;background-clip:border-box,text!important' : '';
                  known.set(key, rule);
                }
                return rule;
              };
              /// The color for the page's edges of something that has none of its own. It is drawn only where a border would be, and there is none: nowhere.
              /// `c`: what is drawn there.
              const edgeColor = (c) => 'background-color:' + ours([c.r, c.g, c.b].map((v) => soft() - slope() * v), 1, 'rgba(0, 0, 0, 0)') +
                '!important;-webkit-background-clip:border-box,border-area!important;background-clip:border-box,border-area!important';
              const canEdge = CSS.supports('background-clip', 'border-area');
              const isEdgeless = (style) => canEdge && !/[1-9]/.test(style.borderWidth);
              /// The color that a gradient ends in, if it is a single one that covers a thing without a ground of its own. (Bars that fade into the page.)
              const solidStop = (style) => {
                const image = style.backgroundImage;
                if (image.split('gradient(').length !== 2 || image.includes('url(') || !/^(auto|cover|100% 100%)$/.test(style.backgroundSize)) { return null; }
                if (parse(undyed(style.backgroundColor))?.a > 0.05) { return null; }
                return (image.match(COLOR) || []).map(undyed).reverse().find((one) => read(one)?.a > 0.9) || null;
              };
              /// Something clear that is pinned to the page's lower edge: WebKit would look for a color in what is drawn there, without the filter.
              const isClearBar = (el, style) => style.position === 'fixed' && isEdgeless(style) && style.backgroundImage === 'none' &&
                !(parse(style.backgroundColor)?.a > 0.25) && el !== document.body && el.offsetWidth >= innerWidth * 0.9 && el.offsetHeight < innerHeight / 3 &&
                el.getBoundingClientRect().bottom > innerHeight - 4;
              /// Whether a clear one has got a ground since. (Our color hides it: off for a moment.)
              const isFilled = (el) => {
                if (!clearBars.has(el) || !el.hasAttribute(DYE)) { return false; }
                const words = el.getAttribute(DYE);
                el.removeAttribute(DYE);
                const style = getComputedStyle(el), is = style.backgroundImage !== 'none' || parse(style.backgroundColor)?.a > 0.25;
                el.setAttribute(DYE, words);
                return is;
              };
              /// The page's ground as it is drawn once it has its colors.
              const canvasDrawn = () => {
                for (const el of [document.documentElement, document.body]) {
                  const own = undyed(getComputedStyle(el).backgroundColor), c = read(own);
                  if (c && c.a > 0.5) { const d = read(colorFor(own, 'ground', markOf(el) === 'keep') || own); return [d.r, d.g, d.b]; }
                }
                return canvas();
              };
              /// Something fixed or sticky, or in it. (Of this frame.)
              const pinned = new Map();
              const isPinned = (el) => {
                if (!el || el === document.body) { return false; }
                let is = pinned.get(el);
                if (is === undefined) {
                  is = /fixed|sticky/.test(getComputedStyle(el).position) || isPinned(above(el));
                  pinned.set(el, is);
                }
                return is;
              };
              const isBar = (el, style) => {
                return style.backgroundImage === 'none' && (parse(style.backgroundColor)?.a ?? 0) > 0.25 && el !== document.body && el !== document.documentElement &&
                  el.offsetWidth >= innerWidth * 0.9 && isPinned(el);
              };
              const COLOR = /(?:rgba?|hsla?|color|lab|lch|oklab|oklch)\([^()]*\)/g;
              const hasWords = (el) => {
                if (/^(INPUT|TEXTAREA|SELECT|LI|SUMMARY)$/.test(el.tagName)) { return true; }
                for (let node = el.firstChild; node; node = node.nextSibling) { if (node.nodeType === 3 && /\S/.test(node.data)) { return true; } }
                return false;
              };
              let moving = new WeakMap();
              const MOVES = 'transform,translate,rotate,scale,opacity,top,right,bottom,left,width,height,max-width,max-height,min-height,margin,padding,visibility,clip-path,grid-template-rows,flex-grow,border-radius';
              /// The word for an element's own movements, but for its fades of colors. What it says can only be read before it has any of our words: what comes
              /// later (a class that a menu gets when it opens) finds `MOVES`.
              const motion = (el, style) => {
                const last = moving.get(el);
                if (last !== undefined && (last || !/[1-9]/.test(style.transitionDuration))) { return last; }
                let own = style;
                if (el.hasAttribute(DYE)) {
                  // (It had no movements when it got our words. A look at it without them, for once: what runs already goes on with the same ones.)
                  const words = el.getAttribute(DYE);
                  el.removeAttribute(DYE);
                  own = { transitionProperty: getComputedStyle(el).transitionProperty, transitionDuration: style.transitionDuration };
                  el.setAttribute(DYE, words);
                }
                const word = motionIn(own);
                moving.set(el, word);
                return word;
              };
              const motionIn = (style) => {
                const own = style.transitionProperty;
                if (!/[1-9]/.test(style.transitionDuration)) { return ''; }
                if (own === 'all') { return wordFor('t', '', 'transition-property:' + MOVES + '!important'); }
                // (One for one, or the others would get its times.)
                const kept = own.split(', ').map((one) => (one === 'all' ? 'transform' : /color|background|shadow|border|outline|filter|fill|stroke/.test(one) ? '--none' : one)).join();
                return wordFor('t', '', 'transition-property:' + kept + '!important');
              };
              /// A cross or a menu's three lines, drawn with thin boxes: ink, not a ground.
              const isLine = (style) => {
                const w = parseFloat(style.width), h = parseFloat(style.height);
                return Math.min(w, h) > 0 && Math.min(w, h) <= 5 && Math.max(w, h) <= 64;
              };
              /// Its words for the sheet. `under`: something around it has another color for its words, which it may have from there.
              /// Bars whose color is only for WebKit; the clear ones; and what has `inherit` in one that has no color of its own.
              const barred = new WeakSet(), flat = new WeakSet(), clearBars = new WeakSet(), heirs = new WeakSet();
              const heirsOf = (el) => {
                const color = getComputedStyle(el).backgroundColor;
                if (!barred.has(el) || undyed(color) !== 'rgba(0, 0, 0, 0)') { return; }
                for (const child of el.children) { if (!heirs.has(child) && getComputedStyle(child).backgroundColor === color) { heirs.add(child); queue.add(child); } }
              };
              const isBareGround = (style) => style.backgroundImage === 'none' && !(parse(style.backgroundColor)?.a > 0);
              const dyes = (el, style, keep, under) => {
                const all = [], up = el.parentElement;
                barred.delete(el);
                flat.delete(el);
                clearBars.delete(el);
                // (`inherit`: a bar's color is only for WebKit.)
                const isFromBar = (ground) => barred.has(up) && (heirs.has(el) || parse(ground)?.a > 0) && undyed(getComputedStyle(up).backgroundColor) === ground;
                const paint = (style, on, writes, keep) => {
                  const color = undyed(style.color), ink = colorFor(color, 'ink', keep);
                  if (writes && (ink || under)) { all.push(wordFor('c', on, 'color:' + (ink || color) + '!important')); }
                  const isInk = isMaskOf(style) || isLine(style), kind = isInk ? 'ink' : 'ground', ground = undyed(style.backgroundColor), g = colorFor(ground, kind, keep);
                  if (!on && !isInk && isClearBar(el, style)) {
                    const page = canvasDrawn();
                    barred.add(el);
                    clearBars.add(el);
                    flat.add(el);
                    floating.add(el);
                    // (On the screen already: WebKit has read a color from it, and keeps that one for as long as it stays there.)
                    if (wasSeen && performance.now() - turnedAt < 1500 && !blinked.has(el)) { blink(el); }
                    all.push(wordFor('b', on, 'background-image:linear-gradient(' + (g || ground) + ',' + (g || ground) + '),none!important;' + edgeColor({ r: page[0], g: page[1], b: page[2] })));
                  } else if (!on && !isInk && isBar(el, style)) {
                    barred.add(el);
                    flat.add(el);
                    all.push(wordFor('b', on, barFor(g || ground, ground)));
                  } else if (g || (isInk && under && ground === color) || (!on && isFromBar(ground))) { all.push(wordFor('b', on, 'background-color:' + (g || ground) + '!important')); }
                  if (/[1-9]/.test(style.borderWidth) && style.borderStyle !== 'none') {
                    const edges = style.borderColor.match(COLOR) || [];
                    if (edges.some((edge) => colorFor(edge, 'edge', keep) || (under && undyed(edge) === color))) {
                      all.push(wordFor('e', on, 'border-color:' + edges.map((edge) => colorFor(edge, 'edge', keep) || undyed(edge)).join(' ') + '!important'));
                    }
                  }
                  // (`background: inherit`: what our layer in a bar is, too.)
                  const isCopy = !on && flat.has(up) && style.backgroundImage !== 'none' && style.backgroundImage === getComputedStyle(up).backgroundImage;
                  if (isCopy) { all.push(wordFor('g', on, 'background-image:none!important')); }
                  const image = isCopy ? 'none' : style.backgroundImage, behind = !on && !keep && isWallpaper(el, style) && (parse(style.backgroundColor)?.a ? parse(style.backgroundColor) : pageGround());
                  if (behind) {
                    const own = written([behind.r, behind.g, behind.b].map((v) => Math.round(v * 255)), 1), drawn = read(colorFor(own, 'ground', false) || own);
                    const veil = 'rgba(' + [drawn.r, drawn.g, drawn.b].map((v) => Math.round(v * 255)).join(',') + ',.9)';
                    all.push(wordFor('g', on, 'background-image:linear-gradient(' + veil + ',' + veil + '),' + image + '!important'));
                  } else if (image.includes('gradient(') && !image.includes('url(')) {
                    const kind = /text/.test(style.webkitBackgroundClip) ? 'ink' : 'ground';
                    const text = image.replace(COLOR, (one) => colorFor(one, kind, keep) || undyed(one));
                    const stop = !on && kind === 'ground' && isPinned(el) && el.offsetWidth >= innerWidth * 0.9 && isEdgeless(style) && solidStop(style);
                    if (stop) {
                      barred.add(el);
                      all.push(wordFor('g', on, 'background-image:' + text + ',none!important;' + edgeColor(read(colorFor(stop, 'ground', keep) || stop))));
                    } else if (text !== image) { all.push(wordFor('g', on, 'background-image:' + text + '!important')); }
                  }
                  // (A dark shadow would be a glow on a dark page.)
                  if (style.boxShadow !== 'none' && (keep || target === 'dark')) {
                    all.push(wordFor('s', on, 'box-shadow:' + style.boxShadow.replace(COLOR, (one) => colorFor(one, 'shade', true) || undyed(one)) + '!important'));
                  }
                };
                // (A link's line is drawn in its own color, also under words of another one.)
                paint(style, '', hasWords(el) || style.textDecorationLine !== 'none', keep);
                // WebKit's own paper isn't in the filter where it goes on behind the clock and the app's bar: a page without a ground gets one like it. (Not a
                // frame: what is behind it may shine through.)
                if (window === top && el === document.documentElement && isBareGround(style) && (!document.body || isBareGround(getComputedStyle(document.body)))) {
                  const paper = made === 'dark' ? 0 : 1;
                  all.push(wordFor('b', '', 'background-color:' + ours([paper, paper, paper], 1, 'rgba(0, 0, 0, 0)') + '!important'));
                }
                for (const part of ['::before', '::after']) {
                  const style = getComputedStyle(el, part), content = style.content;
                  if (content === 'none' || content === 'normal') { continue; }
                  if (keep && (style.backgroundImage + content).includes('url(')) { all.push(wordFor('p', part, 'filter:' + back() + '!important')); continue; }
                  paint(style, part, content !== '""', isMaskOf(style) || isLine(style) ? keep : groundState(style.backgroundColor) ?? keep);
                }
                if (all.length) { all.push(motion(el, style)); }
                return all.filter(Boolean).join(' ');
              };
              /// The picture behind a whole page, in a block of its own. It stays as a faint pattern (`veil`): a filter there would move what the page pins to its edges.
              const isWallpaper = (el, style) => el.childElementCount > 0 && style.backgroundImage.includes('url(') && el.offsetHeight > innerHeight * 1.5 && el.offsetWidth > innerWidth * 0.9;
              const isMaskOf = (style) => (style.maskImage || style.webkitMaskImage || 'none') !== 'none' && style.backgroundImage === 'none';
        """#,
        "walk": #"""
              /// Marks what is on the stack and in it, until `until`. An entry: the element, whether it inherits "keep", its parent's
              /// text color, and whether that is one of ours.
              const walk = (until) => {
                let n = 0;
                while (stack.length) {
                  // (What was undressed is dressed again before a frame is drawn.)
                  if ((++n & 15) === 0 && performance.now() > until && (!undressed.size || performance.now() > until + (performance.now() - turnedAt < 4000 ? 60 : 20))) { return; }
                  const [el, kept, ink, under] = stack.pop();
                  queue.delete(el);
                  if (kept === null || SKIP.test(el.tagName)) { continue; }
                  undress(el);
                  undressed.delete(el);
                  if (PICTURE.test(el.tagName)) {
                    if (el.tagName === 'IMG') { const how = kept ? null : logoMark(el); mark(el, how === 'invert' ? 'bare' : how); }
                    if (el.tagName === 'CANVAS') { mark(el, !kept && isGlow(el) ? 'bare' : null); }
                    if (el.tagName !== 'PICTURE') { continue; }
                  }
                  const style = getComputedStyle(el);
                  endFades(el, style);
                  const color = undyed(style.color);
                  if (style.position === 'fixed') { edges.observe(el); }
                  if (el instanceof SVGElement) {
                    const how = drawing(el, kept);
                    mark(el, how);
                    dye(el, under || kept ? wordFor('c', '', 'color:' + color + '!important') : '');
                    continue;
                  }
                  const value = judge(el, style, color, kept, ink), keep = value === 'keep' || (kept && value !== 'turn');
                  mark(el, value);
                  if (value === 'faint') { continue; }
                  // All that is in it is as it was made, by its filter.
                  if (value === 'picture') { dye(el, under ? wordFor('c', '', 'color:' + color + '!important') : ''); bare(el); continue; }
                  const all = dyes(el, style, keep, under), changes = under || /(^| )c/.test(all);
                  dye(el, all);
                  if (el.hasAttribute('style')) { styled.set(el, ownColors(el)); }
                  // What a person writes: marks in it would be saved or sent with it.
                  if (edits(style)) { continue; }
                  const root = el.shadowRoot;
                  if (root) { adopt(root); for (const child of root.children) { stack.push([child, keep, color, changes]); } }
                  for (let child = el.lastElementChild; child; child = child.previousElementSibling) { stack.push([child, keep, color, changes]); }
                }
                // (Those it had nothing to say about.)
                for (const el of undressed) { dye(el, ''); }
                undressed.clear();
              };
              /// Something seen for the first time while its colors fade (many sites do as they come in): they are at their end, or half a color would stay.
              const endFades = (el, style) => {
                if (dyeOf(el) || !/[1-9]/.test(style.transitionDuration)) { return; }
                for (const one of el.getAnimations()) { if (/color/.test(one.transitionProperty || '')) { one.finish(); } }
              };
              /// Nothing in it has marks (any more).
              const bare = (el) => {
                for (const each of el.querySelectorAll('[' + MARK + '],[' + DYE + ']')) { mark(each, null); dye(each, ''); }
                for (const each of queue) { if (el !== each && el.contains(each)) { queue.delete(each); } }
              };
              /// An svg of one's own. Dark lines turn with the page; one in colors stays as it was made; one with both keeps its hues.
              const drawing = (svg, kept) => {
                if (kept) { return 'picture'; }
                let plain = 0, strong = 0;
                const strongs = new Set();
                for (const el of [...svg.querySelectorAll('path,circle,ellipse,rect,line,polyline,polygon,use,text,image')].slice(0, 16)) {
                  if (el.localName === 'image') { strong += 1; continue; }
                  if (el.closest('defs,clipPath,mask,symbol,pattern')) { continue; }
                  const style = getComputedStyle(el);
                  for (const ink of [style.fill, style.stroke]) {
                    if (ink === 'none') { continue; }
                    const c = ink.startsWith('url') ? { r: 1, g: 0, b: 0, a: 1 } : parse(ink);
                    if (c && c.a > 0) { if (chroma(c) > 0.2) { strong += 1; strongs.add(ink); } else { plain += 1; } }
                  }
                }
                if (!strong) { return null; }
                // (One in a single color is like a word in it.)
                const one = strongs.size === 1 && parse([...strongs][0]);
                return plain || (one && (target === 'dark' ? lightness(one) < 0.5 : lightness(one) > 0.65)) ? 'hue' : 'picture';
              };
              /// What dims a page behind a dialog: dark in both looks. (Turned over it would be a fog.)
              const isShade = (el, style) => {
                // (A frame laid over the page for a question can have it anywhere.)
                if (window === top && !/fixed|absolute/.test(style.position)) { return false; }
                const c = parse(style.backgroundColor);
                return !!c && c.a > 0.15 && c.a < 0.95 && lightness(c) < 0.25 && el.offsetWidth >= innerWidth * 0.95 && el.offsetHeight >= innerHeight * 0.6;
              };
              /// What makes a photo dark enough for the words on it.
              const isAfterPicture = (el) => {
                for (let one = el.previousElementSibling, n = 0; one && n < 6; one = one.previousElementSibling, n += 1) {
                  if (markOf(one) === 'picture' && one.offsetHeight > 60) { return true; }
                }
                return false;
              };
              /// (Its picture may still be on its way: looked at again once one is there.)
              const late = (el) => { if (floating.size < 200) { floating.add(el); } return false; };
              const isPhotoShade = (el, style) => {
                const image = style.backgroundImage;
                if (style.position !== 'absolute' || el.childElementCount || !image.includes('gradient(') || image.includes('url(') || el.textContent.trim()) { return false; }
                const all = (image.match(COLOR) || []).map((one) => read(undyed(one)));
                return all.some((c) => c && c.a > 0.15) && all.every((c) => c && (c.a === 0 || lightness(c) < 0.25)) && (overPicture(el, style) || isAfterPicture(el) || late(el));
              };
              /// A button in plain black on a white page, or the other way round: it is to stand out, so it turns with the page.
              const isLoud = (el, style) => {
                const c = parse(style.backgroundColor);
                return !!c && c.a > 0.9 && chroma(c) < 0.1 && (target === 'dark' ? lightness(c) < 0.25 : lightness(c) > 0.92) &&
                  el.offsetHeight <= 72 && el.offsetWidth < innerWidth && !!el.closest('button,a,[role=button],input') && !/fixed|sticky/.test(style.position) &&
                  // (A white picture on it would stay white, and yellow words are made for black.)
                  !el.querySelector('img,video,canvas') && ![el, ...el.querySelectorAll('*')].slice(0, 6).some((one) => hasWords(one) && chroma(parse(getComputedStyle(one).color) || c) > 0.2);
              };
              /// Those, and what is written on them: white words there are no reason to keep anything.
              const loud = new WeakSet();
              const judge = (el, style, color, kept, ink) => {
                if (isMask(el, style)) { return null; }
                const isRoot = el === document.body || el === document.documentElement;
                if (isShade(el, style) || isPhotoShade(el, style)) { return kept ? null : 'keep'; }
                // (Whatever is under it at the moment.)
                const stop = /fixed|sticky/.test(style.position) && solidStop(style);
                if (stop) { const fits = groundFits(read(stop)); return fits === kept ? null : fits ? 'keep' : 'turn'; }
                if (!isRoot && style.backgroundImage.includes('url(')) {
                  const isEmpty = el.childElementCount === 0 && !el.textContent.trim();
                  if (!kept && isEmpty && isBackdrop(el, style)) { return 'faint'; }
                  // A button's icon turns with the page.
                  if (!kept && isEmpty && isIcon(el, style)) { return null; }
                  // (A small one beside words, an arrow mostly, too.)
                  // (Its pixels can't be read: a line around it, in case its ink is the page's color.)
                  if (!kept && isEmpty && el.offsetHeight <= 120 && el.offsetWidth <= 300 && /logo|brand/i.test(el.className + el.id + el.ariaLabel)) { return 'halo'; }
                  if (kept || isEmpty || ((isCovered(style) || hasPhoto(style)) && !isWallpaper(el, style))) { return 'picture'; }
                  if (isWallpaper(el, style)) { return null; }
                }
                const isOn = !kept && !isRoot && (isLoud(el, style) || (loud.has(above(el)) && groundState(style.backgroundColor) === null));
                if (isOn) { loud.add(el); } else { loud.delete(el); }
                if (isOn || (!isRoot && !el.childElementCount && isLine(style))) { return null; }
                const keep = keeps(el, style, color, kept, ink);
                return keep === kept ? null : keep ? 'keep' : 'turn';
              };
        """#,
        "ink": "",
        "entry": #"""
              const above = (el) => el.parentElement || (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);
              const place = (el) => {
                const up = above(el);
                return [el, up ? closestMark(up) === 'keep' : false, up ? undyed(getComputedStyle(up).color) : '', isUnder(up)];
              };
              const isUnder = (el) => {
                for (; el; el = above(el)) { if (/(^| )c/.test(dyeOf(el))) { return true; } }
                return false;
              };
              /// In a picture, or in what is hardly to be seen: nothing to do.
              const isInPicture = (el) => {
                for (let up = above(el); up; up = above(up)) { if (/picture|faint/.test(markOf(up))) { return true; } }
                return false;
              };
              /// A color of ours hides what the page says now, so it goes first (without a fade: the attribute stays). Not for one alone, or WebKit works out
              /// its styles again for each, and not for a whole page, which would be seen without them: `el` and the next ones in `scope`.
              const undressed = new Set();
              let scope = null;
              const undress = (el) => {
                if (undressed.has(el) || !el.hasAttribute(DYE)) { return; }
                const root = el.getRootNode(), isWhole = !scope || scope.getRootNode() !== root, next = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
                next.currentNode = el;
                for (let each = el, k = 0; each && k < 150 && (isWhole || scope.contains(each)); each = next.nextNode(), k += 1) {
                  if (each.hasAttribute(DYE)) { bareNow(each); }
                }
              };
              const bareNow = (el) => {
                dyed.delete(el);
                // (What it moves right now goes on.)
                el.setAttribute(DYE, ('check ' + (moving.get(el) || '')).trim());
                undressed.add(el);
              };
              /// (A part of an svg: all of it.)
              const entry = (one) => {
                let el = one;
                while (el.ownerSVGElement) { el = el.ownerSVGElement; }
                if (isInPicture(el)) { return [el, null]; }
                scope = el;
                undressed.clear();
                // A few, a button mostly: also those without a color of ours, or one that fades into another would be read halfway.
                const all = el.getElementsByTagName('*');
                if (all.length < 40) {
                  const some = [el, ...all].filter((each) => !(each instanceof SVGElement && each.ownerSVGElement) && !SKIP.test(each.tagName));
                  for (const each of some) { motion(each, getComputedStyle(each)); }
                  writeRules();
                  some.forEach(bareNow);
                }
                return place(el);
              };
              const styled = new WeakMap(), NONE = ',,,,,,,';
              const ownColors = (el) => { const s = el.style; return [s.color, s.background, s.backgroundColor, s.backgroundImage, s.borderColor, s.boxShadow, s.fill, s.stroke].join(); };
              /// A style="" that changed (often every frame, by an animation): what is inside is looked at only when this flips, or when it is about colors.
              const recheck = (el) => {
                const colors = ownColors(el), isNew = colors !== (styled.get(el) ?? NONE);
                styled.set(el, colors);
                if (isNew) { queue.add(el); return; }
                if (el instanceof SVGElement || isInPicture(el)) { return; }
                const [, kept, ink] = place(el), style = getComputedStyle(el);
                if (isFilled(el) || markOf(el) !== judge(el, style, undyed(style.color), kept, ink)) { queue.add(el); }
              };
        """#,
        "judged": #"""
                pinned.clear();
                if (away.size) { lookAway(); }
                if (rescan || mode === 'pending') {
                  const why = rescan, was = mode, roots = [document.documentElement, document.body].filter(Boolean);
                  rescan = 0;
                  // (Their own colors say what look the page has.)
                  const colors = roots.map(ownColors).join('|'), isNew = was !== 'turned' || why > 1 || colors !== rootColors || performance.now() - rootsRead > 400;
                  if (isNew) {
                    [rootColors, rootsRead] = [colors, performance.now()];
                    for (const el of roots) { if (el.hasAttribute(DYE)) { dyed.delete(el); el.setAttribute(DYE, 'check'); } }
                  }
                  decide(why);
                  if (mode === 'turned' && isNew) { roots.forEach(dyeRoot); }
                  if (mode !== was) { tellPaint(); }
                } else { tellPaint(); }
        """#,
        "turn": #"""
                mode = 'turned';
                turnedAt = performance.now();
                wasSeen = performance.getEntriesByType('paint').length > 0;
                blinked = new WeakSet();
                clearDyes();
                made = madeIn();
                sheet.replaceSync(css());
                wear(document, sheet);
                wearVeil();
                markSheet = make('@media screen{' + marks() + '}');
                // A root that shows around body and has the look already.
                const root = ground(getComputedStyle(document.documentElement));
                if (root && groundFits(root)) { mark(document.documentElement, 'keep'); }
                queue.add(document.body);
        """#,
        "cleared": #"""
                  for (const el of root.querySelectorAll('[' + DYE + ']')) { el.removeAttribute(DYE); }
                  for (const el of root.querySelectorAll('[' + AWAY + ']')) { el.removeAttribute(AWAY); }
                  edges.disconnect();
                  away.clear();
        """#,
        "stopped": #"""
                clearDyes();
                tellPaint();
                if (window === top) { window.aereCorner?.look?.(); }
        """#,
        "watched": #"""
              // (A color of ours doesn't follow what a button becomes when it is pressed.)
              LOOKED_AT.push('aria-pressed', 'aria-selected', 'aria-expanded', 'aria-current', 'aria-checked', 'data-state', 'disabled', 'open');
        """#,
        "lift": #"""
              const links = new Set(), shades = new Set(), TOUCHES = ['click', 'change'];
              let fading = 0, rootColors = '', rootsRead = 0;
              const help = () => {}, lift = () => {};
              /// Bars and sheets that wait right outside the page's edges. The page goes on behind the clock and the app's bar, and with a filter on the root
              /// WebKit draws them there. (Without one it leaves out what is outside.)
              const edges = new IntersectionObserver((all) => {
                for (const { target: el, isIntersecting, intersectionRatio: part } of all) {
                  settle(el);
                  // (On its way in or out, and nothing more is heard until it is.)
                  if (isIntersecting && part > 0 && part < 0.05) { chase(el); }
                }
              }, { threshold: [0, 0.001] });
              const away = new Set(), looking = new Set(), chased = new Map();
              const isOut = (r) => r.bottom < 0.01 || r.top > innerHeight - 0.01 || r.right < 0.01 || r.left > innerWidth - 0.01;
              const settle = (el) => {
                if (el.getAttribute(AWAY) === 'blink') { return; }
                const box = el.getBoundingClientRect();
                const isAway = mode === 'turned' && box.width > 0 && box.height > 0 && isOut(box) &&
                  [...el.getElementsByTagName('*')].slice(0, 300).every((each) => { const r = each.getBoundingClientRect(); return !r.width || !r.height || isOut(r); });
                if (isAway) { away.add(el); } else { away.delete(el); }
                if (isAway !== el.hasAttribute(AWAY)) { el.toggleAttribute(AWAY, isAway); }
              };
              /// Gone for two frames once the page has its new look. (As it changes, WebKit doesn't look again.)
              let blinked = new WeakSet();
              const blink = (el) => {
                blinked.add(el);
                setTimeout(() => {
                  // (Somebody may be writing in it, and would lose the keyboard.)
                  if (mode !== 'turned' || !el.isConnected || el.contains(document.activeElement)) { return; }
                  el.setAttribute(AWAY, 'blink');
                  requestAnimationFrame(() => requestAnimationFrame(() => { el.removeAttribute(AWAY); settle(el); }));
                }, 600);
              };
              const chase = (el) => {
                if (!chased.size) { requestAnimationFrame(chasing); }
                chased.set(el, performance.now() + 800);
              };
              const chasing = () => {
                for (const [el, end] of chased) {
                  if (mode === 'turned' && el.isConnected) { settle(el); }
                  if (mode !== 'turned' || !el.isConnected || performance.now() > end) { chased.delete(el); }
                }
                if (chased.size) { requestAnimationFrame(chasing); }
              };
              /// Something in one of them has changed: it may be only that which comes in.
              const lookAway = () => {
                for (const el of away) {
                  if (!el.isConnected) { away.delete(el); continue; }
                  if (looking.has(el) || !(rescan || [...queue, ...restyled].some((one) => el.contains(one) || one.contains(el)))) { continue; }
                  // (A few looks while it may be coming in. Something hidden that changes all the time isn't to cost more than that.)
                  looking.add(el);
                  [60, 200, 450].forEach((wait) => setTimeout(() => { if (mode === 'turned' && away.has(el) && el.isConnected) { settle(el); } }, wait));
                  setTimeout(() => { looking.delete(el); }, 450);
                }
              };
              /// Its color has faded into another one. (`faded`)
              const lookAtIcons = (el) => { if (mode === 'turned' && isElement(el) && !inEditor(el)) { queue.add(el); plan(); } };
              /// A switch that was ticked: it is mostly something beside it that has the color. (`:checked` is no attribute.)
              const touched = (event) => {
                const box = isElement(event.target) && event.target.closest('label,[role=switch],[role=checkbox],[role=radio],input,select,summary,button');
                if (!box) { return; }
                // (All of a group: another one was let go.)
                const name = box.localName === 'input' && box.type === 'radio' && box.name;
                const all = name ? [...(box.form || document).querySelectorAll('input[type=radio]')].filter((one) => one.name === name).slice(0, 20) : [box];
                for (const one of all) { const up = one.parentElement; lookAtIcons(up && up !== document.body && up.getElementsByTagName('*').length < 40 ? up : one); }
              };
              const dyeRoot = (el) => {
                const [, kept, , under] = place(el), style = getComputedStyle(el), value = markOf(el);
                dye(el, dyes(el, style, value === 'keep' || (kept && value !== 'turn'), under));
                // (Its color is another one by the next frame.)
                plan();
              };
              /// What the page is drawn on, before the filter. (Nothing: WebKit's own white or black.)
              const canvas = () => {
                const mix = [document.documentElement, document.body].filter(Boolean).map((el) => read(getComputedStyle(el).backgroundColor)).find((c) => c && c.a > 0);
                const base = made === 'dark' ? 0 : 1;
                return mix ? [mix.r, mix.g, mix.b].map((v) => Math.round((v * mix.a + base * (1 - mix.a)) * 1000) / 1000) : [base, base, base];
              };
              /// Of a page that stays as it is, if it says so.
              const ownGround = () => {
                const c = [document.documentElement, document.body].filter(Boolean).map((el) => read(getComputedStyle(el).backgroundColor)).find((c) => c && c.a > 0);
                return c && c.a > 0.95 ? [c.r, c.g, c.b].map((v) => Math.round(v * 1000) / 1000) : [];
              };
              /// The app paints around the page, in its color as it is seen.
              let told = '';
              const tellPaint = () => {
                if (window !== top || mode === 'pending') { return; }
                const news = { kind: 'paint', turned: mode === 'turned', soft: soft(), ground: mode === 'turned' ? canvas() : ownGround() }, text = JSON.stringify(news);
                if (text === told) { return; }
                told = text;
                try { window.webkit.messageHandlers.aere.postMessage(news); } catch (e) {}
              };
              /// For the app's other scripts: what is drawn there. (`barFor`)
              window.__aereDrawn = (style) => {
                const plain = said.has(style.backgroundColor) && /^linear-gradient\((rgba?\([^()]*\)), \1\)(, none)?$/.exec(style.backgroundImage);
                return plain ? { backgroundColor: plain[1], backgroundImage: 'none', opacity: style.opacity } : style;
              };
              /// Back to a page that was only put aside.
              window.__aereLookTell = () => { told = ''; tellPaint(); };
        """#,
    ]
}
