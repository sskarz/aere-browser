//
//  PasswordPageScript.swift
//  Aere Browser
//
//  (M12c) The passwords part of AerePageScript. It is spliced into that script's source, so it runs in the
//  same isolated "aere" content world (the page can't see or call it), in the main frame only (the user script
//  is `forMainFrameOnly`: a login form inside an iframe, same- or cross-origin, is never seen or filled), and
//  talks to native code through the same single "aere" message handler. Native code re-checks the sending
//  frame and takes the origin from WebKit's frame info, never from these messages.
//
//  Messages:
//    • loginSubmitted {username, password, trigger}: a login form was submitted. A form `submit` that isn't
//      cancelled reports at once (a navigation follows); a cancelled submit, Enter in a login field or a click on
//      a button of a login form ("script" logins: fetch, then swap the DOM) report only when the password field
//      goes away (removed or hidden) or the URL changes within 10 s, or the page is left within 3 s. A wrong
//      password that leaves the form where it was reports nothing, and typing into a password field again
//      forgets the attempt.
//    • loginFieldFocused {field, rect, seq} / loginFieldMoved {rect, seq} / loginFieldBlur {seq} /
//      loginFieldKey {key: "Escape", seq}: a user name or password field got focus / moved (scroll, resize) /
//      lost it / got Esc. `seq` numbers the focus, so stale messages are ignored.
//  `window.__aerePasswords.fill(username, password, origin)` fills the focused field's form after native code
//  chose a login: only when `location.origin` is still `origin`; values go through the input value setter and
//  `input` + `change` events are dispatched so page frameworks notice.
//
//  Which password a form holds (`chosenPassword`): fields marked `autocomplete="new-password"` win (if they
//  agree); one password field is a login; several equal ones are a sign-up (new + confirm); three where the last
//  two agree and differ from the first are a password change (current, new, confirm → the new one). Anything
//  else (two different passwords with no hints) is ambiguous and nothing is offered, so the wrong one is never
//  saved. `autocomplete="off"` is ignored, as in Safari and Chrome: sites use it to stop password managers.
//

import Foundation

