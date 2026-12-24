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
      if (!app || typeof window.aereCorner?.start === "function") return;
      const pressable = "a, button, input, select, textarea, summary, label, [role=button], [role=link], [role=menuitem], [role=tab], [onclick]";
      let corner = null, isFree = true, told = "", timer = 0, due = 0;
      /** Element to the style it had: what was changed can be put back. */
      let changed = new Map();

      // MARK: Changing and putting back

      /** Elements that slide or fade when their style changes: not now, or they would be measured where they were. */
      const quiet = new Map();
      function hush(element) {
        if (quiet.has(element)) return;
        quiet.set(element, [element.style.getPropertyValue("transition"), element.style.getPropertyPriority("transition")]);
        element.style.setProperty("transition", "none", "important");
      }
      function wake() {
        // (Once everything stands where it belongs, so that nothing slides there.)
        if (quiet.size) document.documentElement.getBoundingClientRect();
        for (const [element, before] of quiet) restore(element, "transition", before);
        quiet.clear();
      }
      function restore(element, name, [value, priority]) {
        if (value) element.style.setProperty(name, value, priority); else element.style.removeProperty(name);
      }
      function set(element, values) {
        hush(element);
        const before = changed.get(element) ?? {};
        for (const [name, value] of Object.entries(values)) {
          if (!(name in before)) before[name] = [element.style.getPropertyValue(name), element.style.getPropertyPriority(name)];
          element.style.setProperty(name, value, "important");
        }
        changed.set(element, before);
      }
      function undo(element) {
        hush(element);
        for (const [name, before] of Object.entries(changed.get(element) ?? {})) restore(element, name, before);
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

      /** What can be seen there, down to the first layer that nothing shines through. */
      function under(root, x, y, found) {
        for (const element of root.elementsFromPoint(x, y)) {
          found.add(element);
          if (element.shadowRoot && element.shadowRoot !== root) under(element.shadowRoot, x, y, found);
          const style = getComputedStyle(element);
          if (alpha(style.backgroundColor) > 0.95 && Number(style.opacity) > 0.95) return;
        }
      }
      /** How much a color covers. */
      function alpha(color) {
        const parts = color.match(/[\d.]+/g) ?? [];
        return color === "transparent" ? 0 : color.startsWith("rgba") ? Number(parts[3]) : color.includes("/") ? Number(parts.at(-1)) : 1;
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
      /** It only passes by: scrolled on, it is out of there. */
      function passesBy(element) {
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = above(each)) {
          if (each !== element && each.scrollTop > 2) return true;
          if (["fixed", "sticky"].includes(getComputedStyle(each).position)) return false;
        }
        // (A page that holds still under a dialog often does it this way.)
        return window.scrollY > 2 || getComputedStyle(document.body).position === "fixed";
      }
      /** What has to be seen or pressed and is in the corner. A large picture or color may stay there. */
      function things(area) {
        const seen = new Set(), found = new Set();
        // Close enough together that a small button can't stand between them.
        const columns = Math.ceil(corner.width / 11), rows = Math.ceil(corner.height / 11);
        for (let column = 0; column < columns; column++) for (let row = 0; row < rows; row++) {
          under(document, area.left + area.width * (column + 0.5) / columns, area.bottom * (row + 0.5) / rows, seen);
        }
        for (const element of seen) {
          let button = element.closest(pressable);
          // A link over the whole header can be pressed beside the corner too. What is written in it counts.
          if (button && !button.matches("input, select, textarea, button") && button.getBoundingClientRect().width >= area.page * 0.6) button = null;
          const subject = button ?? element, box = subject.getBoundingClientRect();
          if (found.has(subject) || !isIn(box, area)) continue;
          const isSmall = box.height <= area.bottom * 1.6;
          const isPicture = ["IMG", "svg", "PICTURE", "CANVAS", "VIDEO"].includes(subject.tagName) && box.width < area.page * 0.6;
          // (A button of a kind of its own. And another page in this one: nobody knows what it has there.)
          const isLikeButton = getComputedStyle(subject).cursor === "pointer" && isSmall && box.width <= area.width;
          const counts = button ? isSmall : (isPicture && isSmall) || isLikeButton || subject.tagName === "IFRAME" || hasTextIn(subject, area);
          if (!counts) continue;
          if (!subject.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
          if (passesBy(subject)) continue;
          found.add(subject);
        }
        return [...found];
      }

      // MARK: Making room

      const limit = area => Math.max(area.bottom * 2.6, innerHeight * 0.3);

      /** The smallest part of the page around it that goes from side to side: what is in it ends before the corner, its color goes on to the edge. What is
          around that comes next (`tried`). Not a header of several rows as a whole: those below the corner keep their width. */
      function row(element, area, tried) {
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = above(each)) {
          if (tried.has(each)) continue;
          const box = each.getBoundingClientRect(), display = getComputedStyle(each).display;
          // (Wider than the page: a row of slides, each as wide as the page.)
          if (box.width < area.page * 0.6 || box.width > area.page * 1.05 || box.bottom > area.bottom * 1.6 || !isIn(box, area)) continue;
          if (each.matches("input, select, textarea, button")) continue;
          if (display === "inline" || display === "contents" || display.startsWith("table-")) continue;
          return each;
        }
        return null;
      }
      /** What can be pressed in it, or a logo, that is on top of another one, or a field too small to write in. */
      function crowding(element, area) {
        const boxes = [];
        let count = 0;
        for (const each of element.querySelectorAll(`${pressable}, img, svg`)) {
          if (boxes.length === 60) break;
          const box = each.getBoundingClientRect();
          if (box.width < 2 || box.height < 2 || box.top > area.bottom * 1.6 || box.right < 0 || box.left > area.page) continue;
          if (!each.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
          if (each.matches("input:not([type=checkbox], [type=radio], [type=submit], [type=button], [type=image]), textarea") && box.width < area.page * 0.16) count++;
          for (const [other, there] of boxes) {
            if (other.contains(each) || each.contains(other)) continue;
            if (Math.min(box.right, there.right) - Math.max(box.left, there.left) > area.slack * 2 && Math.min(box.bottom, there.bottom) - Math.max(box.top, there.top) > area.slack * 2) count++;
          }
          boxes.push([each, box]);
        }
        return count;
      }
      /** Something to read that runs on into the corner and is only cut off there: it didn't get narrower. (A row that can be scrolled sideways is.) */
      function isCut(element, area) {
        const edge = corner.isLeft ? area.right : area.left;
        for (const each of [element, ...element.querySelectorAll("*")]) {
          if (![...each.childNodes].some(node => node.nodeType === Node.TEXT_NODE && node.data.trim())) continue;
          const range = document.createRange();
          range.selectNodeContents(each);
          const crosses = [...range.getClientRects()].some(box => isIn(box, area) && box.left < edge - area.slack && box.right > edge + area.slack);
          if (!crosses || !each.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
          let scrolls = false;
          for (let around = each; around && around !== above(element); around = above(around)) {
            if (around.scrollWidth > around.clientWidth + 1 && ["auto", "scroll"].includes(getComputedStyle(around).overflowX)) scrolls = true;
          }
          if (!scrolls) return true;
        }
        return false;
      }
      function pad(element, area) {
        const side = corner.isLeft ? "left" : "right", style = getComputedStyle(element), old = element.getBoundingClientRect();
        const crowded = crowding(element, area);
        const need = (corner.isLeft ? area.right - old.left : old.right - area.left) - parseFloat(style.getPropertyValue(`border-${side}-width`)) + area.slack;
        if (need <= parseFloat(style.getPropertyValue(`padding-${side}`))) return false;
        set(element, { [`padding-${side}`]: `${need}px` });
        if (element.getBoundingClientRect().width > old.width + 1) set(element, { "box-sizing": "border-box", width: `${old.width}px`, "min-width": "0" });
        const box = element.getBoundingClientRect();
        if (Math.abs(box.width - old.width) <= 2 && box.height <= old.height * 1.5 + 24 && crowding(element, area) <= crowded && !isCut(element, area)) return true;
        undo(element);
        return false;
      }
      /** Its menu is as large as the screen now, and would be as large as itself once it is moved. */
      function holdsFixed(element) { return [...element.querySelectorAll("*")].some(each => getComputedStyle(each).position === "fixed"); }
      /** Moved onto something else that can be pressed. (Not what lies under a menu that covers the page.) */
      function coversOthers(mover, area) {
        const box = mover.getBoundingClientRect();
        return [0.1, 0.5, 0.9].some(part => {
          const next = document.elementsFromPoint(box.left + box.width * part, box.top + box.height / 2).find(each => !mover.contains(each));
          const other = next?.closest(pressable);
          return other && !other.contains(mover) && other.getBoundingClientRect().width < area.page * 0.6;
        });
      }
      /** For what is placed by its distance to the edge, whatever is around it. All that stands together moves together: what stands beside something
          that was moved (`ways`) goes just as far, so that they keep their places and don't end up on each other. */
      function shift(element, area, ways) {
        const movers = [];
        for (let each = element; each && each !== document.body; each = above(each)) {
          const box = each.getBoundingClientRect();
          if (box.width >= area.page * 0.6 || box.height > limit(area)) break;
          if (!["inline", "contents"].includes(getComputedStyle(each).display) && !changed.has(each) && !holdsFixed(each)) movers.unshift(each);
        }
        for (const mover of movers) {
          const box = mover.getBoundingClientRect();
          let way = corner.isLeft ? area.right - box.left + area.slack : area.left - box.right - area.slack;
          for (const beside of ways) if (!beside.mover.contains(mover) && beside.top < box.bottom && beside.bottom > box.top && Math.abs(beside.way) > Math.abs(way)) way = beside.way;
          if (box.left + way < 0 || box.right + way > area.page) continue;
          set(mover, { translate: `${way}px 0px` });
          if (!coversOthers(mover, area)) {
            ways.push({ mover, top: box.top, bottom: box.bottom, way });
            return true;
          }
          undo(mover);
        }
        return false;
      }
      function makeRoom(area) {
        // Moved before, and the page has moved it again.
        for (const [element, before] of [...changed]) if ("translate" in before && isIn(element.getBoundingClientRect(), area)) undo(element);
        const tried = new Map(), ways = [];
        // What reaches farthest into the corner comes first: the others follow it.
        const reach = element => { const box = element.getBoundingClientRect(); return corner.isLeft ? -box.left : box.right; };
        for (let pass = 0; pass < 24; pass++) {
          const left = things(area).sort((a, b) => reach(b) - reach(a));
          if (!left.length) return true;
          let didMove = false;
          for (const thing of left) {
            if (!tried.has(thing)) tried.set(thing, new Set());
            const header = row(thing, area, tried.get(thing));
            if (header) {
              // Also when it doesn't help: something else around it is next.
              didMove = true;
              tried.get(thing).add(header);
              if (pad(header, area) && things(area).includes(thing)) undo(header);
            } else if (shift(thing, area, ways)) didMove = true;
            if (didMove) break;
          }
          if (!didMove) return false;
        }
        return !things(area).length;
      }

      // MARK: Telling

      /** Red, green and blue. Newer ways to write a color stay as they are in a computed style, so a dot is drawn with them. */
      function rgb(color) {
        const plain = color.match(/^rgba?\(([\d.]+), ([\d.]+), ([\d.]+)/);
        if (plain) return plain.slice(1, 4).map(Number);
        const dot = Object.assign(document.createElement("canvas"), { width: 1, height: 1 }).getContext("2d");
        if (!dot) return null;
        dot.fillStyle = color;
        dot.fillRect(0, 0, 1, 1);
        return [...dot.getImageData(0, 0, 1, 1).data].slice(0, 3);
      }
      function color(area) {
        // From the top down: a page under a dialog is seen through something dark.
        const mixed = [0, 0, 0];
        let left = 1;
        for (const element of document.elementsFromPoint((area.left + area.right) / 2, area.bottom / 2)) {
          const style = getComputedStyle(element);
          if (["IMG", "VIDEO", "CANVAS"].includes(element.tagName) || style.backgroundImage !== "none") return null;
          const covers = alpha(style.backgroundColor) * Number(style.opacity), parts = covers > 0 ? rgb(style.backgroundColor) : null;
          if (!parts) continue;
          for (let i = 0; i < 3; i++) mixed[i] += parts[i] * covers * left;
          left *= 1 - covers;
          if (left < 0.05) break;
        }
        return left < 0.5 ? mixed.map(part => Math.min(255, part / (1 - left))) : null;
      }
      function look() {
        timer = 0;
        if (!corner || !document.body) return;
        // Somebody zoomed in: they have their own way to every corner.
        if (window.visualViewport && visualViewport.width < pageWidth() * 0.95) return;
        const here = area();
        if (isFree && !makeRoom(here)) { isFree = false; undoAll(); }
        wake();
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
        wake();
      }
      function ask() { Promise.resolve(app.postMessage("corner")).then(value => { if (value || corner) start(value ?? null); }, () => {}); }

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
      // Back to a page that was only put aside: the phone may have been folded since.
      addEventListener("pageshow", event => { if (event.persisted) { told = ""; ask(); } });
      ask();
    })();
    """#
}
