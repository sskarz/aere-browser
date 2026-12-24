import Foundation

/// (M18 Phase 1) Fixture pages for the agent driver tests (`AgentDriverE2ETests`). Each fixture lists the elements and
/// texts an agent must see in the default (overview) snapshot (`critical`, the coverage test needs 100 %), what the
/// interactive mode must keep (`interactive`), and what must never appear (`forbidden`: hidden values, the page
/// behind a modal).
struct AgentDriverFixture {
    var path: String
    var title: String
    var critical: [String]
    var interactive: [String] = []
    var forbidden: [String] = []
    /// Child frames that must say hello before the snapshot is complete.
    var frames: Int = 0
    var html: (_ secondaryBase: String) -> String
}

enum AgentDriverFixtures {
    static let all: [AgentDriverFixture] = [forms, longList, modal, frames, shadow, table, article, hints]

    static func register(on server: LocalHTTPFixtureServer) {
        let secondary = server.secondaryBaseURL.absoluteString
        for fixture in all {
            let html = fixture.html(secondary)
            server.registerRoute(fixture.path) { _ in .html(html) }
        }
        registerActions(on: server)
        registerIntegration(on: server)
        server.registerRoute("/agents-blank") { _ in
            .html("<!doctype html><html><head><title>Agent Blank</title></head><body><p>Blank.</p></body></html>")
        }
        server.registerRoute("/agent/frame-same") { _ in
            .html("""
            <!doctype html><html><head><title>Same frame</title></head><body>
            <p>Same-origin frame text</p><button>Same inner</button><a href="/agent/forms">Same link</a>
            </body></html>
            """)
        }
        server.registerRoute("/agent/frame-cross") { _ in
            .html("""
            <!doctype html><html><head><title>Cross frame</title></head><body style="margin:0">
            <div style="height:40px">Cross-origin frame text</div><button id="cross" style="margin-left:30px">Cross inner</button>
            <label>Cross field <input value="inside"></label>
            </body></html>
            """)
        }
        // A generated page of about `n` elements (metrics): repeated sections of headings, text, links, lists,
        // buttons and inputs.
        server.registerRoute("/agent/big") { request in
            let n = Int(request.query.split(separator: "=").last.map(String.init) ?? "") ?? 1000
            return .html("""
            <!doctype html><html><head><title>Big \(n)</title></head><body><main id="m"></main>
            <script>
            const m = document.getElementById('m');
            let made = 0, i = 0;
            const parts = [];
            while (made < \(n) - 4) {
              parts.push('<section><h3>Section ' + i + '</h3><p>Some text about things <a href="/x' + i + '">link ' + i +
                '</a> and more words.</p><ul><li>One <b>bold</b></li><li>Two</li><li><button>Act ' + i +
                '</button></li></ul><div class="row"><span>Price</span><input aria-label="Qty ' + i + '"></div></section>');
              made += 13; i++;
            }
            m.innerHTML = parts.join('');
            document.title = 'Big \(n) ' + document.querySelectorAll('*').length;
            </script></body></html>
            """)
        }
    }

    static let forms = AgentDriverFixture(
        path: "/agent/forms", title: "Agent Forms",
        critical: [
            "heading \"Checkout\"",
            "textbox \"Full name\"", "textbox \"Email\" type=email", "placeholder=\"you@example.com\"",
            "textbox \"Password\" type=password = (hidden, 7 chars)",
            "checkbox \"Subscribe to news\" checked", "radio \"Standard\"", "radio \"Express\" checked",
            "group \"Delivery\"", "combobox \"Country\" = \"Mexico\"", "options: Canada | Mexico* | United States",
            "textbox \"Delivery date\" type=date = \"2026-12-24\"", "textbox \"Time\" type=time = \"09:30\"",
            "textbox \"Comments\" = \"Ring twice\"", "editable \"Notes\" = \"Leave it at the blue door\"",
            "button \"Place order\"", "button \"Reset\" disabled",
        ],
        interactive: ["textbox \"Full name\"", "combobox \"Country\"", "button \"Place order\"", "editable \"Notes\""],
        forbidden: ["hunter2"],
        html: { _ in """
        <!doctype html><html><head><title>Agent Forms</title></head><body>
        <h1>Checkout</h1>
        <form action="/agent/forms" method="post">
          <label>Full name <input name="name" value=""></label>
          <label>Email <input type="email" name="email" placeholder="you@example.com"></label>
          <label>Password <input type="password" name="pw" value="hunter2"></label>
          <label><input type="checkbox" checked> Subscribe to news</label>
          <fieldset><legend>Delivery</legend>
            <label><input type="radio" name="d" value="s"> Standard</label>
            <label><input type="radio" name="d" value="e" checked> Express</label>
          </fieldset>
          <label>Country <select name="country"><option>Canada</option><option selected>Mexico</option><option>United States</option></select></label>
          <label>Delivery date <input type="date" value="2026-12-24"></label>
          <label>Time <input type="time" value="09:30"></label>
          <label>Comments <textarea>Ring twice</textarea></label>
          <div contenteditable="true" aria-label="Notes">Leave it at the <b>blue</b> door</div>
          <button type="submit">Place order</button>
          <button type="reset" disabled>Reset</button>
        </form>
        </body></html>
        """ })

