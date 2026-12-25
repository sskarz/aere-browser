//
//  AgentTargetScript.swift
//  Aere Browser
//
//  (M18 integration) The `aere-agent` world script behind `AgentDriving.target`: `__aereAgentTarget.fieldKind(ref)`
//  says what an element is for typing: `password`, `card`, `oneTimeCode`, `text` or `none`. The rules are the ones
//  of the password and address page scripts (Features/Passwords, Features/Addresses), kept in one table here:
//    • password: `type=password`, a field that was a password earlier in this document (a "show password" toggle
//      flips it to `type=text`; a mutation observer remembers it, and in a child frame the stub did so before this
//      script came), `autocomplete` `current-password` / `new-password`, a field masked by `-webkit-text-security`;
//    • card: any `cc-*` autocomplete token, or a card-like name / id / label / placeholder / aria-label / title
//      (card number, cardholder, CVC / CVV / CSC, security code, expiry, IBAN, routing / account number, …);
//    • one-time code: `autocomplete=one-time-code`, or an OTP-like text (otp, totp, one-time, verification code,
//      2fa, two-factor, sms code, authentication code);
//    • text: any other text field, textarea or contenteditable; none: buttons, links, checkboxes, selects, files, …
//  The order is password, card, one-time code, text, so a field that matches two is the stricter kind.
//  The page never sees this script and nothing here writes to the page.
//

import Foundation

