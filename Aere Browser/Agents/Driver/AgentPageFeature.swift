//
//  AgentPageFeature.swift
//  Aere Browser
//
//  (M18 Phase 1) The agent driver's `AerePageFeature`. Its scripts run in `AgentPageScripts.world` ("aere-agent"),
//  in every frame, and ONLY in tabs that are agent-controlled and attached (`AgentDriver.attach`): every other tab
//  gets no script and no message handler from it. The page world never sees `__aereAgent` or the ref map.
//
//  The frame hello: each frame's script posts `{type: "hello", path: [Int]}` to the `aereAgent` handler (this
//  world only). The handler takes the frame from WebKit's `WKScriptMessage.frameInfo` (never from the message), checks
//  the shape strictly, keeps the `WKFrameInfo` and answers the frame's id (main = 0). Messages from tabs that aren't
//  attached are dropped.
//
//  For the actions stream: `extraAgentWorldSources` are added after the main script as more `aere-agent` world
//  scripts (all frames, document start; they run after `__aereAgent` exists), `pageWorldScripts` are this feature's
//  page-world scripts for agent tabs (the console capture), both empty in perception.
//

import Foundation
import WebKit

@MainActor
final class AgentPageFeature: AerePageFeature {
    static let shared = AgentPageFeature()

    /// The message handler's name (in the `aere-agent` world only).
    static let handlerName = "aereAgent"

    /// More `aere-agent` world sources (actions stream: probes, waits, developer data), after the main script.
    /// (Review round 2026-12-11, #1697) At document start they run in the main frame only, except the ones also in
    /// `allFramesAgentWorldSources`; a child frame gets the rest when a call first needs it (`AgentDriver.inject`).
    static var extraAgentWorldSources: [String] = [] {
        didSet { compactedExtrasCache = nil }
    }
    /// (#1697) The extra sources every frame runs at document start (the developer data: a child frame's console and
    /// requests are caught from its first line). They must work with either `__aereAgent` or `__aereAgentStub`.
    static var allFramesAgentWorldSources: [String] = [] {
        didSet { compactedAllFramesCache = nil }
    }
    /// (Perf) The extras compacted on first use (the first agent tab or injection), not at launch, where
    /// `AgentDriverFeature.install()` sets them: most launches never drive a page.
    private static var compactedExtrasCache: [String]?
    private static var compactedAllFramesCache: [String]?
    private static var compactedExtras: [String] {
        if let cached = compactedExtrasCache { return cached }
        let compacted = extraAgentWorldSources.map(AerePageScript.compact)
        compactedExtrasCache = compacted
        return compacted
    }
    private static var compactedAllFrames: [String] {
        if let cached = compactedAllFramesCache { return cached }
        let compacted = allFramesAgentWorldSources.map(AerePageScript.compact)
        compactedAllFramesCache = compacted
        return compacted
    }
    /// Page-world scripts for agent tabs (actions stream: console capture). Empty here.
    static var pageWorldScripts: [AgentPageWorldScript] = []

    /// The main agent-world script: Playwright's role utilities + the snapshot engine in one closure, guarded so a
    /// second injection into the same document does nothing.
    /// (#1697) Compacted once (`AerePageScript.compact`: leading whitespace, blank and whole-line `//` lines; none of
    /// the agent scripts has a backtick, so compaction applies).
    static let mainSource: String = AerePageScript.compact("(() => {\n'use strict';\nif (globalThis.__aereAgent) { return; }\n"
        + AgentDocAccess.js + "\n" + AgentRoleUtilsScript.source + "\n" + AgentSnapshotScript.core + "\n" + AgentSnapshotScript.aere + "\n})();\n")

