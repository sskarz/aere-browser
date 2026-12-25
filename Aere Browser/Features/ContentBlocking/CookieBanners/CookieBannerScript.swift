//
//  CookieBannerScript.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The cookie-banner handlers: one fixed script, injected into every frame in the isolated
//  "aere" world (never the page world), one handler per consent platform. Written for Aere (no vendored rules).
//
//  Safety property: REJECT ONLY.
//  • A banner is recognised only by its platform's own DOM markers (ids / classes / data-testid; Usercentrics through
//    its open shadow root). Nothing else on a page is ever clicked, and an unknown banner is left alone.
//  • The only clicks are the platform's known reject / "necessary only" / "decline" buttons, or "settings → untick
//    every non-essential switch → save". Before EVERY click the button's text, aria-label, title, value and inner
//    image alts are checked against an accept vocabulary in a dozen languages (`ACCEPT`); one hit and the button is
//    skipped, unless the text is plainly a negation ("do not accept", "continue without accepting", …).
//  • When a platform is identified but no reject path exists (or the safe path never appears within 2.6 s), only that
//    platform's container is hidden (inline `display: none`, never html / body / main), and an overflow lock the
//    platform left on html / body is lifted.
//  • Cheap: a quick scan at DOMContentLoaded, then a bounded schedule (0.5 … 10.5 s) plus a debounced
//    MutationObserver, all stopped when a banner was handled. Sub-frames (Sourcepoint, TrustArc) stop at 6.5 s; any other
//    sub-frame (ads, embeds) only looks for a frame banner's markers at 0, 1.2, 3.5 and 6.5 s (no observer).
//    Before it acts it asks native code (`permit`), which reads the site's switch and the global switch at that moment.
//
//  Messages (handler "aereCookies", answered by WKScriptMessageHandlerWithReply):
//    {kind: "permit", cmp} → {allow}   {kind: "status", cmp} → {handled}   {kind: "handled", cmp, outcome}
//    {kind: "pressed", cmp, label}: every click it makes, so tests can prove no accept button was ever pressed
//
//  Tests (XCTest host only): `CookieBannerManager.setTestTimeScale` swaps in `testSource(timeScale:)`, the same
//  script with the schedule's times scaled and a {kind: "testSchedule"} message when a frame's run loop starts and
//  ends. `source` itself never changes (docs/features/test-sleeps.md).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum CookieBannerScript {
    /// The platforms the script has handlers for (the names it reports).
    static let platforms: Set<String> = [
        "OneTrust", "Cookiebot", "Didomi", "Quantcast", "TrustArc", "Sourcepoint", "Usercentrics",
        "Funding Choices", "Osano", "Complianz", "CookieYes", "Iubenda", "Ketch", "IKEA",
    ]

    static let source = AerePageScript.compact(#"""
    (() => {
      if (window.__aereCookieBanners) { return; }
      const bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereCookies;
      if (!bridge || !/^https?:$/.test(location.protocol)) { return; }
      window.__aereCookieBanners = true;
      const isTop = window === window.top;
      let curCmp = '';
      const send = (m) => { try { return bridge.postMessage(m); } catch (e) { return Promise.resolve(null); } };

      // ---- Text rules -------------------------------------------------------------------------------------------
      const norm = (s) => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[‘’]/g, "'")
        .toLowerCase().replace(/\s+/g, ' ').trim();
      // Consent vocabulary. Principle: veto on ANY consent word (stems, many languages), never be clever. A negated
      // phrase ("do not accept", "ohne zu akzeptieren") is cut out first, so only what is left can veto; "Accept all,
      // not now" or "do not hesitate to accept" therefore still veto. `norm` removed diacritics.
      const STEMS = "accept|akzept|zustimm|stimme\\w* zu|einwilligen|willige ein|einverstanden|(?<!dis)agree|j'accept|acept|accett|acconsent|consentir|consento|consiento|consenti\\b|aceit|godkann|godkend|hyvaksy|autoris|allow|permit|zulass|erlaub|autoriz|permetti|toestaan|akkoord|zgadz|zgod|akceptuj|souhlas|prijm|elfogad|egyetert|godta|aksepter|tillad|tillat|samtykker|kabul|onay|concord|salli|i consent|consent to|consent all|give consent|grant consent|opt in|opt-in|turn on|enable|approve|разреш|принят|соглас|同意|接受|允许|允許|許可|承認|はい|동의|허용";
      const ACCEPT = new RegExp("(" + STEMS + ")|\\b(ok|okay|yes|yeah|yep|sure|ja|oui|sim|igen|evet|tak|ano|tamam|nice|great|alright|fine|happy|understand\\w*|got it|sounds good|go ahead|let's go|verstanden|verstehe|compris|entendi\\w*|capito|begrijp\\w*|rozumi\\w*|anladim|forstar|forstaet|forstod|d'accord|d'accordo|de acuerdo|va bene|rendben|tudo bem|dakord|vale|bueno)\\b");
      const NEGATION = new RegExp("\\b(do not|don't|dont|never|not|no|without|ohne|nicht|kein\\w*|ne pas|sans|sin|senza|sem|zonder|utan|uden|uten|bez|nie)\\s+(?:(?:any|all|the|optional|non-essential|alle|alles|tout|todas|todos|tutti)\\s+)?(?:" + STEMS + ")\\w*", "g");
      const SAFE_PHRASE = /\b(allow|accept|autoriser|permitir|zulassen|erlauben|toestaan|consenti)\s+(my |the |la |las |die |de )?(selection|selected|choices|seleccion|selezione|selectie|auswahl|selection)\b|\b(auswahl|selection|seleccion|selezione|selectie)\s+(zulassen|erlauben|autoriser|permitir|toestaan)\b/g;
      const EXACT = /^(ok|okay|yes|yeah|sure|continue|continuer|continuar|continua|continuare|weiter|fortfahren|proceed|consent|close|dismiss|got it|i understand|understood|alright|go|fermer|schliessen|cerrar|chiudi|sluiten|x|×|✕|✖|ja|oui|si|sim|tak|ano|igen|evet|tamam|vale)$/;
      const REJECT = /\b(reject\w*|refus\w*|decline\w*|deny|denied|disagree\w*|do not (accept|consent|agree)|don't (accept|consent|agree)|only (necessary|essential|required)|(necessary|essential|required) only|use necessary|continue without|without accepting|ablehn\w*|nur notwendige|nur erforderliche|nur essenzielle|weiter ohne|continuer sans|uniquement necessaires|seulement necessaires|rechaz\w*|solo necesarias|solo esenciales|rifiut\w*|solo necessari|recus\w*|apenas necessarios|weiger\w*|alleen noodzakelijke|avvisa|endast nodvandiga|afvis\w*|kun nodvendige)\b/;
      const SAVE = /\b(save|confirm|apply|submit|speichern|bestatigen|enregistrer|valider|confirmer|guardar|confirmar|salva|conferma|opslaan|bevestig\w*|spara|tallenna)\b/;
      const OPEN = /\b(manage|options|settings|preferences|customi[sz]e|configur\w*|more info\w*|einstellung\w*|optionen|verwalten|gerer|personnaliser|parametr\w*|opciones|ajustes|impostazioni|personalizza|instellingen|alternativ\w*)\b/;
      const ESSENTIAL = /necessar|essential|required|strictly|mandatory|notwendig|erforderlich|essenziell|necessaire|essentiel|obligatoire|esencial|essenzial|noodzakelijk|nodvandig|nodvendig/;
      const textsOf = (el) => {
        const out = [el.innerText, el.textContent, el.getAttribute('aria-label'), el.getAttribute('title'), el.value];
        for (const d of el.querySelectorAll('[aria-label],img[alt],[title]')) {
          out.push(d.getAttribute('aria-label'), d.getAttribute('alt'), d.getAttribute('title'));
        }
        const by = el.getAttribute('aria-labelledby');
        if (by) { for (const id of by.split(/\s+/)) { const n = el.getRootNode().getElementById && el.getRootNode().getElementById(id); if (n) { out.push(n.textContent); } } }
        if (el.labels) { for (const l of el.labels) { out.push(l.textContent); } }
        // text drawn by CSS (::before / ::after content) is part of what the user reads
        const pseudo = [el].concat(Array.from(el.querySelectorAll('*')).slice(0, 20));
        for (const d of pseudo) {
          for (const w of ['::before', '::after']) {
            const c = getComputedStyle(d, w).content;
            if (c && c !== 'none' && c !== 'normal') { out.push(c.replace(/^["']|["']$/g, '')); }
          }
        }
        return out.map(norm).filter(Boolean);
      };
      const bare = (t) => t.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
      const isAccept = (t) => {
        if (EXACT.test(t.trim()) || EXACT.test(bare(t))) { return true; }
        return ACCEPT.test(t.replace(NEGATION, ' ').replace(SAFE_PHRASE, ' '));
      };
      const safe = (el) => !textsOf(el).some(isAccept);
      // (aere world only, invisible to the page) test hooks: the accept check, and the time scans took
      window.__aereCookieVocab = (t) => isAccept(norm(t));
      const stats = window.__aereCookieStats = { scans: 0, ms: 0 };

      // ---- DOM helpers ------------------------------------------------------------------------------------------
      const shown = (el) => {
        if (!el || !el.isConnected) { return false; }
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) { return false; }
        const s = getComputedStyle(el);
        return s.display !== 'none' && s.visibility !== 'hidden' && parseFloat(s.opacity || '1') > 0.01;
      };
      const all = (scope, sel) => { try { return Array.from(scope.querySelectorAll(sel)); } catch (e) { return []; } };
      const first = (scope, sel) => all(scope, sel).find(shown) || null;
      const linkOk = (el) => {
        if (el.tagName !== 'A') { return true; }
        const href = el.getAttribute('href');
        return !href || /^(#[^]*|javascript:\s*(void\(0\))?\s*;?)$/i.test(href);
      };
      // a button that would submit a form (to wherever the page says) is not a reject path
      const submits = (el) => {
        if (el.hasAttribute('formaction')) { return true; }
        const f = el.form || el.closest('form');
        if (!f) { return false; }
        if (el.tagName === 'BUTTON') { return (el.getAttribute('type') || 'submit').toLowerCase() === 'submit'; }
        return el.tagName === 'INPUT' && /^(submit|image)$/i.test(el.type);
      };
      // Our press is el.click() on the button itself, so a layer over it cannot redirect it; what matters is that a
      // layer over the button, in front of a real user's pointer, does not say Accept. Real banners put ripples and
      // wrappers there (zeit.de, elpais), so only a covering element with a consent word skips the button; a button
      // parked far outside the window (left:-9999px) is a hiding trick and skips too.
      const reachable = (el) => {
        const r = el.getBoundingClientRect();
        if (r.right < -innerWidth || r.left > innerWidth * 2 || r.bottom < -innerHeight || r.top > innerHeight * 2) { return false; }
        const x = r.left + r.width / 2, y = r.top + r.height / 2;
        if (x < 0 || y < 0 || x > innerWidth || y > innerHeight) { return true; }
        const root = el.getRootNode();
        const top = (root.elementFromPoint ? root : document).elementFromPoint(x, y);
        if (!top || top === el || el.contains(top) || top.contains(el)) { return true; }
        return !textsOf(top).some(isAccept);
      };
      let skips = 0;
      const press = (el) => {
        if (!el || el.disabled || el.getAttribute('aria-disabled') === 'true') { return false; }
        if (!shown(el)) { return false; }
        // a candidate that is skipped is reported (diagnostics and tests), never clicked
        const why = !linkOk(el) ? 'link' : submits(el) ? 'submit' : !safe(el) ? 'consent-word' : !reachable(el) ? 'covered' : '';
        if (why) { skips += 1; if (skips <= 12) { send({ kind: 'skipped', cmp: curCmp, label: (textsOf(el)[0] || el.id || el.tagName).slice(0, 60), why }); } return false; }
        send({ kind: 'pressed', cmp: curCmp, label: (textsOf(el)[0] || el.id || el.className || el.tagName).slice(0, 80) });
        el.click();
        return true;
      };
      const says = (el, re) => textsOf(el).some((t) => re.test(t));
      const pressFirst = (areas, sels, not) => {
        for (const sel of sels) {
          for (const area of areas) {
            for (const el of all(area, sel)) { if (!(not && says(el, not)) && press(el)) { return true; } }
          }
        }
        return false;
      };
      const CLICKABLE = 'button,[role="button"],a,input[type="button"],input[type="submit"]';
      const pressByLabel = (areas, re, not) => {
        for (const area of areas) {
          for (const el of all(area, CLICKABLE)) {
            if (shown(el) && says(el, re) && !(not && says(el, not)) && press(el)) { return true; }
          }
        }
        return false;
      };
      const SWITCH = 'input[type="checkbox"],[role="switch"],[role="checkbox"],button[aria-checked]';
      const untick = (areas) => {
        let n = 0;
        for (const area of areas) {
          for (const el of all(area, 'input[type="checkbox"]:checked,[role="switch"][aria-checked="true"],[role="checkbox"][aria-checked="true"],button[aria-checked="true"]')) {
            if (el.disabled || el.getAttribute('aria-disabled') === 'true') { continue; }
            const label = el.closest('label');
            const name = norm([el.id, el.name, el.getAttribute('aria-label'), label && label.textContent].join(' '));
            if (ESSENTIAL.test(name)) { continue; }
            el.click();
            n += 1;
          }
        }
        return n;
      };
      const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
      const waitFor = (fn, ms) => new Promise((resolve) => {
        const t0 = Date.now();
        const tick = () => {
          let v = null;
          try { v = fn(); } catch (e) {}
          if (v || Date.now() - t0 > ms) { resolve(v || null); } else { setTimeout(tick, 100); }
        };
        tick();
      });

      // ---- The platforms ----------------------------------------------------------------------------------------
      // box: markers that show a banner (main frame); frameBox: the same inside a frame; area: where its buttons live
      // (default the scope); reject / open / save: the platform's own buttons; hide: its containers (in the document).
      const CMPS = [
        { id: 'OneTrust', box: ['#onetrust-banner-sdk', '#onetrust-pc-sdk'], area: ['#onetrust-consent-sdk'],
          reject: ['#onetrust-reject-all-handler', '.ot-pc-refuse-all-handler'], open: ['#onetrust-pc-btn-handler'],
          save: ['.save-preference-btn-handler'], hide: ['#onetrust-consent-sdk', '.onetrust-pc-dark-filter'] },
        { id: 'Cookiebot', box: ['#CybotCookiebotDialog'], area: ['#CybotCookiebotDialog'],
          reject: ['#CybotCookiebotDialogBodyButtonDecline'],
          open: ['#CybotCookiebotDialogBodyButtonDetails', '#CybotCookiebotDialogBodyLevelButtonCustomize'],
          save: ['#CybotCookiebotDialogBodyLevelButtonLevelOptinAllowallSelection'],
          hide: ['#CybotCookiebotDialog', '#CybotCookiebotDialogBodyUnderlay'] },
        { id: 'Didomi', box: ['#didomi-notice', '.didomi-popup-container'], area: ['#didomi-host'],
          reject: ['#didomi-notice-disagree-button'], open: ['#didomi-notice-learn-more-button'],
          save: [], hide: ['#didomi-host'] },
        { id: 'Quantcast', box: ['.qc-cmp2-container'], area: ['.qc-cmp2-container'],
          reject: [], open: ['.qc-cmp2-summary-buttons button[mode="secondary"]'],
          save: ['.qc-cmp2-footer button[mode="primary"]'], hide: ['.qc-cmp2-container'] },
        { id: 'TrustArc', box: ['#truste-consent-track', '#truste-consent-content'], frameBox: ['a.rejectAll', '.rejectAll'], frameOnlyHost: /(^|\.)(trustarc\.com|truste\.com|truste-svc\.net)$/,
          area: ['#truste-consent-track', '#truste-consent-content'], reject: ['#truste-consent-required', '.rejectAll'],
          open: ['#truste-show-consent'], save: [], hide: ['#truste-consent-track', '#consent_blackbar'] },
        { id: 'Sourcepoint', box: ['[id^="sp_message_container"]'], frameBox: ['[class*="sp_choice_type"]'], frameHost: /(^|\.)(privacy-mgmt\.com|sp-prod\.net)$/, waitFrame: true,
          reject: ['button.sp_choice_type_REJECT_ALL', '.sp_choice_type_REJECT_ALL', 'button[title*="reject" i]'],
          open: ['button.sp_choice_type_12', 'button[title*="options" i]', 'button[title*="settings" i]', 'button[title*="manage" i]'],
          save: ['button.sp_choice_type_SAVE_AND_EXIT', '.sp_choice_type_SAVE_AND_EXIT'],
          hide: ['[id^="sp_message_container"]'] },
        // (`usercentrics-cmp-ui`: its third version.)
        { id: 'Usercentrics', scope: () => { const h = document.querySelector('#usercentrics-root,#usercentrics-cmp-ui'); return h && h.shadowRoot; },
          box: ['[data-testid="uc-deny-all-button"]', '[data-testid="uc-accept-all-button"]', '[data-testid="uc-banner-content"]', '#uc-center-container', 'button[data-action-type="accept"]', 'button[data-action-type="deny"]'],
          reject: ['[data-testid="uc-deny-all-button"]', 'button[data-action-type="deny"]'], open: ['[data-testid="uc-more-button"]', 'button[data-action-type="more"]'],
          save: ['[data-testid="uc-save-button"]', 'button[data-action-type="save"]'], hide: ['#usercentrics-root', '#usercentrics-cmp-ui'] },
        { id: 'Funding Choices', box: ['.fc-consent-root'], area: ['.fc-consent-root'],
          reject: ['.fc-cta-do-not-consent'], open: ['.fc-cta-manage-options'], save: ['.fc-confirm-choices'],
          hide: ['.fc-consent-root'] },
        { id: 'Osano', box: ['.osano-cm-window', '.osano-cm-dialog'], area: ['.osano-cm-window'],
          reject: ['.osano-cm-deny'], open: ['.osano-cm-manage'], save: ['.osano-cm-save'], hide: ['.osano-cm-window'] },
        { id: 'Complianz', box: ['.cmplz-cookiebanner'], area: ['#cmplz-cookiebanner-container', '.cmplz-cookiebanner'],
          reject: ['.cmplz-btn.cmplz-deny', 'button.cmplz-deny'], open: ['.cmplz-btn.cmplz-view-preferences', '.cmplz-view-preferences'],
          save: ['.cmplz-btn.cmplz-save-preferences', '.cmplz-save-preferences'],
          hide: ['#cmplz-cookiebanner-container', '.cmplz-cookiebanner'] },
        { id: 'CookieYes', box: ['.cky-consent-container', '.cky-consent-bar'], area: ['.cky-consent-container', '.cky-modal'],
          reject: ['.cky-btn-reject'], open: ['.cky-btn-customize'], save: ['.cky-btn-preferences'],
          hide: ['.cky-consent-container', '.cky-modal', '.cky-overlay'] },
        { id: 'Iubenda', box: ['#iubenda-cs-banner'], area: ['#iubenda-cs-banner'],
          reject: ['.iubenda-cs-reject-btn'], open: ['.iubenda-cs-customize-btn'], save: [], hide: ['#iubenda-cs-banner'] },
        // (Its buttons' ids say only first, second and third, so their words decide. Its settings take the banner's place:
        // without a reject they aren't opened, and the banner is hidden.)
        { id: 'Ketch', box: ['#ketch-consent-banner'], area: ['#ketch-consent-banner'], reject: [], keepShut: true, open: [], save: [], hide: ['#lanyard_root'] },
        // IKEA's own, in all its shops.
        { id: 'IKEA', scope: () => { const h = document.querySelector('ikea-cookie-consent'); return h && h.shadowRoot; },
          box: ['#consent-banner'], reject: ['#consent-banner-reject-optional'], open: [], save: [], hide: ['ikea-cookie-consent'] },
      ];
      const QUICK = CMPS.filter((c) => !c.scope).flatMap((c) => c.box.concat(c.frameBox || [])).join(',') + ',#usercentrics-root,#usercentrics-cmp-ui,ikea-cookie-consent';

      const areasOf = (c, scope) => {
        const found = (c.area || []).flatMap((sel) => all(scope, sel));
        if (found.length) { return found; }
        // a frame or a shadow root is the platform's own; on the page itself never widen to the whole document
        if (!isTop || scope !== document) { return [scope]; }
        return c.box.flatMap((sel) => all(scope, sel));
      };

      // Settings with a "Reject" for every purpose (Sourcepoint's have a frame of their own): one of them answers nothing.
      // All of them, what is switched on beside them, then save; if one can't be pressed, nothing is saved.
      // Undefined: these are no such settings.
      const refuseEach = async (areas, c, st) => {
        const button = () => areas.flatMap((a) => c.save.flatMap((sel) => all(a, sel))).find((el) => shown(el) && says(el, SAVE) && safe(el));
        if (!st.refused) {
          if (!areas.some((a) => c.save.some((sel) => all(a, sel).some(shown)))) { return undefined; }
          const alike = {};
          for (const el of areas.flatMap((a) => all(a, 'button,[role="button"]'))) {
            if (shown(el) && says(el, REJECT)) { const name = textsOf(el)[0]; (alike[name] || (alike[name] = [])).push(el); }
          }
          const each = Object.values(alike).find((els) => els.length > 1);
          if (!each) { return undefined; }
          // (zeit.de's says "Agree to the selected", which is never pressed: then no answer counts.)
          if (!button()) { return null; }
          // (One that went away with the press before it was a second "Reject all" of a banner that is gone now.)
          st.refused = each.every((el) => press(el) || !shown(el)) ? 'all' : 'some';
          await sleep(120);
          if (st.refused === 'all') { untick(areas); await sleep(120); }
        }
        if (st.refused === 'some') { return null; }
        const save = button();
        return save ? (press(save) ? 'rejected' : null) : (areas.some((a) => all(a, 'button,[role="button"]').some(shown)) ? null : 'rejected');
      };

      // reject path: direct buttons, the platform's own words, then settings → untick → save
      const attempt = async (c, scope, st) => {
        const areas = areasOf(c, scope);
        const refused = await refuseEach(areas, c, st);
        if (refused !== undefined) { return refused; }
        if (pressFirst(areas, c.reject)) { return 'rejected'; }
        if (pressByLabel(areas, REJECT)) { return 'rejected'; }
        if (!st.opened && !c.keepShut) {
          if (pressFirst(areas, c.open, SAVE) || pressByLabel(areas, OPEN, SAVE)) {
            st.opened = true;
            await waitFor(() => first(scope, c.reject.concat(c.save).join(',') || 'x-none') || null, 1800);
            await sleep(120);
            if (!(await permitted(c.id))) { return 'denied'; }
          } else if (areas.some((a) => all(a, CLICKABLE).some((el) => shown(el) && says(el, OPEN) && says(el, SAVE)) && all(a, SWITCH).length > 0)) {
            // "Apply settings": these are the settings already, in a frame of their own. That button can be there before
            // what it saves (spiegel.de), and saving nothing is no "no": wait for the switches.
            st.opened = true;
          }
        }
        if (st.opened) {
          const panel = areasOf(c, scope);
          const each = await refuseEach(panel, c, st);
          if (each !== undefined) { return each; }
          if (pressFirst(panel, c.reject) || pressByLabel(panel, REJECT)) { return 'rejected'; }
          untick(panel);
          await sleep(120);
          if (pressFirst(panel, c.save) || pressByLabel(panel, SAVE)) { return 'rejected'; }
        }
        return null;
      };

      const OVERFLOW_CLASS = /cookie|consent|cmp|didomi|onetrust|ot-sdk|sp-message|sp_message|qc-cmp|truste|usercentrics|cky|osano|cmplz|iubenda|fc-/i;
      const unlock = () => {
        // (The class can be on one and the lock on the other: zeit.de's `html.sp-message-open body`.)
        const held = [document.documentElement, document.body].some((el) => el && OVERFLOW_CLASS.test(String(el.className)));
        for (const el of [document.documentElement, document.body]) {
          if (!el) { continue; }
          const inline = (el.style.overflow + ' ' + el.style.overflowY);
          if (/hidden|clip/.test(inline)) { el.style.removeProperty('overflow'); el.style.removeProperty('overflow-y'); }
          if (held && /hidden|clip/.test(getComputedStyle(el).overflow)) {
            el.style.setProperty('overflow', 'visible', 'important');
          }
          // On an iPhone some hold the page with this instead (Didomi's `didomi-popup-open-ios`).
          if (held && getComputedStyle(el).position === 'fixed') {
            el.style.setProperty('position', 'static', 'important');
          }
        }
      };
      const hideAreas = (c) => {
        let n = 0;
        for (const sel of c.hide) {
          for (const el of all(document, sel)) {
            const tag = el.tagName;
            if (tag === 'HTML' || tag === 'BODY' || tag === 'MAIN' || el.contains(document.body)) { continue; }
            el.style.setProperty('display', 'none', 'important');
            n += 1;
          }
        }
        if (n) { unlock(); }
        return n > 0;
      };

      // ---- Run loop ---------------------------------------------------------------------------------------------
      const GRACE = 2600;
      const done = new Set();
      const state = {};
      // asked fresh every time: a switch changed while a banner waits applies to the next click
      const permitted = (id) => send({ kind: 'permit', cmp: id }).then((r) => !!(r && r.allow === true), () => false);
      let busy = false, finished = false, slotTimer = 0, debounce = 0, observer = null;
      const t0 = Date.now();
      const slots = [0, 500, 1200, 2200, 3500, 5200, 7500, 10500];
      const limit = isTop ? 10500 : 6500;
      const stop = () => { finished = true; clearTimeout(slotTimer); clearTimeout(debounce); if (observer) { observer.disconnect(); } };

      const scan = async () => {
        if (busy || finished) { return; }
        busy = true;
        const began = performance.now();
        try {
          let quick = false;
          try { quick = !!document.querySelector(QUICK); } catch (e) {}
          if (!quick) { return; }
          for (const c of CMPS) {
            if (finished) { break; }
            if (done.has(c.id) || (!isTop && !c.frameBox && !c.frameHost) || (!isTop && c.frameOnlyHost && !c.frameOnlyHost.test(location.hostname))) { continue; }
            const scope = c.scope ? c.scope() : document;
            if (!scope) { continue; }
            let present = (isTop ? c.box : (c.frameBox || [])).some((sel) => first(scope, sel));
            if (!present && !isTop && c.frameHost && c.frameHost.test(location.hostname)) { present = !!first(scope, 'button,[role="button"]'); }
            if (!present) { continue; }
            curCmp = c.id;
            const st = state[c.id] || (state[c.id] = { seen: Date.now(), opened: false });
            if (!(await permitted(c.id))) { done.add(c.id); continue; }
            let outcome = null;
            if (!(c.waitFrame && isTop)) { outcome = await attempt(c, scope, st); }
            if (!outcome && isTop && Date.now() - st.seen > (c.waitFrame ? 6000 : GRACE)) {
              const known = await send({ kind: 'status', cmp: c.id });
              if (known && known.handled) { outcome = 'known'; } else if (hideAreas(c)) { outcome = 'hidden'; }
            }
            if (outcome === 'denied') { done.add(c.id); continue; }
            if (outcome) {
              done.add(c.id);
              if (outcome !== 'known') { send({ kind: 'handled', cmp: c.id, outcome }); }
              stop();
            }
          }
        } catch (e) {
        } finally { busy = false; stats.scans += 1; stats.ms += performance.now() - began; }
      };
      const arm = () => {
        clearTimeout(slotTimer);
        if (finished) { return; }
        const elapsed = Date.now() - t0;
        const next = slots.find((s) => s > elapsed && s <= limit);
        if (next === undefined) { stop(); return; }
        slotTimer = setTimeout(run, Math.max(0, next - elapsed));
      };
      const run = async () => { await scan(); arm(); };
      const begin = () => {
        if (finished) { return; }
        try {
          observer = new MutationObserver(() => { clearTimeout(debounce); debounce = setTimeout(scan, 150); });
          observer.observe(document.documentElement, { childList: true, subtree: true });
        } catch (e) {}
        run();
      };
      // (Page speed 2026-12-18) A sub-frame that isn't a consent platform's own (ads, embeds, widgets: dozens on a news
      // page) gets no observer and no schedule: it only looks for a frame banner's markers a few times and starts the
      // run loop if one appears (Sourcepoint on a site's own domain); otherwise it stops.
      const host = location.hostname;
      const cmpFrame = isTop || CMPS.some((c) => (c.frameHost && c.frameHost.test(host)) || (c.frameOnlyHost && c.frameOnlyHost.test(host)));
      const FRAME_ANY = CMPS.filter((c) => c.frameBox && !c.frameOnlyHost).flatMap((c) => c.frameBox).join(',');
      const FRAME_PROBES = [1200, 2300, 3000];
      const probe = (i) => {
        if (finished) { return; }
        let hit = false;
        try { hit = !!FRAME_ANY && !!document.querySelector(FRAME_ANY); } catch (e) {}
        if (hit) { begin(); } else if (i < FRAME_PROBES.length) { slotTimer = setTimeout(() => probe(i + 1), FRAME_PROBES[i]); } else { stop(); }
      };
      const start = () => { if (cmpFrame) { begin(); } else { probe(0); } };
      if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', start, { once: true }); } else { start(); }
    })();
    """#)

    // MARK: Tests (XCTest host only: `CookieBannerManager.setTestTimeScale`)

    /// The run loop's times as `source` spells them (ms). Only the test variant below reads these; if `source`
    /// changes, change them too (`testSource` then fails to find its targets and returns nil).
    static let scheduleSlots = [0, 500, 1200, 2200, 3500, 5200, 7500, 10500]
    static let topLimit = 10500
    static let frameLimit = 6500
    static let grace = 2600
    static let frameWait = 6000
    /// The waits between an ordinary sub-frame's looks for a frame banner (0, 1.2, 3.5 and 6.5 s).
    static let frameProbes = [1200, 2300, 3000]

    /// `source` with every schedule time (slots, the top and frame limits, the hide grace, Sourcepoint's frame
    /// wait and the sub-frame probes) multiplied by `timeScale`, plus a test-only message (`{kind: "testSchedule", frame, top, ended}`) when a
    /// frame's run loop starts and when it stops (handled, or the schedule ran out). Nil when a target is missing.
    /// Never used outside the XCTest host: the production script is `source`, byte for byte.
    static func testSource(timeScale: Double) -> String? {
        func ms(_ value: Int) -> Int { max(0, Int((Double(value) * timeScale).rounded())) }
        func list(_ values: [Int]) -> String { values.map(String.init).joined(separator: ", ") }
        let sendLine = "const send = (m) => { try { return bridge.postMessage(m); } catch (e) { return Promise.resolve(null); } };"
        let stopLine = "const stop = () => { finished = true; clearTimeout(slotTimer); clearTimeout(debounce); if (observer) { observer.disconnect(); } };"
        let edits: [(String, String)] = [
            ("const slots = [\(list(scheduleSlots))];", "const slots = [\(list(scheduleSlots.map(ms)))];"),
            ("const limit = isTop ? \(topLimit) : \(frameLimit);", "const limit = isTop ? \(ms(topLimit)) : \(ms(frameLimit));"),
            ("const GRACE = \(grace);", "const GRACE = \(ms(grace));"),
            ("(c.waitFrame ? \(frameWait) : GRACE)", "(c.waitFrame ? \(ms(frameWait)) : GRACE)"),
            ("const FRAME_PROBES = [\(list(frameProbes))];", "const FRAME_PROBES = [\(list(frameProbes.map(ms)))];"),
            (sendLine, sendLine + " const __aereTestFrame = Math.random().toString(36).slice(2);"
                + " send({ kind: 'testSchedule', frame: __aereTestFrame, top: isTop, ended: false });"),
            // "ended" waits for a scan still in flight, so nothing of this frame's run loop can follow it.
            (stopLine, "let __aereTestEnded = false; const __aereTestEnd = () => { if (__aereTestEnded) { return; }"
                + " if (busy) { setTimeout(__aereTestEnd, 20); return; } __aereTestEnded = true;"
                + " send({ kind: 'testSchedule', frame: __aereTestFrame, top: isTop, ended: true }); }; "
                + stopLine.replacingOccurrences(of: "observer.disconnect(); } };", with: "observer.disconnect(); } __aereTestEnd(); };")),
        ]
        var out = source
        for (target, replacement) in edits {
            guard out.components(separatedBy: target).count == 2 else { return nil }
            out = out.replacingOccurrences(of: target, with: replacement)
        }
        return out
    }
}
