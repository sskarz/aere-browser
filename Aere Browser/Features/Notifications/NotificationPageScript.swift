//
//  NotificationPageScript.swift
//  Aere Browser
//
//  (M12e) Website notifications. WKWebView has no public Web Notifications API, so a small `Notification` shim is
//  injected into the PAGE world: the one exception (approved 2026-12-03) to "never inject into the page world".
//  Only `window.Notification` lives there, with one dedicated page-world message handler (`aereNotifications`);
//  everything else Aere runs stays in the isolated "aere" world.
//
//  The shim is a convenience, not a security boundary: any page script can replace it or (with some effort) reach
//  the handler, so `NotificationManager` treats every message as untrusted. The origin always comes from WebKit's
//  `WKScriptMessage.frameInfo` (main frame only), never from the message.
//
//  Surface (what pages see, nothing more):
//  • `Notification(title, options)` — options `body`, `tag`, `icon`, `silent`, `data`, `dir`, `lang`,
//    `requireInteraction` are accepted and read back; `icon` and `requireInteraction` don't change what macOS
//    shows, `dir` and `lang` are only read back. An EventTarget with `onclick` / `onshow` / `onclose` / `onerror`.
//    `close()`. A `tag` replaces the earlier notification of the origin with the same tag (which gets `close`).
//  • `Notification.permission` ("default" / "granted" / "denied"), kept current by native code.
//  • `Notification.requestPermission([callback])` → Promise; the legacy callback is called too. Without a recent
//    user gesture it answers "default" and asks nothing (as in Safari).
//  • Defined only in secure contexts: https, or http on 127.0.0.1 / [::1] / localhost. In a same-origin iframe
//    `Notification` is the top window's object; in a cross-origin iframe it isn't defined.
//  • `window.webkit` reads `undefined` in every frame the shim runs in (Safari pages don't have it); only the shim's
//    closure keeps the handler. (WebKit's property can't be deleted, so `'webkit' in window` stays true.)
//  • Where the shim doesn't run (insecure pages, cross-origin iframes, about:blank and srcdoc frames, documents the
//    site sandboxes, whose `window.origin` is "null" though `location.origin` names the site) WebKit's own inert
//    `Notification` remains: permission "default", requests resolve "denied", a new one fires `error`.
//
//  Channel (each message is answered through WKScriptMessageHandlerWithReply's promise):
//    {t: "sync", d: <document token>, p: <permission the page has>} → held until something changes, then
//        {p, ev: [{type: "click" | "close", id}]}; null tells this document to stop listening.
//    {t: "request"} → "granted" | "denied" | "default"
//    {t: "show", title, body, tag, silent, dir, lang, requireInteraction} → {id} | {error}
//    {t: "close", id} → true | false
//

import Foundation
import WebKit

/// (M12e) The permission a page reads before native code answered: baked into the shim per tab for the origin
/// being loaded, so `Notification.permission` is right even for an inline script in `<head>`. `origin` "*" means
/// every origin (incognito: always "denied").
nonisolated struct NotificationBake: Equatable, Sendable {
    var origin: String
    var permission: NotificationPermission
}