    /// (Review round 2026-12-11, #1697) What a child frame runs at document start instead of the engine: it says hello
    /// (so the driver knows the frame and can inject the engine there when a call needs it) and keeps a disarm list
    /// for the developer data. Nothing in the main frame (the engine says hello there).
    static let childStubSource: String = AerePageScript.compact(#"""
    (() => {
    'use strict';
    if (window === window.top || globalThis.__aereAgentStub || globalThis.__aereAgent) { return; }
    const handler = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.aereAgent;
    if (!handler) { return; }
    let frameId = -1, armed = true;
    const handlers = [];
    const framePath = () => {
      const path = [];
      try {
        let w = window;
        for (let guard = 0; w !== w.top && guard < 16; guard++) {
          const parent = w.parent;
          let index = -1;
          for (let i = 0; i < parent.frames.length; i++) { if (parent.frames[i] === w) { index = i; break; } }
          path.unshift(index);
          w = parent;
        }
      } catch (e) {}
      return path;
    };
    // (Review round QA, #1653) Fields that were passwords in this frame before the engine came (it comes on the
    // first call): typed into while `type=password` / `current-` / `new-password`, or flipped away from it ("show
    // password"). Only `type` / `autocomplete` changes and focus / input events wake this; the engine's classifier asks it.
    const PW_TOKEN = /(^|\s)(current-password|new-password)(\s|$)/;
    const seenPassword = new WeakSet();
    const seenKeys = new Set();
    const keysOf = (el) => {
      const keys = [];
      try {
        if (el.id) { keys.push('id:' + el.id); }
        const name = el.getAttribute('name');
        if (name) { keys.push('name:' + name); }
      } catch (e) {}
      return keys;
    };
    const remember = (el) => { seenPassword.add(el); if (seenKeys.size < 200) { for (const k of keysOf(el)) { seenKeys.add(k); } } };
    const notePassword = (el) => {
      try {
        if (el && el.localName === 'input' && (String(el.type || '').toLowerCase() === 'password'
            || PW_TOKEN.test(String(el.getAttribute('autocomplete') || '').toLowerCase()))) { remember(el); }
      } catch (e) {}
    };
    const onFieldEvent = (e) => { try { notePassword(e.composedPath()[0]); } catch (err) {} };
    window.addEventListener('focusin', onFieldEvent, true);
    window.addEventListener('input', onFieldEvent, true);
    const passwordObserver = new MutationObserver((records) => {
      for (const r of records) {
        const old = String(r.oldValue || '').toLowerCase();
        if ((r.attributeName === 'type' && old === 'password') || (r.attributeName === 'autocomplete' && PW_TOKEN.test(old))) {
          remember(r.target);
        }
        notePassword(r.target);
      }
    });
    try {
      passwordObserver.observe(document, { subtree: true, attributes: true, attributeFilter: ['type', 'autocomplete'], attributeOldValue: true });
    } catch (e) {}
    handlers.push(() => {
      passwordObserver.disconnect();
      window.removeEventListener('focusin', onFieldEvent, true);
      window.removeEventListener('input', onFieldEvent, true);
    });
    const stub = Object.freeze({
      get frameId() { return frameId; },
      get armed() { return armed; },
      wasPassword: (el) => {
        try { return seenPassword.has(el) || (el.localName === 'input' && keysOf(el).some((k) => seenKeys.has(k))); } catch (e) { return false; }
      },
      onDisarm: (fn) => { if (typeof fn === 'function') { handlers.push(fn); } },
      disarm: () => {
        armed = false;
        for (const fn of handlers.splice(0)) { try { fn(); } catch (e) {} }
        try { delete globalThis.__aereAgentStub; } catch (e) {}
        return true;
      },
    });
    Object.defineProperty(globalThis, '__aereAgentStub', { value: stub, configurable: true, enumerable: false, writable: false });
    (async () => {
      try {
        const reply = await handler.postMessage({ type: 'hello', path: framePath() });
        if (typeof reply === 'number' && reply >= 0) { frameId = reply; }
      } catch (e) {}
    })();
    })();
    """#)

    private let installedControllers = NSHashTable<WKUserContentController>.weakObjects()
    private let router = AgentFrameHelloRouter()

    private init() {}

    /// Every agent-world source, in order (what an on-demand injection runs in one frame).
    static var agentWorldSources: [String] { [mainSource] + compactedExtras }

    /// (#1697) The stub (every frame; it does nothing in the main one), the engine and the main-frame extras (main
    /// frame only), then the all-frames extras (every frame, after the engine in the main one and the stub in a child).
    static func makeUserScripts() -> [WKUserScript] {
        func script(_ source: String, mainOnly: Bool) -> WKUserScript {
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: mainOnly, in: AgentPageScripts.world)
        }
        let allFrames = Set(compactedAllFrames)
        return [script(childStubSource, mainOnly: false), script(mainSource, mainOnly: true)]
            + compactedExtras.filter { !allFrames.contains($0) }.map { script($0, mainOnly: true) }
            + compactedAllFrames.map { script($0, mainOnly: false) }
    }

    // MARK: AerePageFeature

    func install(in controller: WKUserContentController, for tab: WebKitTab) {
        guard tab.isAgentControlled, AgentDriver.shared.isAttached(tab) else { return }
        installHandler(in: controller)
    }

    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
        guard tab.isAgentControlled, AgentDriver.shared.isAttached(tab) else { return [] }
        return Self.makeUserScripts()
    }

    func pageDidCommit(tab: WebKitTab) {
        AgentDriver.shared.pageDidCommit(tab)
    }

    func agentPageWorldScripts(for tab: WebKitTab) -> [AgentPageWorldScript] {
        // (Integration) Settings ▸ Agents' console switch: off = no page-world console script at all.
        guard AgentDriver.shared.isAttached(tab), AereSettings.shared.agentsConsoleCapture else { return [] }
        return Self.pageWorldScripts
    }

    /// Adds the hello handler to `controller` once (an inert handler: it answers attached agent tabs only).
    func installHandler(in controller: WKUserContentController) {
        guard !installedControllers.contains(controller) else { return }
        installedControllers.add(controller)
        controller.addScriptMessageHandler(router, contentWorld: AgentPageScripts.world, name: Self.handlerName)
    }

    /// Tests: whether the handler was added to this controller.
    func hasHandler(in controller: WKUserContentController) -> Bool { installedControllers.contains(controller) }
}

/// The `aereAgent` handler. Stateless (WKUserContentController holds handlers strongly); every message is untrusted.
final class AgentFrameHelloRouter: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let webView = message.webView as? AereWebView, let tab = webView.tab else {
            replyHandler(nil, nil)
            return
        }
        // (Actions stream) developer data from the agent world: console, errors, resource timing.
        if let body = message.body as? [String: Any], let type = body["type"] as? String, type != "hello" {
            // (Review round) The sending frame's origin from WebKit, so console / network can leave ungranted frames out.
            AgentDriver.shared.devDataMessage(tab, body: body, origin: AgentDriver.normalizedOrigin(message.frameInfo.securityOrigin))
            replyHandler(nil, nil)
            return
        }
        guard let path = Self.helloPath(message.body) else {
            replyHandler(nil, nil)
            return
        }
        replyHandler(AgentDriver.shared.frameSaidHello(tab, info: message.frameInfo, path: path), nil)
    }

    /// The path of a well-formed hello (`{type: "hello", path: [Int]}`, ≤ 16 levels, each 0..<10,000), else nil.
    nonisolated static func helloPath(_ body: Any) -> [Int]? {
        guard let body = body as? [String: Any], body.count == 2, body["type"] as? String == "hello",
              let raw = body["path"] as? [Any], raw.count <= 16 else { return nil }
        var path: [Int] = []
        for value in raw {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            guard double >= 0, double < 10_000, double == double.rounded() else { return nil }
            path.append(Int(double))
        }
        return path
    }
}
