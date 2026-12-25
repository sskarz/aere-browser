//
//  PhoneSizeScript.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) Old sites give their parts a size in points when `resize` comes. WebKit sends that while the page still has the size
//  before (bugs.webkit.org 170595 and 267545, only outside Safari) and says nothing once it has the new one: the parts keep the wrong size.
//  This script waits until the page's size stands still and says `resize` once more, if it isn't the size that was there the last time.
//

import Foundation

public enum PhoneSizeScript {
    /// The app calls `aereSize.watch()` when the page got another size. `aereSize.settle()` says it at once, for who is about to show the page.
    public static let source = #"""
    (() => {
      if (typeof window.aereSize?.watch === "function") return;
      /** How long after something moved the size may still change. */
      const patience = 1500;
      let told = null, last = null, still = 0, until = 0, frame = 0, isOurs = false, left = 0;

      const now = () => [innerWidth, innerHeight, document.documentElement?.clientWidth ?? 0, document.documentElement?.clientHeight ?? 0];
      const isSame = (a, b) => a !== null && b !== null && a.every((each, index) => Math.abs(each - b[index]) < 1);

      function settle() {
        const size = now();
        // (A page that answers by changing its own size could go on forever.)
        if (told === null || isSame(size, told) || left <= 0) return;
        left -= 1;
        isOurs = true;
        try { window.dispatchEvent(new Event("resize")); } finally { isOurs = false; }
      }
      function step() {
        frame = 0;
        const size = now();
        still = isSame(size, last) ? still + 1 : 0;
        last = size;
        if (still >= 2) settle();
        if (performance.now() < until) frame = requestAnimationFrame(step);
      }
      function watch() {
        until = performance.now() + patience;
        left = 3;
        still = 0;
        if (!frame) frame = requestAnimationFrame(step);
      }

      window.aereSize = { watch, settle };
      // First of all listeners: what the page's own read right after this is `told`.
      addEventListener("resize", event => {
        if (event.target !== window) return;
        told = now();
        if (!isOurs && event.isTrusted) watch();
      }, true);
      // Two fingers make the page larger: that is no new size of the screen.
      addEventListener("touchstart", event => { if (event.touches.length > 1) until = 0; }, { capture: true, passive: true });
      // While it wasn't on screen nothing was drawn. And back to a page that was only put aside: it may have been folded since.
      document.addEventListener("visibilitychange", () => { if (!document.hidden) watch(); });
      addEventListener("pageshow", event => { if (event.persisted) watch(); });
      // What the page's scripts found as they ran is their first size.
      function begin() { told ??= now(); }
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", begin); else begin();
      addEventListener("load", watch);
    })();
    """#
}
