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
    /// The app calls `aereSize.watch(sides)` when the page got another size; `sides` is what it keeps clear at the left and right, in points.
    /// `aereSize.settle()` says at once what is left to say, for who knows that this is the size and is about to show the page.
    public static let source = #"""
    (() => {
      if (typeof window.aereSize?.watch === "function") return;
      /** How long after something moved the size may still change. */
      const patience = 1500;
      /** So long without another width, and it is the one that stays. (Near the end of a fold the same one comes for two or three frames.) */
      const calm = 100;
      let told = null, last = null, still = 0, until = 0, frame = 0, timer = 0, isOurs = false, isOwed = false, isPinched = false, left = 0, sides = 0, width = 0, movedAt = -Infinity;

      const now = () => [innerWidth, innerHeight, document.documentElement?.clientWidth ?? 0, document.documentElement?.clientHeight ?? 0];
      const isSame = (a, b) => a !== null && b !== null && a.every((each, index) => Math.abs(each - b[index]) < 1);
      /** What is seen of a page, times how far it is zoomed in, is as wide as its view. Then its numbers belong together. */
      function isTrue() {
        const view = window.visualViewport;
        if (!view || !outerWidth) return true;
        const seen = view.width * view.scale;
        return [outerWidth, outerWidth - sides].some(width => Math.abs(seen - width) < 3);
      }
      function isCalm() {
        if (outerWidth !== width) {
          width = outerWidth;
          movedAt = performance.now();
        }
        return performance.now() - movedAt >= calm;
      }
      /** A page made for phones has no zoom that could be the one before: it hears everything at once. */
      const isForPhones = () => Math.abs((window.visualViewport?.scale ?? 1) - 1) < 0.01;

      function say() {
        isOwed = false;
        isOurs = true;
        try { window.dispatchEvent(new Event("resize")); } finally { isOurs = false; }
      }
      function settle() {
        if (!isTrue()) return;
        const isNews = told !== null && !isSame(now(), told);
        if (!isNews) isOwed = false;
        // (A page that answers by changing its own size could go on forever.)
        if (!isNews || left <= 0 && !isOwed) return;
        left -= 1;
        say();
      }
      function step() {
        frame = 0;
        const size = now();
        still = isSame(size, last) ? still + 1 : 0;
        last = size;
        if (isCalm() && still >= 1 && !isPinched) settle();
        if (performance.now() < until) frame = requestAnimationFrame(step);
      }
      function watch(given) {
        if (typeof given === "number") sides = given;
        until = performance.now() + patience;
        left = 3;
        still = 0;
        if (!frame) frame = requestAnimationFrame(step);
        clearTimeout(timer);
        // What was kept from the page comes in any case.
        timer = setTimeout(() => { if (isOwed && !isSame(now(), told)) say(); }, patience + 100);
      }

      window.aereSize = { watch, settle };
      // First of all listeners, the page's and Aere's own: what they read right after this is `told`.
      addEventListener("resize", event => {
        if (event.target !== window) return;
        if (!isOurs && event.isTrusted) {
          watch();
          if (!isTrue() || isPinched || !isCalm() && !isForPhones()) {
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
        const wasPinched = isPinched;
        isPinched = event.type !== "touchcancel" && event.touches.length > 1;
        if (wasPinched && !isPinched) watch();
      }
      for (const name of ["touchstart", "touchend", "touchcancel"]) addEventListener(name, fingers, { capture: true, passive: true });
      // (It springs back once the fingers are gone, or goes on without a word when WebKit has taken the touch.)
      window.visualViewport?.addEventListener("resize", () => {
        until = Math.max(until, performance.now() + 300);
        if (!frame) frame = requestAnimationFrame(step);
      });
      // While it wasn't on screen nothing was drawn. And back to a page that was only put aside: it may have been folded since.
      document.addEventListener("visibilitychange", () => { if (!document.hidden) watch(); });
      addEventListener("pageshow", event => { if (event.persisted) watch(); });
      // What the page's scripts found as they ran is their first size.
      function begin() {
        told ??= now();
        width ||= outerWidth;
      }
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", begin); else begin();
      addEventListener("load", () => watch());
    })();
    """#
}
