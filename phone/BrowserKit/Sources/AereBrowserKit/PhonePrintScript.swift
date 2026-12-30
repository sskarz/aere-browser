//
//  PhonePrintScript.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-29) A page's own Print button. WebKit tells an app nothing of `window.print()` that Apple documents, so Aere puts its own in the
//  page's world. That one only sends an event, which the script in Aere's world hears and tells the app: the page never sees that there is an app
//  (`window.webkit`). The event has another name in each tab, or sites could listen for it. As in Safari on an iPhone, the page's script goes on at once.
//
//  The event goes over `visualViewport`: `document.write` takes every listener off the window and its nodes, and the usual receipt is written that way.
//

import Foundation

public enum PhonePrintScript {
    public static let name = "aerePrint"

    /// In the page's own world, in every frame.
    public static func pageSource(event: String) -> String {
        """
        (() => {
          const send = EventTarget.prototype.dispatchEvent.bind(visualViewport), Sent = Event;
          // (Bound, so that it reads as one of the browser's own.)
          const value = (() => { send(new Sent("\(event)")); }).bind(null);
          Object.defineProperty(value, "name", { value: "print", configurable: true });
          Object.defineProperty(window, "print", { value, writable: true, enumerable: true, configurable: true });
        })();
        """
    }

    /// In Aere's world, in every frame. Says `{ pressed }`, and a frame also `html` or `pdf`: iOS prints only whole pages, so a frame is printed from a copy.
    public static func source(event: String) -> String { #"""
        (() => {
          if (window.aerePrints) return;
          window.aerePrints = true;
          const same = (window, ask) => { try { return ask(window) === true; } catch { return false; } };
          /** Pressed a moment ago, here or in a page of the same site around it or that opened it. */
          function isPressed() {
            for (let one = window; ; one = one.parent) {
              if (same(one, one => one.navigator.userActivation.isActive)) return true;
              if (one === one.parent) break;
            }
            return same(window.opener, one => one.navigator.userActivation.isActive);
          }
          function copy() {
            const all = document.documentElement.cloneNode(true);
            for (const part of all.querySelectorAll("script, noscript, meta[http-equiv=refresh i]")) part.remove();
            return (document.compatMode === "CSS1Compat" ? "<!doctype html>" : "") + all.outerHTML;
          }
          /** The file itself, as base64. */
          async function sendPDF(pressed) {
            const file = await (await fetch(location.href)).blob();
            if (file.size > 20_000_000) return;
            const reader = new FileReader();
            reader.onload = () => say({ pressed, pdf: reader.result.slice(reader.result.indexOf(",") + 1) });
            reader.readAsDataURL(file);
          }
          const say = news => window.webkit.messageHandlers.aerePrint.postMessage(news);
          visualViewport.addEventListener("\#(event)", () => {
            const pressed = isPressed();
            if (window === top) return say({ pressed });
            // (An ad's frame can't print by itself.)
            if (!pressed && !same(top, top => top.document !== null)) return;
            let isSaid = false;
            const sayOnce = () => {
              if (isSaid) return;
              isSaid = true;
              if (document.contentType === "application/pdf") return sendPDF(pressed);
              const html = copy();
              if (html.length <= 5_000_000) say({ pressed, html });
            };
            if (document.readyState === "complete") return sayOnce();
            window.addEventListener("load", sayOnce, { once: true });
            setTimeout(sayOnce, 3000);
          });
        })();
        """# }
}

/// How often a page may open iOS's print sheet: `PagePrints`.
public struct PhonePrints: Sendable {
    private var prints = PagePrints()
    public init() {}

    /// `lastTap`: the person's last press on the page, if the script says that the print came of one.
    public mutating func mayPrint(lastTap: Date?, now: Date = Date()) -> Bool {
        prints.mayPrint(lastPress: lastTap?.timeIntervalSinceReferenceDate, now: now.timeIntervalSinceReferenceDate)
    }
    public mutating func ended(now: Date = Date()) { prints.ended(now: now.timeIntervalSinceReferenceDate) }
    /// The person went to another page.
    public mutating func personOpenedPage() { prints.personOpenedPage() }
}
