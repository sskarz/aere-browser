//
//  PhoneMarkScript.swift
//  AereBrowserKit
//
//  (iPhone browser) Marked words on a page: how they are found and drawn is the Mac's (`HighlightsPageScript`), and here is what a finger does. A tap on
//  marked words tells the app, and the marker runs over new ones.
//

import Foundation

public nonisolated enum PhoneMarkScript {
    public static let name = HighlightsPageScript.handlerName

    /// What the page's script gets about one of them.
    public static func value(of mark: ShelfMark) -> [String: String] { ["id": mark.id.uuidString, "text": mark.text, "prefix": mark.before, "suffix": mark.after, "color": HighlightColor.parse(mark.color).rawValue] }

    /// For the page's end. The app calls `aereHL.create(color)` for the words that are held, `check()` when only the address changed, `set(page, list)`, `scrollTo(id)`, and
    /// `covered(id, room)`: how far one has to go up when the lowest `room` points of the page are covered.
    public static let source = HighlightsPageScript.source(tail: #"""

      function hideTools() {}

      const isCalm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
      let sweeping = 0;

      /** The marker runs over the words. (The app may send the list anew meanwhile: so the highlight is looked up each time.) */
      drawNew = (item, words) => {
        const id = item.h.id, full = item.range, turn = ++sweeping, began = performance.now(), length = 280 + Math.min(420, 3 * (words.span ? words.span[1] - words.span[0] : 0));
        const put = (range) => {
          const now = state.items.get(id);
          if (!now) { return false; }
          now.range = range;
          redraw();
          return true;
        };
        if (isCalm() || !words.span || !full) { return redraw(); }
        const [from, to] = words.span;
        const step = () => {
          const t = Math.min(1, (performance.now() - began) / length);
          if (t >= 1 || turn !== sweeping) { put(full); return; }
          const part = 1 - (1 - t) ** 2.4;
          if (put(toRange(words.model, [from, from + Math.max(1, Math.round((to - from) * part))]) || full)) { requestAnimationFrame(step); }
        };
        step();
        // (Behind another page nothing is drawn, and no frame comes.)
        setTimeout(() => { if (turn === sweeping) { sweeping++; put(full); } }, length + 400);
      };

      // MARK: A tap
      // (WebKit makes a click of a touch only where something on the page listens for one.)

      const isSelecting = () => { const s = getSelection(); return !!(s && !s.isCollapsed); };
      let began = null;
      document.addEventListener('touchstart', (e) => {
        reassert();
        state.clickToken++;
        const touch = e.touches[0];
        began = e.isTrusted && e.touches.length === 1 ? { x: touch.clientX, y: touch.clientY, at: performance.now(), wasSelecting: isSelecting() } : null;
      }, { capture: true, passive: true });
      document.addEventListener('touchend', (e) => {
        const start = began, touch = e.changedTouches[0], target = e.target;
        began = null;
        if (!start || !e.isTrusted || e.touches.length || start.wasSelecting || performance.now() - start.at > 400) { return; }
        if (Math.hypot(touch.clientX - start.x, touch.clientY - start.y) > 10) { return; }
        if (target && target.closest && target.closest('a[href], button, input, textarea, select, label, summary, video, audio, [role="button"], [contenteditable]')) { return; }
        const id = highlightAt(touch.clientX, touch.clientY), token = state.clickToken;
        if (!id) { return; }
        // (The second tap of two makes the page larger.)
        setTimeout(() => { if (token === state.clickToken && state.items.has(id) && !isSelecting()) { post({ kind: 'click', id }); } }, 280);
      }, { capture: true, passive: true });
      window.addEventListener('scroll', reassert, { capture: true, passive: true });

      window.__aereHL = {
        create,
        check,
        set: (key, list) => { if (key === state.key) { setList(key, list); } return true; },
        scrollTo: (id) => { state.scrollTo = { id, until: Date.now() + 20000 }; return tryScroll(); },
        covered: (id, room) => {
          const item = state.items.get(id);
          if (!item || !live(item)) { return 0; }
          const box = item.range.getBoundingClientRect();
          return Math.max(0, Math.min(box.bottom - (innerHeight - room - 16), box.top - 90));
        },
        status: () => {
          const found = [], missing = [];
          for (const [id, item] of state.items) { (live(item) ? found : missing).push(id); }
          return { key: state.key, found, missing, text: found.map((id) => state.items.get(id).range.toString()) };
        },
      };
    """#)
}
