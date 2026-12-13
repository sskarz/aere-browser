//
//  CaptureSnap.swift
//  Aere Browser
//
//  (Capture snapping) While the region picker is up, the part of the page under the pointer is found and outlined, so
//  one click captures a whole part of the page (a picture, a card, a code block, a post, a table) fitted to its edges,
//  with no dragging. Dragging still picks any rectangle.
//
//  How a part is chosen (in Aere's script world, so the page can't see or change it):
//  1. The element under the point (`elementFromPoint`, through open shadow roots; an SVG's inner shapes count as
//     the whole SVG; an iframe is one part, its inside is never read).
//  2. Walking up from it, every element that looks like a part on its own is kept: media (img, picture, video,
//     canvas, svg, iframe, embed, object), blocks with a meaning (article, section, aside, nav, header, footer,
//     figure, table, pre, blockquote, li, form, p, h1–h6, lists, details, fieldset, dialog, button, main) or a
//     role saying so, and any block that draws a box of its own (a background colour or image, a border, a shadow).
//     Inline text (a span, a link inside a sentence) is never a part. Hidden, transparent and tiny elements
//     (under `minimumSide` CSS px on a side once clipped) are skipped, and an element whose box is the same as the
//     one below it (a wrapper) adds nothing.
//  3. Walking stops at the first element that covers most of the viewport (`maximumViewportShare`; media excepted),
//     at `<body>`, and after `maximumLevels` parts. The innermost part is outlined first; ↑ / ↓ grow and shrink it.
//  4. With nothing found that way, the innermost visible block of a fair size is used; with not even that, nothing
//     is outlined and a click keeps picking.
//
//  Each part's box is clipped by its scrolling / clipping ancestors (what can be seen of it) and reported twice: as it
//  is in the viewport (may reach past its edges), and clipped to the viewport. A part that is all on screen (or is fixed
//  / sticky to the screen) is captured from the screen as it is; a part that runs past the viewport is drawn whole
//  from WebKit's page PDF, like the whole-page capture, without scrolling the page.
//

import AppKit
import Foundation
import WebKit

/// A part of the page the picker can snap to. Rectangles are in web view points with a top-left origin.
struct CaptureSnap: Equatable {
    /// The part's box in the viewport (clipped by the elements that clip it, not by the viewport: it can reach past it).
    var frame: CGRect
    /// The part of `frame` inside the viewport.
    var visible: CGRect
    /// How far the page was scrolled when it was measured.
    var scroll: CGPoint
    /// Fixed or sticky to the screen: always captured as it is on screen.
    var isPinned: Bool
    /// What the part is ("img", "article", "div", …; "page", "sidebar", "window", … for the window's own parts) for
    /// accessibility and tests.
    var label: String
    /// A part of the browser window itself (the sidebar, the toolbar, the page as shown, the whole window), not of the
    /// page: `frame` is still relative to the page's top-left, and it is captured from the window as it is on screen.
    var isWindow = false

    /// The part's box in the page (for WebKit's page PDF).
    var documentRect: CGRect { frame.offsetBy(dx: scroll.x, dy: scroll.y) }

    /// Whether all of it is on screen (so a snapshot of the screen holds all of it).
    var isWhollyVisible: Bool {
        abs(frame.minX - visible.minX) < 1 && abs(frame.minY - visible.minY) < 1
            && abs(frame.width - visible.width) < 1 && abs(frame.height - visible.height) < 1
    }
}

/// What the picker found at a point: the parts around it, innermost first.
struct CaptureSnapChain: Equatable {
    var parts: [CaptureSnap]
    /// Nothing is outlined at first (bare page under the pointer), though ↑ still reaches the parts (the page as shown,
    /// the whole window).
    var startsBare = false
    static let empty = CaptureSnapChain(parts: [])
}

