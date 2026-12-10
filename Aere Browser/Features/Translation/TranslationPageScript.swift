//
//  TranslationPageScript.swift
//  Aere Browser
//
//  (M12d) The translation part of AerePageScript. It is spliced into that script's source, so it runs in the
//  isolated "aere" content world (the page can't see or call it), in the main frame only, and talks to native
//  code through the same single "aere" message handler. Text goes out to native code, is translated on this
//  Mac (`PageTranslator`) and comes back by id; nothing is ever sent anywhere else.
//
//  `window.__aereTranslate`, called from native code with `WebKitTab.callInAereWorld` (values as arguments):
//    • sample(maxChars) → {lang, text}: the `<html lang>` attribute and up to `maxChars` of rendered text (for
//      NLLanguageRecognizer when there's no usable `lang`).
//    • begin(session, maxItems, maxChars) → {items: [[id, text]], truncated}: walks the body's text nodes and the
//      `title` / `alt` / `placeholder` / `aria-label` attributes, gives each a fresh id, keeps the original, and
//      starts a MutationObserver for text added later. Skipped (subtree and all): script, style, noscript,
//      template, code, pre, kbd, samp, var, textarea, input, select-less form text, iframe, object, embed, canvas,
//      svg, math, editable content (`contenteditable`, `isContentEditable`), `translate="no"` and `.notranslate`,
//      and (#145) `<option>`s without a `value` attribute (their text is what the form submits).
//      Inputs and textareas keep their text but have their placeholder / title / aria-label translated.
//      Only the text between leading and trailing whitespace is sent; the whitespace is put back as it was.
//    • apply(session, [[id, text]]) → count: writes translations back, only where the node or attribute still
//      holds its original (a page that changed it meanwhile keeps its own text).
//    • restore() → {restored, changed}: stops the observer and puts every original back where the page hasn't
//      changed the translated text since, so the DOM's text and attributes are exactly what they were.
//  Nothing is written to the DOM besides the text itself (no marker attributes or classes): ids live in a Map /
//  WeakMap in this world, so the page can't see or forge them.
//
//  Messages:
//    • translateMore {session, items}: while translated, text the page added (or changed) since, throttled to
//      one message per 250 ms, at most 400 items / 40 000 characters each, 20 000 items per page in all.
//    • translateLimit {session}: that page-wide limit was reached; the observer stops.
//

import Foundation

