//
//  AddressPageScript.swift
//  Aere Browser
//
//  (M12f) The addresses part of AerePageScript, spliced into its source like PasswordPageScript: it runs in the
//  isolated "aere" content world (the page can't see or call it), in the main frame only (`forMainFrameOnly`), and
//  talks to native code through the single "aere" message handler. Native code takes the origin from WebKit's frame
//  info, never from these messages.
//
//  Which fields are address fields (`classify`):
//    1. `autocomplete` tokens first (WHATWG autofill: optional `section-*`, optional `shipping` / `billing`, optional
//       `home` / `work` / `mobile` / `fax` / `pager`, then the field name). Any `cc-*` token anywhere makes the field a
//       card field: never offered, never filled, never read. Other known non-address names (`username`,
//       `new-password`, `one-time-code`, `bday`, …) are not address fields and skip the heuristics. `on`, `off` and
//       unknown tokens ("nope", "chrome-off") carry no meaning: the heuristics decide.
//    2. Heuristics (English) on the field's name, id, labels, aria-label(ledby), placeholder and title: card-like text
//       ("card", "cvv", "expiry", "iban", …) → card field; login / search / coupon text → not an address; then
//       e-mail, phone, organisation, postal code, country, city, region, address line 2 / 3, street (line 1), first /
//       last / middle name, name, in that order. `type=email` / `type=tel` decide when nothing else does.
//  A scope (the field's form, else the nearest ancestor holding three address fields, else the body) with a
//  password field is a login form: never an address form. Fields group by section (token section + shipping /
//  billing, or "ship" / "bill" in the heuristic text; a field without a mode takes the mode of the field before it
//  in its section, so an `email` after `shipping …` fields joins them); within a section a repeated field kind
//  (other than e-mail and phone, e.g. "confirm e-mail") starts the next group. A heuristic field counts only in a group of at least
//  three address fields (a lone "Name" box is not an address form); a field with an address token always counts.
//
//  Messages (no saved values ever travel this way: the page learns nothing until a fill):
//    • addressFieldFocused {field, rect, seq, doc} / addressFieldMoved {rect, seq} / addressFieldBlur {seq} /
//      addressFieldKey {key: "Escape", seq}: like the login-field messages, for a focused, enabled, editable,
//      on-screen address field.
//    • addressSubmitted {fields: {kind: value}} or {optOut: true}: a form with an address was submitted (an
//      uncancelled submit at once; a cancelled one when its fields go away or the URL changes within 10 s, or the
//      page is left within 3 s). Only fields a person can see on the page are read (#177); the first group with a
//      name, a street and a city or postal code is sent. A form (or every field of the group) marked
//      `autocomplete="off"` opts out: only `optOut` is sent.
//  `window.__aereAddresses.fill(values, origin, seq, doc)` fills the focused field's group after native code chose
//  an address (see `fill` for the rules).
//

import Foundation

