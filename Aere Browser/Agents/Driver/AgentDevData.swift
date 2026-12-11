//
//  AgentDevData.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) Developer data for agent tabs: the console, JavaScript errors and the network.
//  Memory only, per attached tab, gone on detach and when the tab closes.
//
//  How the data gets here:
//    • Console: a page-world script (the owner-approved third page-world script, added only to attached agent tabs by
//      `WebContentServices`) wraps `console.log / info / debug / warn / error` and hands each call to the document as a
//      `CustomEvent` named `__aere_agent_console` whose detail is a JSON string. The `aere-agent` world listens for it,
//      validates the shape, and posts `{type: "console", kind, text}` to the `aereAgent` handler. The page world has no
//      message handler of its own.
//    • JavaScript errors (`error`, `unhandledrejection`, failed resource loads): listened to from the agent world.
//    • Network: a `PerformanceObserver` for resource and navigation timing in the agent world (address, type, status
//      where WebKit reports it, duration, size). It sees finished requests only.
//  Everything the page sends is untrusted data: kinds are an allow-list, text is capped, rates are limited in the
//  page and again here.
//
//  Ring buffers: at most 200 entries and 64 KB of text per tab and kind of log (console / network). A full ring
//  drops its oldest entries; `AgentLogPage.dropped` counts the ones an agent has not seen.
//

import Foundation

/// One ring of log entries.
@MainActor
final class AgentLogRing {
    static let maxEntries = 200
    static let maxBytes = 64 * 1024
    static let maxTextLength = 1_000

    private(set) var entries: [AgentLogEntry] = []
    /// (Review round, #1674) The origin of the frame each entry came from (WebKit's `WKFrameInfo.securityOrigin`,
    /// never the page's word), same index as `entries`; nil = unknown (opaque).
    private(set) var origins: [String?] = []
    private(set) var bytes = 0
    private(set) var lastSequence = 0

    func append(kind: String, text: String, origin: String? = nil, at date: Date = Date()) {
        let clipped = text.count > Self.maxTextLength ? String(text.prefix(Self.maxTextLength - 1)) + "…" : text
        lastSequence += 1
        entries.append(AgentLogEntry(sequence: lastSequence, at: date, kind: kind, text: clipped))
        origins.append(origin)
        bytes += clipped.utf8.count + kind.utf8.count + 16
        while entries.count > Self.maxEntries || bytes > Self.maxBytes, let first = entries.first {
            bytes -= first.text.utf8.count + first.kind.utf8.count + 16
            entries.removeFirst()
            origins.removeFirst()
        }
    }

    /// The entries after `since` (the previous page's `next`; nil = all), `next` for the following call, and how many
    /// of the entries after `since` were already dropped.
    /// `allowedOrigins` as for `read`: nil = every frame's entries; otherwise only entries from frames whose origin
    /// is in the set (an ungranted cross-origin frame's console and requests stay out, as its text does in `read`).
    func page(since: Int?, allowedOrigins: Set<String>? = nil) -> AgentLogPage {
        let from = max(0, since ?? 0)
        let kept = zip(entries, origins).filter { entry, origin in
            entry.sequence > from && AgentDriver.isAllowed(origin, by: allowedOrigins)
        }.map(\.0)
        let firstKept = entries.first?.sequence ?? (lastSequence + 1)
        let dropped = max(0, firstKept - 1 - from)
        return AgentLogPage(entries: kept, next: max(from, lastSequence), dropped: dropped)
    }
}

/// A tab's developer data.
@MainActor
final class AgentDevData {
    let console = AgentLogRing()
    let network = AgentLogRing()

    static let consoleKinds: Set<String> = ["log", "warn", "error", "exception"]
    private static let maxNetworkBatch = 50

    /// Validates one handler message (`{type: "console" | "network", …}`); false = not a dev-data message or malformed.
    @discardableResult
    func receive(_ body: Any, origin: String? = nil) -> Bool {
        guard let body = body as? [String: Any], let type = body["type"] as? String else { return false }
        switch type {
        case "console":
            // (Review round 2026-12-11, #1698) A batch: `{type, items: [[kind, text], …]}` (≤ 50), each entry checked
            // like a single one (a malformed entry is skipped). The single shape `{type, kind, text}` is still read.
            if body.count == 2, let items = body["items"] as? [Any] {
                guard items.count <= Self.maxNetworkBatch else { return false }
                for case let item as [Any] in items {
                    guard item.count == 2, let kind = item[0] as? String, Self.consoleKinds.contains(kind),
                          let text = item[1] as? String, text.utf8.count <= 8_000 else { continue }
                    console.append(kind: kind, text: Self.oneLine(text), origin: origin)
                }
                return true
            }
            guard body.count == 3, let kind = body["kind"] as? String, Self.consoleKinds.contains(kind),
                  let text = body["text"] as? String, text.utf8.count <= 8_000 else { return false }
            console.append(kind: kind, text: Self.oneLine(text), origin: origin)
            return true
        case "network":
            guard body.count == 2, let items = body["items"] as? [Any], items.count <= Self.maxNetworkBatch else { return false }
            for case let item as [Any] in items {
                guard item.count == 2, let kind = item[0] as? String, kind.utf8.count <= 24, kind.allSatisfy({ $0.isLetter || $0 == "-" }),
                      let text = item[1] as? String, text.utf8.count <= 1_200 else { continue }
                network.append(kind: kind, text: Self.oneLine(text), origin: origin)
            }
            return true
        default:
            return false
        }
    }

