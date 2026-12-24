//
//  PhoneCornerScript.swift
//  AereBrowserKit
//
//  (iPhone browser) An iPhone Duo has its clock and battery in one corner. A page starts at the very top there, and what its header has in that corner
//  moves aside, so that it can be seen and pressed (docs/features/iphone-browser.md, "The corner"). WebKit knows no such corner, so this script does
//  it, in a world of its own that the page can't reach. It says when it can't: the page then starts below the corner.
//

import Foundation

public enum PhoneCornerScript {
    /// The name it calls the app by.
    public static let name = "aereCorner"

    /// What it takes for a corner, all in points. `page`: how wide the page is.
    public static func corner(width: Double, height: Double, isLeft: Bool, page: Double) -> [String: Any] {
        ["width": width, "height": height, "isLeft": isLeft, "page": page]
    }

    /// Asks the app for the corner, then tells it `{ isFree, color }` whenever one of them changed. `color`: red, green and blue behind the corner, or null.
    public static let source = #"""
    (() => {
      const app = window.webkit?.messageHandlers?.aereCorner;
      if (!app || window.aereCorner) return;
      const pressable = "a, button, input, select, textarea, summary, label, [role=button], [role=link], [role=menuitem], [role=tab], [onclick]";
      let corner = null, isFree = true, told = "", timer = 0, due = 0;
      /** Element to the style it had: what was changed can be put back. */
      let changed = new Map();

      // MARK: Changing and putting back

      function set(element, values) {
        const before = changed.get(element) ?? {};
        for (const [name, value] of Object.entries(values)) {
          if (!(name in before)) before[name] = [element.style.getPropertyValue(name), element.style.getPropertyPriority(name)];
          element.style.setProperty(name, value, "important");
        }
        changed.set(element, before);
      }
      function undo(element) {
        for (const [name, [value, priority]] of Object.entries(changed.get(element) ?? {})) {
          if (value) element.style.setProperty(name, value, priority); else element.style.removeProperty(name);
        }
        changed.delete(element);
      }
      function undoAll() { for (const element of [...changed.keys()]) undo(element); }

      // MARK: Looking

      /** What is in it can be wider than a page is meant to be: it is drawn smaller then, as a whole. */
      function pageWidth() { return Math.max(document.documentElement.clientWidth, window.visualViewport?.width ?? 0); }
      /** The corner in the page's own measure. A page made for a wide screen is drawn smaller. */
      function area() {
        const page = pageWidth(), scale = page / corner.page, width = corner.width * scale;
        return { page, width, left: corner.isLeft ? 0 : page - width, right: corner.isLeft ? width : page, bottom: corner.height * scale, slack: 3 * scale };
      }
      function isIn(box, area) {
        return box.width > 0 && box.height > 0 && box.right > area.left + area.slack && box.left < area.right - area.slack && box.top < area.bottom - area.slack && box.bottom > area.slack;
      }
      const above = element => element.parentElement ?? (element.getRootNode() instanceof ShadowRoot ? element.getRootNode().host : null);

      function under(root, x, y, found) {
        for (const element of root.elementsFromPoint(x, y)) {
          if (found.has(element)) continue;
          found.add(element);
          if (element.shadowRoot) under(element.shadowRoot, x, y, found);
        }
      }
      function hasTextIn(element, area) {
        for (const node of element.childNodes) {
          if (node.nodeType !== Node.TEXT_NODE || !node.data.trim()) continue;
          const range = document.createRange();
          range.selectNodeContents(node);
          for (const box of range.getClientRects()) if (isIn(box, area)) return true;
        }
        return false;
      }
      /** Stays where it is while the page scrolls. */
      function isPinned(element) {
        for (let each = element; each; each = above(each)) if (["fixed", "sticky"].includes(getComputedStyle(each).position)) return true;
        return false;
      }
      /** What has to be seen or pressed and is in the corner. A large picture or color may stay there. */
      function things(area) {
        const seen = new Set(), found = new Set();
        for (let column = 0; column < 7; column++) for (let row = 0; row < 6; row++) {
          under(document, area.left + area.width * (column + 0.5) / 7, area.bottom * (row + 0.5) / 6, seen);
        }
        for (const element of seen) {
          let button = element.closest(pressable);
          // A link over the whole header can be pressed beside the corner too. What is written in it counts.
          if (button && !button.matches("input, select, textarea, button") && button.getBoundingClientRect().width >= area.page * 0.6) button = null;
          const subject = button ?? element, box = subject.getBoundingClientRect();
          if (found.has(subject) || !isIn(box, area)) continue;
          const isSmall = box.height <= area.bottom * 1.6;
          const isPicture = ["IMG", "svg", "PICTURE", "CANVAS", "VIDEO"].includes(subject.tagName) && box.width < area.page * 0.6;
          if (!(button ? isSmall : (isPicture && isSmall) || hasTextIn(subject, area))) continue;
          if (!subject.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
          // What only passes by can be scrolled out of there.
          if (window.scrollY > 2 && !isPinned(subject)) continue;
          found.add(subject);
        }
        return [...found];
      }

      // MARK: Making room

      const limit = area => Math.max(area.bottom * 2.6, innerHeight * 0.3);

      function hasColor(element) {
        const style = getComputedStyle(element);
        return style.backgroundImage !== "none" || !/^(transparent|rgba\(.*, 0\))$/.test(style.backgroundColor);
      }
      /** The widest part of the page that is still a header around it, and has a color: that goes on to the edge, what is in it ends before the corner. */
      function row(element, area, tried) {
        let best = null, colored = null;
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = above(each)) {
          if (tried.has(each)) continue;
          const box = each.getBoundingClientRect(), display = getComputedStyle(each).display;
          if (box.width < area.page * 0.6 || box.height > limit(area) || !isIn(box, area)) continue;
          if (display === "inline" || display === "contents" || display.startsWith("table-")) continue;
          best = each;
          if (hasColor(each)) colored = each;
        }
        return colored ?? best;
      }
      function pad(element, area) {
        const side = corner.isLeft ? "left" : "right", style = getComputedStyle(element), old = element.getBoundingClientRect();
        const need = (corner.isLeft ? area.right - old.left : old.right - area.left) - parseFloat(style.getPropertyValue(`border-${side}-width`)) + area.slack;
        if (need <= parseFloat(style.getPropertyValue(`padding-${side}`))) return false;
        set(element, { [`padding-${side}`]: `${need}px` });
        if (element.getBoundingClientRect().width > old.width + 1) set(element, { "box-sizing": "border-box", width: `${old.width}px`, "min-width": "0" });
        const box = element.getBoundingClientRect();
        if (Math.abs(box.width - old.width) <= 2 && box.height <= old.height * 1.5 + 24) return true;
        undo(element);
        return false;
      }
      /** Moved onto something else that can be pressed. (Not what lies under a menu that covers the page.) */
      function coversOthers(mover, area) {
        const box = mover.getBoundingClientRect();
        return [0.1, 0.5, 0.9].some(part => {
          const next = document.elementsFromPoint(box.left + box.width * part, box.top + box.height / 2).find(each => !mover.contains(each));
          const other = next?.closest(pressable);
          return other && !other.contains(mover) && other.getBoundingClientRect().width < area.page * 0.6;
        });
      }
      /** For what is placed by its distance to the edge, whatever is around it. All that stands together moves together. */
      function shift(element, area) {
        const movers = [];
        for (let each = element; each && each !== document.body; each = above(each)) {
          const box = each.getBoundingClientRect();
          if (box.width >= area.page * 0.6 || box.height > limit(area)) break;
          if (!["inline", "contents"].includes(getComputedStyle(each).display) && !changed.has(each)) movers.unshift(each);
        }
        for (const mover of movers) {
          const box = mover.getBoundingClientRect(), way = corner.isLeft ? area.right - box.left + area.slack : area.left - box.right - area.slack;
          if (box.left + way < 0 || box.right + way > area.page) continue;
          set(mover, { translate: `${way}px 0px` });
          if (!coversOthers(mover, area)) return true;
          undo(mover);
        }
        return false;
      }
      function makeRoom(area) {
        const tried = new Set();
        for (let pass = 0; pass < 12; pass++) {
          const left = things(area);
          if (!left.length) return true;
          let didMove = false;
          for (const thing of left) {
            const header = row(thing, area, tried);
            // (Also when it didn't help: something else around it is next.)
            if (header) { tried.add(header); pad(header, area); didMove = true; } else if (shift(thing, area)) didMove = true;
            if (didMove) break;
          }
          if (!didMove) return false;
        }
        return !things(area).length;
      }

      // MARK: Telling

      function color(area) {
        for (const element of document.elementsFromPoint((area.left + area.right) / 2, area.bottom / 2)) {
          const style = getComputedStyle(element), parts = style.backgroundColor.match(/^rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)$/);
          if (["IMG", "VIDEO", "CANVAS"].includes(element.tagName) || style.backgroundImage !== "none") return null;
          if (parts && Number(parts[4] ?? 1) > 0.5) return parts.slice(1, 4).map(Number);
        }
        return null;
      }
      function look() {
        timer = 0;
        if (!corner || !document.body) return;
        // Somebody zoomed in: they have their own way to every corner.
        if (window.visualViewport && visualViewport.width < pageWidth() * 0.95) return;
        const here = area();
        if (isFree && !makeRoom(here)) { isFree = false; undoAll(); }
        const news = { isFree, color: color(here) }, text = JSON.stringify(news);
        if (text !== told) { told = text; app.postMessage(news); }
      }
      function lookIn(milliseconds) {
        const at = performance.now() + milliseconds;
        if (timer && due <= at) return;
        clearTimeout(timer);
        due = at;
        timer = setTimeout(look, milliseconds);
      }
      /** Null: the phone was turned or folded, and there is no corner any more. */
      function start(value) {
        if (value) listen();
        undoAll();
        corner = value;
        isFree = true;
        told = "";
        look();
      }

      window.aereCorner = { start };
      let width = innerWidth, isListening = false;
      function listen() {
        if (isListening) return;
        isListening = true;
        addEventListener("resize", () => { if (corner && isFree && innerWidth !== width) { width = innerWidth; start(corner); } });
        addEventListener("scroll", () => lookIn(180), { passive: true });
        // A menu opens over the page, with its own button in the corner.
        addEventListener("click", () => { setTimeout(look, 350); setTimeout(look, 1000); }, true);
        addEventListener("load", () => { look(); setTimeout(look, 800); });
        new MutationObserver(() => lookIn(500)).observe(document.documentElement, { childList: true, subtree: true });
      }
      Promise.resolve(app.postMessage("corner")).then(value => { if (value) start(value); }, () => {});
    })();
    """#
}