nonisolated enum AddressPageScript {
    static let source = #"""
      (() => {
        // (`visible`, `inViewport`, `rectOf`, `isTextLike`, `fieldFocus` and `submissions` come from AerePageScript.)
        // (M12f QA, #172) What a person sees of an element: `opacity` and `filter: opacity()` multiplied up the
        // tree. Below 10 % a field (and what is filled into it) can't be made out.
        const MIN_OPACITY = 0.1;
        const filterOpacity = (filter) => {
          let total = 1;
          if (filter && filter !== 'none') {
            for (const m of filter.matchAll(/opacity\(\s*([\d.]+)(%?)\s*\)/g)) { total *= m[2] ? parseFloat(m[1]) / 100 : parseFloat(m[1]); }
          }
          return total;
        };
        const opaque = (el) => {
          let total = 1;
          for (let node = el; node && node.nodeType === 1; node = node.parentElement) {
            const s = getComputedStyle(node);
            total *= parseFloat(s.opacity) * filterOpacity(s.filter);
            if (!(total >= MIN_OPACITY)) { return false; }
          }
          return true;
        };
        // The alpha of a computed colour ("rgba(0, 0, 0, 0)", "rgb(…)", "color(srgb … / a)"); 1 when unknown.
        const alphaOf = (color) => {
          const m = /\(([^)]*)\)/.exec(color || '');
          if (!m) { return 1; }
          const slash = m[1].split('/');
          if (slash.length > 1) { return parseFloat(slash[1]); }
          const parts = m[1].split(',');
          return parts.length >= 4 ? parseFloat(parts[3]) : 1;
        };
        // (#172) Text a person can read: not transparent and not shrunk to nothing.
        const readable = (s) => parseFloat(s.fontSize) >= 4
          && alphaOf(s.getPropertyValue('-webkit-text-fill-color') || s.color) >= MIN_OPACITY;
        const lengthOf = (text, size) => String(text).trim().endsWith('%') ? parseFloat(text) / 100 * size : parseFloat(text);
        // (#172) The box an ancestor's `clip-path` (inset, circle / ellipse of radius 0, polygon by its bounding
        // box) or `clip` (absolutely positioned) leaves visible, in viewport coordinates; null when it doesn't clip
        // or clips with a shape Aere doesn't measure (path(), url()).
        const clipBox = (node, s) => {
          const b = node.getBoundingClientRect();
          const path = s.clipPath;
          if (path && path !== 'none') {
            let m = /^inset\(([^)]*)\)/.exec(path);
            if (m) {
              const parts = m[1].split(/\s+round\s+/)[0].trim().split(/\s+/);
              const [t, r = t, bottom = t, l = r] = parts;
              return { left: b.left + lengthOf(l, b.width), top: b.top + lengthOf(t, b.height),
                       right: b.right - lengthOf(r, b.width), bottom: b.bottom - lengthOf(bottom, b.height) };
            }
            m = /^(circle|ellipse)\(([^)]*)\)/.exec(path);
            if (m) {
              const radii = m[2].split(/\s+at\s+/)[0].trim().split(/\s+/).filter(Boolean);
              return radii.some((x) => parseFloat(x) === 0) ? { left: 0, top: 0, right: 0, bottom: 0 } : null;
            }
            m = /^polygon\(([^)]*)\)/.exec(path);
            if (m) {
              let box = null;
              for (const point of m[1].replace(/^\s*(nonzero|evenodd)\s*,/, '').split(',')) {
                const [x, y] = point.trim().split(/\s+/);
                const px = b.left + lengthOf(x, b.width), py = b.top + lengthOf(y, b.height);
                box = box ? { left: Math.min(box.left, px), top: Math.min(box.top, py), right: Math.max(box.right, px),
                              bottom: Math.max(box.bottom, py) } : { left: px, top: py, right: px, bottom: py };
              }
              return box;
            }
            return null;
          }
          if ((s.position === 'absolute' || s.position === 'fixed') && s.clip && s.clip !== 'auto') {
            const m = /rect\(([^)]*)\)/.exec(s.clip);
            if (m) {
              const [t, r, bottom, l] = m[1].split(/[,\s]+/).filter(Boolean);
              const at = (x, edge) => (x === 'auto' ? edge : parseFloat(x));
              return { left: b.left + at(l, 0), top: b.top + at(t, 0), right: b.left + at(r, b.width),
                       bottom: b.top + at(bottom, b.height) };
            }
          }
          return null;
        };
        // At least 4 px each way, not transparent (up the tree), readable text, not clipped away (clip / clip-path on
        // the field, a clip-path or clip on an ancestor that leaves less than 4 × 4 px of it, or an ancestor that
        // clips its overflow and doesn't overlap the field). An element painted over the field is not detected.
        const seen = (el) => {
          if (!visible(el) || !opaque(el)) { return false; }
          const r = el.getBoundingClientRect();
          if (r.width < 4 || r.height < 4) { return false; }
          if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })) {
            return false;
          }
          const own = getComputedStyle(el);
          if ((own.clipPath && own.clipPath !== 'none') || (own.clip && own.clip !== 'auto' && own.position === 'absolute')) {
            return false;
          }
          if (!readable(own)) { return false; }
          for (let node = el.parentElement; node && node !== document.documentElement; node = node.parentElement) {
            const s = getComputedStyle(node);
            const clip = clipBox(node, s);
            if (clip && (Math.min(r.right, clip.right) - Math.max(r.left, clip.left) < 4
                         || Math.min(r.bottom, clip.bottom) - Math.max(r.top, clip.top) < 4)) { return false; }
            if (s.overflowX === 'visible' && s.overflowY === 'visible') { continue; }
            const a = node.getBoundingClientRect();
            if (r.right <= a.left || r.left >= a.right || r.bottom <= a.top || r.top >= a.bottom) { return false; }
          }
          return true;
        };
        // Inside the viewport (focus and suggestions).
        const onScreen = (el) => seen(el) && inViewport(el.getBoundingClientRect());
        // Somewhere a person can scroll to without horizontal scrolling: inside the viewport's width, and between the
        // top of the document and its end (fills reach fields below the fold, never ones parked off the page).
        const onPage = (el) => {
          if (!seen(el)) { return false; }
          const r = el.getBoundingClientRect();
          const top = r.top + scrollY;
          const height = Math.max(document.documentElement.scrollHeight, innerHeight);
          return r.right > 0 && r.left < innerWidth && top + r.height > 0 && top < height;
        };

        const TOKEN_KINDS = {
          'name': 'name', 'given-name': 'givenName', 'additional-name': 'additionalName', 'family-name': 'familyName',
          'organization': 'organization', 'street-address': 'street', 'address-line1': 'line1',
          'address-line2': 'line2', 'address-line3': 'line3', 'address-level2': 'city', 'address-level1': 'region',
          'postal-code': 'postalCode', 'country': 'country', 'country-name': 'countryName', 'tel': 'phone',
          'tel-national': 'phone', 'email': 'email'
        };
        const OTHER_TOKENS = new Set(['username', 'new-password', 'current-password', 'one-time-code',
          'organization-title', 'honorific-prefix', 'honorific-suffix', 'nickname', 'address-level3', 'address-level4',
          'tel-country-code', 'tel-area-code', 'tel-local', 'tel-local-prefix', 'tel-local-suffix', 'tel-extension',
          'impp', 'url', 'photo', 'bday', 'bday-day', 'bday-month', 'bday-year', 'sex', 'language',
          'transaction-currency', 'transaction-amount', 'webauthn']);
        const tokensOf = (el) => String(el.getAttribute('autocomplete') || '').toLowerCase().trim().split(/\s+/).filter(Boolean);
        // { card } | { kind, section, explicit } | { none: true } (explicitly not an address) | null (no meaning).
        const fromTokens = (el) => {
          const tokens = tokensOf(el);
          if (!tokens.length) { return null; }
          if (tokens.some((t) => t.startsWith('cc-'))) { return { card: true }; }
          let i = 0;
          let section = '';
          if (tokens[i] && tokens[i].startsWith('section-')) { section = tokens[i]; i += 1; }
          let mode = '';
          if (tokens[i] === 'shipping' || tokens[i] === 'billing') { mode = tokens[i]; i += 1; }
          if (['home', 'work', 'mobile', 'fax', 'pager'].includes(tokens[i])) { i += 1; }
          const field = tokens[i];
          if (field && TOKEN_KINDS[field]) { return { kind: TOKEN_KINDS[field], section: section + '|' + mode, explicit: true }; }
          if (field && OTHER_TOKENS.has(field)) { return { none: true }; }
          return null;
        };
        const describe = (el) => {
          const parts = [el.getAttribute('name'), el.id, el.getAttribute('aria-label'), el.getAttribute('placeholder'),
                         el.getAttribute('title')];
          if (el.labels) { for (const label of el.labels) { parts.push(label.textContent); } }
          const by = el.getAttribute('aria-labelledby');
          if (by) {
            for (const id of by.split(/\s+/).slice(0, 4)) {
              const node = document.getElementById(id);
              if (node) { parts.push(node.textContent); }
            }
          }
          return parts.filter(Boolean).map((s) => String(s).slice(0, 200)).join(' ')
            .replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase()
            .replace(/[_\-\[\].:*()\/,#]+/g, ' ').replace(/\s+/g, ' ').trim();
        };
        const CARD_TEXT = /\b(card|cards|cardholder|cc ?(num|number|name|exp|csc|cvv|cvc)|ccnum|ccexp|credit|debit|cvv2?|cvc2?|csc|security code|expir\w*|exp (month|year|date)|mm ?yy|iban|routing|account (number|no)|sort code|bsb)\b/;
        const NOT_ADDRESS = /\b(user ?name|login|password|passcode|search|query|captcha|coupon|promo|voucher|discount|otp|one time|verification|subject|message|comment|quantity|qty)\b/;
        const HEURISTICS = [
          ['email', /\be ?mail\b/],
          ['phone', /\b(phone|telephone|tel|mobile|cell)\b/],
          ['organization', /\b(company|organi[sz]ation|business|employer|org)\b/],
          ['postalCode', /\b(zip|zip ?code|postal|post ?code|postcode|pin ?code)\b/],
          ['country', /\bcountry\b/],
          ['city', /\b(city|town|suburb|locality)\b/],
          ['region', /\b(state|province|region|county|prefecture)\b/],
          ['line2', /\b(address ?(line)? ?2|addr ?2|line ?2|apt|apartment|suite|unit|flat|building|floor)\b/],
          ['line3', /\b(address ?(line)? ?3|addr ?3|line ?3)\b/],
          ['line1', /\b(address ?(line)? ?1|addr ?1|line ?1|street|address|addr)\b/],
          ['givenName', /\b(first ?name|given ?name|fname|forename|first)\b/],
          ['familyName', /\b(last ?name|family ?name|surname|lname|last)\b/],
          ['additionalName', /\b(middle ?name|mname|middle)\b/],
          ['name', /\b(full ?name|name|recipient|addressee)\b/]
        ];
        const isField = (el) => isTextLike(el) || el instanceof HTMLTextAreaElement || (el instanceof HTMLSelectElement && !el.multiple);
        // { card } | { kind, section, explicit } | null.
        const classify = (el) => {
          if (!isField(el)) { return null; }
          const token = fromTokens(el);
          if (token && (token.card || token.none)) { return token.card ? { card: true } : null; }
          const text = describe(el);
          if (CARD_TEXT.test(text)) { return { card: true }; }
          if (token) {
            if (el instanceof HTMLTextAreaElement && token.kind === 'line1') { token.kind = 'street'; }
            return token;
          }
          if (NOT_ADDRESS.test(text)) { return null; }
          let kind = null;
          for (const [name, pattern] of HEURISTICS) { if (pattern.test(text)) { kind = name; break; } }
          if (!kind && el instanceof HTMLInputElement) { kind = el.type === 'email' ? 'email' : el.type === 'tel' ? 'phone' : null; }
          if (!kind) { return null; }
          if (el instanceof HTMLTextAreaElement && kind === 'line1') { kind = 'street'; }
          if (kind === 'country' && !(el instanceof HTMLSelectElement)) { kind = 'countryName'; }
          const mode = /\b(ship|shipping|delivery|deliver)\b/.test(text) ? 'shipping'
            : /\b(bill|billing|invoice|payment)\b/.test(text) ? 'billing' : '';
          return { kind, section: '|' + mode, explicit: false };
        };
        const fieldsOf = (scope) => scope instanceof HTMLFormElement
          ? Array.from(scope.elements)
          : Array.from(scope.querySelectorAll('input, select, textarea')).filter((el) => !el.form);
        const hasPassword = (fields) => fields.some((el) => el instanceof HTMLInputElement && el.type === 'password' && visible(el));
        const MAX_FIELDS = 300;
        const classifyAll = (scope) => {
          const fields = fieldsOf(scope).slice(0, MAX_FIELDS);
          if (hasPassword(fields)) { return []; }
          const out = [];
          for (const el of fields) {
            const c = classify(el);
            if (c && c.kind) { out.push({ el, kind: c.kind, section: c.section, explicit: c.explicit }); }
          }
          // A field without shipping / billing belongs to the mode of the field before it in its section-* (an
          // e-mail after the shipping fields is part of the shipping address).
          const lastMode = new Map();
          for (const f of out) {
            const bar = f.section.indexOf('|');
            const name = f.section.slice(0, bar);
            const mode = f.section.slice(bar + 1);
            if (mode) { lastMode.set(name, mode); } else { f.section = name + '|' + (lastMode.get(name) || ''); }
          }
          const index = new Map();
          const kinds = new Map();
          for (const f of out) {
            let n = index.get(f.section) || 0;
            let set = kinds.get(f.section + '#' + n);
            if (!set) { set = new Set(); kinds.set(f.section + '#' + n, set); }
            if (set.has(f.kind) && f.kind !== 'email' && f.kind !== 'phone') {
              n += 1;
              index.set(f.section, n);
              set = new Set();
              kinds.set(f.section + '#' + n, set);
            }
            set.add(f.kind);
            f.group = f.section + '#' + n;
          }
          return out;
        };
        const countIn = (scope) => classifyAll(scope).length;
        const scopeOf = (el) => {
          if (el.form) { return el.form; }
          for (let node = el.parentElement; node && node !== document.body && node !== document.documentElement; node = node.parentElement) {
            if (node.querySelectorAll('input, select, textarea').length >= 3 && countIn(node) >= 3) { return node; }
          }
          return document.body || document.documentElement;
        };
        // The address field `el` and its group, if `el` is one that counts.
        const infoFor = (el) => {
          if (!isField(el)) { return null; }
          const scope = scopeOf(el);
          const all = classifyAll(scope);
          const self = all.find((f) => f.el === el);
          if (!self) { return null; }
          const group = all.filter((f) => f.group === self.group);
          if (!self.explicit && group.length < 3) { return null; }
          return { scope, self, group };
        };
        const editable = (el) => !el.disabled && !(el.readOnly) && !(el.matches && el.matches(':disabled'));

        // Values the user changed by hand (a fill never replaces them).
        const touched = new WeakSet();
        document.addEventListener('input', (event) => { if (event.isTrusted) { touched.add(event.target); } }, true);
        document.addEventListener('change', (event) => { if (event.isTrusted) { touched.add(event.target); } }, true);

        // Focus on address fields (suggestions). (#174) `documentID` names this document: a choice is filled only into
        // the document, and the focus, its card was made for.
        const documentID = Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) => n.toString(16)).join('-');
        const focus = fieldFocus('address', onScreen);
        let focusedKind = null;
        const report = () => post({ kind: 'addressFieldFocused', field: focusedKind, rect: rectOf(focus.el), seq: focus.seq,
                                    doc: documentID });
        document.addEventListener('focusin', (event) => {
          const el = event.target;
          if (!isField(el) || !editable(el)) { return; }
          const info = infoFor(el);
          if (!info) { return; }
          focus.el = el;
          focusedKind = info.self.kind;
          focus.seq += 1;
          if (onScreen(el)) { report(); }
        }, true);
        document.addEventListener('mousedown', (event) => {
          const focused = focus.el;
          if (focused && event.target === focused && document.activeElement === focused && onScreen(focused)) { report(); }
        }, true);

        // Submissions (offer to save).
        const valueOf = (el) => {
          if (el instanceof HTMLSelectElement) {
            const option = el.selectedIndex >= 0 ? el.options[el.selectedIndex] : null;
            return option ? String(option.value || option.text || '') : '';
          }
          return String(el.value || '');
        };
        const off = (el) => tokensOf(el).length === 1 && tokensOf(el)[0] === 'off';
        const capture = (form) => {
          const all = classifyAll(form);
          if (!all.length) { return null; }
          const groups = [];
          for (const f of all) {
            let g = groups.find((x) => x.key === f.group);
            if (!g) { g = { key: f.group, fields: [] }; groups.push(g); }
            g.fields.push(f);
          }
          for (const g of groups) {
            const values = {};
            for (const f of g.fields) {
              // (M12f QA, #177) Only fields a fill could reach: seen and on the page. A field parked off the page
              // (fixed above the top, translated away) holds the page's text, not the user's.
              if (!onPage(f.el)) { continue; }
              const v = valueOf(f.el).trim();
              if (!v || v.length > 512 || values[f.kind]) { continue; }
              values[f.kind] = v;
            }
            const named = values.name || values.givenName || values.familyName;
            const street = values.street || values.line1;
            if (!(named && street && (values.city || values.postalCode))) { continue; }
            const optOut = (form.getAttribute && String(form.getAttribute('autocomplete') || '').toLowerCase() === 'off')
              || g.fields.every((f) => off(f.el));
            return { values, optOut, field: g.fields[0].el };
          }
          return null;
        };
        let lastSent = { key: '', at: 0 };
        const submitted = submissions((found) => {
          if (found.optOut) { post({ kind: 'addressSubmitted', optOut: true }); return; }
          const key = JSON.stringify(found.values);
          const now = Date.now();
          if (key === lastSent.key && now - lastSent.at < 5000) { return; }
          lastSent = { key, at: now };
          post({ kind: 'addressSubmitted', fields: found.values });
        });
        window.addEventListener('submit', (event) => {
          const form = event.target;
          if (!(form instanceof HTMLFormElement)) { return; }
          const found = capture(form);
          if (!found) { return; }
          setTimeout(() => { if (event.defaultPrevented) { submitted.watch(found); } else { submitted.send(found); } }, 0);
        }, true);

        // Filling (after the user chose an address in Aere's card).
        const fold = (s) => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
        const setValue = (el, value) => {
          const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        };
        const chooseOption = (select, candidates) => {
          const options = Array.from(select.options);
          for (const candidate of candidates) {
            const key = fold(candidate);
            if (!key) { continue; }
            const index = options.findIndex((o) => !o.disabled && (fold(o.value) === key || fold(o.text) === key));
            if (index >= 0) { return index; }
          }
          return -1;
        };
        window.__aereAddresses = {
          // `values`: kind → text (country / region: a list of candidates). Fills only the focused field's group, only
          // fields a person can see (≥ 4 px, opaque, not clipped, on the page), enabled and editable, never one the
          // user typed into or changed (the focused field only when its text starts the new value), and never a
          // card field (they are not address fields at all). Only for the document and the focus (`seq`, `doc`) the
          // card was made for (#174). Returns the kinds filled, comma-separated.
          fill(values, origin, seq, doc) {
            if (location.origin !== origin) { return 'origin-mismatch'; }
            if (doc !== documentID) { return 'stale-document'; }
            const anchor = focus.el;
            if (!anchor || !anchor.isConnected || seq !== focus.seq) { return 'stale-field'; }
            if (!onScreen(anchor)) { return 'hidden-field'; }
            const info = infoFor(anchor);
            if (!info) { return 'no-field'; }
            const filled = [];
            for (const f of info.group) {
              const el = f.el;
              const raw = values[f.kind];
              if (raw === undefined || raw === null || !editable(el) || !onPage(el)) { continue; }
              const candidates = Array.isArray(raw) ? raw.map(String) : [String(raw)];
              if (!candidates.length || !candidates[0]) { continue; }
              if (el instanceof HTMLSelectElement) {
                if (touched.has(el)) { continue; }
                const index = chooseOption(el, candidates);
                if (index < 0) { continue; }
                if (el.selectedIndex !== index) {
                  el.selectedIndex = index;
                  el.dispatchEvent(new Event('input', { bubbles: true }));
                  el.dispatchEvent(new Event('change', { bubbles: true }));
                }
                filled.push(f.kind);
                continue;
              }
              let value = candidates[0];
              if (f.kind === 'street' && el instanceof HTMLInputElement) { value = value.split('\n').join(', '); }
              const current = String(el.value || '');
              if (current) {
                const startsIt = el === anchor && value.toLowerCase().startsWith(current.toLowerCase());
                if (!startsIt) { continue; }
              }
              if (el.maxLength > 0 && value.length > el.maxLength) { value = value.slice(0, el.maxLength); }
              setValue(el, value);
              filled.push(f.kind);
            }
            return filled.join(',') || 'nothing';
          }
        };
      })();
    """#
}