nonisolated enum CaptureSnapRules {
    /// A part is at least this many CSS px on each side (once clipped).
    static let minimumSide = 12
    /// A part covering more of the viewport than this is the page itself, not a part of it (media excepted).
    static let maximumViewportShare = 0.9
    /// At most this many parts, innermost first.
    static let maximumLevels = 10
    /// The longest the picker waits for the page to say what is under the pointer (then: nothing).
    static let answerTimeout: TimeInterval = 0.5

    /// How far (CSS px) from the pointer a part may be and still be outlined: the pointer needn't be pixel-perfect.
    static let tolerance = 14
    /// A "meaningful" part (media, a control, a heading or text block, a card) covers less than this share of the
    /// viewport; bigger boxes are layout, and a meaningful part near the pointer inside them is preferred.
    static let meaningfulViewportShare = 0.35

    /// Finds the parts at (x, y) CSS px. Returns `{ s: [scrollX, scrollY], p: [[fx, fy, fw, fh, vx, vy, vw, vh,
    /// pinned, label], …] }` in CSS px.
    static let script = """
    const MEDIA = new Set(['IMG','PICTURE','VIDEO','CANVAS','SVG','IFRAME','EMBED','OBJECT']);
    const BLOCKS = new Set(['ARTICLE','SECTION','ASIDE','NAV','HEADER','FOOTER','FIGURE','TABLE','PRE','BLOCKQUOTE',
      'LI','FORM','P','H1','H2','H3','H4','H5','H6','UL','OL','DL','DETAILS','FIELDSET','DIALOG','BUTTON','MAIN',
      'A','LABEL','INPUT','SELECT','TEXTAREA','FIGCAPTION','SUMMARY','DT','DD']);
    const ROLES = new Set(['article','region','dialog','figure','listitem','img','table','grid','banner','navigation',
      'complementary','contentinfo','main','form','search','button','tabpanel','alertdialog','link','heading','tab',
      'menuitem','option','checkbox','radio','switch']);
    // Parts someone means to pick: media, controls, headings and text blocks, cards. Layout boxes are not.
    const MEANT = new Set(['FIGURE','TABLE','PRE','BLOCKQUOTE','LI','P','H1','H2','H3','H4','H5','H6','BUTTON','A',
      'LABEL','INPUT','SELECT','TEXTAREA','FIGCAPTION','SUMMARY','DT','DD']);
    const MEANT_ROLES = new Set(['figure','listitem','img','button','link','heading','tab','menuitem','option','checkbox',
      'radio','switch','article']);
    const CONTROLS = new Set(['BUTTON','INPUT','SELECT','TEXTAREA','A','LABEL']);
    // Picked as a whole even when something meaningful sits inside (a button's icon, a link in a paragraph).
    const ATOMIC = new Set(['P','H1','H2','H3','H4','H5','H6','PRE','BLOCKQUOTE','FIGCAPTION','DT','DD','SUMMARY']);
    const ATOMIC_ROLES = new Set(['button','link','heading','tab','menuitem','option','checkbox','radio','switch']);
    const vw = window.innerWidth, vh = window.innerHeight;
    const out = { s: [window.scrollX, window.scrollY], p: [] };
    if (!(vw > 0 && vh > 0) || !document.elementFromPoint) return out;
    const tag = (e) => (e.tagName || '').toUpperCase();
    const parentOf = (e) => {
      if (e.parentElement) return e.parentElement;
      const root = e.getRootNode && e.getRootNode();
      return root && root.host ? root.host : null;
    };
    const hitAt = (px, py) => {
      if (px < 0 || py < 0 || px >= vw || py >= vh) return null;
      let hit = document.elementFromPoint(px, py);
      for (let i = 0; hit && hit.shadowRoot && i < 32; i++) {
        const inner = hit.shadowRoot.elementFromPoint(px, py);
        if (!inner || inner === hit) break;
        hit = inner;
      }
      // An SVG's shapes are the SVG.
      if (hit && hit.ownerSVGElement) { let svg = hit.ownerSVGElement; while (svg.ownerSVGElement) svg = svg.ownerSVGElement; hit = svg; }
      return hit;
    };
    const alpha = (color) => {
      // rgb()/rgba() with commas, and any colour function with "/ alpha" (color(), oklch(), lab(), …).
      if (!color || color === 'transparent') return 0;
      const m = color.match(/^[a-z-]+\\(([^)]*)\\)$/i);
      if (!m) return 1;
      const body = m[1];
      const slash = body.lastIndexOf('/');
      let a = null;
      if (slash >= 0) a = body.slice(slash + 1).trim();
      else if (/^rgba?$/i.test(color.slice(0, color.indexOf('(')))) {
        const parts = body.split(',');
        if (parts.length === 4) a = parts[3].trim();
      }
      if (a === null) return 1;
      const v = a.endsWith('%') ? parseFloat(a) / 100 : parseFloat(a);
      return isFinite(v) ? v : 1;
    };
    const drawsBox = (cs) => {
      if (alpha(cs.backgroundColor) > 0.05 || cs.backgroundImage !== 'none') return true;
      if (cs.boxShadow && cs.boxShadow !== 'none') return true;
      for (const side of ['Top','Right','Bottom','Left']) {
        if (parseFloat(cs['border' + side + 'Width']) > 0 && cs['border' + side + 'Style'] !== 'none'
            && alpha(cs['border' + side + 'Color']) > 0.05) return true;
      }
      return false;
    };
    // A block holding words of its own (a <div> of text with no <p>) is a text block.
    const ownText = (e) => {
      for (let n = e.firstChild, i = 0; n && i < 64; n = n.nextSibling, i++) {
        if (n.nodeType === 3 && n.textContent.trim()) return true;
      }
      return false;
    };
    // One style lookup per element per question (the clip walk and the nearby search revisit elements).
    const styles = new Map();
    const styleOf = (e) => { let cs = styles.get(e); if (!cs) { cs = getComputedStyle(e); styles.set(e, cs); } return cs; };
    const isInline = (cs) => cs.display === 'inline' || cs.display === 'contents' || cs.display === 'none';
    const clipOf = (e) => {
      // What can be seen of e: its box cut by every ancestor that clips its overflow.
      let r = e.getBoundingClientRect();
      let left = r.left, top = r.top, right = r.right, bottom = r.bottom, pinned = false;
      for (let a = e; a && a !== document.documentElement; a = parentOf(a)) {
        const cs = styleOf(a);
        if (cs.position === 'fixed' || cs.position === 'sticky') pinned = true;
        if (a !== e && (cs.overflowX !== 'visible' || cs.overflowY !== 'visible') && a !== document.body) {
          const c = a.getBoundingClientRect();
          if (cs.overflowX !== 'visible') { left = Math.max(left, c.left); right = Math.min(right, c.right); }
          if (cs.overflowY !== 'visible') { top = Math.max(top, c.top); bottom = Math.min(bottom, c.bottom); }
        }
      }
      return { left, top, right, bottom, pinned };
    };
    // The parts from `start` outwards: { box, el, meant } innermost first, and a fallback block when none is a part.
    const chainFrom = (start, limit) => {
      const found = [];
      let fallback = null, last = null;
      for (let e = start; e && e !== document.body && e !== document.documentElement; e = parentOf(e)) {
        const cs = styleOf(e);
        if (cs.visibility === 'hidden' || parseFloat(cs.opacity) < 0.05) continue;
        const name = tag(e);
        const media = MEDIA.has(name);
        if (isInline(cs) && !media) continue;
        const c = clipOf(e);
        const vl = Math.max(0, c.left), vt = Math.max(0, c.top), vr = Math.min(vw, c.right), vb = Math.min(vh, c.bottom);
        const w = vr - vl, h = vb - vt;
        if (w < \(minimumSide) || h < \(minimumSide)) continue;
        if (!media && w * h > \(maximumViewportShare) * vw * vh) break;
        const role = (e.getAttribute && e.getAttribute('role')) || '';
        const boxed = drawsBox(cs), text = ownText(e);
        const part = media || BLOCKS.has(name) || ROLES.has(role) || boxed || text;
        const box = [c.left, c.top, c.right - c.left, c.bottom - c.top, vl, vt, w, h, c.pinned, name.toLowerCase()];
        if (!part) {
          if (!fallback && w >= 40 && h >= 20) fallback = { box, el: e, meant: false, atomic: false };
          continue;
        }
        // A wrapper with the same box as the part inside it adds nothing.
        if (last && Math.abs(last[0] - box[0]) < 2 && Math.abs(last[1] - box[1]) < 2
            && Math.abs(last[2] - box[2]) < 2 && Math.abs(last[3] - box[3]) < 2) continue;
        const small = w * h < \(meaningfulViewportShare) * vw * vh;
        const tiny = w < 24 && h < 24 && !media && !CONTROLS.has(name);
        const meant = !tiny && (media || CONTROLS.has(name) || (small && (MEANT.has(name) || MEANT_ROLES.has(role) || boxed || text)));
        const atomic = media || CONTROLS.has(name) || ATOMIC.has(name) || ATOMIC_ROLES.has(role);
        found.push({ box, el: e, meant, atomic });
        last = box;
        if (found.length >= limit) break;
      }
      return { found, fallback };
    };
    // How far (x, y) is from a part's visible box (0 inside it).
    const distance = (box) => {
      const dx = Math.max(box[4] - x, 0, x - (box[4] + box[6]));
      const dy = Math.max(box[5] - y, 0, y - (box[5] + box[7]));
      return Math.hypot(dx, dy);
    };
    const exact = chainFrom(hitAt(x, y), \(maximumLevels));
    const inner = exact.found.length ? exact.found[0] : exact.fallback;
    // Whether `el` is inside `box` (through shadow roots).
    const within = (el, box) => { for (let e = el; e; e = parentOf(e)) { if (e === box) return true; } return false; };
    // Forgiving: a meaningful part near the pointer (within `tolerance`) inside what is under it (or anywhere, over
    // bare page) is outlined instead, so a pointer just past an image, a button or a paragraph (in a card's padding,
    // a gap between list items, the margin beside a picture) still finds it. Exactly on a part picked as a whole (a
    // picture, a control, a paragraph, a heading), that part wins.
    let near = null;
    if (!inner || !inner.atomic) {
      const T = \(tolerance);
      const seen = new Set();
      for (const r of [T / 2, T]) {
        for (let k = 0; k < 8; k++) {
          const a = k * Math.PI / 4;
          const h = hitAt(x + Math.cos(a) * r, y + Math.sin(a) * r);
          if (!h || seen.has(h)) continue;
          seen.add(h);
          const c = chainFrom(h, 4).found.find((p) => p.meant);
          if (!c || c.el === (inner && inner.el)) continue;
          if (inner && !within(c.el, inner.el)) continue;
          const d = distance(c.box);
          if (d > T) continue;
          const area = c.box[6] * c.box[7];
          if (!near || d < near.d - 0.5 || (Math.abs(d - near.d) <= 0.5 && area < near.area)) near = { el: c.el, d, area };
        }
      }
    }
    const chosen = near ? chainFrom(near.el, \(maximumLevels)) : exact;
    const candidates = chosen.found.map((p) => p.box);
    if (!candidates.length && chosen.fallback) candidates.push(chosen.fallback.box);
    out.p = candidates;
    return out;
    """
}

