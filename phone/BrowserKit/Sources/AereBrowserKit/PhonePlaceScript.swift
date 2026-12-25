//
//  PhonePlaceScript.swift
//  AereBrowserKit
//
//  (iPhone browser) An iPhone Duo is unfolded, or an iPhone turned: the same text takes fewer lines, and as many points from the top is another part of it.
//  WebKit leaves the page there. This script knows which line stood near the top of the screen and puts that one back. It never says anything to the app.
//

import Foundation

public enum PhonePlaceScript {
    /// The body of a function that returns once the page is laid out for one of `widths` and drawn. (What can be seen of a page, times how far it is
    /// zoomed in, is as wide as its view, also for a page made for one width.)
    public static let laidOut = #"""
    const end = performance.now() + 1000, view = window.visualViewport, frame = () => new Promise(done => requestAnimationFrame(done));
    while (view && performance.now() < end && !widths.some(width => Math.abs(view.width * view.scale - width) < 3)) await frame();
    // What the page's own scripts do about its new size is in the first picture of it too.
    window.aereSize?.settle();
    await frame();
    await frame();
    """#

    /// The app calls `aerePlace.turned()` when the page got another width, also for pages made for one width, which are only drawn larger then. `aerePlace.stop()`: the person went elsewhere without touching the page.
    public static let source = #"""
    (() => {
      if (typeof window.aerePlace?.turned === "function") return;
      /** The line that is read: `{ node, offset, top }`, or a picture and how far down in it: `{ node, part, top }`. Null: the page's beginning. */
      let kept = null;
      /** It is from before the page got another width. So it stays until the person goes on: folded back, the page is exactly where it was. */
      let isOld = false;
      let width = 0, turnedAt = -Infinity, isTouched = false, timer = 0, puts = [], left = 0;

      const pageWidth = () => document.documentElement?.clientWidth ?? 0;

      /** Headers that stay on the screen say nothing about the place, and neither does what scrolls by itself. */
      function stays(element) {
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = each.parentElement) {
          if (["fixed", "sticky"].includes(getComputedStyle(each).position) || each.scrollTop > 0) return true;
        }
        return false;
      }
      function lineAt(node, offset) {
        const range = document.createRange();
        range.setStart(node, offset);
        range.setEnd(node, offset + 1);
        return [...range.getClientRects()].find(box => box.height > 0) ?? null;
      }
      function find() {
        if (window.scrollY <= 2) return null;
        let picture = null;
        for (let part = 0.12; part < 0.7; part += 0.05) for (const side of [0.5, 0.2, 0.8]) {
          const x = pageWidth() * side, y = innerHeight * part, element = document.elementFromPoint(x, y);
          if (!element || element === document.body || element === document.documentElement || stays(element)) continue;
          const caret = document.caretRangeFromPoint?.(x, y), node = caret?.startContainer;
          if (node?.nodeType === Node.TEXT_NODE && element.contains(node)) {
            // (A space at the end of a line has no place of its own.)
            const next = node.data.slice(caret.startOffset).search(/\S/), offset = next < 0 ? node.data.trimEnd().length - 1 : caret.startOffset + next;
            const box = offset >= 0 ? lineAt(node, offset) : null;
            // (The nearest text can be far away.)
            if (box && box.top < y + 40 && box.bottom > y - 40) return { node, offset, top: box.top };
          }
          const box = element.getBoundingClientRect();
          if (!picture && box.height > 0 && box.height < innerHeight * 2) picture = { node: element, part: (y - box.top) / box.height, top: y };
        }
        return picture;
      }
      /** Where it is now. Null: the page has put it away. */
      function place() {
        if (!kept?.node.isConnected) return null;
        if (kept.part === undefined) return kept.offset < kept.node.length ? lineAt(kept.node, kept.offset)?.top ?? null : null;
        const box = kept.node.getBoundingClientRect();
        return box.height > 0 ? box.top + kept.part * box.height : null;
      }
      function put() {
        if (isTouched) return;
        const now = place();
        // (A screen that got lower has it higher up.)
        const way = now === null ? 0 : now - Math.min(kept.top, innerHeight * 0.6);
        if (Math.abs(way) > 1) window.scrollBy({ top: way, behavior: "instant" });
        left = window.scrollY;
      }
      function turned() {
        width = pageWidth();
        turnedAt = performance.now();
        isTouched = false;
        isOld = true;
        clearTimeout(timer);
        timer = 0;
        puts.forEach(clearTimeout);
        put();
        // Pictures and headers find their new size a little later.
        puts = [50, 200, 500, 1000].map(delay => setTimeout(put, delay));
        // Something else than the finger moved the page meanwhile (VoiceOver, a press on the clock): that is the place now.
        puts.push(setTimeout(() => { if (!isTouched && Math.abs(window.scrollY - left) > 2) keepSoon(); }, 1500));
      }
      function keepSoon() {
        // (Also while the page still rolls: folded then, it is a moment behind, not back where the finger began.)
        if (!timer) timer = setTimeout(() => {
          timer = 0;
          // (Folded in between, and nobody has said so yet: what is near the top now is already another line.)
          if (pageWidth() !== width) return turned();
          kept = find();
          isOld = false;
        }, 100);
      }

      window.aerePlace = { turned, stop: () => { isTouched = true; } };
      addEventListener("resize", () => {
        // (Not when only the bar or the keyboard came: the width is the same.)
        if (pageWidth() !== width) turned();
      });
      addEventListener("scroll", () => {
        // Right after it was folded, the page moves by itself.
        if (isTouched || performance.now() - turnedAt > 1500) keepSoon();
      }, { passive: true });
      for (const name of ["touchstart", "touchmove", "wheel", "keydown"]) addEventListener(name, event => { if (event.isTrusted) isTouched = true; }, { capture: true, passive: true });
      // Back to a page that was only put aside: the phone may have been folded since.
      addEventListener("pageshow", event => { if (event.persisted && pageWidth() !== width) turned(); });
      function begin() {
        width = pageWidth();
        // Something above the line came late and pushed it down.
        new ResizeObserver(() => { if (!isOld) keepSoon(); }).observe(document.documentElement);
      }
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", begin); else begin();
    })();
    """#
}
