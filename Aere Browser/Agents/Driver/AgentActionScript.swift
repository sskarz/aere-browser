//
//  AgentActionScript.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) The `aere-agent` world script of the actions: `globalThis.__aereAgentActions`.
//  It runs after the perception script (`__aereAgent`, see AgentSnapshotScript.swift) in every frame of an attached
//  agent tab and does five things:
//    • `probe(ref, opts)`: scrolls the element into view, rejects disabled / inert / hidden / pointer-events:none
//      targets, hit-tests the click point (through open shadow roots) and names what covers it;
//    • `setValue` / `prepareText` / `afterText`: `<select>`, date-like inputs and typing (insertText + verify);
//    • `awaitInput`, `settle`, `epoch`, `fingerprint`: the wait rule (80 ms without DOM changes, first style change
//      per element only; a quick 24 ms exit when the page didn't change and isn't navigating) and the
//      speculative-snapshot check;
//    • `scrollBy`, `waitFor`: scrolling and the `wait` tool's text / ref conditions;
//    • counters of real `mouseup` / `keyup` events so native knows the page has seen the input it sent.
//  Nothing here touches the page world; it never writes to the DOM except through the page's own editing commands
//  (typing) and the value setters the user asked for (select, date).
//

import Foundation

nonisolated enum AgentActionScript {
    static let source: String = #"""
(() => {
'use strict';
\#(AgentDocAccess.js)
const A = globalThis.__aereAgent;
if (!A || globalThis.__aereAgentActions) { return; }
const I = A.internal;
const now = () => performance.now();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ---- counters, mutation epoch ----
const cnt = { mouseup: 0, keyup: 0 };
let epoch = 0, lastAt = now(), seenStyle = new WeakSet();
// (2026-12-18, quick settle) The last DOM change that counted (events don't move it), and the last sign that the page is
// about to navigate (submit or formdata, a click on a link to another document or on a form's submit control,
// beforeunload): the quick settle needs a page that hasn't changed since it began and isn't leaving. Navigations the
// page can't see coming are caught natively (AgentWaits).
let lastMutAt = -1e9, navHintAt = -1e9;
const onNavHint = () => { navHintAt = now(); };
const onClickNav = (e) => {
  try {
    for (const n of e.composedPath()) {
      if (!n || !n.localName) continue;
      if ((n.localName === 'a' || n.localName === 'area') && n.hasAttribute('href')) {
        if (!String(n.getAttribute('href') || '').startsWith('#')) navHintAt = now();
        break;
      }
      const t = String(n.type || '').toLowerCase();
      if (n.form && ((n.localName === 'button' && (t === 'submit' || !n.hasAttribute('type'))) ||
                     (n.localName === 'input' && (t === 'submit' || t === 'image')))) {
        navHintAt = now();
        break;
      }
    }
  } catch { navHintAt = now(); }
};
const onUp = () => { cnt.mouseup++; };
const onKeyUp = () => { cnt.keyup++; };
const bumpEvent = () => { epoch++; lastAt = now(); };
const listeners = [['mouseup', onUp], ['keyup', onKeyUp], ['input', bumpEvent], ['change', bumpEvent], ['click', bumpEvent],
  ['focusin', bumpEvent], ['focusout', bumpEvent], ['toggle', bumpEvent], ['click', onClickNav], ['submit', onNavHint],
  ['formdata', onNavHint], ['beforeunload', onNavHint]];
for (const [name, fn] of listeners) { window.addEventListener(name, fn, true); }
// (Review round 2026-12-11, #1699) The observer watches in full only while the agent acts: from an action's first call
// (probe, value, text, scroll, a wait) until its settle ends, and while a wait runs; 3 s after the last call it drops to
// 'idle' (settle ending drops it at once). Idle: the first mutation bumps the epoch (so the speculative snapshot is
// known stale) and disconnects ('off'): an animated page costs one callback per idle stretch, not one per frame.
// Arming from 'off' takes the last change as now (changes made while off were not seen).
let watching = 'idle', holds = 0, idleTimer = 0, observed = 0;
const OBSERVE = { subtree: true, childList: true, attributes: true, characterData: true };
const observer = new MutationObserver((records) => {
  observed++;
  if (watching !== 'full') {
    epoch++; lastAt = now();
    observer.disconnect(); watching = 'off';
    return;
  }
  let meaningful = false;
  for (const r of records) {
    epoch++;
    if (r.type === 'attributes' && r.attributeName === 'style') {
      if (seenStyle.has(r.target)) continue;
      seenStyle.add(r.target);
    }
    meaningful = true;
  }
  if (meaningful) { lastAt = now(); lastMutAt = lastAt; }
});
observer.observe(document, OBSERVE);
function relax() {
  idleTimer = 0;
  if (holds > 0) { idleTimer = setTimeout(relax, 3000); return; }
  if (watching === 'full') { watching = 'idle'; }
}
function arm() {
  if (watching === 'off') { observer.observe(document, OBSERVE); lastAt = now(); }
  watching = 'full';
  if (idleTimer) { clearTimeout(idleTimer); }
  idleTimer = setTimeout(relax, 3000);
}
async function holding(work) {
  arm(); holds++;
  try { return await work(); } finally { holds--; arm(); }
}

// ---- helpers ----
const parentOf = (n) => n.parentNode || n.host || null;
const composedContains = (a, b) => { for (let n = b; n; n = parentOf(n)) { if (n === a) return true; } return false; };
const deepActive = () => { let a = D.activeElement(document); while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a; };
const clean = (s, n) => { s = String(s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
const q = (s) => '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';
function nameOf(el) {
  try { I.beginAriaCaches(); try { const n = I.getElementAccessibleName(el, false); return (n && typeof n === 'object' ? n.text : n) || ''; } finally { I.endAriaCaches(); } } catch { return ''; }
}
function describeEl(el) {
  let role = '';
  try { role = I.getAriaRole(el) || ''; } catch {}
  if (!role) role = el.localName === 'iframe' ? 'iframe' : (el.isContentEditable ? 'editable' : 'generic');
  const name = clean(nameOf(el) || (el.localName === 'input' ? '' : el.innerText || el.textContent), 60);
  return role + (name ? ' ' + q(name) : '');
}
function kindOf(el) {
  const tag = el.localName;
  if (tag === 'select') return 'select';
  if (tag === 'textarea') return 'text';
  if (tag === 'input') {
    const t = (el.type || 'text').toLowerCase();
    if (['date', 'time', 'datetime-local', 'month', 'week', 'color', 'range'].includes(t)) return 'value';
    if (t === 'file') return 'file';
    if (t === 'checkbox' || t === 'radio') return 'toggle';
    if (['button', 'submit', 'reset', 'image'].includes(t)) return 'button';
    return 'text';
  }
  if (el.isContentEditable) return 'editable';
  return 'other';
}
function isVisible(el) {
  const style = getComputedStyle(el);
  if (style.visibility !== 'visible' || style.display === 'none') return false;
  if (typeof el.checkVisibility === 'function' && !el.checkVisibility()) return false;
  const r = el.getBoundingClientRect();
  return r.width >= 1 && r.height >= 1;
}
function pointFor(el) {
  const rects = Array.from(el.getClientRects()).filter((r) => r.width >= 1 && r.height >= 1);
  const vw = innerWidth, vh = innerHeight;
  let best = null, area = 0;
  for (const r of rects) {
    const l = Math.max(r.left, 0), t = Math.max(r.top, 0), rr = Math.min(r.right, vw), b = Math.min(r.bottom, vh);
    const w = rr - l, h = b - t;
    if (w >= 1 && h >= 1 && w * h > area) { area = w * h; best = { x: l + w / 2, y: t + h / 2 }; }
  }
  return best;
}
function hitAt(x, y) {
  let node = D.elementFromPoint(x, y);
  for (let i = 0; node && node.shadowRoot && i < 12; i++) {
    const inner = node.shadowRoot.elementFromPoint(x, y);
    if (!inner || inner === node) break;
    node = inner;
  }
  return node;
}
function accepts(hit, target) {
  if (!hit) return false;
  if (hit === target || composedContains(target, hit)) return true;
  const label = hit.closest && hit.closest('label');
  if (label && label.control === target) return true;
  return false;
}
const INTERACTIVE = 'button,a[href],[role=button],[role=link],input,select,textarea,summary,[role=checkbox],[role=menuitem],[role=tab]';
const CONTAINER = 'dialog,[role=dialog],[role=alertdialog],[aria-modal=true],[id*="cookie" i],[class*="cookie" i],[class*="consent" i],[class*="banner" i],[class*="modal" i],[class*="overlay" i],[class*="popup" i]';
function coverInfo(hit, target) {
  let cover = (hit.closest && hit.closest(INTERACTIVE)) || hit;
  if (cover === target || composedContains(cover, target)) cover = hit;
  const info = { ref: A.refFor(cover), desc: describeEl(cover), button: null };
  let button = cover.matches && cover.matches('button,[role=button],input[type=button],input[type=submit],a[href]') ? cover : null;
  if (!button) {
    const container = (hit.closest && hit.closest(CONTAINER)) || cover;
    const candidates = Array.from(container.querySelectorAll('button,[role=button],input[type=button],input[type=submit],a[href]'))
      .filter((b) => b !== target && !composedContains(b, target) && isVisible(b));
    button = candidates.find((b) => /accept|agree|\bok\b|got it|allow|close|dismiss|continue/i.test(clean(nameOf(b) || b.textContent, 80))) || candidates[0] || null;
  }
  if (button) info.button = { ref: A.refFor(button), desc: describeEl(button) };
  return info;
}
function isDisabled(el) {
  try { if (el.matches(':disabled')) return true; } catch {}
  return !!(el.closest && el.closest('[aria-disabled="true"]'));
}

// ---- probe ----
function probe(ref, opts) {
  arm();
  opts = opts || {};
  const el = A.element(ref);
  if (!el) return { ok: false, reason: 'stale', nearest: A.nearest(ref) };
  const kind = kindOf(el);
  const base = { kind, tag: el.localName, type: String(el.type || ''), desc: describeEl(el), checked: kind === 'toggle' ? !!el.checked : null, inputs: Object.assign({}, cnt) };
  if (I.isElementInert(el) || (el.closest && el.closest('[inert]'))) return Object.assign(base, { ok: false, reason: 'inert' });
  if (opts.enabled !== false && isDisabled(el)) return Object.assign(base, { ok: false, reason: 'disabled' });
  if (opts.forText && (el.readOnly)) return Object.assign(base, { ok: false, reason: 'readonly' });
  const style = getComputedStyle(el);
  let target = el;
  const hiddenish = !isVisible(el) || style.opacity === '0';
  if (hiddenish) {
    if (kind === 'toggle' || kind === 'file') {
      const label = el.labels && el.labels[0];
      if (label && isVisible(label)) target = label;
      else if (opts.hit === false) return Object.assign(base, { ok: true, viaJS: true });
      else if (style.display !== 'none' || kind === 'file') return Object.assign(base, { ok: true, viaJS: true });
      else return Object.assign(base, { ok: false, reason: 'hidden' });
    } else {
      return Object.assign(base, { ok: false, reason: 'hidden' });
    }
  } else if (style.pointerEvents === 'none' && opts.hit !== false) {
    return Object.assign(base, { ok: false, reason: 'pointer-events' });
  }
  const aligns = [{ block: 'center', inline: 'center' }, { block: 'nearest', inline: 'nearest' },
    { block: 'start', inline: 'nearest' }, { block: 'end', inline: 'nearest' }];
  let last = null;
  for (const a of aligns) {
    if (opts.scroll !== false) { try { target.scrollIntoView({ block: a.block, inline: a.inline, behavior: 'instant' }); } catch { target.scrollIntoView(); } }
    const pt = pointFor(target);
    if (!pt) { last = { reason: 'offscreen' }; if (opts.scroll === false) break; continue; }
    if (opts.hit === false) return Object.assign(base, { ok: true, x: pt.x, y: pt.y });
    const hit = hitAt(pt.x, pt.y);
    if (accepts(hit, target)) return Object.assign(base, { ok: true, x: pt.x, y: pt.y });
    last = { reason: 'covered', hit, pt };
    if (opts.scroll === false) break;
  }
  if (last && last.reason === 'covered' && last.hit) {
    return Object.assign(base, { ok: false, reason: 'covered', cover: coverInfo(last.hit, target) });
  }
  return Object.assign(base, { ok: false, reason: 'offscreen' });
}

// ---- values ----
const norm = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
function fire(el, names) { for (const n of names) el.dispatchEvent(new Event(n, { bubbles: true })); }
// (2026-12-23) The options for an answer to a wrong one: those that share the most words with it first. None is picked for
// the agent: 12/11 isn't 11/12, and No insurance isn't insurance.
function closestFirst(options, wanted) {
  const words = (s) => norm(s).toLowerCase().match(/[\p{L}\p{N}]+/gu) || [];
  const asked = new Set(words(wanted));
  const score = (s) => new Set(words(s).filter((w) => asked.has(w))).size;
  return options.map((x) => norm(x.label || x.text)).map((text, i) => ({ text, i, n: score(text) }))
    .sort((a, b) => b.n - a.n || a.i - b.i).map((x) => x.text);
}
function setValue(ref, values) {
  arm();
  const el = A.element(ref);
  if (!el) return { ok: false, reason: 'stale', nearest: A.nearest(ref) };
  if (isDisabled(el)) return { ok: false, reason: 'disabled' };
  const tag = el.localName;
  if (tag === 'select') {
    const options = Array.from(el.options);
    if (!el.multiple && values.length > 1) return { ok: false, reason: 'single', options: options.map((o) => norm(o.label || o.text)).slice(0, 30) };
    const picked = [];
    for (const v of values) {
      const o = options.find((x) => x.value === v) || options.find((x) => norm(x.label || x.text) === norm(v)) ||
        options.find((x) => norm(x.label || x.text).toLowerCase() === norm(v).toLowerCase());
      if (!o) return { ok: false, reason: 'no-option', wanted: v, options: closestFirst(options, v).slice(0, 30) };
      if (o.disabled) return { ok: false, reason: 'option-disabled', wanted: v };
      picked.push(o);
    }
    if (el.multiple) { for (const o of options) o.selected = picked.includes(o); }
    else { el.selectedIndex = picked[0].index; }
    fire(el, ['input', 'change']);
    return { ok: true, selected: Array.from(el.selectedOptions).map((o) => norm(o.label || o.text)), inputs: Object.assign({}, cnt) };
  }
  if (tag === 'input') {
    const type = (el.type || '').toLowerCase();
    if (!['date', 'time', 'datetime-local', 'month', 'week', 'color', 'range'].includes(type)) return { ok: false, reason: 'not-value', type };
    if (values.length !== 1) return { ok: false, reason: 'one-value' };
    const wanted = String(values[0]);
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    const previous = el.value;
    setter.call(el, wanted);
    const got = el.value;
    if (wanted !== '' && got === '') setter.call(el, previous);
    if (wanted !== '' && got === '') return { ok: false, reason: 'invalid-value', type, wanted };
    fire(el, ['input', 'change']);
    return { ok: true, value: got, type, inputs: Object.assign({}, cnt) };
  }
  return { ok: false, reason: 'not-value', type: tag };
}

// ---- typing ----
// (Review round) Password, card and one-time-code fields are never typed into (AgentTargetScript's classifier). Asked
// in the same turn as the text goes in, so a page that flips a field between the policy check and the typing is
// still caught. No classifier (it didn't load) = refused.
function secretKind(el) {
  const T = globalThis.__aereAgentTarget;
  if (!T || !T.kindOfElement) return 'unknown';
  const k = T.kindOfElement(el);
  return (k === 'password' || k === 'card' || k === 'oneTimeCode') ? k : null;
}
function readText(el) { return kindOf(el) === 'editable' ? (el.textContent || '') : String(el.value == null ? '' : el.value); }
// (2026-12-22) Typing can also add to a field (`append`) or change one passage of it (`replace`, with the old words): what
// to select instead of everything. Whitespace is matched loosely, as a snapshot shows it; the words must be there once.
function loosely(text) {
  let out = '';
  const at = [];
  for (let i = 0; i < text.length; i++) {
    if (/[\u200b\u00ad]/.test(text[i])) continue;
    if (/\s/.test(text[i])) { if (out.endsWith(' ')) continue; out += ' '; } else { out += text[i]; }
    at.push(i);
  }
  return { out, at };
}
function passage(text, wanted) {
  const { out, at } = loosely(text), want = norm(wanted);
  if (!want) return { reason: 'no-match' };
  const first = out.indexOf(want);
  if (first < 0) return { reason: 'no-match' };
  if (out.indexOf(want, first + 1) >= 0) return { reason: 'many' };
  return { start: at[first], end: at[first + want.length - 1] + 1 };
}
function selectPart(el, kind, edit) {
  if (kind === 'text') {
    const value = String(el.value || '');
    const part = edit.mode === 'append' ? { start: value.length, end: value.length } : passage(value, edit.old);
    if (part.reason) return part;
    try { el.setSelectionRange(part.start, part.end); return { ok: true, start: part.start, end: part.end }; } catch {
      // An email or number field has no text selection: the whole value goes in again with the change made.
      try { el.select(); } catch {}
      return { ok: true, start: 0, end: value.length, before: value.slice(0, part.start), after: value.slice(part.end) };
    }
  }
  const range = D.createRange(document), selection = getSelection();
  if (edit.mode === 'append') {
    let last = el;
    while (last.lastChild && !(last.lastChild.nodeType === 1 && /^(BR|IMG|HR|INPUT)$/.test(last.lastChild.nodeName))) last = last.lastChild;
    if (last.nodeType === 3) range.setStart(last, last.length); else range.selectNodeContents(last);
    range.collapse(false);
  } else {
    // Text nodes joined; a new block or line break between two of them counts as a space.
    const nodes = [], walker = D.createTreeWalker(document, el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    let text = '';
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (n.nodeType === 1) {
        if (n.nodeName === 'BR' || !/^inline/.test(getComputedStyle(n).display)) { if (text && !text.endsWith(' ')) text += ' '; }
        continue;
      }
      nodes.push({ n, at: text.length });
      text += n.nodeValue;
    }
    const part = passage(text, edit.old);
    if (part.reason) return part;
    const place = (offset, end) => {
      for (let i = nodes.length - 1; i >= 0; i--) {
        if (nodes[i].at < offset || (!end && nodes[i].at === offset)) return [nodes[i].n, Math.min(offset - nodes[i].at, nodes[i].n.length)];
      }
      return [nodes[0].n, 0];
    };
    range.setStart(...place(part.start, false));
    range.setEnd(...place(part.end, true));
  }
  selection.removeAllRanges();
  selection.addRange(range);
  return { ok: true };
}
function prepareText(ref, head, willKey, edit) {
  arm();
  const el = A.element(ref);
  if (!el) return { ok: false, reason: 'stale', nearest: A.nearest(ref) };
  const kind = kindOf(el);
  if (kind !== 'text' && kind !== 'editable') return { ok: false, reason: 'not-text', kind, tag: el.localName, type: String(el.type || '') };
  let secret = secretKind(el);
  if (secret) return { ok: false, reason: 'sensitive', field: secret };
  const active = deepActive();
  if (active !== el && !(active && el.contains && el.contains(active))) { try { el.focus({ preventScroll: true }); } catch {} }
  const partial = !!edit && edit.mode !== 'all';
  let part = null;
  if (partial) {
    part = selectPart(el, kind, edit);
    if (part.reason) return { ok: false, reason: part.reason, has: secretKind(el) ? '' : clean(readText(el), 200) };
    if (part.before) head = part.before + head;
    // What follows the change in a field that can't be edited in part goes in with it, so no last key is pressed.
    if (part.before !== undefined && willKey) { head += edit.tail; willKey = false; }
    if (part.after) head += part.after;
  } else if (kind === 'text') { try { el.select(); } catch { try { el.setSelectionRange(0, String(el.value || '').length); } catch {} } }
  else { const r = D.createRange(document); r.selectNodeContents(el); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
  // Focus handlers run synchronously and can flip the field: ask again, and check what has focus now.
  secret = secretKind(el);
  if (!secret) { const now = deepActive(); if (now && now !== el && !(el.contains && el.contains(now))) secret = secretKind(now); }
  if (secret) return { ok: false, reason: 'sensitive', field: secret };
  const had = readText(el).length > 0;
  let usedFallback = false;
  const whole = kind === 'text' ? String(el.value || '') : '';
  if (head.length > 0) {
    if (!D.execCommand('insertText', false, head)) {
      if (kind === 'text') {
        const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value').set;
        // Only the selected part changes; the caret goes after it, where a last key press continues.
        const cut = part || { start: 0, end: whole.length };
        setter.call(el, whole.slice(0, cut.start) + head + whole.slice(cut.end)); fire(el, ['input']); usedFallback = true;
        try { el.setSelectionRange(cut.start + head.length, cut.start + head.length); } catch {}
      }
    }
  } else if (!willKey && had) {
    D.execCommand('delete');
  }
  return { ok: true, before: readText(el), whole: part && part.before !== undefined, fallback: usedFallback, focused: deepActive() === el, inputs: Object.assign({}, cnt) };
}
// (Pen nib cursor) Where the typed text ends, in this frame's viewport (CSS px): the nib rests there after typing.
// Measures only; never touches the DOM (an OffscreenCanvas, no document involved).
let measureCtx = null;
function caretPoint(el) {
  try {
    const r = el.getBoundingClientRect();
    if (!(r.width >= 1 && r.height >= 1)) return null;
    const mid = { x: r.left + r.width / 2, y: r.top + r.height / 2 };
    const clamp = (p) => ({ x: Math.max(r.left, Math.min(r.right, p.x)), y: Math.max(r.top, Math.min(r.bottom, p.y)) });
    // (Review) A secret's text is never measured: its width would say something about what was typed.
    if (String(el.type || '').toLowerCase() === 'password' || secretKind(el)) return mid;
    if (el.localName === 'input' && typeof el.value === 'string') {
      const cs = getComputedStyle(el);
      if (!measureCtx && typeof OffscreenCanvas === 'function') measureCtx = new OffscreenCanvas(1, 1).getContext('2d');
      if (!measureCtx) return mid;
      measureCtx.font = '10px sans-serif';
      measureCtx.font = cs.font || (cs.fontSize + ' ' + cs.fontFamily);
      const left = r.left + (parseFloat(cs.borderLeftWidth) || 0) + (parseFloat(cs.paddingLeft) || 0);
      const right = r.right - (parseFloat(cs.borderRightWidth) || 0) - (parseFloat(cs.paddingRight) || 0);
      if (cs.direction === 'rtl' || (cs.textAlign !== 'start' && cs.textAlign !== 'left')) return mid;
      const x = left + measureCtx.measureText(String(el.value)).width - (el.scrollLeft || 0);
      return clamp({ x: Math.max(left, Math.min(right, x)), y: mid.y });
    }
    // Textareas wrap and scroll: the field's centre. Editable regions: the caret, when it is still inside the field.
    if (el.localName === 'textarea') return mid;
    const sel = getSelection();
    if (sel && sel.rangeCount && sel.focusNode && (el === sel.focusNode || el.contains(sel.focusNode))) {
      const cr = sel.getRangeAt(0).getBoundingClientRect();
      if (cr.height >= 1) return clamp({ x: cr.right, y: cr.top + cr.height / 2 });
    }
    return mid;
  } catch { return null; }
}
// (2026-12-23) A field that answers typing with a list of its own (people, cities, search results), usually a moment later.
function suggests(el) {
  const has = (name, words) => words.test(el.getAttribute(name) || '');
  if (el.closest('[role=combobox]') || has('aria-autocomplete', /^(?:list|both)$/i) || has('aria-haspopup', /^listbox$/i)) return true;
  if (String(el.type || '').toLowerCase() === 'search' || has('role', /^searchbox$/i)) return true;
  return /\b(?:search|find|filter)\b/i.test((el.getAttribute('placeholder') || '') + ' ' + nameOf(el));
}
async function afterText(ref, tail, before, base) {
  arm();
  const el = A.element(ref);
  if (!el) return { ok: false, reason: 'stale' };
  const start = now();
  const type = String(el.type || '').toLowerCase();
  if (tail) {
    while (now() - start < 250 && !(cnt.keyup > base.keyup && readText(el) !== before)) await sleep(3);
    if (readText(el) === before) {
      if (secretKind(el)) return { ok: false, reason: 'sensitive' };
      // The real key press didn't type (window not key, odd keyboard): insert the character as text instead.
      D.execCommand('insertText', false, tail);
      var fallback = true;
    }
  }
  const text = readText(el);
  return { ok: true, value: (type === 'password' || secretKind(el)) ? null : text.slice(0, 200), length: text.length, type, suggests: suggests(el), fallback: !!fallback, inputs: Object.assign({}, cnt), caret: caretPoint(el) };
}

// ---- dragging (2026-12-22) ----
// Where something is dropped on a target: its middle, or just inside its leading / trailing edge (`before` / `after`),
// along the way the target and its neighbours are laid out (stacked, or side by side).
function dropPoint(el, place) {
  const r = el.getBoundingClientRect();
  const l = Math.max(r.left, 0), t = Math.max(r.top, 0), right = Math.min(r.right, innerWidth), bottom = Math.min(r.bottom, innerHeight);
  if (right - l < 1 || bottom - t < 1) return null;
  const mid = { x: (l + right) / 2, y: (t + bottom) / 2 };
  if (place !== 'before' && place !== 'after') return mid;
  let beside = false;
  const next = el.nextElementSibling || el.previousElementSibling;
  if (next) { const n = next.getBoundingClientRect(); beside = n.top < r.bottom - 1 && n.bottom > r.top + 1; }
  else {
    // Alone in its list: how the list lays its items out.
    const list = parentOf(el);
    const style = list && list.nodeType === 1 ? getComputedStyle(list) : null;
    if (style && /flex$/.test(style.display)) beside = style.flexDirection.startsWith('row');
    else if (style && /grid$/.test(style.display)) beside = style.gridTemplateColumns.split(' ').length > 1;
    else beside = /^inline/.test(getComputedStyle(el).display);
  }
  const inset = (size) => Math.min(6, size / 4);
  if (beside) mid.x = place === 'before' ? l + inset(right - l) : right - inset(right - l);
  else mid.y = place === 'before' ? t + inset(bottom - t) : bottom - inset(bottom - t);
  return mid;
}
function draggableOf(el) {
  for (let n = el; n; n = parentOf(n)) if (n.nodeType === 1 && n.getAttribute('draggable') === 'true') return n;
  return null;
}
// How `ref` is dragged: 'html5' when the page made it (or something around it) draggable, else with the mouse.
function dragKind(ref) {
  const el = A.element(ref);
  return el ? { ok: true, html5: !!draggableOf(el) } : { ok: false, reason: 'stale', nearest: A.nearest(ref) };
}
function dropAt(ref, place) {
  const el = A.element(ref);
  if (!el) return { ok: false, reason: 'stale', nearest: A.nearest(ref) };
  const pt = dropPoint(el, place);
  return pt ? { ok: true, x: pt.x, y: pt.y } : { ok: false, reason: 'offscreen' };
}
// HTML5 drag and drop, as the page sees it: WebKit only starts a real one from the user's own mouse (and it would carry
// the real pointer along), so the page gets the same events in the same order, with one DataTransfer.
async function dragHTML5(fromRef, toRef, place) {
  arm();
  const from = A.element(fromRef), to = A.element(toRef);
  if (!from || !to) return { ok: false, reason: 'stale', missing: from ? 'to' : 'from', nearest: A.nearest(from ? toRef : fromRef) };
  let source = draggableOf(from);
  if (source && composedContains(source, to)) return { ok: false, reason: 'same' };
  if (isDisabled(from)) return { ok: false, reason: 'disabled' };
  const data = new DataTransfer();
  const frame = () => new Promise((r) => { let done = false; const go = () => { if (!done) { done = true; r(); } }; requestAnimationFrame(go); setTimeout(go, 40); });
  const send = (Type, name, target, pt, extra) => target.dispatchEvent(new Type(name, Object.assign({ bubbles: true, cancelable: true,
    composed: true, view: window, clientX: pt.x, clientY: pt.y, screenX: pt.x + screenX, screenY: pt.y + screenY, button: 0, buttons: 1 }, extra)));
  const drag = (name, target, pt, extra) => send(DragEvent, name, target, pt, Object.assign({ dataTransfer: data }, extra));
  const start = pointFor(from) || { x: 0, y: 0 };
  send(PointerEvent, 'pointerdown', from, start, { pointerId: 1, isPrimary: true, pointerType: 'mouse' });
  send(MouseEvent, 'mousedown', from, start, { detail: 1 });
  // Lists like SortableJS make an item draggable only once it is pressed.
  source = source || draggableOf(from);
  if (!source || composedContains(source, to)) {
    send(PointerEvent, 'pointerup', from, start, { pointerId: 1, isPrimary: true, pointerType: 'mouse', buttons: 0 });
    send(MouseEvent, 'mouseup', from, start, { detail: 1, buttons: 0 });
    return { ok: false, reason: source ? 'same' : 'not-draggable' };
  }
  let accepted = false, over = null;
  try {
    if (!drag('dragstart', source, start)) return { ok: false, reason: 'refused' };
    send(PointerEvent, 'pointercancel', from, start, { pointerId: 1, isPrimary: true, pointerType: 'mouse', buttons: 0 });
    await frame();
    // A few steps on the way, then the drop point again: lists make room while something is held over them.
    for (let i = 1; i <= 4; i++) {
      if (!to.isConnected) return { ok: false, reason: 'target-gone' };
      const end = dropPoint(to, place) || start;
      const pt = i < 3 ? { x: start.x + (end.x - start.x) * i / 3, y: start.y + (end.y - start.y) * i / 3 } : end;
      const hit = hitAt(pt.x, pt.y);
      const target = i < 3 ? hit : (hit && composedContains(to, hit) ? hit : to);
      if (!target) continue;
      drag('drag', source, pt);
      if (target !== over) {
        drag('dragenter', target, pt, { relatedTarget: over });
        if (over) drag('dragleave', over, pt, { relatedTarget: target });
        over = target;
      }
      accepted = !drag('dragover', target, pt);
      await frame();
    }
    const end = dropPoint(to, place) || start;
    if (accepted && over && over.isConnected) drag('drop', over, end, { buttons: 0 });
    else if (over) drag('dragleave', over, end);
  } finally {
    if (source.isConnected) drag('dragend', source, start, { buttons: 0 }); else window.dispatchEvent(new DragEvent('dragend', { dataTransfer: data }));
  }
  return accepted ? { ok: true } : { ok: false, reason: 'not-a-target' };
}
// While the mouse drags something for the agent, WebKit must not start a drag of its own (a link, a picture, selected
// text): that would be the system's, with the user's real pointer.
// Off again, it answers whether the page wanted one: something it made draggable once the button was down.
let stopDragGuard = null, pageWantedDrag = false;
function guardDrag(on) {
  if (stopDragGuard) { stopDragGuard(); stopDragGuard = null; }
  if (!on) return pageWantedDrag;
  arm();
  pageWantedDrag = false;
  const stop = (e) => {
    const el = e.composedPath ? e.composedPath()[0] : e.target;
    if (draggableOf(el && el.nodeType === 1 ? el : e.target)) pageWantedDrag = true;
    e.preventDefault();
    e.stopImmediatePropagation();
  };
  window.addEventListener('dragstart', stop, true);
  const timer = setTimeout(() => { if (stopDragGuard) { stopDragGuard(); stopDragGuard = null; } }, 10000);
  stopDragGuard = () => { clearTimeout(timer); window.removeEventListener('dragstart', stop, true); };
  return true;
}

// ---- waits ----
function awaitInput(base, which, ms) {
  return holding(async () => {
    const start = now();
    while ((which === 'key' ? cnt.keyup <= base.keyup : cnt.mouseup <= base.mouseup) && now() - start < ms) await sleep(2);
    return { got: which === 'key' ? cnt.keyup > base.keyup : cnt.mouseup > base.mouseup, inputs: Object.assign({}, cnt) };
  });
}
async function settle(quiet, cap, quick, first) {
  arm(); holds++;
  try { return await settleNow(quiet, cap, +quick || 0, +first || 0); } finally {
    holds--;
    // The action is over: back to idle watching (the next call arms again).
    if (holds === 0) { if (idleTimer) { clearTimeout(idleTimer); idleTimer = 0; } watching = 'idle'; }
  }
}
// The wait rule: `quiet` ms without DOM changes or input events, `cap` ms at most. (2026-12-18, quick settle) With
// `quick` > 0, also done once `quick` ms have passed with no DOM change since the settle began and no sign of a
// navigation in the last second: an action whose effect was immediate (a checkbox, a typed value, a menu its handler
// opened at once) doesn't wait out the full quiet window. A page that changes during those first ms gets the full rule.
// (2026-12-23) With `first` > 0 (typed into a field that suggests) the page gets that long to begin to change: these lists
// follow a pause in the typing, so the reply showed what the list had held before. One that says it is loading is waited for.
function settleNow(quiet, cap, quick, first) {
  const start = now();
  seenStyle = new WeakSet();
  return new Promise((resolve) => {
    const tick = () => {
      const t = now();
      const idle = t - lastAt;
      if (first > 0 && t - start < cap) {
        if (lastMutAt < start && t - start < first) return void setTimeout(tick, Math.max(3, Math.min(20, first - (t - start))));
        if (idle >= quiet && A.looksLoading()) return void setTimeout(tick, 50);
      }
      if (idle >= quiet) return resolve({ epoch, waited: Math.round(t - start), capped: false });
      if (t - start >= cap) return resolve({ epoch, waited: Math.round(t - start), capped: true });
      const stillQuick = quick > 0 && !first && lastMutAt < start && t - navHintAt > 1000;
      if (stillQuick && t - start >= quick) {
        return resolve({ epoch, waited: Math.round(t - start), capped: false, quick: true });
      }
      let next = Math.min(quiet - idle, cap - (t - start));
      if (stillQuick) next = Math.min(next, quick - (t - start));
      setTimeout(tick, Math.max(3, next));
    };
    tick();
  });
}
function fingerprint() {
  // (Review round QA, #1704) A fingerprint is a promise that an equal one later means "nothing changed". Changes made
  // while the observer is 'off' are never counted, so a fingerprint taken then (a change landed between the action's
  // settle and this call) would vouch for a page nobody watched: count the unseen stretch as a change and watch again
  // ('idle': the next change bumps the epoch once and disconnects).
  if (watching === 'off') { epoch++; observer.observe(document, OBSERVE); watching = 'idle'; }
  let h = 0;
  const mix = (s) => { for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; };
  for (const c of D.qsa(document, 'input,textarea,select')) {
    mix(c.localName);
    if (c.type === 'checkbox' || c.type === 'radio') mix(c.checked ? '1' : '0');
    else if (c.localName === 'select') mix(String(c.selectedIndex));
    else mix(String(c.value));
  }
  const active = deepActive();
  return epoch + ':' + h + ':' + (D.hasFocus() ? 1 : 0) + ':' + (active ? active.localName : '');
}
function hasText(text) {
  const want = norm(text).toLowerCase();
  const body = D.body(document);
  if (!body) return false;
  return norm(body.innerText || '').toLowerCase().includes(want);
}
function refState(ref) {
  const el = A.element(ref);
  if (!el) return { exists: false, visible: false };
  return { exists: true, visible: isVisible(el) };
}
function waitFor(kind, value, timeoutMs) { return holding(() => waitForNow(kind, value, timeoutMs)); }
async function waitForNow(kind, value, timeoutMs) {
  const start = now();
  for (;;) {
    let ok = false;
    if (kind === 'text') ok = hasText(value);
    else if (kind === 'ref') { const s = refState(value); ok = s.exists && s.visible; }
    if (ok) return { ok: true, waited: Math.round(now() - start) };
    if (now() - start >= timeoutMs) return { ok: false, waited: Math.round(now() - start) };
    await sleep(25);
  }
}

// ---- scrolling ----
function scrollable(el, dx, dy) {
  for (let n = el; n && D.nodeType(n) === 1; n = n.parentElement) {
    const s = getComputedStyle(n);
    const y = (s.overflowY === 'auto' || s.overflowY === 'scroll') && n.scrollHeight > n.clientHeight + 1;
    const x = (s.overflowX === 'auto' || s.overflowX === 'scroll') && n.scrollWidth > n.clientWidth + 1;
    if ((dy !== 0 && y) || (dx !== 0 && x)) return n;
  }
  return null;
}
function scrollBy(ref, dx, dy) {
  arm();
  let el = null;
  if (ref) {
    const target = A.element(ref);
    if (!target) return { ok: false, reason: 'stale', nearest: A.nearest(ref) };
    el = scrollable(target, dx, dy);
    if (!el) return { ok: false, reason: 'not-scrollable', desc: describeEl(target) };
  }
  const scroller = el || D.scrollingElement(document) || D.documentElement(document);
  const before = { x: scroller.scrollLeft, y: scroller.scrollTop };
  const stepX = dx, stepY = dy;
  if (el) el.scrollBy({ left: stepX, top: stepY, behavior: 'instant' }); else window.scrollBy({ left: stepX, top: stepY, behavior: 'instant' });
  const after = { x: scroller.scrollLeft, y: scroller.scrollTop };
  const view = el ? { w: el.clientWidth, h: el.clientHeight } : { w: innerWidth, h: innerHeight };
  return { ok: true, before, after, maxX: Math.max(0, scroller.scrollWidth - view.w), maxY: Math.max(0, scroller.scrollHeight - view.h),
    viewport: view, inputs: Object.assign({}, cnt) };
}
function viewport() { return { w: innerWidth, h: innerHeight }; }

// ---- cleanup ----
const api = { probe, setValue, prepareText, afterText, awaitInput, settle, fingerprint, scrollBy, waitFor, viewport,
  dragKind, dropAt, dragHTML5, guardDrag,
  inputs: () => Object.assign({}, cnt), epoch: () => epoch, watching: () => watching, observed: () => observed };
Object.defineProperty(globalThis, '__aereAgentActions', { value: Object.freeze(api), configurable: true, enumerable: false, writable: false });
A.onDisarm(() => {
  observer.disconnect();
  guardDrag(false);
  if (idleTimer) { clearTimeout(idleTimer); idleTimer = 0; }
  for (const [name, fn] of listeners) { window.removeEventListener(name, fn, true); }
  try { delete globalThis.__aereAgentActions; } catch {}
});
})();
"""#
}