extension WebKitTab {
    /// The parts of the page at `point` (web view points, top-left origin), innermost first. Empty when there are
    /// none or the script couldn't run.
    func captureSnapChain(at point: CGPoint) async -> CaptureSnapChain {
        // A pinch-magnified page is panned in ways the page's own coordinates don't show: no snapping there (a drag
        // still works).
        guard let webView, captureProblem == nil, abs(webView.magnification - 1) < 0.001 else { return .empty }
        let scale = max(0.1, Double(webView.pageZoom))
        let arguments: [String: Any] = ["x": Double(point.x) / scale, "y": Double(point.y) / scale]
        // A page busy in its own script may not answer for a long time: the picker never waits on it for long.
        let value: Any? = await withCheckedContinuation { continuation in
            let once = SnapAnswer(continuation)
            webView.callAsyncJavaScript(CaptureSnapRules.script, arguments: arguments, in: nil, in: AerePageScript.world) { result in
                once.resume(try? result.get())
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(CaptureSnapRules.answerTimeout * 1_000_000_000))
                once.resume(nil)
            }
        }
        return Self.snapChain(from: value, scale: scale)
    }

    /// Reads the script's answer (CSS px) as web view points. Anything malformed is dropped.
    static func snapChain(from value: Any?, scale: Double) -> CaptureSnapChain {
        guard let object = value as? [String: Any], let parts = object["p"] as? [[Any]] else { return .empty }
        let scrollValues = (object["s"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        let scroll = scrollValues.count == 2 ? CGPoint(x: scrollValues[0] * scale, y: scrollValues[1] * scale) : .zero
        func number(_ any: Any) -> Double? {
            guard let value = (any as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return value
        }
        var result: [CaptureSnap] = []
        for part in parts.prefix(CaptureSnapRules.maximumLevels) where part.count >= 10 {
            let numbers = part.prefix(8).compactMap(number)
            guard numbers.count == 8 else { continue }
            let frame = CGRect(x: numbers[0] * scale, y: numbers[1] * scale, width: numbers[2] * scale, height: numbers[3] * scale)
            let visible = CGRect(x: numbers[4] * scale, y: numbers[5] * scale, width: numbers[6] * scale, height: numbers[7] * scale)
            guard frame.width > 0, frame.height > 0, visible.width > 0, visible.height > 0 else { continue }
            let pinned = (part[8] as? Bool) ?? ((part[8] as? NSNumber)?.boolValue ?? false)
            let label = String(((part[9] as? String) ?? "element").prefix(32))
            result.append(CaptureSnap(frame: frame, visible: visible, scroll: scroll, isPinned: pinned, label: label))
        }
        return CaptureSnapChain(parts: result)
    }

    /// A picture of the part: from the screen when all of it is there (or it is pinned to the screen), else drawn whole
    /// from WebKit's page PDF (cut at the capture limits, and the cut is reported).
    func captureSnap(_ snap: CaptureSnap, token: String?) async throws -> PageCaptureResult {
        if snap.isPinned || snap.isWhollyVisible {
            return PageCaptureResult(rendered: try await captureRegion(snap.visible.integral, token: token), cutNote: nil)
        }
        if let problem = captureProblem { throw problem }
        guard webView != nil else { throw CaptureError.noPage }
        var area = snap.documentRect
        // Never above or left of the page.
        area = CGRect(x: max(0, area.minX), y: max(0, area.minY), width: area.maxX - max(0, area.minX),
                      height: area.maxY - max(0, area.minY)).integral
        guard area.width >= CaptureImage.minimumRegion, area.height >= CaptureImage.minimumRegion else {
            throw CaptureError.tooSmall
        }
        let allowed = min(CaptureImage.maxPageHeight, (CaptureImage.pixelBudget / max(1, area.width)).rounded(.down))
        var cutNote: String?
        if area.height > allowed + 0.5 {
            cutNote = CaptureImage.cutNote(subject: "That part", captured: allowed, total: area.height,
                                           screen: webView?.bounds.height ?? allowed)
            area.size.height = allowed
        }
        return PageCaptureResult(rendered: try await capturePDFArea(area, token: token), cutNote: cutNote)
    }
}

/// Resumes a snap question's continuation once: with the page's answer or, after the timeout, with nothing.
@MainActor
private final class SnapAnswer {
    private var continuation: CheckedContinuation<Any?, Never>?
    init(_ continuation: CheckedContinuation<Any?, Never>) { self.continuation = continuation }
    func resume(_ value: Any?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
