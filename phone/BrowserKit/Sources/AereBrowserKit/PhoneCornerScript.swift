//
//  PhoneCornerScript.swift
//  AereBrowserKit
//
//  (iPhone browser) A closed iPhone Duo has its camera in one corner. A page starts at the very top there, and what its header has in that corner
//  moves aside, so that it can be seen and pressed (docs/features/iphone-browser.md, "The corner"). WebKit knows no such corner, so this script does
//  it, in a world of its own that the page can't reach. It says when it can't: the page then starts below the corner.
//

import Foundation

public enum PhoneCornerScript {
    /// The name it calls the app by.
    public static let name = "aereCorner"

    /// What it takes for a corner, all in points. `page`: how wide the page is. `isKnown`: it was tried, and the page can't. `isRow`: the clock has the whole
    /// row above the page, as on most iPhones, so nothing has to make room. Of both only the color the page starts with is asked for.
    public static func corner(width: Double, height: Double, isLeft: Bool, page: Double, isKnown: Bool = false, isRow: Bool = false) -> [String: Any] {
        ["width": width, "height": height, "isLeft": isLeft, "page": page, "isKnown": isKnown || isRow, "isRow": isRow]
    }

    /// Asks the app for the corner, then tells it `{ isFree, color }` whenever one of them changed. `color`: red, green and blue behind the corner, or null.
    /// `address` and `page`: which page that was, and how wide, because it can be another one by the time the app hears it.
    /// Where the page starts below the corner, `color` is what the page starts with.
    public static let source = #"""
    (() => {
      const app = window.webkit?.messageHandlers?.aereCorner;
      if (!app || typeof window.aereCorner?.start === "function") return;
      const pressable = "a, button, input, select, textarea, summary, label, [role=button], [role=link], [role=menuitem], [role=tab], [onclick]";
      let corner = null, isFree = true, told = "", shade = null, stood = ["", ""], isDrawn = false, waiting = null, tries = 0, retried = 0, timer = 0, due = 0, next = 0;
      /** The page's when it was looked at last, and until when it may still be getting another one. */
      let width = innerWidth, widthDue = 0;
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
      /** How it is now, to come back to: what was done to it before stays. */
      function moment(element) {
        const before = changed.get(element), had = before && { ...before };
        const now = Object.fromEntries(Object.keys(before ?? {}).map(name => [name, [element.style.getPropertyValue(name), element.style.getPropertyPriority(name)]]));
        return () => {
          undo(element);
          if (!had) return;
          for (const [name, value] of Object.entries(now)) restore(element, name, value);
          changed.set(element, had);
        };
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

      /** What can be seen there, down to the first layer that nothing shines through. `roots`: where it has looked. (One shadow root in another finds its way back to the first.) */
      function under(root, x, y, found, roots = new Set([root])) {
        for (const element of root.elementsFromPoint(x, y)) {
          found.add(element);
          if (element.shadowRoot && !roots.has(element.shadowRoot)) under(element.shadowRoot, x, y, found, roots.add(element.shadowRoot));
          const style = drawnOn(element);
          if (alpha(style.backgroundColor) > 0.95 && Number(style.opacity) > 0.95) return;
        }
      }
      /** How much a color covers. */
      function alpha(color) {
        const parts = color.match(/[\d.]+/g) ?? [];
        return color === "transparent" ? 0 : color.startsWith("rgba") ? Number(parts[3]) : color.includes("/") ? Number(parts.at(-1)) : 1;
      }
      /** Only there to be read aloud: in a box without any size, or cut off to nothing. */
      function isUnseen(element) {
        for (let each = element, steps = 0; each && each !== document.body && steps < 4; each = above(each), steps++) {
          const style = getComputedStyle(each);
          if (style.display === "inline" || style.display === "contents") continue;
          if (style.position === "absolute" && /^rect\((0|1)px, (0|1)px, (0|1)px, (0|1)px\)$/.test(style.clip)) return true;
          if (/^inset\((50|100)%/.test(style.clipPath)) return true;
          const box = each.getBoundingClientRect();
          if ((box.width < 2 || box.height < 2) && (style.overflowX !== "visible" || style.overflowY !== "visible")) return true;
        }
        return false;
      }
      function hasTextIn(element, area) {
        for (const node of element.childNodes) {
          if (node.nodeType !== Node.TEXT_NODE || !node.data.trim()) continue;
          const range = document.createRange();
          range.selectNodeContents(node);
          for (const box of range.getClientRects()) if (isIn(box, area)) return !isUnseen(element);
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
        // Close enough together that a small button can't stand between them, and no closer: on a long page each one takes its time.
        const columns = Math.ceil(corner.width / 16), rows = Math.ceil(corner.height / 16);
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
          around that comes next (`tried`). Not a header of several rows as a whole: those below the corner keep their width. `ends`: where each one ended at
          first, because a row above that made room can have pushed it down. */
      function row(element, area, tried, ends) {
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = above(each)) {
          if (tried.has(each)) continue;
          const box = each.getBoundingClientRect(), display = getComputedStyle(each).display;
          if (!ends.has(each)) ends.set(each, box.bottom);
          // (Wider than the page: a row of slides, each as wide as the page.)
          if (box.width < area.page * 0.6 || box.width > area.page * 1.05 || Math.min(box.bottom, ends.get(each)) > area.bottom * 1.6 || !isIn(box, area)) continue;
          if (each.matches("input, select, textarea, button")) continue;
          if (display === "inline" || display === "contents" || display.startsWith("table-")) continue;
          return each;
        }
        return null;
      }
      /** What can be pressed in it, or a logo, that is on top of another one, or a field too small to write in. */
      function crowding(element, area) {
        const boxes = [];
        // (What lies under a menu that covers the page isn't in its way.)
        const layer = each => { while (each && getComputedStyle(each).position !== "fixed") each = above(each); return each; };
        let count = 0;
        for (const each of element.querySelectorAll(`${pressable}, img, svg`)) {
          if (boxes.length === 120) break;
          const box = each.getBoundingClientRect();
          if (box.width < 2 || box.height < 2 || box.top > area.bottom * 1.6 || box.right < 0 || box.left > area.page) continue;
          if (!each.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
          if (each.matches("input:not([type=checkbox], [type=radio], [type=submit], [type=button], [type=image]), textarea") && box.width < area.page * 0.16) count++;
          for (const [other, there] of boxes) {
            if (other.contains(each) || each.contains(other)) continue;
            if (Math.min(box.right, there.right) - Math.max(box.left, there.left) <= area.slack / 3 || Math.min(box.bottom, there.bottom) - Math.max(box.top, there.top) <= area.slack * 2) continue;
            if (layer(other) === layer(each)) count++;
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
          if (!crosses || !each.checkVisibility({ opacityProperty: true, visibilityProperty: true }) || isUnseen(each)) continue;
          let scrolls = false;
          for (let around = each; around && around !== above(element); around = above(around)) {
            if (around.scrollWidth > around.clientWidth + 1 && ["auto", "scroll"].includes(getComputedStyle(around).overflowX)) scrolls = true;
          }
          if (!scrolls) return true;
        }
        return false;
      }
      /** The color of the row at the page's edge, beside or under the clock. Only from what reaches that edge: not a button's or a field's. */
      function edgeColor(element, area) {
        const box = element.getBoundingClientRect(), y = (Math.max(box.top, 0) + Math.min(box.bottom, area.bottom)) / 2;
        const isAtEdge = each => { const box = each.getBoundingClientRect(); return corner.isLeft ? box.left <= area.slack : box.right >= area.page - area.slack; };
        return color(corner.isLeft ? area.slack * 2 : area.page - area.slack * 2, y, each => !isAtEdge(each) || each.matches("input, select, textarea, button"));
      }
      /** What a height of its own cuts off, or lets run on over what is below: in this row, and in the header around it. */
      function outgrown(element, area) {
        const all = [element, ...element.querySelectorAll("*")];
        for (let around = above(element); around && around !== document.body && around.getBoundingClientRect().height <= limit(area); around = above(around)) all.push(around);
        return all.filter(each => each.clientHeight > 0 && each.scrollHeight > each.clientHeight + 4 && !["auto", "scroll"].includes(getComputedStyle(each).overflowY));
      }
      /** A text in it has more than one line. (Whole links that go to a second line are often hidden there on purpose.) */
      function hasLines(element) {
        const texts = document.createTreeWalker(element, NodeFilter.SHOW_TEXT), range = document.createRange();
        while (texts.nextNode()) {
          if (!texts.currentNode.data.trim()) continue;
          range.selectNodeContents(texts.currentNode);
          const tops = [...range.getClientRects()].filter(box => box.width > 0).map(box => box.top);
          if (tops.length > 1 && Math.max(...tops) - Math.min(...tops) > 6) return true;
        }
        return false;
      }
      const isSame = (one, other) => one === other || (!!one && !!other && one.every((part, i) => Math.abs(part - other[i]) < 14));
      /** Its answer takes it back. Null: it didn't work, and all is as it was. */
      function pad(element, area) {
        const side = corner.isLeft ? "left" : "right", style = getComputedStyle(element), old = element.getBoundingClientRect();
        const crowded = crowding(element, area), shade = edgeColor(element, area), outgrew = outgrown(element, area), steps = [];
        const change = (each, values) => { steps.push(moment(each)); set(each, values); };
        const back = () => { while (steps.length) steps.pop()(); };
        // What was moved beside the clock already stands there: this row ends before that.
        let edge = corner.isLeft ? area.right : area.left;
        for (const [mover, before] of changed) {
          if (!("translate" in before) || element.contains(mover) || mover.contains(element)) continue;
          const box = mover.getBoundingClientRect();
          if (box.top >= old.bottom || box.bottom <= old.top || !box.width) continue;
          edge = corner.isLeft ? Math.max(edge, box.right) : Math.min(edge, box.left);
        }
        const need = (corner.isLeft ? edge - old.left : old.right - edge) - parseFloat(style.getPropertyValue(`border-${side}-width`)) + area.slack;
        if (need <= parseFloat(style.getPropertyValue(`padding-${side}`))) return null;
        change(element, { [`padding-${side}`]: `${need}px` });
        if (element.getBoundingClientRect().width > old.width + 1) change(element, { "box-sizing": "border-box", width: `${old.width}px`, "min-width": "0" });
        // A line of text became two: its row gets higher with it, and then what is around that one.
        for (let round = 0; round < 3; round++) {
          const grown = outgrown(element, area).filter(each => !outgrew.includes(each) && !changed.get(each)?.height && hasLines(each));
          if (!grown.length) break;
          for (const each of grown) change(each, { height: "auto", "max-height": "none", "min-height": getComputedStyle(each).height });
        }
        const box = element.getBoundingClientRect();
        if (Math.abs(box.width - old.width) <= 2 && box.height <= old.height * 1.5 + 24 && crowding(element, area) <= crowded && !isCut(element, area) &&
            isSame(shade, edgeColor(element, area))) return back;
        back();
        return null;
      }
      /** Its menu is as large as the screen now, and would be as large as itself once it is moved. */
      function holdsFixed(element) { return [...element.querySelectorAll("*")].some(each => getComputedStyle(each).position === "fixed"); }
      /** What it was moved onto and can be pressed too. (Not what lies under a menu that covers the page. And not what has to move itself: `left`.) */
      function covered(mover, area, left) {
        const box = mover.getBoundingClientRect();
        // (Its two ends too, with a hair's breadth beside them.)
        const beside = area.slack * 0.6, overlaps = other => { const there = other.getBoundingClientRect(); return Math.min(box.right, there.right) - Math.max(box.left, there.left) > 0.5; };
        for (const x of [box.left - beside, box.left + box.width * 0.1, box.left + box.width * 0.5, box.left + box.width * 0.9, box.right + beside]) {
          const next = document.elementsFromPoint(x, box.top + box.height / 2).find(each => !mover.contains(each));
          let other = next?.closest(pressable);
          // A logo in a link that goes from side to side.
          if (other && other.getBoundingClientRect().width >= area.page * 0.6) other = next.closest("img, svg");
          if (other && !other.contains(mover) && other.getBoundingClientRect().width < area.page * 0.6 && !left.includes(other) && overlaps(other)) return other;
        }
        return null;
      }
      /** To the side, from where the page itself has put it. */
      function moveBy(element, way) {
        const own = getComputedStyle(element).translate, [x = "0px", y = "0px"] = own === "none" ? [] : own.split(" ");
        set(element, { translate: `calc(${x} + ${way}px) ${y}` });
      }
      /** What stands where it was moved to makes way: its row ends before it, or it goes just as far. */
      function clearWay(mover, area, way, left, made) {
        for (let steps = 0; steps < 4; steps++) {
          const other = covered(mover, area, left);
          if (!other) return true;
          let around = above(other);
          while (around && around !== document.body && !around.contains(mover) && around.getBoundingClientRect().width < area.page * 0.6) around = above(around);
          const back = around && around !== document.body && !around.contains(mover) ? pad(around, area) : null;
          if (back) { made.push(back); continue; }
          const box = other.getBoundingClientRect();
          if (made.length > 5 || changed.has(other) || other.closest("[style*=translate]") || box.left + way < 0 || box.right + way > area.page) return false;
          moveBy(other, way);
          made.push(() => undo(other));
          if (!clearWay(other, area, way, left, made)) return false;
        }
        return false;
      }
      /** For what is placed by its distance to the edge, whatever is around it. All that stands together moves together: what stands beside something
          that was moved (`ways`) goes just as far, so that they keep their places and don't end up on each other. */
      function shift(element, area, ways, left) {
        const movers = [];
        for (let each = element; each && each !== document.body; each = above(each)) {
          const box = each.getBoundingClientRect();
          if (box.width >= area.page * 0.6 || box.height > limit(area)) break;
          if (!["inline", "contents"].includes(getComputedStyle(each).display) && !changed.has(each) && !holdsFixed(each)) movers.unshift(each);
        }
        for (const mover of movers) {
          const box = mover.getBoundingClientRect();
          // (What it is about can stand out of what is around it.)
          const own = element.getBoundingClientRect();
          let way = corner.isLeft ? area.right - Math.min(box.left, own.left) + area.slack : area.left - Math.max(box.right, own.right) - area.slack;
          for (const beside of ways) if (!beside.mover.contains(mover) && beside.top < box.bottom && beside.bottom > box.top && Math.abs(beside.way) > Math.abs(way)) way = beside.way;
          if (box.left + way < 0 || box.right + way > area.page) continue;
          moveBy(mover, way);
          const made = [() => undo(mover)];
          if (clearWay(mover, area, way, left, made)) {
            ways.push({ mover, top: box.top, bottom: box.bottom, way });
            return true;
          }
          while (made.length) made.pop()();
        }
        return false;
      }
      /** A row under another one, too full to get narrower: it starts below the corner, and the one above it stays beside the clock. */
      function lower(element, area) {
        for (let each = element; each && each !== document.body && each !== document.documentElement; each = above(each)) {
          const box = each.getBoundingClientRect(), style = getComputedStyle(each);
          // (What is pinned would lie on the page's beginning then.)
          if (style.position === "fixed") return false;
          if (box.width < area.page * 0.6 || box.width > area.page * 1.05 || box.top < area.bottom * 0.3 || each.matches("input, select, textarea, button")) continue;
          if (changed.has(each) || style.display === "inline" || style.display === "contents" || style.display.startsWith("table-")) continue;
          const need = area.bottom + area.slack - element.getBoundingClientRect().top;
          for (let around = above(each); around && around !== document.body; around = above(around)) if (getComputedStyle(around).position === "fixed") return false;
          // A border moves also what is placed by its distance to the top. The row's own color is behind it.
          set(each, { "border-top": `${parseFloat(style.borderTopWidth) + need}px solid transparent`, "background-clip": "border-box" });
          if (each.getBoundingClientRect().height < box.height + need - 1) set(each, { "box-sizing": "border-box", height: `${box.height + need}px`, "max-height": "none" });
          if (!isIn(element.getBoundingClientRect(), area) && Math.abs(each.getBoundingClientRect().width - box.width) <= 2) {
            // What was moved in it by itself has its place back.
            for (const [inside, before] of [...changed]) if (inside !== each && each.contains(inside) && "translate" in before) undo(inside);
            return true;
          }
          undo(each);
        }
        return false;
      }
      /** With single buttons moved where a row can't make room, or else without that: a full row starts below the corner then. */
      function makeRoom(area) {
        const began = performance.now();
        if (arrange(area, true, began + 200)) return true;
        undoAll();
        return arrange(area, false, began + 300);
      }
      function arrange(area, mayShift, end) {
        // Moved before, and the page has moved it again.
        for (const [element, before] of [...changed]) if ("translate" in before && isIn(element.getBoundingClientRect(), area)) undo(element);
        const tried = new Map(), ways = [], ends = new Map();
        let before = null;
        // What reaches farthest into the corner comes first: the others follow it.
        const reach = element => { const box = element.getBoundingClientRect(); return corner.isLeft ? -box.left : box.right; };
        for (let pass = 0; pass < 24 && performance.now() < end; pass++) {
          const left = things(area).sort((a, b) => reach(b) - reach(a));
          // All of it together, at last: moved well one by one, two things can still have met.
          if (!left.length) return before === null || crowding(document.documentElement, area) <= before;
          before ??= crowding(document.documentElement, area);
          for (const thing of left) for (let each = thing; each; each = above(each)) if (!ends.has(each)) ends.set(each, each.getBoundingClientRect().bottom);
          let didMove = false;
          for (const thing of left) {
            if (!tried.has(thing)) tried.set(thing, new Set());
            const header = row(thing, area, tried.get(thing), ends);
            if (header) {
              // Also when it doesn't help: something else around it is next.
              didMove = true;
              tried.get(thing).add(header);
              const back = pad(header, area);
              if (back && things(area).includes(thing)) back();
              break;
            }
          }
          // Rows first: one that gets higher can take the next one out of the corner with it.
          if (!didMove && mayShift) didMove = left.some(thing => shift(thing, area, ways, left));
          if (!didMove && !left.some(thing => lower(thing, area))) return false;
        }
        return !things(area).length && crowding(document.documentElement, area) <= before;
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
      /** A page that is turned draws the color of a bar in another way (`PhoneLookScript`). */
      function drawnOn(element) {
        const style = getComputedStyle(element);
        return window.__aereDrawn?.(style) ?? style;
      }
      function color(x, y, isOut = () => false) {
        // From the top down: a page under a dialog is seen through something dark.
        const mixed = [0, 0, 0];
        let left = 1;
        for (const element of document.elementsFromPoint(x, y)) {
          if (isOut(element)) continue;
          const style = drawnOn(element);
          if (["IMG", "VIDEO", "CANVAS"].includes(element.tagName) || style.backgroundImage !== "none") return null;
          const covers = alpha(style.backgroundColor) * Number(style.opacity), parts = covers > 0 ? rgb(style.backgroundColor) : null;
          if (!parts) continue;
          for (let i = 0; i < 3; i++) mixed[i] += parts[i] * covers * left;
          left *= 1 - covers;
          if (left < 0.05) break;
        }
        return left < 0.5 ? mixed.map(part => Math.min(255, part / (1 - left))) : null;
      }
      /** What the page starts with, from side to side: a logo in the middle says nothing. */
      function edges(area) {
        let isPicture = false;
        for (const x of [area.slack * 2, area.page - area.slack * 2, area.page / 2]) {
          const found = color(x, area.slack);
          if (found) return found;
          isPicture ||= document.elementsFromPoint(x, area.slack).some(each => ["IMG", "VIDEO", "CANVAS"].includes(each.tagName) || drawnOn(each).backgroundImage !== "none");
        }
        // (Nothing is drawn there: that is the page's own ground, which the app knows.)
        // (And on a turned page its makers' color for the browser is of the look it doesn't have.)
        if (!isPicture || window.__aereLook?.mode === "turned") return null;
        // A picture or something that fades: what the page itself says for the browser around it.
        const said = [...document.querySelectorAll("meta[name=theme-color]")].find(each => !each.media || matchMedia(each.media).matches)?.content;
        return said && CSS.supports("color", said) ? rgb(said) : null;
      }
      /** Where everything stands that was changed: on the screen, and on the page. */
      function places() {
        const boxes = [...changed.keys()].map(each => each.getBoundingClientRect());
        return [boxes.map(box => Math.round(box.top) + " " + Math.round(box.width)).join(), boxes.map(box => Math.round(box.top + window.scrollY) + " " + Math.round(box.width)).join()];
      }
      /** The old page is still on the screen until this one has drawn something: the app has to hear it then, not earlier. */
      function tell(news) {
        if (isDrawn) app.postMessage(news); else waiting = news;
      }
      function drawn() {
        if (isDrawn) return;
        isDrawn = true;
        if (waiting) app.postMessage(waiting);
        waiting = null;
        look();
      }
      function look() {
        clearTimeout(timer);
        timer = 0;
        // (Before it has drawn anything, half a page says nothing about its header.)
        if (!corner || !document.body || (document.readyState === "loading" && !isDrawn)) return;
        // The phone was folded just now, and the page is still as wide as before: its header isn't where it will be.
        if (performance.now() < widthDue && Math.abs(outerWidth - corner.page) > 2) return lookIn(30);
        // Somebody zoomed in: they have their own way to every corner.
        if (window.visualViewport && visualViewport.width < pageWidth() * 0.95) return;
        // (It couldn't a moment ago, and more is still coming.)
        if (document.readyState === "loading" && performance.now() < next) return lookIn(next - performance.now());
        const here = area(), isAtTop = window.scrollY <= 2;
        if (isFree) {
          // Something came later and pushed the rest down, or away: it is all looked at anew. (Scrolled on, headers hide and come back by themselves.)
          const now = isAtTop ? places() : stood;
          if (now[0] !== stood[0] && now[1] !== stood[1]) undoAll();
          if (!makeRoom(here)) {
            undoAll();
            // (Still loading: the next look can find more.)
            if (document.readyState === "loading") { next = performance.now() + 1000; wake(); return; }
            isFree = false;
          }
          if (isAtTop) stood = places();
        } else if (!corner.isRow && tries > 0 && performance.now() < 8000 && isAtTop) {
          // It couldn't, but a page that is still being put together gets another row on top, and then it can.
          tries--;
          // (An empty corner says nothing: the header may only be on its way.)
          if (makeRoom(here) && changed.size) { isFree = true; stood = places(); } else undoAll();
        }
        wake();
        const middle = (here.left + here.right) / 2;
        // (Below the corner: what the page starts with. Scrolled on, that is out of sight.)
        if (isFree) shade = color(middle, here.bottom / 2); else if (isAtTop) shade = corner.isRow ? edges(here) : color(middle, here.slack);
        const news = { isFree, isAtTop: isFree || isAtTop, color: shade, address: location.href, page: corner.page }, text = JSON.stringify(news);
        if (text !== told) { told = text; tell(news); }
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
        // (Found out before that it can't: only the color is asked for.)
        isFree = !value?.isKnown;
        told = "";
        next = 0;
        width = innerWidth;
        widthDue = performance.now() + 1000;
        look();
        wake();
      }
      function ask() { Promise.resolve(app.postMessage("corner")).then(value => { if (value || corner) start(value ?? null); }, () => {}); }

      // (`look`: `PhoneLookScript` gave something another color.)
      window.aereCorner = { start, look: () => { if (corner) lookIn(150); } };
      let isListening = false;
      function listen() {
        if (isListening) return;
        isListening = true;
        addEventListener("resize", () => { if (corner && innerWidth !== width) { if (isFree) start(corner); else width = innerWidth; } });
        addEventListener("scroll", () => lookIn(180), { passive: true });
        // A menu opens over the page, with its own button in the corner.
        addEventListener("click", () => { setTimeout(look, 350); setTimeout(look, 1000); }, true);
        matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => lookIn(300));
        document.addEventListener("DOMContentLoaded", look);
        addEventListener("load", () => { look(); setTimeout(look, 800); setTimeout(look, 2500); });
        // Something came in softly, and nothing about it could be seen before.
        for (const name of ["transitionend", "animationend"]) document.addEventListener(name, () => lookIn(400), { capture: true, passive: true });
        // (While it loads, a header can be there in pieces.)
        new MutationObserver(() => { if (tries < 1 && retried < 6) { tries = 1; retried++; } lookIn(performance.now() < 10000 ? 150 : 500); }).observe(document.documentElement, { childList: true, subtree: true });
      }
      // Back to a page that was only put aside: the phone may have been folded since.
      addEventListener("pageshow", event => { if (event.persisted) { told = ""; ask(); } });
      ask();
      try {
        new PerformanceObserver(list => { if (list.getEntriesByName("first-contentful-paint").length) requestAnimationFrame(drawn); }).observe({ type: "paint", buffered: true });
      } catch {}
      // (A page without anything to draw.)
      addEventListener("load", () => setTimeout(drawn, 300));
      if (document.readyState === "complete") setTimeout(drawn, 300);
    })();
    """#
}