    static let longList = AgentDriverFixture(
        path: "/agent/list", title: "Agent List",
        critical: ["heading \"Products\"", "link \"Product 1\"", "costs $3", "link \"Product 8\"",
                   "120 items, showing 8 (more: L", "link \"Next page\""],
        interactive: ["link \"Product 1\"", "link \"Next page\""],
        forbidden: ["link \"Product 9\""],
        html: { _ in
            let items = (1...120).map { "<li><a href=\"/p/\($0)\">Product \($0)</a> costs $\($0 * 3)</li>" }.joined()
            return """
            <!doctype html><html><head><title>Agent List</title></head><body>
            <h1>Products</h1><ul id="products">\(items)</ul><a href="/agent/list?page=2">Next page</a>
            </body></html>
            """
        })

    static let modal = AgentDriverFixture(
        path: "/agent/modal", title: "Agent Modal",
        critical: ["modal open", "dialog \"Delete file?\"", "This can't be undone.", "button \"Delete\"",
                   "button \"Keep it\""],
        interactive: ["button \"Delete\"", "button \"Keep it\""],
        forbidden: ["Background article", "button \"Behind\""],
        html: { _ in """
        <!doctype html><html><head><title>Agent Modal</title></head><body>
        <p>Background article text that the modal hides.</p><button>Behind</button>
        <dialog id="d" aria-labelledby="dt"><h2 id="dt">Delete file?</h2><p>This can't be undone.</p>
          <button>Delete</button><button>Keep it</button></dialog>
        <script>document.getElementById('d').showModal();</script>
        </body></html>
        """ })

    static let frames = AgentDriverFixture(
        path: "/agent/frames", title: "Agent Frames",
        critical: ["Main page text", "button \"Main button\"", "iframe \"Same\":", "iframe \"Cross\":",
                   "Same-origin frame text", "button \"Same inner\"", "Cross-origin frame text",
                   "button \"Cross inner\"", "textbox \"Cross field\" = \"inside\""],
        interactive: ["button \"Main button\"", "button \"Same inner\"", "button \"Cross inner\""],
        frames: 2,
        html: { secondary in """
        <!doctype html><html><head><title>Agent Frames</title></head><body style="margin:0">
        <p style="margin:10px">Main page text</p><button>Main button</button>
        <div style="padding:20px"><iframe title="Same" src="/agent/frame-same" width="400" height="120" style="border:3px solid #000"></iframe></div>
        <iframe title="Cross" src="\(secondary)/agent/frame-cross" width="400" height="140" style="border:0; margin-left:50px"></iframe>
        </body></html>
        """ })

    static let shadow = AgentDriverFixture(
        path: "/agent/shadow", title: "Agent Shadow",
        critical: ["heading \"Account\"", "textbox \"Shadow name\"", "button \"Shadow save\"", "Inside the shadow root",
                   "button \"Slotted action\""],
        interactive: ["textbox \"Shadow name\"", "button \"Shadow save\"", "button \"Slotted action\""],
        html: { _ in """
        <!doctype html><html><head><title>Agent Shadow</title></head><body>
        <h1>Account</h1>
        <aere-card><button slot="extra">Slotted action</button></aere-card>
        <script>
        customElements.define('aere-card', class extends HTMLElement {
          constructor() {
            super();
            this.attachShadow({ mode: 'open' }).innerHTML =
              '<p>Inside the shadow root</p><label>Shadow name <input></label><button>Shadow save</button><slot name="extra"></slot>';
          }
        });
        </script>
        </body></html>
        """ })

