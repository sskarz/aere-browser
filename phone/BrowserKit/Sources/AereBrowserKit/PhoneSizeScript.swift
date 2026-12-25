//
//  PhoneSizeScript.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) Old sites give their parts a size in points when `resize` comes. Outside Safari WebKit says it too early, while the
//  page's new width still goes with its old zoom (bugs.webkit.org 170595 and 267545), and nothing once it is right. A page made for computers then
//  hears 667 instead of 980, or 1440, and a part that got 1440 keeps the page that wide for good.
//  So this script keeps a `resize` with such numbers from the page, and all those on the way while the width still moves (a phone that is being
//  folded), waits until the size stands still, and says it then.
//

import Foundation

public enum PhoneSizeScript {
    /// The app calls `aereSize.watch()` when the page got another size, and `aereSize.settle()` when it knows that this is the size and is about to
    /// show the page: what is left to say is said at once then.
    public static let source = #"""
    (() => {
      if (typeof window.aereSize?.watch === "function") return;
      /** How long after something moved the size may still change. */
      const patience = 1500;
      /** So long without another width, and it is the one that stays. (Near the end of a fold the same one comes for two or three frames.) */
      const calm = 100;
      /** `told`: the size the page knows. `isOwed`: a `resize` was kept from it. */
      let told = null, isOwed = false, isOurs = false, last = null, still = 0, until = 0, frame = 0, timer = 0, left = 0;
      let width = outerWidth, movedAt = -Infinity, pinchedUntil = 0;
      /** The width changed while the page was still coming (`first`: what it began with), and what came of that hasn't been looked at. */
      let first = outerWidth, isUnsure = false, isMending = false;

      const root = () => document.documentElement;
      // (In an old page without a doctype the root is as high as all of the page, and the body as the screen.)
      const now = () => ({ inner: [innerWidth, innerHeight], client: [root()?.clientWidth ?? 0, (document.compatMode === "BackCompat" ? document.body : root())?.clientHeight ?? 0] });
      const isSame = (a, b) => a.every((each, index) => Math.abs(each - b[index]) < 1);
      function isNews() {
        if (told === null) return isOwed;
        const size = now();
        // (Something in the page is wider than it, and WebKit shows all of it: that is the page's own doing. Told, it could grow each time.)
        return !isSame(size.client, told.client) || (size.inner[0] <= size.client[0] + 1 && !isSame(size.inner, told.inner));
      }
      /** What is seen of a page, times how far it is zoomed in, is as wide as its view, or a little less where a camera is at its side. Then its numbers belong together. */
      function isTrue() {
        const view = window.visualViewport, seen = view ? view.width * view.scale : outerWidth;
        return !outerWidth || (seen < outerWidth + 3 && seen > outerWidth - 130);
      }
      function isCalm() {
        if (outerWidth !== width) {
          width = outerWidth;
          movedAt = performance.now();
        }
        return performance.now() - movedAt >= calm;
      }
      /** A page made for phones has no zoom that could be the one before. */
      const isForPhones = () => Math.abs((window.visualViewport?.scale ?? 1) - 1) < 0.01;
      const isPinched = () => performance.now() < pinchedUntil;

      function say() {
        isOwed = false;
        isOurs = true;
        try { window.dispatchEvent(new Event("resize")); } finally { isOurs = false; }
        told = now();
      }
      function settle() {
        if (!isTrue()) return;
        if (!isNews()) isOwed = false; else if (isOwed || left > 0) {
          // (A page that answers by changing its own size could go on forever.)
          left -= 1;
          say();
        }
      }
      function step() {
        frame = 0;
        const size = now();
        still = last && isSame(size.inner, last.inner) && isSame(size.client, last.client) ? still + 1 : 0;
        last = size;
        if (isCalm() && still >= 1 && !isPinched() && !isMending) {
          if (isUnsure && document.readyState === "complete") mend(); else settle();
        }
        if (performance.now() < until) frame = requestAnimationFrame(step);
      }
      const isWider = () => innerWidth > (root()?.clientWidth ?? 0) + 1;
      /**
       * While a page is still coming, WebKit keeps the zoom from before: a script that measures it then finds 1440 instead of 980, and the part that
       * gets 1440 holds the page there for good. So what is too wide is cut off for a few frames, the page hears its size without it, and then
       * nothing is cut off any more: a page that is meant to be that wide is as before. Once for each page, and only if its width changed that early.
       */
      function mend() {
        // (Not wider yet: it is looked at again until a while after the page is there. Its numbers don't belong together here, and stay so: 1440 at 0.97.)
        if (!isWider() || !document.body) return settle();
        isUnsure = false;
        isMending = true;
        // (The body would become a box that scrolls by itself, and the page would jump to its top, if only its sides were cut off.)
        const cut = [[root(), "overflow-x", "clip"], [document.body, "overflow-x", "clip"], [document.body, "overflow-y", "visible"]]
          .map(([part, name, value]) => ({ style: part.style, name, value, before: [part.style.getPropertyValue(name), part.style.getPropertyPriority(name)] }));
        for (const { style, name, value } of cut) style.setProperty(name, value, "important");
        const end = performance.now() + 500;
        const next = () => {
          if (isWider() && performance.now() < end) return requestAnimationFrame(next);
          if (!isWider()) say();
          for (const { style, name, value, before } of cut) {
            // (The page's own scripts may have set it anew in the meantime.)
            if (style.getPropertyValue(name) !== value || style.getPropertyPriority(name) !== "important") continue;
            if (before[0]) style.setProperty(name, ...before); else style.removeProperty(name);
          }
          isMending = false;
        };
        requestAnimationFrame(next);
      }
      function look(time) {
        until = Math.max(until, performance.now() + time);
        if (!frame) frame = requestAnimationFrame(step);
      }
      function watch() {
        first ||= outerWidth;
        if (document.readyState !== "complete" && outerWidth !== first) isUnsure = true;
        left = 3;
        still = 0;
        look(patience);
        clearTimeout(timer);
        // Whatever the numbers say by then, what was kept from the page comes.
        timer = setTimeout(() => { if (isOwed && isNews()) say(); }, patience + calm);
      }

      window.aereSize = { watch, settle };
      // First of all listeners, the page's and Aere's own.
      addEventListener("resize", event => {
        if (event.target !== window || isOurs) return;
        if (event.isTrusted) {
          watch();
          const isLate = !isCalm();
          if (isPinched() || !isForPhones() && (isLate || !isTrue())) {
            isOwed = true;
            event.stopImmediatePropagation();
            return;
          }
        }
        isOwed = false;
        told = now();
      }, true);
      // Two fingers make the page larger or smaller, and WebKit says every size on the way but not always the last one. That one counts.
      function fingers(event) {
        const was = isPinched();
        // (For a while only: a page can take away what is touched, and then nobody says that the fingers are gone.)
        pinchedUntil = event.type !== "touchcancel" && event.touches.length > 1 ? performance.now() + 3000 : 0;
        // (Who has zoomed keeps that.)
        if (isPinched()) isUnsure = false;
        if (was && !isPinched()) watch();
      }
      for (const name of ["touchstart", "touchend", "touchcancel"]) addEventListener(name, fingers, { capture: true, passive: true });
      // (It springs back once the fingers are gone, or goes on without a word when WebKit has taken the touch.)
      window.visualViewport?.addEventListener("resize", () => {
        if (isPinched()) pinchedUntil = performance.now() + 3000;
        look(300);
      });
      // While it wasn't on screen nothing was drawn. And back to a page that was only put aside: it may have been folded since.
      document.addEventListener("visibilitychange", () => { if (!document.hidden) watch(); });
      addEventListener("pageshow", event => { if (event.persisted) watch(); });
      // What the page's scripts found as they ran is its first size, unless they missed one meanwhile.
      function begin() { if (!isOwed) told ??= now(); }
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", begin); else begin();
      // (The page's own answer to this comes after it.)
      addEventListener("load", () => {
        if (!isUnsure) return;
        look(patience);
        setTimeout(() => { isUnsure = false; }, patience + calm);
      });
    })();
    """#
}
