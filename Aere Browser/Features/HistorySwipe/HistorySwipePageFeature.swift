//
//  HistorySwipePageFeature.swift
//  Aere Browser
//
//  (Ink Nudge, 2026-12-13) Did the page handle the swipe's first wheel events itself? A page that pans something on
//  the wheel (a map, a canvas app, a script carousel) calls `preventDefault()` on it; WebKit's own swipe only began
//  once the page left the event unhandled, and Aere's swipe does the same.
//
//  A small script in Aere's isolated world, every frame, document start, listens to `wheel` on `window` (capture,
//  passive: it never blocks or slows scrolling) and, after the event's dispatch has finished (a 0 ms timer, so every
//  page listener has run), reports whether a horizontally dominant event was cancelled. The page world can't see or
//  change the listener, and the isolated world reads the DOM event's real `defaultPrevented` flag. Only trusted events
//  count (a page re-dispatching its own can't decide). Every cancelled one is reported, a not-cancelled one at most
//  every 40 ms, each with its time (epoch ms) so the swipe ignores an earlier gesture's report.
//
//  `HistorySwipeController` forwards the gesture's events to the page until it has an answer (`pageHandledWheel`):
//  cancelled = the page's gesture for good; not cancelled = the swipe's.
//

import WebKit

@MainActor
final class HistorySwipePageFeature: NSObject, AerePageFeature, WKScriptMessageHandler {
    static let shared = HistorySwipePageFeature()
    static let handlerName = "aereSwipeWheel"

    private static var installed = false
    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    /// Window controllers' swipes, told of every report (weak).
    private let listeners = NSHashTable<HistorySwipeController>.weakObjects()

    /// Registers the page feature (idempotent; at launch, before the first web view).
    static func install() {
        guard !installed else { return }
        installed = true
        AerePageFeatures.register(shared)
    }

    func addListener(_ controller: HistorySwipeController) { listeners.add(controller) }

    // MARK: AerePageFeature

    func install(in controller: WKUserContentController, for tab: WebKitTab) {
        guard !controllers.contains(controller) else { return }
        controllers.add(controller)
        // A copied configuration shares its controller (lesson 161): never add the same handler twice.
        controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: AerePageScript.world)
        controller.add(self, contentWorld: AerePageScript.world, name: Self.handlerName)
    }

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
        [WKUserScript(source: Self.source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                      in: AerePageScript.world)]
    }

    // MARK: Messages

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let webView = message.webView, let body = message.body as? [String: Any],
                  let cancelled = body["c"] as? Int else { return }
            let time = (body["t"] as? NSNumber)?.doubleValue
            for controller in listeners.allObjects {
                controller.pageHandledWheel(in: webView, cancelled: cancelled != 0, at: time)
            }
        }
    }

    static let source = """
    (() => {
      if (window.__aereSwipeWheel) { return; }
      window.__aereSwipeWheel = true;
      let lastKept = -1e9;
      addEventListener('wheel', (event) => {
        if (!event.isTrusted) { return; }
        const dx = Math.abs(event.deltaX), dy = Math.abs(event.deltaY);
        if (dx === 0 || dx < dy) { return; }
        const t = performance.timeOrigin + event.timeStamp;
        setTimeout(() => {
          const c = event.defaultPrevented ? 1 : 0;
          if (!c) { if (t - lastKept < 40) { return; } lastKept = t; }
          try { window.webkit.messageHandlers.aereSwipeWheel.postMessage({ c, t }); } catch (e) {}
        }, 0);
      }, { capture: true, passive: true });
    })();
    """
}