    static let table = AgentDriverFixture(
        path: "/agent/table", title: "Agent Table",
        critical: ["table \"Team\":", "| Name | Age | Profile |", "| Alice | 42 |", "link \"Alice's page\"",
                   "| Bob | 37 |"],
        html: { _ in """
        <!doctype html><html><head><title>Agent Table</title></head><body>
        <table><caption>Team</caption>
          <thead><tr><th>Name</th><th>Age</th><th>Profile</th></tr></thead>
          <tbody><tr><td>Alice</td><td>42</td><td><a href="/a">Alice's page</a></td></tr>
          <tr><td>Bob</td><td>37</td><td>none</td></tr></tbody></table>
        </body></html>
        """ })

    /// Long enough that the page isn't short (`WHOLE_PAGE` in AgentSnapshotScript.swift: a short page is never cut).
    static let longParagraph = String(repeating: "The quick blue fox jumps over the lazy dog. ", count: 200) + "THE-END-MARK"

    static let article = AgentDriverFixture(
        path: "/agent/article", title: "Agent Article",
        critical: ["heading \"Field notes\"", "First paragraph with bold words and code inside.",
                   "The quick blue fox", "(more: x", "navigation \"Site\":", "link \"Home\""],
        forbidden: ["THE-END-MARK"],
        html: { _ in """
        <!doctype html><html><head><title>Agent Article</title></head><body>
        <nav aria-label="Site"><a href="/">Home</a> <a href="/about">About</a></nav>
        <article><h1>Field notes</h1>
          <p>First paragraph with <strong>bold</strong> words and <code>code</code> inside.</p>
          <p id="long">\(longParagraph)</p>
        </article>
        </body></html>
        """ })

    static let hints = AgentDriverFixture(
        path: "/agent/hints", title: "Agent Hints",
        critical: ["heading \"Blue mug\"", "button hint=icon:trash in:\"Blue mug\"", "button hint=icon:heart in:\"Red plate\"",
                   "button \"Add to cart\"", "clickable \"Open card details\""],
        interactive: ["button hint=icon:trash in:\"Blue mug\""],
        html: { _ in """
        <!doctype html><html><head><title>Agent Hints</title></head><body>
        <svg style="display:none"><symbol id="icon-trash" viewBox="0 0 10 10"><rect width="10" height="10"/></symbol></svg>
        <ul>
          <li class="card"><h3>Blue mug</h3><button><svg width="12" height="12"><use href="#icon-trash"/></svg></button><button>Add to cart</button></li>
          <li class="card"><h3>Red plate</h3><button><i class="fa-solid fa-heart">&#8203;</i></button></li>
        </ul>
        <div style="cursor:pointer" onclick="this.textContent = 'opened'">Open card details</div>
        </body></html>
        """ })

    // MARK: Actions (the pages the actions tests click, type into and wait on; not part of `all`)