    /// Control and bidi characters out, newlines kept as `⏎` so one entry stays one line.
    nonisolated static func oneLine(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0D: out += "⏎"
            case 0x00..<0x20, 0x7F, 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069: continue
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

nonisolated enum AgentDevDataScript {
    /// The page-world console capture: wraps the console methods, reports to the document through a CustomEvent.
    static let pageSource: String = #"""
(() => {
'use strict';
const c = window.console;
if (!c) { return; }
const EV = '__aere_agent_console';
let armed = true;
let windowStart = 0, inWindow = 0;
const bounded = (v, depth) => {
  try {
    if (typeof v === 'string') return v.length > 500 ? v.slice(0, 499) + '…' : v;
    if (v === null || v === undefined || typeof v === 'number' || typeof v === 'boolean' || typeof v === 'bigint') return String(v);
    if (typeof v === 'symbol') return v.toString();
    if (typeof v === 'function') return '[function ' + (v.name || '') + ']';
    if (v instanceof Error) return String(v.stack || v).slice(0, 600);
    if (depth > 2) return Array.isArray(v) ? '[array]' : '[object]';
    if (Array.isArray(v)) return '[' + v.slice(0, 10).map((x) => bounded(x, depth + 1)).join(', ') + (v.length > 10 ? ', …' : '') + ']';
    if (v && typeof v === 'object') {
      if (v.nodeType === 1) return '<' + String(v.localName) + '>';
      const keys = Object.keys(v).slice(0, 12);
      return '{' + keys.map((k) => k + ': ' + bounded(v[k], depth + 1)).join(', ') + (Object.keys(v).length > 12 ? ', …' : '') + '}';
    }
    return String(v);
  } catch (e) { return '[unprintable]'; }
};
const send = (kind, args) => {
  if (!armed) { return; }
  const t = Date.now();
  if (t - windowStart > 1000) { windowStart = t; inWindow = 0; }
  if (++inWindow > 300) { return; }
  const parts = [];
  for (let i = 0; i < args.length && i < 8; i++) { parts.push(bounded(args[i], 0)); }
  let text = parts.join(' ');
  if (text.length > 2000) { text = text.slice(0, 1999) + '…'; }
  window.dispatchEvent(new CustomEvent(EV, { detail: JSON.stringify([kind, text]) }));
};
const wrapped = [];
for (const [method, kind] of [['log', 'log'], ['info', 'log'], ['debug', 'log'], ['warn', 'warn'], ['error', 'error']]) {
  const orig = c[method];
  if (typeof orig !== 'function') { continue; }
  const wrapper = function () { try { send(kind, arguments); } catch (e) {} return orig.apply(this, arguments); };
  try { Object.defineProperty(wrapper, 'name', { value: orig.name }); } catch (e) {}
  c[method] = wrapper;
  wrapped.push([method, orig, wrapper]);
}
window.addEventListener(EV + '_off', () => {
  armed = false;
  for (const [method, orig, wrapper] of wrapped) { if (c[method] === wrapper) { c[method] = orig; } }
}, { once: true });
})();
"""#

    /// The agent-world side: console relay, JS errors, resource timing.
    static let agentSource: String = #"""
(() => {
'use strict';
// (Review round 2026-12-11, #1697) In a child frame the engine may not be there yet: the hello stub's disarm list.
const A = globalThis.__aereAgent || globalThis.__aereAgentStub;
if (!A || globalThis.__aereAgentDevData) { return; }
const handler = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.aereAgent;
if (!handler) { return; }
const post = (body) => { try { handler.postMessage(body); } catch (e) {} };
let windowStart = 0, inWindow = 0;
const allowed = () => {
  const t = Date.now();
  if (t - windowStart > 1000) { windowStart = t; inWindow = 0; }
  return ++inWindow <= 300;
};
const clip = (s, n) => { s = String(s == null ? '' : s); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
const KINDS = ['log', 'warn', 'error'];
// (Review round 2026-12-11, #1698) Console entries are batched like the network ones: one message per 60 ms, at most
// 50 entries each, in order. `flush()` sends what is waiting at once (the console / network tools call it first).
let consolePending = [];
let consoleTimer = 0;
const flushConsole = () => {
  consoleTimer = 0;
  while (consolePending.length) { post({ type: 'console', items: consolePending.splice(0, 50) }); }
};
// (Review round QA, #1703) A document that is going away (`pagehide`: a navigation, a reload, the tab closing) runs no
// more timers, so what waits for the 60 ms timer would be lost: everything waiting goes at once then, and so does every
// line logged after it (the page's own `pagehide` / `unload` handlers). A page restored from the back/forward cache
// batches again.
let leaving = false;
const queue = (kind, text) => {
  consolePending.push([kind, text]);
  if (consolePending.length > 500) { consolePending.splice(0, consolePending.length - 500); }
  if (leaving) { if (consoleTimer) { clearTimeout(consoleTimer); } flushConsole(); return; }
  if (!consoleTimer) { consoleTimer = setTimeout(flushConsole, 60); }
};
const onConsole = (e) => {
  const d = e.detail;
  if (typeof d !== 'string' || d.length > 6000 || !allowed()) { return; }
  let parsed;
  try { parsed = JSON.parse(d); } catch (err) { return; }
  if (!Array.isArray(parsed) || parsed.length !== 2 || !KINDS.includes(parsed[0]) || typeof parsed[1] !== 'string') { return; }
  queue(parsed[0], clip(parsed[1], 2000));
};
const onError = (e) => {
  if (!allowed()) { return; }
  if (e.target && e.target !== window && e.target.localName) {
    const src = e.target.currentSrc || e.target.src || e.target.href || '';
    queue('error', clip('failed to load <' + e.target.localName + '> ' + src, 600));
    return;
  }
  const where = e.filename ? ' (' + clip(e.filename, 200) + ':' + e.lineno + ':' + e.colno + ')' : '';
  queue('exception', clip((e.message || 'Script error') + where, 1200));
};
const onRejection = (e) => {
  if (!allowed()) { return; }
  const r = e.reason;
  queue('exception', clip('Unhandled promise rejection: ' + (r && r.message ? r.message + ' ' + (r.stack || '') : (r && r.stack ? r.stack : String(r))), 1200));
};
window.addEventListener('__aere_agent_console', onConsole);
window.addEventListener('error', onError, true);
window.addEventListener('unhandledrejection', onRejection);

let observer = null;
let pending = [];
let flushTimer = 0;
const flush = () => {
  flushTimer = 0;
  while (pending.length) { post({ type: 'network', items: pending.splice(0, 50) }); }
};
const onEntries = (list) => {
  for (const e of list.getEntries()) {
    const kind = clip(e.entryType === 'navigation' ? 'navigation' : (e.initiatorType || 'other'), 24).replace(/[^A-Za-z-]/g, '') || 'other';
    const status = e.responseStatus ? e.responseStatus : '-';
    const size = e.transferSize ? ' ' + e.transferSize + 'B' : '';
    pending.push([kind, clip(e.name, 600) + ' ' + status + ' ' + Math.round(e.duration) + 'ms' + size]);
  }
  if (pending.length > 500) { pending.splice(0, pending.length - 500); }
  if (!flushTimer) { flushTimer = setTimeout(flush, 60); }
};
try {
  observer = new PerformanceObserver(onEntries);
  observer.observe({ type: 'resource', buffered: true });
  try { observer.observe({ type: 'navigation', buffered: true }); } catch (e) {}
} catch (e) {}

const flushAll = () => {
  if (consoleTimer) { clearTimeout(consoleTimer); }
  flushConsole();
  if (flushTimer) { clearTimeout(flushTimer); }
  flush();
  return true;
};
Object.defineProperty(globalThis, '__aereAgentDevData', { value: Object.freeze({ flush: flushAll }), configurable: true, enumerable: false, writable: false });
const onPageHide = () => { leaving = true; flushAll(); };
const onPageShow = () => { leaving = false; };
window.addEventListener('pagehide', onPageHide, true);
window.addEventListener('pageshow', onPageShow, true);
A.onDisarm(() => {
  window.removeEventListener('pagehide', onPageHide, true);
  window.removeEventListener('pageshow', onPageShow, true);
  window.removeEventListener('__aere_agent_console', onConsole);
  window.removeEventListener('error', onError, true);
  window.removeEventListener('unhandledrejection', onRejection);
  if (observer) { observer.disconnect(); }
  if (flushTimer) { clearTimeout(flushTimer); }
  if (consoleTimer) { clearTimeout(consoleTimer); }
  pending = [];
  consolePending = [];
  // Tell the page-world capture to stop (it restores the console methods it still owns).
  try { window.dispatchEvent(new CustomEvent('__aere_agent_console_off')); } catch (e) {}
  try { delete globalThis.__aereAgentDevData; } catch (e) {}
});
})();
"""#
}