nonisolated enum AgentTargetScript {
    static let source: String = #"""
(() => {
'use strict';
\#(AgentDocAccess.js)
const A = globalThis.__aereAgent;
if (!A || globalThis.__aereAgentTarget) { return; }
const wasPassword = new WeakSet();
const isPasswordType = (el) => el && el.localName === 'input' && String(el.type || '').toLowerCase() === 'password';
const isPasswordToken = (el) => {
  try {
    const t = String(el.getAttribute('autocomplete') || '').toLowerCase();
    return /(^|\s)(current-password|new-password)(\s|$)/.test(t);
  } catch (e) { return false; }
};
// (Review round) A field remembered as a password stays one for this document, whichever way it flipped: to
// `type=password` (text → password, a one-page sign-in), away from it ("show password"), or through autocomplete.
// (Review round QA, #1658) A "show password" button that swaps the <input> for a new type=text one (a re-render)
// leaves no element to remember: the id and name of every password field are remembered too.
const passwordKeys = new Set();
const keysOf = (el) => {
  const keys = [];
  try {
    const id = String(el.id || ''), name = String(el.getAttribute('name') || '');
    if (id) { keys.push('id:' + id); }
    if (name) { keys.push('name:' + name); }
  } catch (e) {}
  return keys;
};
const note = (el) => {
  if (el && el.localName === 'input' && (isPasswordType(el) || isPasswordToken(el))) {
    wasPassword.add(el);
    if (passwordKeys.size < 200) { for (const k of keysOf(el)) { passwordKeys.add(k); } }
  }
};
const keyWasPassword = (el) => keysOf(el).some((k) => passwordKeys.has(k));
const scan = (root) => {
  try {
    note(root);
    const list = root === document ? D.qsa(document, 'input') : (root.querySelectorAll ? root.querySelectorAll('input') : []);
    for (const el of list) { note(el); }
  } catch (e) {}
};
const observer = new MutationObserver((records) => {
  for (const r of records) {
    if (r.type === 'attributes') {
      const old = String(r.oldValue || '').toLowerCase();
      if (r.attributeName === 'type' && old === 'password') { wasPassword.add(r.target); for (const k of keysOf(r.target)) { passwordKeys.add(k); } }
      if (r.attributeName === 'autocomplete' && /(^|\s)(current-password|new-password)(\s|$)/.test(old)) { wasPassword.add(r.target); }
      note(r.target);
    } else {
      for (const n of r.addedNodes) { if (n.nodeType === 1) { scan(n); } }
    }
  }
});
try {
  observer.observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ['type', 'autocomplete'], attributeOldValue: true });
} catch (e) {}
// (Review round) The fields already in the document when the agent attached (the observer only sees later changes).
scan(document);
const onFocus = (e) => { try { note(e.composedPath()[0]); } catch (err) {} };
window.addEventListener('focusin', onFocus, true);
window.addEventListener('input', onFocus, true);

const tokens = (el) => String(el.getAttribute('autocomplete') || '').toLowerCase().trim().split(/\s+/).filter(Boolean);
const describe = (el) => {
  const parts = [el.getAttribute('name'), el.id, el.getAttribute('aria-label'), el.getAttribute('placeholder'), el.getAttribute('title')];
  if (el.labels) { for (const label of el.labels) { parts.push(label.textContent); } }
  const by = el.getAttribute('aria-labelledby');
  if (by) {
    for (const id of by.split(/\s+/).slice(0, 4)) {
      const node = el.getRootNode().getElementById ? el.getRootNode().getElementById(id) : null;
      if (node) { parts.push(node.textContent); }
    }
  }
  return parts.filter(Boolean).map((s) => String(s).slice(0, 200)).join(' ')
    .replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase()
    .replace(/[_\-\[\].:*()\/,#]+/g, ' ').replace(/\s+/g, ' ').trim();
};
const CARD_TEXT = /\b(card|cards|cardholder|cc ?(num|number|name|exp|csc|cvv|cvc)|ccnum|ccexp|credit|debit|cvv2?|cvc2?|csc|security code|expir\w*|exp (month|year|date)|mm ?yy|iban|routing|account (number|no)|sort code|bsb)\b/;
// A card ends in a month. A field with a day in it that only says "expires" is a passport's or a coupon's.
const DAY_TYPES = new Set(['date', 'datetime-local', 'time', 'week']);
const EXPIRY_TEXT = /\b(expir\w*|exp (month|year|date)|mm ?yy)\b/g, SHORT_FOR_CARD = /\bcc\b/;
const OTP_TEXT = /\b(otp|totp|hotp|one time( code| password| pass ?code)?|verification code|2fa|two factor( code)?|mfa code|sms code|auth(entication)? code)\b/;
const NON_TEXT = new Set(['button', 'submit', 'reset', 'checkbox', 'radio', 'image', 'file', 'range', 'color', 'hidden']);

// (Review round QA, #1653) A child frame gets this script on the agent's first call there; its stub remembered the
// password fields from the frame's start (a field the user typed into and then revealed before that call).
const stubSaw = (el) => {
  try { const s = globalThis.__aereAgentStub; return !!(s && typeof s.wasPassword === 'function' && s.wasPassword(el)); } catch (e) { return false; }
};
// (Review round QA, #1654) A text field masked with CSS (`-webkit-text-security: disc`, a common home-made password
// field that keeps the browser from offering to save it) shows dots to the user: it is a password field.
const isMasked = (el) => {
  try {
    const v = String(getComputedStyle(el).getPropertyValue('-webkit-text-security') || '').trim().toLowerCase();
    return v !== '' && v !== 'none';
  } catch (e) { return false; }
};
const kindOf = (el) => {
    if (!el || el.nodeType !== 1) { return 'none'; }
    const tag = el.localName;
    let typable = false;
    if (tag === 'input') { typable = !NON_TEXT.has(String(el.type || '').toLowerCase()); }
    else if (tag === 'textarea') { typable = true; }
    else if (el.isContentEditable) { typable = true; }
    if (tag === 'select' && tokens(el).some((t) => t.startsWith('cc-exp'))) { return 'card'; }
    if (!typable) { return 'none'; }
    const toks = tokens(el);
    if (isPasswordType(el) || wasPassword.has(el) || stubSaw(el) || (tag === 'input' && keyWasPassword(el)) || toks.includes('current-password') || toks.includes('new-password')
        || isMasked(el)) { return 'password'; }
    const text = describe(el);
    const named = tag === 'input' && DAY_TYPES.has(el.type) ? text.replace(EXPIRY_TEXT, ' ') : text;
    if (toks.some((t) => t.startsWith('cc-')) || CARD_TEXT.test(named) || (named !== text && SHORT_FOR_CARD.test(text))) { return 'card'; }
    if (toks.includes('one-time-code') || OTP_TEXT.test(text)) { return 'oneTimeCode'; }
    return 'text';
};
const SECRET = new Set(['password', 'card', 'oneTimeCode']);
// The element with focus in this document (through open shadow roots).
const deepActive = () => {
  let a = D.activeElement(document);
  try { while (a && a.shadowRoot && a.shadowRoot.activeElement) { a = a.shadowRoot.activeElement; } } catch (e) {}
  return a;
};

globalThis.__aereAgentTarget = Object.freeze({
  fieldKind(ref) { return kindOf(A.element(ref)); },
  // (Review round) The same answer for an element (snapshot, inspect and the typing scripts use it).
  kindOfElement(el) { try { return kindOf(el); } catch (e) { return 'none'; } },
  isSecret(el) { try { return SECRET.has(kindOf(el)); } catch (e) { return false; } },
  // (Review round) What a key press would type into: the focused element's kind, `frame` when focus is inside a
  // child frame (its own document must be asked), `none` when nothing typable has focus.
  focused() {
    const el = deepActive();
    if (!el || el === D.body(document) || el === D.documentElement(document)) { return { kind: 'none', frame: false, focus: D.hasFocus() }; }
    const tag = el.localName;
    if (tag === 'iframe' || tag === 'frame') { return { kind: 'none', frame: true, focus: D.hasFocus() }; }
    return { kind: kindOf(el), frame: false, focus: D.hasFocus(), multiline: tag === 'textarea' || !!el.isContentEditable };
  },
});
A.onDisarm(() => {
  observer.disconnect();
  window.removeEventListener('focusin', onFocus, true);
  window.removeEventListener('input', onFocus, true);
  try { delete globalThis.__aereAgentTarget; } catch (e) {}
});
})();
"""#
}
