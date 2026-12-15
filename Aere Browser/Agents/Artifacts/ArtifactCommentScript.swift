//
//  ArtifactCommentScript.swift
//  Aere Browser
//
//  (Agent experience PR D) Aere's eyes for comments on an artifact's page: what is under a point, which words are between
//  two points, and where the pins' elements are now. It runs in a content world of its own and only looks: it changes
//  nothing, selects nothing and draws nothing (outlines and pins are native, over the web view), so the page can't see,
//  forge or remove a comment. Its message handler exists in that world only.
//
//  The page is an agent's, so it may be hostile. The DOM's getters and methods are taken from the prototypes of Aere's own
//  world, never read from an element (a form field named "parentElement" would answer instead), and every answer is
//  checked again by `ArtifactCommentAnchor(page:)`.
//

import WebKit

final class ArtifactCommentScript: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "aere-artifact-comments")
    private let moved: ([Any]) -> Void

    private init(moved: @escaping ([Any]) -> Void) { self.moved = moved }

    /// `moved` gets the round of the last `watch`, then the pins' places as it returns them, each time they change.
    static func install(in controller: WKUserContentController, moved: @escaping ([Any]) -> Void) {
        controller.add(ArtifactCommentScript(moved: moved), contentWorld: world, name: "aereComments")
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let list = message.body as? [Any] else { return }
        moved(list)
    }

    /// Calls one of the script's functions; `then` gets nil when the page gives no answer.
    static func call(_ function: String, _ arguments: [String: Any], in view: WKWebView, then: @escaping (Any?) -> Void) {
        let names = ["at": "x, y, full", "between": "x, y, toX, toY, full", "watch": "pins, round", "reveal": "pin"][function] ?? ""
        view.callAsyncJavaScript("return globalThis.aereComments.\(function)(\(names))", arguments: arguments, in: nil, in: world) { result in
            then(try? result.get())
        }
    }

    /// Points are in the view's own points, before its page zoom; pinch zoom is taken care of here.
    static let source = #"""
    (() => {
      const getter = (proto, name) => { const get = Object.getOwnPropertyDescriptor(proto, name).get; return (o) => get.call(o); };
      const method = (proto, name) => { const f = proto[name]; return (o, ...a) => f.apply(o, a); };
      const D = Document.prototype, E = Element.prototype, N = Node.prototype;
      const root = getter(D, 'documentElement'), fromPoint = method(D, 'elementFromPoint'), caretAt = method(D, 'caretRangeFromPoint');
      const newRange = method(D, 'createRange'), all = method(D, 'querySelectorAll');
      const tagOf = getter(E, 'localName'), attr = method(E, 'getAttribute'), box = method(E, 'getBoundingClientRect'), closest = method(E, 'closest');
      const textOf = getter(N, 'textContent');
      const parentOf = getter(N, 'parentElement'), connected = getter(N, 'isConnected'), holds = method(N, 'contains'), typeOf = getter(N, 'nodeType');
      const wide = getter(E, 'scrollWidth'), tall = getter(E, 'scrollHeight'), into = method(E, 'scrollIntoView');

      const line = (text) => String(text ?? '').slice(0, 20000).replace(/\s+/g, ' ').trim();
      /// What two texts are compared by: letters and digits only, so quotes and cuts made in Swift don't matter.
      const key = (text) => String(text ?? '').toLowerCase().replace(/[^\p{L}\p{N}]+|\p{Default_Ignorable_Code_Point}+/gu, '');
      // The words a person sees: text that is hidden, see-through, tiny, clipped away or off the page is left out, so it
      // can't go to an agent as if they had quoted it. One question looks at `budget` nodes, and for a fifth
      // of a second, at most.
      const treeOf = method(D, 'createTreeWalker'), valueOf = getter(HTMLInputElement.prototype, 'value');
      const areaValueOf = getter(HTMLTextAreaElement.prototype, 'value');
      let states = new Map(), budget = 0, until = 0;
      const begin = () => { states = new Map(); budget = 20000; until = performance.now() + 200; };
      const isSpent = () => { if (budget > 0 && performance.now() > until) budget = 0; return budget <= 0; };
      const top = { off: false, opacity: 1, clip: null, fixedClip: null, painted: false, block: null };
      const meet = (a, b) => !a ? b : !b ? a : [Math.max(a[0], b[0]), Math.max(a[1], b[1]), Math.min(a[2], b[2]), Math.min(a[3], b[3])];
      // (In a drawing the size is in its own units, which its viewBox may scale up.)
      const matrixOf = method(SVGGraphicsElement.prototype, 'getScreenCTM');
      const isTiny = (el, size) => {
        if (!(size < 3)) return false;
        const m = el instanceof SVGGraphicsElement ? matrixOf(el) : null;
        return !m || size * Math.hypot(m.c, m.d) < 3;
      };
      const stateFrom = (el, up) => {
        const s = getComputedStyle(el), r = box(el), tag = tagOf(el), opacity = up.opacity * (parseFloat(s.opacity) || 0);
        const cut = s.clipPath ?? 'none', old = s.clip ?? 'auto';
        const nothing = /^inset\((?:[5-9]\d|\d{3,})(?:\.\d+)?%|^(?:circle|ellipse)\(0(?:px|%)?[\s)]/.test(cut) || /^rect\((?:0px|1px)[, ]+(?:0px|1px)[, ]+(?:0px|1px)[, ]+(?:0px|1px)\)$/.test(old);
        // What is taken out of the flow is clipped by the positioned elements around it only.
        let clip = s.position === 'fixed' ? null : s.position === 'absolute' ? up.fixedClip : up.clip;
        const small = r.width < 8 || r.height < 8, flows = `${s.overflowX} ${s.overflowY}`;
        if (tag !== 'html' && tag !== 'body' && !/^inline$|^contents$/.test(s.display) && (/hidden|clip/.test(flows) || (small && /auto|scroll/.test(flows)))) {
          const x = s.overflowX !== 'visible', y = s.overflowY !== 'visible';
          clip = meet(clip, [x ? r.left : -Infinity, y ? r.top : -Infinity, x ? r.right : Infinity, y ? r.bottom : Infinity]);
        }
        const painted = up.painted || (s.webkitBackgroundClip ?? s.backgroundClip ?? '').includes('text');
        const ink = s.webkitTextFillColor ?? s.color, clear = !(el instanceof SVGElement) && !painted && /^rgba\(.*,\s*0(?:\.0\d*)?\)$/.test(ink);
        const off = up.off || s.display === 'none' || s.contentVisibility === 'hidden' || opacity < 0.1 || nothing;
        return { off, opacity, clip, fixedClip: s.position === 'static' ? up.fixedClip : clip, painted,
          mute: off || s.visibility !== 'visible' || clear || isTiny(el, parseFloat(s.fontSize)), block: /^inline|^contents|^ruby/.test(s.display) ? up.block ?? el : el };
      };
      const stateOf = (el) => {
        const chain = [];
        let at = el, state = top;
        for (; at; at = parentOf(at)) {
          const known = states.get(at);
          if (known) { state = known; break; }
          chain.push(at);
          // (Deeper than any real page: nothing can be said about it.)
          if (chain.length > 400) return { ...top, off: true, mute: true };
        }
        while (chain.length) { const one = chain.pop(); budget--; state = stateFrom(one, state); states.set(one, state); }
        return state;
      };
      const isSeen = (r, clip) => {
        if (r.width < 0.5 || r.height < 2) return false;
        if (r.bottom + scrollY <= 0 || (r.right + scrollX <= 0 && document.dir !== 'rtl')) return false;
        return !clip || (Math.min(r.right, clip[2]) - Math.max(r.left, clip[0]) >= Math.min(2, r.width) && Math.min(r.bottom, clip[3]) - Math.max(r.top, clip[1]) >= 2);
      };
      const inside = (r, clip) => !clip || (r.left >= clip[0] - 1 && r.top >= clip[1] - 1 && r.right <= clip[2] + 1 && r.bottom <= clip[3] + 1);
      /// The seen text in `within` (only what `range` holds, then also cut where a box cuts a text): its words, and the
      /// pieces of text nodes they are.
      const seen = (within, range, most) => {
        const pieces = [], part = newRange(document);
        let text = '', block = null;
        const walk = treeOf(document, within, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, (node) =>
          isSpent() || (typeOf(node) === 1 && stateOf(node).off) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
        const rectOf = (node, from, to) => { budget--; part.setStart(node, from); part.setEnd(node, to); return part.getBoundingClientRect(); };
        const add = (node, from, to, said) => { text += said; pieces.push([node, from, to]); };
        let node = within, began = false;
        if (range) { walk.currentNode = range.startContainer; node = range.startContainer; }
        for (; node && !isSpent() && text.length < most; node = walk.nextNode()) {
          budget--;
          if (range && !range.intersectsNode(node)) { if (began) break; continue; }
          began = true;
          if (typeOf(node) === 1) { if (tagOf(node) === 'br') text += ' '; continue; }
          const parent = typeOf(node) === 3 ? parentOf(node) : null;
          if (!parent) continue;
          const state = stateOf(parent);
          if (state.mute) continue;
          const data = textOf(node), from = range && node === range.startContainer ? range.startOffset : 0;
          const to = Math.min(range && node === range.endContainer ? range.endOffset : data.length, from + (most - text.length) * 4);
          if (from >= to) continue;
          if (state.block !== block) { text += ' '; block = state.block; }
          const said = data.slice(from, to);
          if (!/\S/.test(said)) { text += ' '; continue; }
          const whole = parent instanceof SVGElement ? box(parent) : rectOf(node, from, to);
          if (!isSeen(whole, state.clip)) continue;
          if (!range || parent instanceof SVGElement || inside(whole, state.clip)) { add(node, from, to, said); continue; }
          for (const word of said.matchAll(/\S+\s*/g)) {
            if (isSpent() || text.length >= most) break;
            const start = from + word.index;
            if (isSeen(rectOf(node, start, start + word[0].trimEnd().length), state.clip)) add(node, start, start + word[0].length, word[0]);
          }
        }
        return { text: line(text).slice(0, most), pieces };
      };
      const label = (el) => {
        const tag = tagOf(el);
        if (tag === 'img' || tag === 'select') return '';
        if (tag === 'input' || tag === 'textarea') {
          if (stateOf(el).mute) return '';
          const type = (attr(el, 'type') ?? '').toLowerCase();
          if (tag === 'input' && /^(button|submit|reset)$/.test(type)) return line(attr(el, 'value')).slice(0, 400);
          return (tag === 'input' ? valueOf(el) : areaValueOf(el)) ? '' : line(attr(el, 'placeholder')).slice(0, 400);
        }
        return seen(el, null, 400).text;
      };

      const kinds = { p: 'text', span: 'text', li: 'list item', dt: 'list item', dd: 'list item', td: 'table cell', th: 'table cell', table: 'table',
        input: 'field', textarea: 'field', select: 'field', label: 'label', legend: 'label', nav: 'menu', pre: 'code', code: 'code', blockquote: 'quote',
        img: 'picture', picture: 'picture', canvas: 'drawing', svg: 'drawing', video: 'video', section: 'section', article: 'section', main: 'section',
        header: 'section', footer: 'section', aside: 'section', div: 'section', figure: 'section', figcaption: 'text', html: 'page', body: 'page' };
      const what = (el) => {
        const tag = tagOf(el), role = attr(el, 'role');
        if (tag === 'button' || role === 'button' || (tag === 'input' && /^(button|submit|reset)$/.test(attr(el, 'type') ?? ''))) return 'button';
        if (tag === 'a') return /(^|[\s_-])(btn|button|cta)([\s_-]|$)/i.test(attr(el, 'class') ?? '') ? 'button' : 'link';
        if (/^h[1-6]$/.test(tag) || role === 'heading') return 'heading';
        if (tag !== 'svg' && el instanceof SVGElement) return 'shape';
        return kinds[tag] ?? 'element';
      };

      const inline = new Set(['span', 'b', 'strong', 'i', 'em', 'small', 'code', 'mark', 'sup', 'sub', 'u', 's', 'br', 'time', 'abbr', 'kbd', 'q', 'del', 'ins']);
      /// The element a person means: the button, link or heading around the words, the paragraph around a bold word, a diagram's node.
      const meant = (el) => {
        if (!el) return root(document);
        const svg = closest(el, 'svg');
        if (svg) {
          const whole = box(svg);
          // (Mermaid's shape with its words, not only the words.)
          const shape = closest(el, 'g.node');
          // (The area first: reading the words of a whole map on every movement is slow.)
          const isNamed = (g, most) => {
            const r = box(g);
            if (r.width * r.height >= whole.width * whole.height * most) return false;
            const said = label(g);
            return !!said && said.length <= 160;
          };
          if (shape && holds(svg, shape) && isNamed(shape, 0.8)) return shape;
          for (let at = el; at && at !== svg; at = parentOf(at)) {
            if (tagOf(at) === 'g' && isNamed(at, 0.5)) return at;
          }
          return closest(svg, 'button,a[href],[role=button]') ?? svg;
        }
        const named = closest(el, 'button,a[href],[role=button],summary,h1,h2,h3,h4,h5,h6,label');
        if (named) return named;
        return (inline.has(tagOf(el)) && closest(el, 'p,li,td,th,dt,dd,figcaption,blockquote,pre')) || el;
      };

      /// Short names only, "btn-primary": a class can't be a sentence in the message (`ArtifactCommentAnchor.isShort`).
      const short = /^[A-Za-z][A-Za-z0-9]*([_-]+[A-Za-z0-9]+)?$/, safe = { test: (name) => name.length <= 20 && short.test(name) };
      const name = (el) => {
        const tag = tagOf(el);
        if (!/^[A-Za-z][A-Za-z0-9-]{0,30}$/.test(tag) || tag === 'html' || tag === 'body') return { selector: '', nth: 0 };
        const id = attr(el, 'id') ?? '';
        // (Mermaid's ids change each time a diagram is drawn.)
        if (safe.test(id) && !id.startsWith('aere-') && !closest(el, 'svg')) {
          const found = all(document, `${tag}#${id}`);
          if (found.length === 1 && found[0] === el) return { selector: `${tag}#${id}`, nth: 0 };
        }
        const classes = (attr(el, 'class') ?? '').split(/\s+/).filter((c) => safe.test(c)).slice(0, 2);
        const selector = [tag, ...classes].join('.');
        const found = [...all(document, selector)];
        return { selector, nth: found.length > 1 ? found.indexOf(el) + 1 : 0 };
      };
      const hasTwin = (el, said) => {
        if (!said) return false;
        let seen = 0;
        for (const other of all(document, tagOf(el))) {
          if (++seen > 500) break;
          if (!holds(other, el) && !holds(el, other) && label(other) === said) return true;
        }
        return false;
      };

      // Pinch zoom (docs and pictures): the view shows `visualViewport` of the page.
      const lens = () => { const v = visualViewport; return { x: v?.offsetLeft ?? 0, y: v?.offsetTop ?? 0, s: v?.scale || 1 }; };
      const toPage = (x, y) => { const l = lens(); return [l.x + x / l.s, l.y + y / l.s]; };
      const toView = (r) => { const l = lens(); return [(r.left - l.x) * l.s, (r.top - l.y) * l.s, r.width * l.s, r.height * l.s]; };
      const part = (n, of) => of > 0 ? Math.min(1, Math.max(0, n / of)) : 0;

      const at = (x, y, full) => {
        const [px, py] = toPage(x, y);
        const hit = fromPoint(document, px, py);
        begin();  // (what WebKit takes to find it doesn't count)
        const el = meant(hit), kind = what(el), page = kind === 'page', r = box(el);
        const isSpot = page || ['picture', 'drawing', 'video'].includes(kind);
        if (!full) return { view: page ? null : toView(r) };
        const said = page ? '' : label(el);
        const spot = page ? [part(px + scrollX, wide(root(document))), part(py + scrollY, tall(root(document)))]
          : isSpot ? [part(px - r.left, r.width), part(py - r.top, r.height)] : null;
        return { ...name(el), what: kind, text: kind === 'drawing' ? '' : said.slice(0, 400), alike: !page && hasTwin(el, said), spot,
          rect: [r.left + scrollX, r.top + scrollY, r.width, r.height], view: spot ? [x, y, 0, 0] : toView(r) };
      };

      const between = (x, y, toX, toY, full) => {
        const a = caretAt(document, ...toPage(x, y)), b = caretAt(document, ...toPage(toX, toY));
        if (!a || !b) return null;
        begin();
        const range = newRange(document);
        range.setStart(a.startContainer, a.startOffset); range.setEnd(b.startContainer, b.startOffset);
        if (range.collapsed) { range.setStart(b.startContainer, b.startOffset); range.setEnd(a.startContainer, a.startOffset); }
        let around = range.commonAncestorContainer;
        if (typeOf(around) !== 1) around = parentOf(around);
        if (!around) return null;
        const said = seen(around, range, full ? 1600 : 40).text;
        if (!said) return null;
        const lines = [...range.getClientRects()].slice(0, 60).map(toView);
        if (!full) return { lines };
        const el = meant(around);
        const r = range.getBoundingClientRect();
        return { ...name(el), what: what(el), text: said.slice(0, 1600), quoted: true, alike: false, spot: null, lines,
          rect: [r.left + scrollX, r.top + scrollY, r.width, r.height], view: toView(r) };
      };

      // Where the pins are now.
      let pins = [], last = '', timer = 0, asked = false, stamp = 0, told = 0;
      const sameText = (pin, el) => {
        const want = key(pin.text);
        if (!want) return true;
        if (pin.quoted) return key(seen(el, null, 20000).text).includes(want);
        const have = key(label(el));
        return pin.text.endsWith('…') ? have.startsWith(want) : have === want;
      };
      /// The selected words again, in `el`.
      const quote = (el, want) => {
        const places = [];
        let text = '';
        for (const [node, start, end] of seen(el, null, 20000).pieces) {
          const data = textOf(node);
          for (let i = start; i < end; i++) { const k = key(data[i]); for (const c of k) { text += c; places.push([node, i]); } }
        }
        const from = text.indexOf(want);
        if (from < 0 || !want) return null;
        const range = newRange(document), [a, i] = places[from], [b, j] = places[from + want.length - 1];
        range.setStart(a, i); range.setEnd(b, j + 1);
        return range;
      };
      const find = (pin) => {
        if (!pin.selector) return { el: root(document) };
        const list = [...all(document, pin.selector)].slice(0, 1000), want = list[(pin.nth || 1) - 1];
        const isSpot = !!pin.spot;
        let el = null;
        if (isSpot || !key(pin.text)) el = want ?? null;
        else if (want && sameText(pin, want)) el = want;
        else el = list.find((e) => sameText(pin, e)) ?? (list.length === 1 && !pin.nth ? list[0] : null);
        return el && { el, range: pin.quoted ? quote(el, key(pin.text)) : null };
      };
      const place = (pin, now) => {
        if (!pin.found || !connected(pin.found.el) || (pin.found.range && pin.found.range.collapsed)) {
          // (Looking reads the page's text: less and less often for what isn't there.)
          if (pin.looked && now - pin.looked < Math.min(16000, 1000 * 2 ** (pin.misses ?? 0))) return null;
          pin.looked = now;
          pin.found = find(pin);
          if (!pin.found) { pin.misses = Math.min(4, (pin.misses ?? -1) + 1); return null; }
          pin.misses = undefined;
        }
        const { el, range } = pin.found;
        if (!pin.selector) {
          const l = lens(), [fx, fy] = pin.spot ?? [0, 0];
          return [(fx * wide(el) - scrollX - l.x) * l.s, (fy * tall(el) - scrollY - l.y) * l.s, 0, 0];
        }
        const r = range ? range.getBoundingClientRect() : box(el);
        if (r.width === 0 && r.height === 0) return null;
        const v = toView(r);
        return pin.spot ? [v[0] + v[2] * pin.spot[0], v[1] + v[3] * pin.spot[1], 0, 0] : v;
      };
      const places = () => { begin(); const now = performance.now(); return pins.map((pin) => place(pin, now)); };
      const report = () => {
        asked = false;
        told = performance.now();
        const list = places(), said = JSON.stringify(list);
        if (said !== last) { last = said; webkit.messageHandlers.aereComments.postMessage([stamp, ...list]); }
      };
      // (At most 30 times a second, whatever events the page makes.)
      const soon = () => {
        if (!pins.length || asked) return;
        asked = true;
        setTimeout(() => requestAnimationFrame(report), Math.max(0, 20 - (performance.now() - told)));
      };
      addEventListener('scroll', soon, true);
      addEventListener('resize', soon, true);
      visualViewport?.addEventListener('scroll', soon);
      visualViewport?.addEventListener('resize', soon);
      const watch = (list, round) => {
        pins = list.slice(0, 120);
        stamp = round;
        clearInterval(timer);
        // What no event tells: pictures that load, things the page moves or removes. (Not by animation frame: a covered
        // window has none.)
        if (pins.length) timer = setInterval(report, 400);
        const found = places();
        last = JSON.stringify(found);
        return found;
      };
      const reveal = (pin) => { begin(); const found = find(pin); if (found && pin.selector) into(found.el, { block: 'center', behavior: 'smooth' }); return !!found; };

      globalThis.aereComments = { at, between, watch, reveal };
    })();
    """#
}

extension ArtifactCommentAnchor {
    /// What the script needs to find it again.
    var forPage: [String: Any] {
        ["selector": selector, "text": text, "nth": nth, "quoted": quoted, "spot": spot as Any? ?? NSNull()]
    }
}
