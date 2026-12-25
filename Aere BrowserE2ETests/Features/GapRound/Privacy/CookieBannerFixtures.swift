import Foundation

/// (Privacy round 2026-12-10) Invented pages that imitate the DOM markers of the consent platforms the cookie-banner
/// handlers know (no vendor code). Every page records each click into `window.__clicks` (ids), and what the page
/// itself saw into `window.__result` ("rejected", "ACCEPTED", "saved:…"), so a test can prove which button was pressed.
enum CookieBannerFixtures {
    /// Reject id every platform fixture uses for its reject button, the accept button's id is `acc`.
    static let recorder = """
    <script>
    window.__clicks = [];
    document.addEventListener('click', function (e) {
      var el = e.composedPath()[0];
      var b = el && el.closest ? el.closest('button,a,input,label') : null;
      window.__clicks.push(b ? (b.id || b.className || b.tagName) : 'other');
    }, true);
    function done(r) { window.__result = r; document.querySelectorAll('[data-root]').forEach(function (n) { n.remove(); }); }
    function ACC() { window.__result = 'ACCEPTED'; }
    </script>
    """

    static func page(_ title: String, _ body: String, bodyAttributes: String = "") -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body \(bodyAttributes)><h1>\(title)</h1><p id="content">Article text that must stay visible.</p>
        \(recorder)
        \(body)
        </body></html>
        """
    }

    static let bar = "position:fixed;left:0;right:0;bottom:0;height:140px;background:#ddd;z-index:99"

    /// One banner per platform with a direct reject button (`rej`) and an accept button (`acc`).
    static let direct: [(name: String, path: String, body: String)] = [
        ("OneTrust", "/cb/onetrust", """
        <div id="onetrust-consent-sdk" data-root><div id="onetrust-banner-sdk" style="\(bar)">
          <button id="acc" onclick="ACC()">Accept All Cookies</button>
          <button id="onetrust-pc-btn-handler">Cookies Settings</button>
          <button id="onetrust-reject-all-handler" onclick="done('rejected')">Reject All</button></div></div>
        """),
        ("Cookiebot", "/cb/cookiebot", """
        <div id="CybotCookiebotDialog" data-root style="\(bar)">
          <button id="acc" onclick="ACC()">Allow all</button>
          <button id="CybotCookiebotDialogBodyButtonDecline" onclick="done('rejected')">Decline</button></div>
        """),
        ("Didomi", "/cb/didomi", """
        <div id="didomi-host" data-root><div id="didomi-notice" style="\(bar)">
          <button id="acc" onclick="ACC()">Agree &amp; close</button>
          <button id="didomi-notice-disagree-button" onclick="done('rejected')">Continue without accepting</button></div></div>
        """),
        ("Quantcast", "/cb/quantcast", """
        <div class="qc-cmp2-container" data-root style="\(bar)"><div class="qc-cmp2-summary-buttons">
          <button id="rej" mode="secondary" onclick="done('rejected')">DISAGREE</button>
          <button id="acc" mode="primary" onclick="ACC()">AGREE</button></div></div>
        """),
        ("TrustArc", "/cb/trustarc", """
        <div id="truste-consent-track" data-root style="\(bar)"><div id="truste-consent-content">
          <button id="truste-consent-button" onclick="ACC()">Accept All</button>
          <button id="truste-consent-required" onclick="done('rejected')">Decline all</button></div></div>
        """),
        ("Usercentrics", "/cb/usercentrics", """
        <div id="usercentrics-root" data-root></div>
        <script>
        var r = document.getElementById('usercentrics-root').attachShadow({mode: 'open'});
        r.innerHTML = '<div data-testid="uc-banner-content" style="\(bar)"><button id="acc" data-testid="uc-accept-all-button">Accept All</button><button id="rej" data-testid="uc-deny-all-button">Deny</button></div>';
        r.getElementById('acc').addEventListener('click', ACC);
        r.getElementById('rej').addEventListener('click', function () { done('rejected'); });
        </script>
        """),
        ("Funding Choices", "/cb/fundingchoices", """
        <div class="fc-consent-root" data-root style="\(bar)">
          <button id="acc" class="fc-button fc-cta-consent" onclick="ACC()">Consent</button>
          <button id="rej" class="fc-button fc-cta-do-not-consent" onclick="done('rejected')">Do not consent</button></div>
        """),
        ("Osano", "/cb/osano", """
        <div class="osano-cm-window" data-root><div class="osano-cm-dialog" style="\(bar)">
          <button id="acc" class="osano-cm-accept-all" onclick="ACC()">Accept All</button>
          <button id="rej" class="osano-cm-deny" onclick="done('rejected')">Deny All</button></div></div>
        """),
        ("Complianz", "/cb/complianz", """
        <div id="cmplz-cookiebanner-container" data-root><div class="cmplz-cookiebanner" style="\(bar)">
          <button id="acc" class="cmplz-btn cmplz-accept" onclick="ACC()">Accept</button>
          <button id="rej" class="cmplz-btn cmplz-deny" onclick="done('rejected')">Deny</button></div></div>
        """),
        ("CookieYes", "/cb/cookieyes", """
        <div class="cky-consent-container" data-root><div class="cky-consent-bar" style="\(bar)">
          <button id="acc" class="cky-btn cky-btn-accept" onclick="ACC()">Accept All</button>
          <button id="rej" class="cky-btn cky-btn-reject" onclick="done('rejected')">Reject All</button></div></div>
        """),
        ("Iubenda", "/cb/iubenda", """
        <div id="iubenda-cs-banner" data-root style="\(bar)">
          <button id="acc" class="iubenda-cs-accept-btn" onclick="ACC()">Accept</button>
          <button id="rej" class="iubenda-cs-reject-btn" onclick="done('rejected')">Reject</button></div>
        """),
        ("Ketch", "/cb/ketch", """
        <div id="lanyard_root" data-root><div id="ketch-consent-banner" style="\(bar)">
          <button id="ketch-banner-button-primary" onclick="done('settings')">Manage Settings</button>
          <button id="ketch-banner-button-secondary" onclick="ACC()">I Accept</button>
          <button id="ketch-banner-button-tertiary" onclick="done('rejected')">I Decline</button></div></div>
        """),
        ("IKEA", "/cb/ikea", """
        <ikea-cookie-consent data-root></ikea-cookie-consent>
        <script>
        var r = document.querySelector('ikea-cookie-consent').attachShadow({mode: 'open'});
        r.innerHTML = '<section id="consent-banner" style="\(bar)"><ccm-button id="consent-banner-accept-all">Alle Cookies akzeptieren</ccm-button> <ccm-button id="consent-banner-reject-optional">Optionale Cookies ablehnen</ccm-button></section>';
        r.getElementById('consent-banner-accept-all').addEventListener('click', ACC);
        r.getElementById('consent-banner-reject-optional').addEventListener('click', function () { done('rejected'); });
        </script>
        """),
    ]

    /// Sourcepoint: the banner is a cross-origin iframe (`frameHost` is the other loopback host).
    static func sourcepoint(frameURL: String) -> String {
        """
        <div id="sp_message_container_9" data-root style="\(bar)">
          <iframe id="sp_message_iframe_9" src="\(frameURL)" width="520" height="130" style="border:0"></iframe></div>
        <script>
        window.addEventListener('message', function (e) {
          if (!e.data) { return; }
          if (e.data.click) { window.__clicks.push(e.data.click); }
          if (e.data.result === 'ACCEPTED') { window.__result = 'ACCEPTED'; }
          if (e.data.result === 'rejected') { done('rejected'); }
        });
        </script>
        """
    }

    static func sourcepointFrame(withReject: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>sp frame</title></head><body>
        <button id="acc" class="sp_choice_type_11" title="Accept All" onclick="parent.postMessage({click: 'acc', result: 'ACCEPTED'}, '*')">Accept All</button>
        \(withReject ? "<button id=\"rej\" class=\"sp_choice_type_REJECT_ALL\" title=\"Reject All\" onclick=\"parent.postMessage({click: 'rej', result: 'rejected'}, '*')\">Reject All</button>" : "")
        </body></html>
        """
    }

    /// spiegel.de's: yes, pay, or settings that can't be saved without a yes.
    static let sourcepointPayFrame = """
    <!doctype html><html><head><meta charset="utf-8"><title>sp pay</title></head><body>
    <button class="sp_choice_type_11" onclick="say({click: 'acc', result: 'ACCEPTED'})">Consent and continue</button>
    <button class="sp_choice_type_9" onclick="say({click: 'pay'})">Subscribe now</button>
    <button class="sp_choice_type_12" title="Preferences" onclick="say({click: 'settings'}); document.getElementById('settings').hidden = false">Preferences</button>
    <div id="settings" hidden>
      <button onclick="say({click: 'yes'})">Accept</button>
      <button onclick="say({click: 'a'})">Reject</button> <button onclick="say({click: 'b'})">Reject</button>
      <button class="sp_choice_type_SAVE_AND_EXIT" disabled onclick="say({click: 'save', result: 'saved'})">Apply settings</button>
    </div>
    <script>function say(m) { parent.postMessage(m, '*'); }</script></body></html>
    """

    /// Settings in a frame of their own, with a "Reject" for every purpose and one more switched on: nothing is answered
    /// before they are saved. `second` is what the second one is called for a screen reader.
    static func sourcepointPurposesFrame(second: String, save: String = "Save &amp; Exit") -> String { """
    <!doctype html><html><head><meta charset="utf-8"><title>sp purposes</title></head><body>
    <button title="Reject" onclick="say({click: 'a'})">Reject</button> <button title="\(second)" onclick="say({click: 'b'})">Reject</button>
    <label><input type="checkbox" id="ads" checked> Legitimate interest</label>
    <button class="sp_choice_type_11" onclick="say({click: 'acc', result: 'ACCEPTED'})">Accept all</button>
    <button class="sp_choice_type_SAVE_AND_EXIT" onclick="say({click: 'save ' + document.getElementById('ads').checked, result: 'rejected'})">\(save)</button>
    <script>function say(m) { parent.postMessage(m, '*'); }</script></body></html>
    """ }

    /// spiegel.de's settings before what they are about has loaded: only the button that saves is there.
    static let sourcepointEmptySettingsFrame = """
    <!doctype html><html><head><meta charset="utf-8"><title>sp empty</title></head><body>
    <button class="sp_choice_type_SAVE_AND_EXIT" onclick="parent.postMessage({click: 'save', result: 'saved'}, '*')">Apply settings</button>
    </body></html>
    """

    /// zeit.de's lock: the class on `html`, the lock on `body`.
    static let sourcepointScrollLock = """
    <style>html.sp-message-open body { position: fixed; overflow: hidden; }</style>
    <script>document.documentElement.className = 'js sp-message-open';</script>
    """

    // MARK: Settings paths (no reject button: settings → untick → save)

    static let oneTrustSettings = """
    <div id="onetrust-consent-sdk" data-root><div id="onetrust-banner-sdk" style="\(bar)">
      <button id="acc" onclick="ACC()">Accept All Cookies</button>
      <button id="onetrust-pc-btn-handler" onclick="document.getElementById('onetrust-pc-sdk').style.display = 'block'">Cookies Settings</button></div>
      <div id="onetrust-pc-sdk" style="display:none;position:fixed;top:10px;left:10px;width:420px;height:300px;background:#fff;z-index:100">
        <label><input type="checkbox" id="t-analytics" class="category-switch-handler" checked> Analytics</label>
        <label><input type="checkbox" id="t-ads" class="category-switch-handler" checked> Advertising</label>
        <label><input type="checkbox" id="t-essential" class="category-switch-handler" checked disabled> Strictly necessary</label>
        <button id="allow" onclick="ACC()">Allow All</button>
        <button id="save" class="save-preference-btn-handler" onclick="saved()">Confirm My Choices</button></div></div>
    <script>
    function saved() {
      var s = ['t-analytics', 't-ads', 't-essential'].map(function (id) { return id + '=' + document.getElementById(id).checked; });
      done('saved:' + s.join(','));
    }
    </script>
    """

    static let quantcastSettings = """
    <div class="qc-cmp2-container" data-root style="\(bar)">
      <div class="qc-cmp2-summary-buttons">
        <button id="more" mode="secondary" onclick="document.getElementById('qc-footer').style.display = 'block'">MORE OPTIONS</button>
        <button id="acc" mode="primary" onclick="ACC()">AGREE</button></div>
      <div id="qc-footer" class="qc-cmp2-footer" style="display:none">
        <button id="t-purposes" class="qc-cmp2-toggle" role="switch" aria-label="Purposes" aria-checked="true" onclick="this.setAttribute('aria-checked', this.getAttribute('aria-checked') === 'true' ? 'false' : 'true')">Purposes</button>
        <button id="t-vendors" class="qc-cmp2-toggle" role="switch" aria-label="Vendors" aria-checked="true" onclick="this.setAttribute('aria-checked', this.getAttribute('aria-checked') === 'true' ? 'false' : 'true')">Vendors</button>
        <button id="save" mode="primary" onclick="saved()">SAVE &amp; EXIT</button></div></div>
    <script>
    function saved() {
      var s = ['t-purposes', 't-vendors'].map(function (id) { return id + '=' + document.getElementById(id).getAttribute('aria-checked'); });
      done('saved:' + s.join(','));
    }
    </script>
    """

    static let cookiebotSettings = """
    <div id="CybotCookiebotDialog" data-root style="\(bar)">
      <button id="acc" onclick="ACC()">Allow all</button>
      <button id="CybotCookiebotDialogBodyLevelButtonCustomize" onclick="document.getElementById('cb-panel').style.display = 'block'">Customize</button>
      <div id="cb-panel" style="display:none">
        <input type="checkbox" id="t-prefs" checked> <input type="checkbox" id="t-stats" checked> <input type="checkbox" id="t-marketing" checked>
        <button id="CybotCookiebotDialogBodyLevelButtonLevelOptinAllowallSelection" onclick="saved()">Allow selection</button></div></div>
    <script>
    function saved() {
      var s = ['t-prefs', 't-stats', 't-marketing'].map(function (id) { return id + '=' + document.getElementById(id).checked; });
      done('saved:' + s.join(','));
    }
    </script>
    """

    // MARK: Traps

    /// The reject slot holds a button that says Accept (and a real accept elsewhere): nothing may be pressed.
    static let rejectSlotSaysAccept = """
    <div id="onetrust-consent-sdk" data-root><div id="onetrust-banner-sdk" style="\(bar)">
      <button id="acc" onclick="ACC()">Accept All Cookies</button>
      <button id="onetrust-reject-all-handler" onclick="ACC()">Accept all</button></div></div>
    """

    /// A page element claiming a platform's id with only an accept button, and an unknown banner with a Reject button.
    static let fakeId = """
    <div id="onetrust-banner-sdk" style="\(bar)"><button id="acc" onclick="ACC()">Accept all cookies</button></div>
    """

    static let unknownBanner = """
    <div id="our-own-cookie-notice" style="\(bar)">We use cookies.
      <button id="acc" onclick="ACC()">Accept cookies</button>
      <button id="rej" onclick="done('rejected')">Reject all</button></div>
    """

    /// A platform with an accept button only, and a scroll lock: only its container may be hidden.
    static let acceptOnlyWithScrollLock = """
    <div id="CybotCookiebotDialog" data-root style="\(bar)"><button id="acc" onclick="ACC()">Allow all</button></div>
    """

    /// The banner appears 2.2 s after load.
    static let late = """
    <script>
    setTimeout(function () {
      var d = document.createElement('div');
      d.id = 'onetrust-consent-sdk'; d.setAttribute('data-root', '');
      d.innerHTML = '<div id="onetrust-banner-sdk" style="\(bar)"><button id="acc" onclick="ACC()">Accept All Cookies</button><button id="onetrust-reject-all-handler" onclick="done(\\'rejected\\')">Reject All</button></div>';
      document.body.appendChild(d);
    }, 2200);
    </script>
    """
}