    static func registerActions(on server: LocalHTTPFixtureServer) {
        let pages: [(String, String)] = [("/agent/act", actMain), ("/agent/act-next", actNext), ("/agent/act-banner", actBanner),
                                         ("/agent/act-form", actForm), ("/agent/act-submitted", actSubmitted),
                                         ("/agent/act-dialogs", actDialogs), ("/agent/act-upload", actUpload),
                                         ("/agent/act-download", actDownload), ("/agent/act-dev", actDev),
                                         ("/agent/act-scroll", actScroll)]
        for (path, html) in pages { server.registerRoute(path) { _ in .html(html) } }
        server.registerRoute("/agent/act-file.zip") { _ in
            .init(contentType: "application/zip", headers: ["Content-Disposition": "attachment; filename=\"report.zip\""],
                  body: Data("PK-not-really-a-zip".utf8))
        }
        server.registerRoute("/agent/act-data.json") { _ in
            .init(contentType: "application/json", body: Data(#"{"ok":true}"#.utf8))
        }
    }

    static let actMain = #"""
    <!doctype html><html><head><title>Agent Act</title><style>body{margin:8px;font:16px sans-serif}</style></head><body>
    <h1>Act page</h1>
    <button id="count">Count</button> <span id="n">0</span>
    <a id="next" href="/agent/act-next">Go next</a>
    <button id="jsnav" onclick="location.assign('/agent/act-next')">Navigate now</button>
    <button id="jsnavlater" onclick="setTimeout(() => location.assign('/agent/act-next'), 400)">Navigate later</button>
    <button id="dis" disabled>Disabled one</button>
    <button id="vanish" onclick="this.style.display='none'">Vanishing</button>
    <button id="hideme">Hide me</button>
    <button id="rerender">Rerender</button> <span id="slot"><button id="target">Target</button></span>
    <button id="later" onclick="setTimeout(() => { const p = document.createElement('p'); p.id = 'lateP'; p.textContent = 'Loaded later'; document.body.appendChild(p); }, 300)">Load later</button>
    <button id="flash" onclick="const b = this; b.style.visibility = 'hidden'; setTimeout(() => { b.style.visibility = 'visible'; }, 300)">Flash</button>
    <script>
    window.__log = [];
    document.getElementById('count').addEventListener('click', (e) => {
      const n = document.getElementById('n'); n.textContent = String(Number(n.textContent) + 1);
      window.__log.push('click:' + e.isTrusted); window.__lastClickAt = Date.now();
    });
    document.getElementById('rerender').addEventListener('click', () => { document.getElementById('slot').innerHTML = '<button id="target">Target</button>'; });
    document.getElementById('hideme').addEventListener('click', () => { window.__log.push('hideme'); });
    </script></body></html>
    """#

    static let actNext = #"""
    <!doctype html><html><head><title>Act Next</title></head><body><h1>Next page</h1><p>You arrived.</p></body></html>
    """#

    static let actBanner = #"""
    <!doctype html><html><head><title>Act Banner</title></head><body style="margin:0">
    <button id="under" style="position:absolute;left:20px;top:30px" onclick="window.__log.push('under')">Subscribe</button>
    <div id="banner" role="dialog" aria-label="Cookie notice" style="position:fixed;left:0;top:0;right:0;height:100px;background:#eee;z-index:10">
      We use cookies. <button id="accept" style="margin-left:300px" onclick="document.getElementById('banner').remove()">Accept cookies</button>
    </div>
    <p style="margin-top:200px">Page under the banner.</p>
    <script>window.__log = [];</script></body></html>
    """#

    static let actForm = #"""
    <!doctype html><html><head><title>Act Form</title></head><body>
    <form id="f" action="/agent/act-submitted" method="get">
      <p><label>Name <input id="name" name="name"></label></p>
      <p><label>Notes <textarea id="notes" name="notes"></textarea></label></p>
      <p><label>Color <select id="color" name="color"><option value="r">Red</option><option value="g">Green</option><option value="b">Blue</option></select></label></p>
      <p><label>Day <input id="day" type="date" name="day"></label></p>
      <p><label><input id="agree" type="checkbox" name="agree"> I agree</label></p>
      <button type="submit" id="send">Send</button>
    </form>
    <script>
    window.__ev = [];
    const rec = (e) => window.__ev.push(e.type + ':' + (e.key || e.inputType || '') + (e.metaKey ? ':meta' : '') + (e.shiftKey ? ':shift' : '') + (e.isTrusted ? '' : ':synthetic'));
    for (const id of ['name', 'notes']) { for (const t of ['keydown', 'input', 'keyup']) document.getElementById(id).addEventListener(t, rec); }
    for (const id of ['color', 'day']) { for (const t of ['input', 'change']) document.getElementById(id).addEventListener(t, (e) => window.__ev.push(id + ':' + t + ':' + e.target.value)); }
    document.addEventListener('keydown', (e) => window.__ev.push('doc-keydown:' + e.key + (e.metaKey ? ':meta' : '') + (e.shiftKey ? ':shift' : '')));
    document.getElementById('f').addEventListener('submit', () => window.__ev.push('submit'));
    </script></body></html>
    """#

    static let actSubmitted = #"""
    <!doctype html><html><head><title>Act Submitted</title></head><body><h1>Submitted</h1><p id="q"></p>
    <script>document.getElementById('q').textContent = location.search;</script></body></html>
    """#

    static let actDialogs = #"""
    <!doctype html><html><head><title>Act Dialogs</title></head><body>
    <button id="alertBtn" onclick="alert('Saved!'); window.__r = 'after-alert'">Show alert</button>
    <button id="confirmBtn" onclick="window.__r = 'confirm:' + String(confirm('Delete it?'))">Ask confirm</button>
    <button id="promptBtn" onclick="window.__r = 'prompt:' + String(prompt('Your name?', 'anon'))">Ask name</button>
    <script>window.__r = '';</script></body></html>
    """#

    static let actUpload = #"""
    <!doctype html><html><head><title>Act Upload</title></head><body>
    <label>Resume <input type="file" id="up"></label>
    <button id="byitself" onclick="document.getElementById('up').click()">Open chooser</button>
    <p id="files">none</p>
    <script>
    document.getElementById('up').addEventListener('change', (e) => {
      document.getElementById('files').textContent = Array.from(e.target.files).map((f) => f.name + ':' + f.size).join(',') || 'none';
    });
    </script></body></html>
    """#

    static let actDownload = #"""
    <!doctype html><html><head><title>Act Download</title></head><body>
    <a id="dl" href="/agent/act-file.zip" download>Get report</a></body></html>
    """#

    static let actDev = #"""
    <!doctype html><html><head><title>Act Dev</title></head><body>
    <button id="log250" onclick="for (let i = 0; i < 250; i++) console.log('entry ' + i)">Log 250</button>
    <button id="logbig" onclick="for (let i = 0; i < 150; i++) console.log('big ' + i + ' ' + 'x'.repeat(990))">Log big</button>
    <button id="warn" onclick="console.warn('careful', 42); console.error('bad', {a: 1, b: [1, 2]})">Warn and error</button>
    <button id="throw" onclick="setTimeout(() => { throw new Error('boom') }, 0)">Throw</button>
    <button id="reject" onclick="Promise.reject(new Error('nope'))">Reject</button>
    <button id="fetch" onclick="fetch('/agent/act-data.json').then((r) => r.text())">Fetch</button>
    <script>window.__log = [];</script></body></html>
    """#

    static let actScroll = #"""
    <!doctype html><html><head><title>Act Scroll</title></head><body style="margin:0">
    <h1>Top</h1>
    <div id="box" style="height:100px;overflow:auto;border:1px solid #888"><div style="height:900px">Inside the box<br><button id="inbox" style="margin-top:600px">Inside button</button></div></div>
    <div style="height:3000px"></div>
    <button id="far" onclick="window.__log.push('far')">Far button</button>
    <div style="height:600px"></div>
    <script>window.__log = [];</script></body></html>
    """#

    // MARK: Integration (frame filter, target)

    /// `/agent/int-frames` (127.0.0.1) holds an `Ads` frame from `localhost` (`/agent/int-frame`). "Poke" changes the
    /// main page and tells the frame to change its own text to SECRET-AFTER; the frame also has its own button.
    /// `/agent/int-targets` has one field of every kind `target` tells apart.
    static func registerIntegration(on server: LocalHTTPFixtureServer) {
        let secondary = server.secondaryBaseURL.absoluteString
        server.registerRoute("/agent/int-frames") { _ in
            .html("""
            <!doctype html><html><head><title>Int Frames</title></head><body>
            <button id="poke" onclick="document.getElementById('m').textContent='Main changed'; document.getElementById('f').contentWindow.postMessage('go','*')">Poke</button>
            <p id="m">Main stays</p>
            <iframe id="f" title="Ads" src="\(secondary)/agent/int-frame" width="400" height="140"></iframe>
            </body></html>
            """)
        }
        server.registerRoute("/agent/int-frame") { _ in
            .html("""
            <!doctype html><html><head><title>Int Frame</title></head><body>
            <p>Frame secret one</p>
            <button id="b" onclick="document.getElementById('s').textContent='SECRET-AFTER'">Frame button</button>
            <p id="s">calm</p>
            <script>addEventListener('message', () => { document.getElementById('s').textContent = 'SECRET-AFTER'; });</script>
            </body></html>
            """)
        }
        server.registerRoute("/agent/int-targets") { _ in .html(targets) }
    }

    static let targets = #"""
    <!doctype html><html><head><title>Int Targets</title></head><body>
    <label>Username <input name="user"></label>
    <label>Password <input type="password" name="pw"></label>
    <label>Revealed <input type="password" id="reveal"></label>
    <label>Card number <input name="cardnumber"></label>
    <label>Secure thing <input autocomplete="cc-csc"></label>
    <label>CVV <input></label>
    <label>Expiry <input placeholder="MM/YY"></label>
    <label>Sms <input autocomplete="one-time-code"></label>
    <label>Enter your 2FA code <input></label>
    <label>Notes <textarea></textarea></label>
    <div role="textbox" contenteditable="true" aria-label="Rich editor">edit me</div>
    <label><input type="checkbox"> Agree</label>
    <button id="go">Go ahead</button> <a href="/agent/forms">Plain link</a>
    <script>setTimeout(() => { document.getElementById('reveal').type = 'text'; }, 0);</script>
    </body></html>
    """#
}