nonisolated enum PasswordPageScript {
    static let source = #"""
      (() => {
        // (`visible`, `inViewport`, `rectOf`, `isTextLike`, `fieldFocus` and `submissions` come from AerePageScript.)
        // (M12c QA) Can the user actually see it? Not transparent (itself or an ancestor), at least 4 px each way,
        // and (for focus) inside the viewport. Suggestions are offered, and passwords filled, only into fields the
        // user can see: a script can't harvest a login through an invisible or off-screen form.
        const opaque = (el) => {
          for (let node = el; node && node.nodeType === 1; node = node.parentElement) {
            if (parseFloat(getComputedStyle(node).opacity) === 0) { return false; }
          }
          return true;
        };
        const seen = (el) => {
          if (!visible(el) || !opaque(el)) { return false; }
          const r = el.getBoundingClientRect();
          return r.width >= 4 && r.height >= 4;
        };
        const onScreen = (el) => seen(el) && inViewport(el.getBoundingClientRect());
        const isPassword = (el) => el instanceof HTMLInputElement && el.type === 'password';
        const hint = (el, word) => new RegExp('(^|\\s)' + word + '(\\s|$)').test(String(el.getAttribute('autocomplete') || '').toLowerCase());
        const passwordFields = (scope) => Array.from(scope.querySelectorAll('input'))
          .filter((el) => isPassword(el) && !el.disabled && visible(el));
        // The form of a field, else the nearest ancestor holding a password field, else the whole page.
        const scopeOf = (el) => {
          if (el.form) { return el.form; }
          for (let node = el.parentElement; node && node !== document.documentElement; node = node.parentElement) {
            if (node.querySelector('input[type=password]')) { return node; }
          }
          return document.body || document.documentElement;
        };
        // autocomplete="username" / "email", else the last text field before the first password field.
        const usernameField = (scope, firstPassword) => {
          const fields = Array.from(scope.querySelectorAll('input')).filter((el) => isTextLike(el) && !el.disabled && visible(el));
          const hinted = fields.find((el) => hint(el, 'username') || hint(el, 'email'));
          if (hinted) { return hinted; }
          let best = null;
          for (const el of fields) {
            if (!firstPassword || (el.compareDocumentPosition(firstPassword) & Node.DOCUMENT_POSITION_FOLLOWING)) { best = el; }
          }
          return best;
        };
        const chosenPassword = (fields) => {
          const filled = fields.filter((el) => el.value);
          if (!filled.length) { return null; }
          const distinct = (list) => Array.from(new Set(list.map((el) => el.value)));
          const fresh = filled.filter((el) => hint(el, 'new-password'));
          if (fresh.length) { const values = distinct(fresh); return values.length === 1 ? values[0] : null; }
          if (fields.length === 1) { return filled[0].value; }
          if (filled.length === fields.length && distinct(filled).length === 1) { return filled[0].value; }
          if (fields.length === 3 && filled.length === 3) {
            const [a, b, c] = filled.map((el) => el.value);
            if (b === c && a !== b) { return b; }
          }
          return null;
        };
        const capture = (el) => {
          const scope = scopeOf(el);
          const fields = passwordFields(scope);
          if (!fields.length) { return null; }
          const password = chosenPassword(fields);
          if (!password || password.length > 4096) { return null; }
          const user = usernameField(scope, fields[0]);
          return { username: user ? String(user.value || '') : '', password, field: fields[0] };
        };

        let lastSent = { key: '', at: 0 };
        // Leaving the page soon after a login attempt counts as success (a script login that then navigates);
        // leaving later, after the page showed an error and the user gave up, doesn't (see `submissions`).
        const submitted = submissions((found, trigger) => {
          const key = found.username + '\u0000' + found.password;
          const now = Date.now();
          if (key === lastSent.key && now - lastSent.at < 5000) { return; }
          lastSent = { key, at: now };
          post({ kind: 'loginSubmitted', username: found.username.slice(0, 1024), password: found.password, trigger });
        });
        window.addEventListener('submit', (event) => {
          const form = event.target;
          if (!(form instanceof HTMLFormElement)) { return; }
          const fields = passwordFields(form);
          if (!fields.length) { return; }
          const found = capture(fields[0]);
          if (!found) { return; }
          submitted.pending = { found, trigger: 'submit', at: Date.now(), until: Date.now() + 10000, href: location.href };
          // After every listener ran: a submit nobody cancelled navigates (report now); a cancelled one is a
          // script login (report when the form goes away).
          setTimeout(() => {
            if (event.defaultPrevented) { submitted.watch(found, 'script'); } else { submitted.send(found, 'submit'); }
          }, 0);
        }, true);
        window.addEventListener('keydown', (event) => {
          if (event.key !== 'Enter' || event.isComposing) { return; }
          const el = event.target;
          if (!(isPassword(el) || isTextLike(el))) { return; }
          const found = capture(el);
          if (found) { submitted.watch(found, 'enter'); }
        }, true);
        window.addEventListener('click', (event) => {
          const target = event.target instanceof Element
            ? event.target.closest('button, input[type=submit], input[type=button], input[type=image], [role=button]') : null;
          if (!target) { return; }
          const found = capture(target);
          if (found) { submitted.watch(found, 'click'); }
        }, true);
        // Typing into the password field again after an attempt means it failed: forget it.
        window.addEventListener('input', (event) => {
          if (submitted.pending && event.isTrusted && isPassword(event.target)) { submitted.pending = null; }
        }, true);

        // Focus on login fields (suggestions).
        const focus = fieldFocus('login', onScreen);
        const fieldKind = (el) => {
          if (!(el instanceof HTMLInputElement) || el.disabled || el.readOnly) { return null; }
          if (isPassword(el)) { return hint(el, 'new-password') ? null : 'password'; }
          if (!isTextLike(el)) { return null; }
          if (hint(el, 'username') || hint(el, 'email')) { return 'username'; }
          const scope = scopeOf(el);
          const fields = passwordFields(scope);
          return fields.length && usernameField(scope, fields[0]) === el ? 'username' : null;
        };
        const report = (el, kind) => post({ kind: 'loginFieldFocused', field: kind, rect: rectOf(el), seq: focus.seq });
        document.addEventListener('focusin', (event) => {
          const kind = fieldKind(event.target);
          if (!kind) { return; }
          focus.el = event.target;
          focus.seq += 1;
          if (onScreen(focus.el)) { report(focus.el, kind); }
        }, true);
        // A click on the field that already has focus brings dismissed suggestions back.
        document.addEventListener('mousedown', (event) => {
          const focused = focus.el;
          if (focused && event.target === focused && document.activeElement === focused) {
            const kind = fieldKind(focused);
            if (kind && onScreen(focused)) { report(focused, kind); }
          }
        }, true);

        window.__aerePasswords = {
          fill(username, password, origin) {
            if (location.origin !== origin) { return 'origin-mismatch'; }
            const active = document.activeElement instanceof HTMLInputElement ? document.activeElement : null;
            const anchor = focus.el && focus.el.isConnected ? focus.el : active;
            if (!anchor) { return 'no-field'; }
            // The field the card was shown for must still be in view (a page could hide it after the card opened).
            if (!onScreen(anchor)) { return 'hidden-field'; }
            const scope = scopeOf(anchor);
            const all = passwordFields(scope);
            const current = all.filter((el) => !hint(el, 'new-password') && seen(el));
            const target = current.find((el) => hint(el, 'current-password')) || current[0]
              || (isPassword(anchor) && !hint(anchor, 'new-password') ? anchor : null);
            const named = isTextLike(anchor) ? anchor : usernameField(scope, all[0] || null);
            const user = named && seen(named) ? named : null;
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
            const put = (el, value) => {
              setter.call(el, value);
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
            };
            const filled = [];
            if (user && username) { put(user, username); filled.push('username'); }
            if (target) { put(target, password); filled.push('password'); }
            return filled.join(',') || 'nothing';
          }
        };
      })();
    """#
}