nonisolated enum TranslationPageScript {
    static let source = #"""
      (() => {
        const SKIP = new Set(['script', 'style', 'noscript', 'template', 'code', 'pre', 'kbd', 'samp', 'var',
                              'textarea', 'input', 'iframe', 'object', 'embed', 'canvas', 'svg', 'math']);
        // Form fields: their own text is never touched, but their placeholder / title / label is.
        const FIELDS = new Set(['input', 'textarea']);
        const ATTRS = ['title', 'alt', 'placeholder', 'aria-label'];
        const LETTER = /\p{L}/u;
        const MAX_ITEM = 20000;
        const MAX_DYNAMIC = 20000;

        let session = 0;
        let nextId = 1;
        // id → {node, attr (null for a text node), original, lead, trail, applied}
        let entries = new Map();
        // node → {text: id, attrs: {name: id}}
        let ids = new WeakMap();
        let observer = null;
        let flushTimer = null;
        let pendingNodes = new Set();
        let pendingAttrs = new Map();
        let dynamicCount = 0;

        // Opted out of translation, or editable: the element and everything inside it is left alone.
        const optedOut = (el) => {
          const flag = el.getAttribute('translate');
          if (flag !== null && flag.trim().toLowerCase() === 'no') { return true; }
          if (el.classList && el.classList.contains('notranslate')) { return true; }
          return !!el.isContentEditable;
        };
        // (M12d QA, #145) An <option> without a value attribute submits its text: translating that text changed what
        // the form sent (and what the page's own script read from select.value). Such options keep their text.
        const blocked = (el) => SKIP.has(el.localName) || optedOut(el)
          || (el.localName === 'option' && !el.hasAttribute('value'));
        const blockedAncestor = (el) => {
          for (let node = el; node && node.nodeType === 1; node = node.parentElement) {
            if (blocked(node)) { return true; }
          }
          return false;
        };
        const split = (text) => {
          const match = /^(\s*)([\s\S]*?)(\s*)$/.exec(text);
          return [match[1], match[2], match[3]];
        };
        const record = (node) => {
          let entry = ids.get(node);
          if (!entry) { entry = { text: 0, attrs: {} }; ids.set(node, entry); }
          return entry;
        };

        // A text node: a new entry, or a fresh one when the page changed text it had (a stale reply for the old
        // id then finds nothing).
        const considerText = (node, out, budget) => {
          const data = node.data;
          if (!LETTER.test(data)) { return; }
          const rec = record(node);
          const old = rec.text ? entries.get(rec.text) : null;
          if (old) {
            if (old.applied !== null && data === old.applied) { return; }
            if (old.applied === null && data === old.original) { return; }
            entries.delete(rec.text);
          }
          const [lead, core, trail] = split(data);
          if (!core || core.length > MAX_ITEM) { return; }
          const id = nextId++;
          rec.text = id;
          entries.set(id, { node, attr: null, original: data, lead, trail, applied: null });
          out.push([id, core]);
          budget.chars += core.length;
        };

        const considerAttr = (el, name, out, budget) => {
          const value = el.getAttribute(name);
          if (value === null || !LETTER.test(value)) { return; }
          const rec = record(el);
          const oldId = rec.attrs[name];
          const old = oldId ? entries.get(oldId) : null;
          if (old) {
            if (old.applied !== null && value === old.applied) { return; }
            if (old.applied === null && value === old.original) { return; }
            entries.delete(oldId);
          }
          const [lead, core, trail] = split(value);
          if (!core || core.length > MAX_ITEM) { return; }
          const id = nextId++;
          rec.attrs[name] = id;
          entries.set(id, { node: el, attr: name, original: value, lead, trail, applied: null });
          out.push([id, core]);
          budget.chars += core.length;
        };

        const full = (out, budget) => {
          if (out.length >= budget.maxItems || budget.chars >= budget.maxChars) { budget.truncated = true; return true; }
          return false;
        };

        const considerAttrs = (el, out, budget) => {
          for (const name of ATTRS) {
            if (full(out, budget)) { return; }
            if (el.hasAttribute(name)) { considerAttr(el, name, out, budget); }
          }
        };

        // Everything translatable inside `root` (its ancestors were already checked).
        const collect = (root, out, budget) => {
          if (root.nodeType === 3) { considerText(root, out, budget); return; }
          if (root.nodeType !== 1) { return; }
          if (blocked(root)) {
            if (FIELDS.has(root.localName) && !optedOut(root)) { considerAttrs(root, out, budget); }
            return;
          }
          considerAttrs(root, out, budget);
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
              if (node.nodeType === 3) { return NodeFilter.FILTER_ACCEPT; }
              if (blocked(node)) {
                if (FIELDS.has(node.localName) && !optedOut(node)) { considerAttrs(node, out, budget); }
                return NodeFilter.FILTER_REJECT;
              }
              considerAttrs(node, out, budget);
              return NodeFilter.FILTER_SKIP;
            }
          });
          while (!full(out, budget)) {
            const node = walker.nextNode();
            if (!node) { break; }
            considerText(node, out, budget);
          }
        };

        const stopObserving = () => {
          if (observer) { observer.disconnect(); observer = null; }
          if (flushTimer) { clearTimeout(flushTimer); flushTimer = null; }
          pendingNodes = new Set();
          pendingAttrs = new Map();
        };

        const flush = () => {
          flushTimer = null;
          if (!session) { return; }
          const out = [];
          const budget = { chars: 0, maxItems: 400, maxChars: 40000, truncated: false };
          for (const node of pendingNodes) {
            if (full(out, budget)) { break; }
            pendingNodes.delete(node);
            if (!node.isConnected) { continue; }
            if (node.nodeType === 3) {
              if (node.parentElement && !blockedAncestor(node.parentElement)) { considerText(node, out, budget); }
            } else if (node.nodeType === 1) {
              if (!node.parentElement || !blockedAncestor(node.parentElement)) {
                collect(node, out, budget);
                // A big subtree didn't fit in this message: walk it again next time (text already sent is skipped).
                if (budget.truncated) { pendingNodes.add(node); break; }
              }
            }
          }
          for (const [el, names] of pendingAttrs) {
            if (full(out, budget)) { break; }
            pendingAttrs.delete(el);
            if (!el.isConnected) { continue; }
            const fieldOnly = FIELDS.has(el.localName) && !optedOut(el);
            if (!fieldOnly && blockedAncestor(el)) { continue; }
            if (el.parentElement && blockedAncestor(el.parentElement)) { continue; }
            for (const name of names) { considerAttr(el, name, out, budget); }
          }
          if (pendingNodes.size || pendingAttrs.size) { schedule(); }
          if (!out.length) { return; }
          dynamicCount += out.length;
          post({ kind: 'translateMore', session, items: out });
          if (dynamicCount >= MAX_DYNAMIC) {
            stopObserving();
            post({ kind: 'translateLimit', session });
          }
        };

        // Throttled, not debounced: a page that adds text every 100 ms still gets it translated.
        const schedule = () => { if (!flushTimer) { flushTimer = setTimeout(flush, 250); } };

        const observe = () => {
          const root = document.body || document.documentElement;
          if (!root) { return; }
          observer = new MutationObserver((records) => {
            if (!session) { return; }
            for (const change of records) {
              if (change.type === 'childList') {
                for (const node of change.addedNodes) {
                  if (pendingNodes.size < 5000) { pendingNodes.add(node); }
                }
              } else if (change.type === 'characterData') {
                if (pendingNodes.size < 5000) { pendingNodes.add(change.target); }
              } else if (change.type === 'attributes' && change.target.nodeType === 1) {
                let names = pendingAttrs.get(change.target);
                if (!names) {
                  if (pendingAttrs.size >= 5000) { continue; }
                  names = new Set();
                  pendingAttrs.set(change.target, names);
                }
                names.add(change.attributeName);
              }
            }
            schedule();
          });
          observer.observe(root, { childList: true, subtree: true, characterData: true, attributes: true,
                                   attributeFilter: ATTRS });
        };

        const restore = () => {
          stopObserving();
          let restored = 0, changed = 0;
          for (const entry of entries.values()) {
            if (entry.applied === null) { continue; }
            if (entry.attr) {
              if (entry.node.getAttribute(entry.attr) === entry.applied) {
                entry.node.setAttribute(entry.attr, entry.original);
                restored++;
              } else { changed++; }
            } else if (entry.node.data === entry.applied) {
              entry.node.data = entry.original;
              restored++;
            } else { changed++; }
          }
          entries = new Map();
          ids = new WeakMap();
          session = 0;
          dynamicCount = 0;
          return { restored, changed };
        };

        // Rendered text for language detection: visible text nodes outside skipped elements, in order.
        const sample = (maxChars) => {
          const lang = String(document.documentElement.getAttribute('lang') || '').slice(0, 64);
          let text = '';
          const root = document.body;
          if (root) {
            const shown = new Map();
            const visible = (el) => {
              if (shown.has(el)) { return shown.get(el); }
              const value = typeof el.checkVisibility === 'function' ? el.checkVisibility({ visibilityProperty: true })
                                                                        : el.getClientRects().length > 0;
              shown.set(el, value);
              return value;
            };
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
              acceptNode(node) {
                if (node.nodeType === 3) { return NodeFilter.FILTER_ACCEPT; }
                return blocked(node) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
              }
            });
            let node;
            while (text.length < maxChars && (node = walker.nextNode())) {
              if (!LETTER.test(node.data) || !node.parentElement || !visible(node.parentElement)) { continue; }
              text += node.data.replace(/\s+/g, ' ').trim() + '\n';
            }
          }
          return { lang, text: text.slice(0, maxChars) };
        };

        window.__aereTranslate = {
          sample(maxChars) { return sample(Math.max(0, Math.min(Number(maxChars) || 0, 20000))); },
          begin(newSession, maxItems, maxChars) {
            restore();
            session = Number(newSession) || 0;
            const out = [];
            const budget = { chars: 0, maxItems: Number(maxItems) || 0, maxChars: Number(maxChars) || 0, truncated: false };
            if (document.body) { collect(document.body, out, budget); }
            if (session) { observe(); }
            return { items: out, truncated: budget.truncated };
          },
          apply(forSession, pairs) {
            if (!session || forSession !== session || !Array.isArray(pairs)) { return -1; }
            let count = 0;
            for (const pair of pairs) {
              if (!Array.isArray(pair) || pair.length !== 2 || typeof pair[1] !== 'string') { continue; }
              const entry = entries.get(pair[0]);
              if (!entry) { continue; }
              const value = entry.lead + pair[1] + entry.trail;
              if (entry.attr) {
                if (entry.node.getAttribute(entry.attr) !== (entry.applied === null ? entry.original : entry.applied)) { continue; }
                entry.applied = value;
                entry.node.setAttribute(entry.attr, value);
              } else {
                if (entry.node.data !== (entry.applied === null ? entry.original : entry.applied)) { continue; }
                entry.applied = value;
                entry.node.data = value;
              }
              count++;
            }
            return count;
          },
          restore() { return restore(); },
          active() { return { session, entries: entries.size, observing: !!observer, dynamic: dynamicCount }; }
        };
        // Back / Forward can bring a translated page out of the back-forward cache. Native code treats every
        // commit as a fresh page (original text, language detected again), so the page goes back to its original.
        window.addEventListener('pageshow', (event) => { if (event.persisted && session) { restore(); } });
      })();
    """#
}
