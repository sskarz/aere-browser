//
//  PhoneParts.swift
//  AereBrowserKit
//
//  (iPhone browser) Parts of a site that the person hid, as the Mac's Touch-ups do. A part that has a name of its own on the site (an id, or a bar
//  that stays in place) is hidden on all of its pages, anything else only on the page it was hidden on: "the third box" is another one there.
//

import Foundation

public nonisolated struct PhonePart: Codable, Equatable, Sendable {
    /// How to find it, for CSS.
    public let selector: String
    /// The page it is on. Nil: on all of the site's.
    public let path: String?
    /// It lay over the page, which can't be scrolled until it is gone.
    public let frees: Bool

    /// What the script says. Anything could be in it.
    public init?(_ news: Any?) {
        guard let news = news as? [String: Any], let selector = news["selector"] as? String, !selector.isEmpty, selector.count <= 1000 else { return nil }
        let path = news["path"] as? String
        guard path.map({ $0.count <= 2000 }) != false else { return nil }
        (self.selector, self.path, self.frees) = (selector, path, news["frees"] as? Bool == true)
    }

    public var forScript: [String: Any] {
        var all: [String: Any] = ["selector": selector, "frees": frees]
        all["path"] = path
        return all
    }
}

public nonisolated struct PhoneParts: Codable, Equatable, Sendable {
    /// The oldest one goes then.
    static let mostOfASite = 100
    private var sites: [String: [PhonePart]] = [:]

    public init() {}

    private static func site(_ url: URL?) -> String? { url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0.host()?.lowercased() : nil } }

    public func of(_ url: URL?) -> [PhonePart] { Self.site(url).flatMap { sites[$0] } ?? [] }

    public mutating func hide(_ part: PhonePart, on url: URL?) {
        guard let site = Self.site(url) else { return }
        sites[site] = (sites[site, default: []].filter { $0 != part } + [part]).suffix(Self.mostOfASite)
    }

    public mutating func show(_ part: PhonePart, on url: URL?) { set(of(url).filter { $0 != part }, on: url) }

    public mutating func set(_ parts: [PhonePart], on url: URL?) { if let site = Self.site(url) { sites[site] = parts.isEmpty ? nil : parts } }

    public mutating func forget(where isOne: (String) -> Bool) { sites = sites.filter { !isOne($0.key) } }

    /// Whether some of them are on this very page.
    public func hasAny(on url: URL?) -> Bool { of(url).contains { $0.path == nil || $0.path == url?.path(percentEncoded: true) } }

    /// For the start of the page, before anything of it is drawn.
    public func script(for url: URL?) -> String? {
        let parts = of(url)
        guard !parts.isEmpty, let data = try? JSONSerialization.data(withJSONObject: parts.map(\.forScript)) else { return nil }
        return "window.aereParts?.write(\(String(decoding: data, as: UTF8.self)))"
    }

    public static let messageName = "aereParts"

    public static let source = #"""
    (() => {
      if (window.aereParts) { return; }
      let parts = [], sheet = null, glass = null, ink = null, isCalm = false, busy = new Set();
      const say = part => window.webkit?.messageHandlers?.aereParts?.postMessage(part);
      const isHere = part => !part.path || part.path === location.pathname;
      const css = () => parts.filter(isHere).map(part => part.selector + " { display: none !important; }" + (part.frees ? "\nhtml, body { overflow: auto !important; position: static !important; }" : ""));
      // (Not a <style>: a strict page, github.com for one, allows only its own.)
      const draw = () => {
        const rules = css(), all = document.adoptedStyleSheets, isIn = all.includes(sheet);
        if (!rules.length) { if (isIn) { document.adoptedStyleSheets = all.filter(one => one !== sheet); } return; }
        sheet ??= new CSSStyleSheet();
        // (Each by itself: one that can't be read doesn't take the others with it.)
        sheet.replaceSync(rules.join("\n"));
        if (!isIn) { document.adoptedStyleSheets = [...all, sheet]; }
      };
      // A page that sets up its own meanwhile may have put ours out. (Some do it long after they are there: looked at again while they are read.)
      const again = () => { if (parts.length && !(sheet && document.adoptedStyleSheets.includes(sheet))) { draw(); } };
      for (const kind of ["DOMContentLoaded", "load", "scroll", "touchend"]) { window.addEventListener(kind, again, { capture: true, passive: true }); }
      const write = list => { parts = list; draw(); };

      // ---- which part is meant
      const isName = name => /^[A-Za-z][A-Za-z_-]{2,40}$/.test(name);
      const isOne = selector => { try { return document.querySelectorAll(selector).length === 1; } catch { return false; } };
      const area = box => Math.max(0, box.width) * Math.max(0, box.height);
      const isPinned = node => ["fixed", "sticky"].includes(getComputedStyle(node).position);
      const whole = "main, article, [role=main], #root, #app, #__next";
      const part = node => {
        const screen = innerWidth * innerHeight;
        let best = node, isOver = null;
        // Something that lies over the page is one part, whatever in it was pressed.
        for (let up = node; up && up !== document.body && up !== document.documentElement; up = up.parentElement) { if (getComputedStyle(up).position === "fixed" || up.matches("dialog[open]")) { isOver = up; } }
        if (isOver) {
          const box = isOver.getBoundingClientRect(), own = node.getBoundingClientRect();
          // (Unless that is the whole site in a box of its own.)
          if (area(box) < screen * 0.95 || isOver.innerText.length < 3000 && isOver.querySelectorAll("*").length < 400) { return isOver; }
          if (area(own) >= screen * 0.9) { return null; }
        }
        // What is around it and hardly larger is the same thing to the eye, and a word or a button alone is too little.
        for (let up = node.parentElement; up && up !== document.body && up !== document.documentElement; up = up.parentElement) {
          const box = best.getBoundingClientRect(), around = up.getBoundingClientRect();
          const isSmall = box.height < 40 || box.width < 60 || getComputedStyle(best).display.startsWith("inline");
          // (Nothing else is in it.)
          const isAll = up.childElementCount === 1 && up.innerText?.trim() === best.innerText?.trim();
          if (up.matches(whole) || area(around) > screen * 0.75 && area(around) > area(box) * 1.1) { break; }
          if (isAll || area(around) <= area(box) * 1.35 || isSmall && area(around) <= Math.max(area(box) * 12, 12000)) { best = up; } else { break; }
        }
        const box = best.getBoundingClientRect();
        // The page itself, or nearly.
        if (best === document.body || best === document.documentElement || best.matches(whole) || box.height > innerHeight * 2.5 && box.width > innerWidth * 0.8) { return null; }
        return area(box) > 0 ? best : null;
      };
      const steps = (node, stop) => {
        const path = [];
        for (let at = node; at && at !== stop; at = at.parentElement) {
          const same = at.parentElement ? [...at.parentElement.children].filter(child => child.tagName === at.tagName) : [];
          path.unshift(CSS.escape(at.localName) + (same.length > 1 ? `:nth-of-type(${same.indexOf(at) + 1})` : ""));
        }
        return path.join(" > ");
      };
      const find = node => {
        const id = node.id && isName(node.id) ? "#" + CSS.escape(node.id) : null;
        if (id && isOne(id)) { return { selector: id }; }
        const names = [...node.classList].filter(isName).slice(0, 4), named = names.length ? node.localName + names.map(name => "." + CSS.escape(name)).join("") : null;
        if (named && isOne(named)) { return isPinned(node) || node.matches("header, footer, nav, aside, dialog") ? { selector: named } : { selector: named, path: location.pathname }; }
        for (let up = node.parentElement; up; up = up.parentElement) {
          const from = up === document.body ? "body" : up.id && isName(up.id) && isOne("#" + CSS.escape(up.id)) ? "#" + CSS.escape(up.id) : null;
          if (!from) { continue; }
          const selector = from + " > " + steps(node, up);
          return isOne(selector) ? { selector, path: location.pathname } : null;
        }
        return null;
      };

      // ---- the red pen
      const scribble = async node => {
        const box = node.getBoundingClientRect(), top = Math.max(box.top, 0), bottom = Math.min(box.bottom, innerHeight), high = bottom - top, wide = box.width;
        if (isCalm || high < 1) { return; }
        const lines = Math.max(4, Math.round(wide / 42));
        let way = `M8 ${high * 0.25}`;
        for (let i = 1; i <= lines; i++) { way += `L${8 + (wide - 16) * (i - 0.5) / lines} ${i % 2 ? high * 0.86 : high * 0.14}`; }
        const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg"), line = document.createElementNS("http://www.w3.org/2000/svg", "path");
        svg.style.cssText = `position:absolute;left:${box.left}px;top:${top}px;width:${wide}px;height:${high}px;overflow:visible;pointer-events:none`;
        line.setAttribute("d", way + `L${wide - 8} ${high * 0.7}`);
        line.setAttribute("pathLength", "1");
        line.style.cssText = `fill:none;stroke:${ink};stroke-width:7;stroke-linecap:round;stroke-linejoin:round;stroke-dasharray:1`;
        svg.append(line);
        glass?.shadow.append(svg);
        const drawn = line.animate([{ strokeDashoffset: 1 }, { strokeDashoffset: 0 }], { duration: 360, easing: "linear", fill: "both" });
        await Promise.race([drawn.finished.catch(() => {}), new Promise(done => setTimeout(done, 700))]);
        svg.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 260, delay: 60, fill: "both" });
        setTimeout(() => svg.remove(), 400);
      };
      const collapse = async node => {
        const box = node.getBoundingClientRect(), style = getComputedStyle(node), isFlat = isCalm || isPinned(node) || style.position === "absolute" || style.display.startsWith("inline") || style.display.startsWith("table") || box.height > innerHeight;
        const from = { opacity: 1 }, to = { opacity: 0 };
        if (!isFlat) {
          Object.assign(from, { height: box.height + "px", overflow: "hidden", boxSizing: "border-box", minHeight: "0" });
          Object.assign(to, { height: "0", overflow: "hidden", boxSizing: "border-box", minHeight: "0" });
          for (const side of ["marginTop", "marginBottom", "paddingTop", "paddingBottom", "borderTopWidth", "borderBottomWidth"]) { from[side] = style[side]; to[side] = "0px"; }
        }
        const going = node.animate([from, to], { duration: isCalm ? 160 : 300, easing: "cubic-bezier(.3,.8,.3,1)", fill: "both" });
        await Promise.race([going.finished.catch(() => {}), new Promise(done => setTimeout(done, 700))]);
        return going;
      };
      const isLocked = () => [document.documentElement, document.body].some(node => node && (["hidden", "clip"].includes(getComputedStyle(node).overflowY) || getComputedStyle(node).position === "fixed"));
      const hide = async node => {
        const chosen = node && part(node);
        if (!chosen || busy.has(chosen)) { return; }
        const found = find(chosen);
        if (!found) { return; }
        busy.add(chosen);
        const box = chosen.getBoundingClientRect(), isOver = isPinned(chosen) || chosen.matches("dialog");
        const news = { selector: found.selector, path: found.path ?? null, frees: isOver && area(box) > innerWidth * innerHeight * 0.3 && isLocked() };
        await scribble(chosen);
        const going = await collapse(chosen);
        // (Hidden for good before what moved it lets go.)
        parts = [...parts, news];
        draw();
        going.cancel();
        busy.delete(chosen);
        say(news);
      };

      // ---- the person's finger: the page doesn't hear of it
      const under = event => {
        const seen = document.elementsFromPoint(event.clientX, event.clientY).find(node => node !== glass?.node);
        return seen && seen !== document.body && seen !== document.documentElement ? seen : null;
      };
      const pressed = event => {
        // (What the page presses by itself isn't the person's finger.)
        if (!glass || !event.isTrusted) { return; }
        // (Not of a touch: there would be no click then, and no scrolling.)
        if (!event.type.startsWith("touch") && !event.type.startsWith("pointer")) { event.preventDefault(); }
        event.stopImmediatePropagation();
        // (VoiceOver presses the part itself, not what is over it.)
        if (event.type === "click") { hide(event.target === glass.node ? under(event) : event.target); }
      };
      const kinds = ["click", "mousedown", "mouseup", "pointerdown", "pointerup", "touchstart", "touchend", "contextmenu"];
      const start = (color, calm) => {
        if (glass) { return; }
        [ink, isCalm] = [color, calm];
        const node = document.createElement("div"), shadow = node.attachShadow({ mode: "closed" });
        node.style.cssText = "all:initial!important;position:fixed!important;inset:0!important;width:100%!important;height:100%!important;margin:0!important;padding:0!important;border:0!important;background:transparent!important;z-index:2147483647!important;touch-action:manipulation!important;-webkit-tap-highlight-color:transparent!important;-webkit-user-select:none!important;overflow:visible!important";
        node.setAttribute("aria-hidden", "true");
        // WebKit on a phone makes a click of a touch only where somebody listens for one: the window doesn't count.
        node.addEventListener("click", () => {});
        // (Over what is over everything, and in a dialog that keeps the rest of the page still.)
        ([...document.querySelectorAll("dialog[open]")].filter(open => open.matches(":modal")).pop() ?? document.documentElement).append(node);
        try { node.popover = "manual"; node.showPopover(); } catch {}
        glass = { node, shadow };
        kinds.forEach(kind => window.addEventListener(kind, pressed, { capture: true, passive: false }));
      };
      const stop = () => {
        kinds.forEach(kind => window.removeEventListener(kind, pressed, { capture: true }));
        glass?.node.remove();
        glass = null;
      };
      /// Those that are there again come back softly.
      const show = list => {
        const old = parts.filter(part => isHere(part) && !list.some(other => other.selector === part.selector && (other.path ?? null) === (part.path ?? null)));
        write(list);
        for (const part of old) {
          let node = null;
          try { node = document.querySelector(part.selector); } catch {}
          node?.animate(isCalm ? [{ opacity: 0 }, { opacity: 1 }] : [{ opacity: 0, transform: "scale(.94)" }, { opacity: 1, transform: "none" }], { duration: 320, easing: "cubic-bezier(.3,1.3,.5,1)" });
        }
        const first = old[old.length - 1] && document.querySelector(old[old.length - 1].selector), box = first?.getBoundingClientRect();
        if (box && old.length === 1 && (box.bottom < 0 || box.top > innerHeight)) { first.scrollIntoView({ block: "center", behavior: isCalm ? "auto" : "smooth" }); }
      };
      window.aereParts = { write, start, stop, show };
    })();
    """#
}