nonisolated enum NotificationPageScript {
    static let messageHandlerName = "aereNotifications"

    /// Adds the page-world handler (once per configuration; it survives `removeAllUserScripts`).
    @MainActor static func installHandler(in controller: WKUserContentController, router: NotificationMessageRouter) {
        controller.addScriptMessageHandler(router, contentWorld: .page, name: messageHandlerName)
    }

    /// Adds the shim (document start, every frame, page world).
    @MainActor static func addScript(in controller: WKUserContentController, bake: NotificationBake?) {
        controller.addUserScript(WKUserScript(source: source(bake: bake), injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .page))
    }

    /// The shim with `bake` as its starting permission (a JSON literal; origins are ASCII).
    static func source(bake: NotificationBake?) -> String {
        var literal = "null"
        if let bake, let data = try? JSONSerialization.data(withJSONObject: ["o": bake.origin, "p": bake.permission.rawValue],
                                                             options: .sortedKeys),
           let text = String(data: data, encoding: .utf8) {
            literal = text
        }
        return pieces.before + literal + pieces.after
    }

    /// (Overnight round) The template cut once at its one `__BAKED__` (with `__HANDLER__` filled in), so each new web view
    /// only joins three strings instead of searching and copying the 8 KB script twice.
    private static let pieces: (before: String, after: String) = {
        let parts = template.replacingOccurrences(of: "__HANDLER__", with: messageHandlerName)
            .components(separatedBy: "__BAKED__")
        precondition(parts.count == 2, "the shim has exactly one __BAKED__ placeholder")
        return (parts[0], parts[1])
    }()

    /// (M17) Without comment lines and indentation (`AerePageScript.compact`); the logic is untouched.
    private static let template = AerePageScript.compact(#"""
    (() => {
      'use strict';
      const w = window;
      let channel = null;
      try {
        const handlers = w.webkit && w.webkit.messageHandlers;
        const handler = handlers ? handlers.__HANDLER__ : null;
        if (handler && typeof handler.postMessage === 'function') { channel = handler; }
      } catch (e) {}
      // Safari pages have no window.webkit; the handler stays reachable only through this closure. WebKit's
      // `webkit` property can't be deleted, but it can be replaced (so it reads undefined in this frame).
      try { Reflect.set(w, 'webkit', undefined); } catch (e) {}
      if (!channel) { return; }

      const apply = Reflect.apply;
      const postMessage = channel.postMessage;
      const send = (message) => {
        try { return apply(postMessage, channel, [message]); } catch (e) { return Promise.reject(e); }
      };
      const loc = w.location;
      // A document the site sandboxes (CSP sandbox, an iframe's sandbox attribute) has an opaque origin
      // (window.origin "null") although location.origin reads the site; about:blank / srcdoc frames are the
      // reverse. Only a document whose real origin is its URL's gets the shim (#163).
      if (String(w.origin) !== String(loc.origin)) { return; }
      const loopback = ['127.0.0.1', '[::1]', 'localhost'];
      const parts = /^(https?):\/\/(\[[^\]]+\]|[^:\/]+)(?::\d+)?$/.exec(String(loc.origin));
      const secure = w.isSecureContext === true && !!parts && (parts[1] === 'https' || loopback.indexOf(parts[2]) !== -1);
      if (!secure) { return; }

      if (w !== w.top) {
        // A same-origin frame (every ancestor has this origin) uses the top window's Notification, so requests and
        // notifications go through the main frame. Cross-origin frames get nothing.
        let sameOrigin = false;
        try {
          const ancestors = loc.ancestorOrigins;
          sameOrigin = !!ancestors && ancestors.length > 0;
          for (let i = 0; sameOrigin && i < ancestors.length; i++) {
            if (ancestors[i] !== loc.origin) { sameOrigin = false; }
          }
        } catch (e) { sameOrigin = false; }
        if (sameOrigin) {
          const top = w.top;
          Object.defineProperty(w, 'Notification', {
            configurable: true, enumerable: false,
            get() { return top.Notification; },
            set(value) {
              Object.defineProperty(w, 'Notification', { value, writable: true, configurable: true, enumerable: false });
            }
          });
        }
        return;
      }

      const baked = __BAKED__;
      const states = ['default', 'granted', 'denied'];
      let permission = 'default';
      if (baked && (baked.o === '*' || baked.o === loc.origin) && states.indexOf(baked.p) !== -1) { permission = baked.p; }

      const EventCtor = Event;
      const addListener = EventTarget.prototype.addEventListener;
      const dispatch = EventTarget.prototype.dispatchEvent;
      const later = setTimeout;
      const clone = typeof structuredClone === 'function' ? structuredClone : (value) => value;
      const live = new Map();
      const cut = (text, max) => {
        if (text.length <= max) { return text; }
        let kept = text.slice(0, max - 1);
        const last = kept.charCodeAt(kept.length - 1);
        if (last >= 0xD800 && last <= 0xDBFF) { kept = kept.slice(0, -1); }
        return kept + '…';
      };
      let deliver = null;

      class Notification extends EventTarget {
        #title; #body; #tag; #icon; #silent; #data; #dir; #lang; #requireInteraction;
        #id = null;
        #closed = false;
        #handlers = { click: null, show: null, close: null, error: null };
        #hooked = { click: false, show: false, close: false, error: false };

        constructor(title, options) {
          if (arguments.length < 1) {
            throw new TypeError("Failed to construct 'Notification': 1 argument required, but only 0 present.");
          }
          super();
          if (options !== undefined && options !== null && typeof options !== 'object' && typeof options !== 'function') {
            throw new TypeError("Failed to construct 'Notification': The provided value is not of type 'NotificationOptions'.");
          }
          const o = options == null ? {} : options;
          const dir = o.dir === undefined ? 'auto' : String(o.dir);
          if (dir !== 'auto' && dir !== 'ltr' && dir !== 'rtl') {
            throw new TypeError("Failed to construct 'Notification': The provided value '" + dir
              + "' is not a valid enum value of type NotificationDirection.");
          }
          this.#title = String(title);
          this.#dir = dir;
          this.#lang = o.lang === undefined ? '' : String(o.lang);
          this.#body = o.body === undefined ? '' : String(o.body);
          this.#tag = o.tag === undefined ? '' : String(o.tag);
          let icon = '';
          if (o.icon !== undefined) {
            try { icon = new URL(String(o.icon), document.baseURI).href; } catch (e) { icon = ''; }
          }
          this.#icon = icon;
          this.#silent = o.silent === undefined || o.silent === null ? null : !!o.silent;
          this.#requireInteraction = !!o.requireInteraction;
          this.#data = o.data === undefined ? null : clone(o.data);

          if (permission !== 'granted') {
            this.#closed = true;
            later(() => this.#fire('error'), 0);
            return;
          }
          const message = {
            t: 'show', title: cut(this.#title, 256), body: cut(this.#body, 2048), tag: this.#tag,
            silent: this.#silent === true, dir: this.#dir, lang: this.#lang.slice(0, 35),
            requireInteraction: this.#requireInteraction
          };
          send(message).then((reply) => {
            if (reply && typeof reply.id === 'string') {
              this.#id = reply.id;
              if (this.#closed) { send({ t: 'close', id: reply.id }).catch(() => {}); return; }
              live.set(reply.id, this);
              this.#fire('show');
            } else {
              this.#closed = true;
              this.#fire('error');
            }
          }, () => {
            this.#closed = true;
            this.#fire('error');
          });
        }

        #fire(type) {
          const event = new EventCtor(type, { cancelable: type === 'click' });
          apply(dispatch, this, [event]);
        }

        #setHandler(type, value) {
          const handler = typeof value === 'function' ? value : null;
          if (!this.#hooked[type]) {
            this.#hooked[type] = true;
            apply(addListener, this, [type, (event) => {
              const current = this.#handlers[type];
              if (typeof current === 'function' && apply(current, this, [event]) === false) { event.preventDefault(); }
            }]);
          }
          this.#handlers[type] = handler;
        }

        static {
          deliver = (event) => {
            const target = live.get(event.id);
            if (!target) { return; }
            if (event.type === 'click') {
              target.#fire('click');
            } else if (event.type === 'close') {
              live.delete(event.id);
              if (!target.#closed) { target.#closed = true; target.#fire('close'); }
            }
          };
        }

        static get permission() { return permission; }

        static requestPermission(callback) {
          return new Promise((resolve) => {
            const done = (result) => {
              if (typeof callback === 'function') {
                try { callback(result); } catch (error) { later(() => { throw error; }, 0); }
              }
              resolve(result);
            };
            if (permission !== 'default') { done(permission); return; }
            const activation = navigator.userActivation;
            if (activation && !activation.isActive) { done('default'); return; }
            send({ t: 'request' }).then((reply) => {
              if (states.indexOf(reply) !== -1) { permission = reply; }
              done(permission);
            }, () => done(permission));
          });
        }

        get title() { return this.#title; }
        get body() { return this.#body; }
        get tag() { return this.#tag; }
        get icon() { return this.#icon; }
        get silent() { return this.#silent; }
        get data() { return this.#data; }
        get dir() { return this.#dir; }
        get lang() { return this.#lang; }
        get requireInteraction() { return this.#requireInteraction; }
        get onclick() { return this.#handlers.click; }
        set onclick(value) { this.#setHandler('click', value); }
        get onshow() { return this.#handlers.show; }
        set onshow(value) { this.#setHandler('show', value); }
        get onclose() { return this.#handlers.close; }
        set onclose(value) { this.#setHandler('close', value); }
        get onerror() { return this.#handlers.error; }
        set onerror(value) { this.#setHandler('error', value); }

        close() {
          if (this.#closed) { return; }
          this.#closed = true;
          if (this.#id !== null) {
            live.delete(this.#id);
            send({ t: 'close', id: this.#id }).catch(() => {});
          }
          later(() => this.#fire('close'), 0);
        }
      }

      // Shaped like WebKit's own interface object: length 1, "[object Notification]".
      Object.defineProperty(Notification, 'length', { value: 1, configurable: true });
      Object.defineProperty(Notification.prototype, Symbol.toStringTag, { value: 'Notification', configurable: true });
      Object.defineProperty(w, 'Notification', { value: Notification, writable: true, configurable: true, enumerable: false });

      // Native code answers a sync when the permission changes or a notification was clicked or closed; null means
      // another document of this tab took over (or the tab went away). A page restored from the back-forward cache
      // listens again.
      const token = (w.crypto && typeof w.crypto.randomUUID === 'function') ? w.crypto.randomUUID()
        : String(Math.random()).slice(2) + String(Date.now());
      let listening = false;
      // A page restored from the back-forward cache listens again even though its last listen never settled
      // (that reply was null or held while the page was cached): only the newest listen re-listens (#164).
      let generation = 0;
      let quick = 0;
      let windowStart = Date.now();
      const listen = () => {
        if (listening) { return; }
        listening = true;
        const mine = ++generation;
        send({ t: 'sync', d: token, p: permission }).then((reply) => {
          const newest = mine === generation;
          if (newest) { listening = false; }
          if (!reply || typeof reply !== 'object') { return; }
          if (states.indexOf(reply.p) !== -1) { permission = reply.p; }
          const events = Array.isArray(reply.ev) ? reply.ev : [];
          for (const event of events) {
            if (event && typeof event.id === 'string') { deliver(event); }
          }
          if (!newest) { return; }
          const now = Date.now();
          if (now - windowStart > 1000) { windowStart = now; quick = 0; }
          if (++quick > 50) { return; }
          listen();
        }, () => { if (mine === generation) { listening = false; } });
      };
      w.addEventListener('pageshow', (event) => {
        if (event.persisted) { listening = false; listen(); }
      });
      listen();
    })();
    """#)
}

/// (M12e) The page-world handler. Holds nothing: it forwards each message, with WebKit's frame info, to the web
/// view's tab (WKUserContentController retains its handlers strongly).
final class NotificationMessageRouter: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let webView = message.webView as? AereWebView, let tab = webView.tab,
              let manager = tab.notificationManager else {
            replyHandler(nil, nil)
            return
        }
        let frame = message.frameInfo
        let origin = frame.securityOrigin
        manager.handle(message.body, from: tab, isMainFrame: frame.isMainFrame,
                       frameOrigin: PasswordPolicy.origin(scheme: origin.protocol, host: origin.host, port: origin.port),
                       reply: replyHandler)
    }
}
