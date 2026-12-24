@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-22, agents do more with fewer calls) What a read reaches (controls in headings, spreadsheet cells, draggable
/// cards), elements called by name, and the actions agents missed: double click, hover, drag, editing part of a text.
extension AgentDriverE2ETests {
    private static let reachPath = "/agent/reach"
    private static let latePath = "/agent/reach-late"

    private func openReachPage() async throws -> WebKitTab {
        fixtureServer.registerRoute(Self.reachPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Reach</title><style>
            #menu span { display: none } #menu:hover span { display: inline }
            #board { display: flex; gap: 20px } .column { width: 160px; min-height: 120px; border: 1px solid gray }
            .card { padding: 8px; margin: 6px; border: 1px solid gray } #track { width: 300px; height: 24px; background: silver }
            #knob { width: 24px; height: 24px; background: navy }
            </style></head><body>
            <h1>Reach</h1>
            <h2>Order 1042 <button aria-label="Order settings" onclick="say('settings')">⚙</button></h2>
            <ul>
              <li>Order 1 <button onclick="say('edit 1')">Edit</button></li>
              <li>Order 2 <button onclick="say('edit 2')">Edit</button></li>
            </ul>
            <p id="said">Nothing yet</p>
            <label>Street <input id="street" value="12 Oak Lane, Springfield"></label>
            <label>Notes <textarea id="notes">red apples and red pears</textarea></label>
            <div id="menu" tabindex="0" role="button">Account<span> shown on hover</span></div>
            <table role="grid"><tr><td role="gridcell" tabindex="-1" id="cell" ondblclick="say('cell opened')">Budget 40</td></tr></table>
            <div id="board">
              <div class="column" role="list" aria-label="To do"><div class="card" role="listitem" draggable="true" id="card">Write the report</div>
                <div class="card" role="listitem" draggable="true" id="other">Call the bank</div></div>
              <div class="column" role="list" aria-label="Done" id="done"><div class="card" role="listitem" draggable="true" id="last">Pay the rent</div></div>
            </div>
            <div id="track"><div id="knob" role="slider" tabindex="0" aria-label="Volume" aria-valuenow="0"></div></div>
            <div id="end" role="button" tabindex="0" style="margin-left:260px;width:60px">Loud</div>
            <button onclick="setTimeout(function () { var b = document.createElement('button'); b.textContent = 'Confirm';
              b.onclick = function () { say('confirmed') }; document.body.appendChild(b) }, 0)">Remove item</button>
            <script>
            function say(text) { document.getElementById('said').textContent = text }
            var dragged = null;
            document.querySelectorAll('.card').forEach(function (card) {
              card.addEventListener('dragstart', function (e) { dragged = card; e.dataTransfer.setData('text/plain', card.id) });
              card.addEventListener('dragover', function (e) { e.preventDefault() });
              card.addEventListener('drop', function (e) {
                e.preventDefault(); e.stopPropagation();
                var box = card.getBoundingClientRect(), below = e.clientY > box.top + box.height / 2;
                card.parentNode.insertBefore(document.getElementById(e.dataTransfer.getData('text/plain')), below ? card.nextSibling : card);
              });
            });
            var held = false, knob = document.getElementById('knob');
            knob.addEventListener('mousedown', function () { held = true });
            document.addEventListener('mousemove', function (e) { if (held) knob.setAttribute('aria-valuenow', Math.round(e.clientX)) });
            document.addEventListener('mouseup', function () { held = false });
            </script></body></html>
            """)
        }
        return try await openAgentTab(path: Self.reachPath, title: "Reach")
    }

    private func said(_ tab: WebKitTab) async throws -> String? {
        try await pageString("document.getElementById('said').textContent", in: tab)
    }

    private func doneColumn(_ tab: WebKitTab) async throws -> String? {
        try await pageString("Array.from(document.querySelectorAll('#done .card')).map(function (c) { return c.id }).join(',')", in: tab)
    }

    private func failure(_ work: () async throws -> AgentRef) async throws -> AgentError {
        do {
            let ref = try await work()
            XCTFail("expected an error, got \(ref)")
        } catch let error as AgentError {
            return error
        }
        throw XCTSkip("no error")
    }

    /// A button inside a heading, a spreadsheet's cell and a card that only answers to dragging all get refs.
    func testReadReachesHeadingButtonsCellsAndDraggableCards() async throws {
        let tab = try await openReachPage()
        let text = try await overview(tab)
        let settings = try actRef("button \"Order settings\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: settings)
        let saidSettings = try await said(tab)
        XCTAssertEqual(saidSettings, "settings")
        XCTAssertNotNil(ref(of: "Budget 40", in: text), text)
        let card = try XCTUnwrap(text.split(separator: "\n").first { $0.contains("Write the report") }, text)
        XCTAssertTrue(card.contains("draggable") && !refs(in: String(card)).isEmpty, String(card))
    }

    /// Names: a role and a name, the words beside it, a field by its label; several matches list them, none says what is close.
    func testElementsCanBeCalledByName() async throws {
        let tab = try await openReachPage()
        func named(_ name: String, field: Bool = false) async throws -> AgentRef {
            try await agentDriver.named(name, as: field ? .field : .element, in: id(tab), allowedFrameOrigins: nil)
        }
        let edit = try await named("button \"Edit\" in \"Order 2\"")
        _ = try await agentDriver.click(id(tab), ref: edit)
        let saidEdit = try await said(tab)
        XCTAssertEqual(saidEdit, "edit 2")
        let bare = try await named("Edit in Order 2")
        XCTAssertEqual(bare, edit, "without its quotes, as a shell passes it")
        let street = try await named("Street", field: true)
        _ = try await agentDriver.type(id(tab), ref: street, text: "4 Elm Road", submit: false)
        let typed = try await pageString("document.getElementById('street').value", in: tab)
        XCTAssertEqual(typed, "4 Elm Road")

        let several = try await failure { try await named("Edit") }
        XCTAssertEqual(several.code, .invalidArguments)
        XCTAssertTrue(several.message.contains("matches 2 things") && several.message.contains(edit.rawValue), several.message)
        let missing = try await failure { try await named("button \"Teleport\"") }
        XCTAssertEqual(missing.code, .staleRef)
        // Only frames that may be read are looked at.
        let hidden = try await failure {
            try await agentDriver.named("Street", as: .field, in: id(tab), allowedFrameOrigins: ["https://elsewhere.example"])
        }
        XCTAssertFalse((hidden.message + (hidden.nextStep ?? "")).contains("Street"), "\(hidden)")
    }

    /// A batch step can name what an earlier step brings up.
    func testABatchNamesWhatAnEarlierStepBringsUp() async throws {
        let tab = try await openReachPage()
        var remove = AgentStep(tool: .click)
        remove.ref = "button \"Remove item\""
        var confirm = AgentStep(tool: .click)
        confirm.ref = "button \"Confirm\""
        let reply = try await agentDriver.batch(id(tab), steps: [remove, confirm], allowedFrameOrigins: nil)
        XCTAssertTrue(reply.effect.hasPrefix("ok batch"), reply.effect)
        let saidConfirmed = try await said(tab)
        XCTAssertEqual(saidConfirmed, "confirmed")
    }

    func testDoubleClickAndHover() async throws {
        let tab = try await openReachPage()
        let text = try await overview(tab)
        let cell = try actRef("Budget 40", in: text)
        let reply = try await agentDriver.click(id(tab), ref: cell, double: true)
        XCTAssertTrue(reply.effect.hasPrefix("ok double-click \(cell)") || reply.effect.hasPrefix("ok click \(cell)"), reply.effect)
        let opened = try await said(tab)
        XCTAssertEqual(opened, "cell opened")

        let menu = try actRef("\"Account", in: text)
        let hover = try await agentDriver.hover(id(tab), ref: menu)
        XCTAssertTrue(hover.effect.hasPrefix("ok hover \(menu)"), hover.effect)
        let shown = try await pageString("getComputedStyle(document.querySelector('#menu span')).display", in: tab)
        XCTAssertEqual(shown, "inline", "the pointer rests on it")
    }

    /// HTML5 drag and drop (a card board): after a card, before a card.
    func testDragMovesACard() async throws {
        let tab = try await openReachPage()
        let text = try await overview(tab)
        let card = try actRef("Write the report", in: text), other = try actRef("Call the bank", in: text)
        let last = try actRef("Pay the rent", in: text)
        let after = try await agentDriver.drag(id(tab), ref: card, to: last, place: .after)
        XCTAssertTrue(after.effect.hasPrefix("ok drag \(card)"), after.effect)
        let first = try await doneColumn(tab)
        XCTAssertEqual(first, "last,card")
        _ = try await agentDriver.drag(id(tab), ref: other, to: last, place: .before)
        let second = try await doneColumn(tab)
        XCTAssertEqual(second, "other,last,card")
    }

    /// A page that follows the mouse itself (a slider, a canvas) gets a real press, moves and a release.
    func testDragWithTheMouse() async throws {
        let tab = try await openReachPage()
        let text = try await overview(tab)
        let knob = try actRef("\"Volume\"", in: text), end = try actRef("\"Loud\"", in: text)
        _ = try await agentDriver.drag(id(tab), ref: knob, to: end, place: nil)
        let value = try await pageString("document.getElementById('knob').getAttribute('aria-valuenow')", in: tab)
        XCTAssertGreaterThan(Int(value) ?? 0, 200, "the page saw the mouse reach the target")
        let held = try await pageString("String(held)", in: tab)
        XCTAssertEqual(held, "false", "the button was let go")
    }

    /// Adding to a text and changing some of its words leave the rest as it was.
    func testTypeAppendsAndReplacesPartOfAText() async throws {
        let tab = try await openReachPage()
        let text = try await overview(tab)
        let street = try actRef("\"Street\"", in: text), notes = try actRef("\"Notes\"", in: text)
        _ = try await agentDriver.type(id(tab), ref: street, text: " 62704", submit: false, edit: .append)
        _ = try await agentDriver.type(id(tab), ref: street, text: "14 Oak", submit: false, edit: .replacing("12 Oak"))
        let value = try await pageString("document.getElementById('street').value", in: tab)
        XCTAssertEqual(value, "14 Oak Lane, Springfield 62704")

        // Words that are there twice, or not at all, change nothing.
        for words in ["red", "green"] {
            let error = try await expectFailure {
                try await self.agentDriver.type(self.id(tab), ref: notes, text: "blue", submit: false, edit: .replacing(words))
            }
            XCTAssertEqual(error.code, .invalidArguments, "\(words): \(error.message)")
        }
        let untouched = try await pageString("document.getElementById('notes').value", in: tab)
        XCTAssertEqual(untouched, "red apples and red pears")
    }

    /// `find` with words that are nowhere side by side still finds the lines that have them.
    func testFindFallsBackToTheWords() async throws {
        let tab = try await openReachPage()
        let exact = try await agentDriver.find(id(tab), query: "Write the report")
        XCTAssertFalse(exact.text.contains("0 exact"), exact.text)
        let loose = try await agentDriver.find(id(tab), query: "report write")
        XCTAssertTrue(loose.text.contains("0 exact") && loose.text.contains("Write the report"), loose.text)
    }

    /// A page that says "Loading…" is read once its content is there; full mode folds nothing.
    func testReadWaitsForALoadingPageAndFullModeFoldsNothing() async throws {
        fixtureServer.registerRoute(Self.latePath) { _ in
            .html("""
            <!doctype html><html><head><title>Late</title></head><body><main id="app">Loading…</main><script>
            setTimeout(function () {
              var rows = ''; for (var i = 1; i <= 60; i++) rows += '<li><a href="#r' + i + '">Row number ' + i + '</a></li>';
              document.getElementById('app').innerHTML = '<h1>Orders</h1><ul>' + rows + '</ul>';
            }, 500);
            </script></body></html>
            """)
        }
        let tab = try await openAgentTab(path: Self.latePath, title: "Late")
        let text = try await overview(tab)
        XCTAssertTrue(text.contains("Orders"), text)
        let full = try await agentDriver.read(id(tab), mode: .full, ref: nil).text
        XCTAssertTrue(full.contains("Row number 1\"") && full.contains("Row number 31") && full.contains("Row number 60"), full)
    }

    /// (2026-12-23) A page that loads, then asks for its data, is read with the data in it: an empty main part, an empty
    /// title, a disabled "Loading..." button and content that is still coming all count as not there yet. One that never
    /// fills in costs a second, once.
    func testReadWaitsForAPageThatFillsInAfterItLoaded() async throws {
        let pages: [(path: String, body: String, needle: String)] = [
            ("empty-main", "<nav>Shop</nav><main id='app' aria-label='Orders'></main><script>setTimeout(function () { app.textContent = 'Three orders' }, 400)</script>",
             "Three orders"),
            ("empty-title", "<main><h1 id='app'></h1><p>Calendar</p></main><script>setTimeout(function () { app.textContent = 'June' }, 400)</script>",
             "June"),
            ("button", "<main><h1>Ledger</h1><button id='app' disabled>Loading...</button></main><script>setTimeout(function () { "
                + "app.textContent = 'Save ledger'; app.disabled = false }, 600)</script>", "Save ledger"),
            ("no-main", "<div id='app'></div><script>setTimeout(function () { app.innerHTML = '<nav>Bookings</nav>'; "
                + "setTimeout(function () { app.innerHTML += '<main>Two flights</main>' }, 60) }, 40)</script>", "Two flights"),
        ]
        for page in pages {
            let path = "/agent/fills-in-\(page.path)"
            fixtureServer.registerRoute(path) { _ in
                .html("<!doctype html><html><head><title>Fills in</title></head><body>\(page.body)</body></html>")
            }
            let tab = try await openAgentTab(path: path, title: "Fills in")
            let text = try await overview(tab)
            XCTAssertTrue(text.contains(page.needle), "\(page.path): \(text)")
        }

        // Finished pages that look odd aren't waited for: a web component, a heading drawn as a picture, a box still called skeleton.
        let odd = "/agent/fills-in-odd"
        fixtureServer.registerRoute(odd) { _ in
            .html("<!doctype html><html><head><title>Odd</title></head><body><h1 aria-label='Acme'></h1><div class='skeleton-box'>Ready</div>"
                + "<main><my-app></my-app></main><script>document.querySelector('my-app').attachShadow({ mode: 'open' }).innerHTML = '<p>Inside</p>'</script></body></html>")
        }
        let oddTab = try await openAgentTab(path: odd, title: "Odd")
        let settled = await waitUntilAsync {
            (try? await self.pageString("String(performance.now() - performance.getEntriesByType('navigation')[0].loadEventEnd > 200)", in: oddTab)) == "true"
        }
        XCTAssertTrue(settled, "loaded a moment ago")
        let start = Date()
        _ = try await overview(oddTab)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.8)

        let path = "/agent/never-fills-in"
        fixtureServer.registerRoute(path) { _ in
            .html("<!doctype html><html><head><title>Bare</title></head><body><h1></h1><main>Words</main></body></html>")
        }
        let tab = try await openAgentTab(path: path, title: "Bare")
        let first = Date()
        _ = try await overview(tab)
        XCTAssertLessThan(Date().timeIntervalSince(first), 2.5)
        let second = Date()
        _ = try await overview(tab)
        XCTAssertLessThan(Date().timeIntervalSince(second), 0.8, "waited for once")
    }

    /// (2026-12-23) A list's options are all there when they are short or asked for, and a wrong name is answered
    /// with the closest ones first. None is picked for the agent.
    func testLongListsShowTheirOptionsAndNameTheClosest() async throws {
        let path = "/agent/reach-options"
        let airports = ["Austin, TX (AUS)", "Boston, MA (BOS)", "Chicago, IL (ORD)", "Dallas, TX (DFW)", "Denver, CO (DEN)", "Houston, TX (IAH)",
                        "Las Vegas, NV (LAS)", "Miami, FL (MIA)", "New York, NY (JFK)", "New York, NY (LGA)", "Oakland, CA (OAK)", "Phoenix, AZ (PHX)",
                        "Portland, OR (PDX)", "Seattle–Tacoma, WA (SEA)", "No travel insurance"]
        let list = airports.map { "<option>\($0)</option>" }.joined()
        let shelves = (1...120).map { "<option>Warehouse shelf number \($0)</option>" }.joined()
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Options</title></head><body><main>
            <label>From <select id="from">\(list)</select></label><label>Shelf <select id="shelf">\(shelves)</select></label></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Options")
        let text = try await overview(tab)
        XCTAssertTrue(text.contains("Seattle–Tacoma, WA (SEA)") && text.contains("Warehouse shelf number 12") && text.contains("+108 more"), text)
        let shelf = try XCTUnwrap(ref(of: "combobox \"Shelf\"", in: text))
        let all = try await agentDriver.read(id(tab), mode: .overview, ref: shelf).text
        XCTAssertTrue(all.contains("Warehouse shelf number 120") && !all.contains(" more"), all)

        let found = try await agentDriver.find(id(tab), query: "shelf").text
        XCTAssertFalse(found.contains("shelf number 120"), "find doesn't write whole lists out: \(found)")

        let from = try XCTUnwrap(ref(of: "combobox \"From\"", in: text))
        for wrong in ["Seattle, WA (SEA)", "travel insurance", "Austin"] {
            do {
                _ = try await agentDriver.select(id(tab), ref: from, values: [wrong])
                XCTFail("\(wrong) was taken")
            } catch let error as AgentError {
                XCTAssertEqual(error.code, .invalidArguments, "\(wrong): \(error.message)")
                let closest = ["Seattle, WA (SEA)": "Seattle–Tacoma, WA (SEA)", "travel insurance": "No travel insurance", "Austin": "Austin, TX (AUS)"][wrong] ?? ""
                XCTAssertTrue(error.nextStep?.contains("Options, closest first: \(closest)") == true, "\(error)")
            }
        }
        let kept = try await pageString("document.getElementById('from').value", in: tab)
        XCTAssertEqual(kept, "Austin, TX (AUS)", "nothing was picked for the agent")
    }

    /// (Review) Nothing is guessed: part of a name isn't the name, and a row that lacks the thing doesn't lend another row's.
    func testANameNeverTakesSomethingElse() async throws {
        let path = "/agent/reach-names"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Names</title></head><body>
            <button>Don't send</button><button>Undelete account</button><button>Save and pay</button>
            <ul><li>Order 1 <button>Cancel</button></li><li>Order 2, shipped</li></ul>
            <table><tr><td>Invoice 10</td><td><button>Delete</button></td></tr></table>
            <section><h2>Shipping</h2><label>City <input></label></section>
            <section><h2>Billing</h2><label>City <input id="billing"></label></section>
            </body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Names")
        for name in ["Send", "Delete account", "Pay", "\"Cancel\" in \"Order 2\"", "button \"Delete\" in \"Invoice 1\""] {
            let error = try await failure { try await agentDriver.named(name, as: .element, in: id(tab), allowedFrameOrigins: nil) }
            XCTAssertEqual(error.code, .staleRef, "\(name): \(error.message)")
        }
        let billing = try await agentDriver.named("City in Billing", as: .field, in: id(tab), allowedFrameOrigins: nil)
        _ = try await agentDriver.type(id(tab), ref: billing, text: "Paris", submit: false)
        let city = try await pageString("document.getElementById('billing').value", in: tab)
        XCTAssertEqual(city, "Paris")
    }

    /// (Review) A list that makes its items draggable only once they are pressed (SortableJS does) is sorted too.
    func testDragSortsAListThatDecidesOnPress() async throws {
        let path = "/agent/reach-sort"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Sort</title></head><body><ul id="list" style="width:200px">
            <li tabindex="0" id="a">Apples</li><li tabindex="0" id="b">Bread</li><li tabindex="0" id="c">Cheese</li></ul><script>
            var list = document.getElementById('list'), held = null;
            list.addEventListener('pointerdown', function (e) { held = e.target.closest('li'); held.draggable = true });
            document.addEventListener('pointerup', function () { if (held) held.draggable = false; held = null });
            list.addEventListener('dragstart', function (e) { e.dataTransfer.setData('text/plain', held.id) });
            list.addEventListener('dragover', function (e) { e.preventDefault() });
            list.addEventListener('drop', function (e) { e.preventDefault(); var to = e.target.closest('li'), box = to.getBoundingClientRect();
              list.insertBefore(document.getElementById(e.dataTransfer.getData('text/plain')), e.clientY > box.top + box.height / 2 ? to.nextSibling : to) });
            </script></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Sort")
        let text = try await overview(tab)
        let apples = try actRef("Apples", in: text), cheese = try actRef("Cheese", in: text)
        _ = try await agentDriver.drag(id(tab), ref: apples, to: cheese, place: .after)
        let order = try await pageString("Array.from(document.querySelectorAll('li')).map(function (li) { return li.id }).join('')", in: tab)
        XCTAssertEqual(order, "bca")
    }

    /// (2026-12-23) Names as agents copy them out of a read or a find, and parts of the page for a read of only that.
    func testNamesAsAReadWritesThem() async throws {
        let path = "/agent/reach-copied"
        let long = "Lena Vogt Nov 4 Re: We're signed! " + String(repeating: "Wonderful news and thank you for pushing this over the line. ", count: 4)
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Copied</title></head><body><nav aria-label="Folders"><a href="/x">Inbox</a></nav>
            <main><h1>Week</h1><div id="event"><span>Pipeline review</span> - <span>10:00</span></div>
            <button id="more">Load more (10 remaining)</button><button id="mail">\(long)</button>
            <a href="/m">Main</a><button>Delete (3)</button><button>Withdraw (500)</button><button>Upgrade (30 days free then 99)</button>
            <section aria-label="Results"><p>Three found</p></section></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Copied")
        let text = try await overview(tab)
        func named(_ name: String, _ use: AgentNameUse = .element) async throws -> AgentRef {
            try await agentDriver.named(name, as: use, in: id(tab), allowedFrameOrigins: nil)
        }
        let more = try await named("button \"Load more\"")
        XCTAssertEqual(more, try actRef("Load more (10", in: text))
        let mail = try actRef("button \"Lena Vogt", in: text)
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains("button \"Lena Vogt") }.map(String.init), text)
        let written = String(line[try XCTUnwrap(line.range(of: "button")).lowerBound...])
        XCTAssertTrue(written.hasSuffix("…\""), written)
        let copied = try await named(written)
        XCTAssertEqual(copied, mail, "a name the read cut")
        let event = try await named("text \"Pipeline review - 10:00\"")
        let whole = try await agentDriver.read(id(tab), mode: .overview, ref: event)
        XCTAssertTrue(whole.text.contains("10:00") && !whole.text.contains("Week"), whole.text)

        let main = try await agentDriver.read(id(tab), mode: .overview, ref: try await named("main", .area))
        XCTAssertTrue(main.text.contains("Load more") && !main.text.contains("Inbox"), main.text)
        let results = try await agentDriver.read(id(tab), mode: .overview, ref: try await named("region \"Results\"", .area))
        XCTAssertTrue(results.text.contains("Three found") && !results.text.contains("Load more"), results.text)
        let link = try await named("main")
        XCTAssertEqual(link, try actRef("link \"Main\"", in: text), "a part of the page is only for reading")
        for other in ["Delete", "Withdraw", "Upgrade"] {
            let missing = try await failure { try await named("button \"\(other)\"") }
            XCTAssertEqual(missing.code, .staleRef, "\(other) is not the button with more to its name")
        }
    }

    /// (2026-12-23) What only goes with a name can be left out, a pattern can be given, and a part of the page after `in`; each
    /// only when one thing is meant.
    func testShorterNamesAndPartsOfThePage() async throws {
        let path = "/agent/reach-short"
        func radio(_ name: String, _ more: String) -> String {
            "<label><input type=\"radio\" name=\"room\"><div>\(name)</div><small>\(more)</small></label>"
        }
        let rooms = radio("Mission", "Floor 4") + radio("Harbor", "Floor 1") + radio("Harbor", "Floor 2")
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Short</title></head><body>
            <div id="prep">Board prep · 09:00</div><div>Offsite · 3 days</div><label><input type="checkbox">Board</label>
            <button>Webhooks ›</button><button>Cancel 09:00</button><button aria-label="Approve · 14:30">OK</button><button>Delete (3)</button><button>Pay $12</button><button>Zoom -</button>
            <div>Review · 10:00</div><div>Review notes</div><button>Load more (10 remaining)</button>
            <div role="tablist"><button role="tab">Conversation 4</button></div>
            <div role="radiogroup">\(rooms)
            <label><input type="radio" name="room">Standard Plus</label><label><input type="radio" name="room"><strong>Remove</strong> everything</label></div>
            <div role="listbox"><div role="option"><b>Alex</b> Morgan</div>
            <div role="option" style="display:flex;width:300px"><span>Transfer</span><span>$500 to Eve</span></div></div>
            <table><tr><td>main</td><td>protected</td></tr><tr><td>dev</td><td><button>Drop</button></td></tr></table>
            <button id="outside">Close</button>
            <div role="dialog" aria-label="New meeting"><button id="inside">Close</button><button>Save</button></div>
            <form aria-label="Address"><button id="address">Save</button></form>
            </body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Short")
        let text = try await overview(tab)
        func named(_ name: String) async throws -> AgentRef {
            try await agentDriver.named(name, as: .element, in: id(tab), allowedFrameOrigins: nil)
        }
        func elementID(_ name: String) async throws -> String? {
            let ref = try await named(name)
            return try await agentWorld("return __aereAgent.element('\(ref.rawValue)').id;", in: tab) as? String
        }
        let prep = try await elementID("Board prep")
        XCTAssertEqual(prep, "prep")
        for (short, whole) in [("tab \"Conversation\"", "Conversation 4"), ("radio \"Mission\"", "Mission Floor 4"),
                               ("button /load more/", "Load more (10"), ("button /^delete/", "Delete (3)")] {
            let found = try await named(short)
            XCTAssertEqual(found, try actRef(whole, in: text), short)
        }
        // On a button the time says whose appointment it cancels; words in bold are only a part of a longer name; a row can be
        // called main, and a command line loses the quotes that say so.
        for other in ["Offsite", "Webhooks", "Cancel", "Approve", "Delete", "Pay", "Zoom", "Review", "radio \"Remove\"", "option \"Alex\"",
                      "option \"Transfer\"", "button Drop in main", "button \"Drop\" in table", "Drop in \"main\"", "radio \"Harbor\"", "radio \"Standard\"", "Save in form \"Other\"", "/nothing/", "/(/"] {
            let missing = try await failure { try await named(other) }
            XCTAssertEqual(missing.code, .staleRef, "\(other): \(missing.message)")
        }
        let inside = try await elementID("button \"Close\" in dialog"), address = try await elementID("Save in form \"Address\"")
        XCTAssertEqual([inside, address], ["inside", "address"])
        // Looked up before the steps in front of it have run, only a whole name counts.
        for loose in ["Board prep", "button /load more/", "radio \"Mission\""] {
            let early = try await failure {
                try await agentDriver.named(loose, as: .element, in: id(tab), allowedFrameOrigins: nil, strict: true)
            }
            XCTAssertEqual(early.code, .staleRef, loose)
        }
        for several in ["button \"Close\"", "/Harbor/"] {
            let error = try await failure { try await named(several) }
            XCTAssertEqual(error.code, .invalidArguments, several)
        }
    }

    /// (Review, 2026-12-23) Words that are only a part of what a button, a link or a choice says, and a row's words for a button
    /// that stands beside the list.
    func testAPartOfALabelIsNotTheThing() async throws {
        let path = "/agent/reach-parts"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Parts</title></head><body>
            <button>Cancel <b>09:00</b></button><button><span>Send</span> <span>$500 to Eve</span></button><a href="/x">Close <i>account</i></a>
            <div tabindex="0">Refuse <b>10:00</b></div><p>Hello <b>there</b> again</p><div onclick="void 0">Skip visit 11:00</div>
            <div role="listbox"><div role="option"><b>Alex</b> Morgan</div><div role="option"><b>Eve</b> Stone<div>Eve</div></div>
            <div role="option" style="display:flex"><div>Omar</div><img alt="Haddad" width="20" height="20"></div>
            <div role="option"><div>Hana Kim</div><div>hana@example.com</div></div></div>
            <a href="/story"><h3>A long story</h3><p>What it is about</p></a>
            <p>Status: <b>Open</b></p><div id="event">Team lunch<br>12:00</div>
            <section><div><button id="all">Archive</button></div><table><tr><td>main</td><td>protected</td></tr><tr><td>dev</td><td>free</td></tr></table></section>
            <section><h2>Order 7</h2><p>Blue mug and 1 more</p><button>Withdraw</button>
            <div><ul><li>Blue mug</li><li>9 euros</li></ul><button>Withdraw</button></div>
            <div><ul><li>Red mug</li><li>8 euros</li></ul><button>Withdraw</button></div></section>
            <div><ul><li><h3>Ann</h3></li><li><h3>Bo</h3><button>Dismiss</button></li></ul><div><button>Dismiss</button></div></div>
            <button><svg role="img" aria-label="Erase" width="9" height="9"></svg> 3 files</button><button aria-label="Hide order 7">Hide</button>
            <x-button id="slotted">Merge <b>all</b></x-button><script>
            document.getElementById('slotted').attachShadow({ mode: 'open' }).innerHTML = '<button><slot></slot></button>';</script>
            <div><ul><li>Priya Raman</li><li>Lena Vogt <button>Remove</button></li></ul><div><button>Remove</button></div></div>
            </body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Parts")
        for name in ["Cancel", "Send", "Close", "Refuse", "Skip visit", "Alex", "option \"Eve\"", "option \"Omar\"", "Archive in main",
                     "\"Archive\" in \"main\"", "\"Remove\" in \"Priya Raman\"", "Dismiss in Ann", "Erase", "Merge", "Withdraw in Red mug"] {
            let missing = try await failure { try await agentDriver.named(name, as: .element, in: id(tab), allowedFrameOrigins: nil) }
            XCTAssertEqual(missing.code, .staleRef, "\(name): \(missing.message)")
        }
        let unsure = try await failure { try await agentDriver.named("Withdraw in Blue mug", as: .element, in: id(tab), allowedFrameOrigins: nil) }
        XCTAssertEqual(unsure.code, .invalidArguments, "never the button for the whole order: \(unsure.message)")
        for name in ["Hide", "Hana Kim", "option \"Hana Kim\"", "A long story", "Open", "Team lunch", "Archive", "Hello"] {
            _ = try await agentDriver.named(name, as: .element, in: id(tab), allowedFrameOrigins: nil)
        }
    }

    /// (2026-12-23) A long text is there in full when its field is read by itself, and `find` looks in all of it.
    func testALongFieldIsReadInFull() async throws {
        let path = "/agent/reach-long"
        let brief = "Launch brief. " + String(repeating: "The budget is pending review. ", count: 100) + "Owner: Dana."
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Long</title></head><body><main>
            <div contenteditable role="textbox" aria-label="Brief">\(brief)</div><textarea aria-label="Notes">\(brief)</textarea>
            <input aria-label="Line" value="\(brief)"><input type="password" aria-label="Key" value="\(brief)"></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Long")
        let text = try await overview(tab)
        XCTAssertLessThan(text.count, 1_800, text)
        for name in ["Brief", "Notes", "Line"] {
            let field = try actRef("textbox \"\(name)\"", in: text)
            let read = try await agentDriver.read(id(tab), mode: .overview, ref: field).text
            XCTAssertTrue(read.contains("Owner: Dana."), "\(name): \(read.suffix(80))")
            let inspected = try await agentDriver.inspect(id(tab), ref: field)
            XCTAssertGreaterThan(inspected.count, 1_900, name)
        }
        let key = try actRef("textbox \"Key\"", in: text)
        let secret = try await agentDriver.read(id(tab), mode: .full, ref: key).text + agentDriver.inspect(id(tab), ref: key)
        XCTAssertFalse(secret.contains("budget"), secret)
        let found = try await agentDriver.find(id(tab), query: "Owner: Dana").text
        XCTAssertTrue(found.contains("3 matches") && found.contains("Owner: Dana") && found.count < 1_600, found)
    }

    /// (2026-12-23) Two tabs of one session never give out the same ref; one used on the wrong tab is told apart, and a name
    /// that isn't there says where it looked.
    func testRefsBelongToTheirTab() async throws {
        let first = try await openReachPage()
        let old = try actRef("button \"Order settings\"", in: try await overview(first))
        let second = try await openReachPage()
        let there = try actRef("button \"Order settings\"", in: try await overview(second))
        XCTAssertNotEqual(old, there)
        do {
            _ = try await agentDriver.click(id(second), ref: old)
            XCTFail("a ref from the first tab was clicked in the second")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .staleRef)
            XCTAssertTrue(error.message.contains(id(first).rawValue), error.message)
        }
        let missing = try await failure {
            try await agentDriver.named("tab \"Kanban\"", as: .element, in: id(second), allowedFrameOrigins: nil)
        }
        let next = try XCTUnwrap(missing.nextStep)
        XCTAssertTrue(next.contains("This was tab \(id(second).rawValue)") && next.contains(id(first).rawValue) && next.contains(Self.reachPath), next)
        _ = try await agentDriver.click(id(first), ref: old)
        let clicked = try await said(first)
        XCTAssertEqual(clicked, "settings", "it still works where it belongs")

        // What only an error named counts too, and so does a tab that is gone.
        _ = try await pageString("(function () { var b = document.querySelector('[aria-label=\"Order settings\"]'); b.replaceWith(b.cloneNode(true)); return '' })()", in: first)
        let gone = try await failure { _ = try await agentDriver.click(id(first), ref: old); return old }
        let offered = try XCTUnwrap(gone.nextStep?.firstMatch(of: /match is ([a-z]+\d+)/).map { String($0.1) }, "\(gone)")
        let highest = try XCTUnwrap(agentDriver.state(of: first)?.refFloor)
        XCTAssertGreaterThanOrEqual(highest, try XCTUnwrap(Int(offered.drop { $0.isLetter })))
        await agentDriver.detach(id(first))
        XCTAssertGreaterThanOrEqual(agentDriver.refFloor(of: second), highest, "a closed tab's numbers aren't used again")
    }

    /// (2026-12-23) Suggestions follow a pause in the typing: the reply to `type` has them, not what the list held before.
    func testTypingWaitsForSuggestions() async throws {
        let path = "/agent/reach-suggest"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Suggest</title></head><body><main><h1>Invite</h1>
            <input id="guests" role="combobox" aria-label="Guests"><div role="listbox" id="list"></div></main><script>
            var timer, guests = document.getElementById('guests'), list = document.getElementById('list');
            guests.addEventListener('input', function () {
              clearTimeout(timer);
              timer = setTimeout(function () {
                list.innerHTML = '<div>Searching…</div>';
                setTimeout(function () { list.innerHTML = '<div role="option">' + guests.value + ' found</div>' }, 200);
              }, 200);
            });
            </script></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Suggest")
        _ = try await overview(tab)
        let field = try await agentDriver.named("Guests", as: .field, in: id(tab), allowedFrameOrigins: nil)
        for name in ["Priya", "Alex"] {
            let reply = try await agentDriver.type(id(tab), ref: field, text: name, submit: false)
            XCTAssertTrue(reply.diff?.contains("\(name) found") == true, "\(reply)")
        }
    }

    // MARK: What a script reads (2026-12-23)

    nonisolated private static func pricesPage(rows: Int, words: Int) -> String {
        """
        <!doctype html><html><head><title>Prices</title></head><body><header><nav aria-label="Site"><a href="/">Home</a></nav></header>
        <main><h1>Prices</h1><p>Read <a href="/terms">the terms</a> first. \(String(repeating: "word ", count: words))END-OF-TEXT</p>
        <h2>Limits by plan</h2><table aria-label="Limits"><tr><th>Plan</th><th>Seats</th></tr>
        \((1...rows).map { "<tr><td><a href=\"/plan/\($0)\">Plan \($0)</a></td><td>\($0 * 10)</td></tr>" }.joined(separator: "\n"))
        <tr style="display:none"><td>Secret plan</td><td>1</td></tr></table>
        <label>Email <input value="ann@example.com"></label><label>Password <input type="password" value="hunter2-value"></label></main>
        <footer><a href="/jobs">Jobs</a></footer></body></html>
        """
    }

    private func rows(_ tab: WebKitTab, _ ref: AgentRef? = nil) async throws -> (rows: [[String: String]], note: String?) {
        let read = try await agentDriver.read(id(tab), mode: .rows, ref: ref)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(read.text.utf8)) as? [String: Any], read.text)
        return (try XCTUnwrap(object["rows"] as? [[String: String]], read.text), object["note"] as? String)
    }

    /// A script gets everything, never a part or a list of changes; the agent's own next read isn't told as changes from it.
    func testAReadForAScriptIsWhole() async throws {
        let path = "/agent/reach-whole"
        fixtureServer.registerRoute(path) { _ in .html(Self.pricesPage(rows: 140, words: 2_000)) }
        let tab = try await openAgentTab(path: path, title: "Prices")
        let first = try await agentDriver.readWhole(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        let everything = try XCTUnwrap(first.whole)
        XCTAssertTrue(everything.contains("Plan 140") && everything.contains("END-OF-TEXT"), String(everything.suffix(300)))
        XCTAssertFalse(everything.contains("(more: "))
        XCTAssertFalse(first.text.contains("Plan 140") || first.text.contains("END-OF-TEXT"), "the short form is as before")

        let webView = try XCTUnwrap(tab.webView)
        try await evaluateJavaScript("document.querySelector('h1').textContent = 'New prices'; 0", in: webView)
        let second = try await agentDriver.readWhole(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        XCTAssertNil(second.baseRevision, "never changes")
        XCTAssertTrue(second.whole?.contains("New prices") == true && second.whole?.contains("Plan 140") == true)
        XCTAssertTrue(second.text.hasPrefix("page r"), second.text)

        try await evaluateJavaScript("document.querySelector('h1').textContent = 'Newest prices'; 0", in: webView)
        let own = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertNil(own.baseRevision, "the agent may never have seen what the script read")
        XCTAssertNil(own.whole)
        try await evaluateJavaScript("document.querySelector('h1').textContent = 'Last prices'; 0", in: webView)
        let next = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertEqual(next.baseRevision, own.revision, next.text)
    }

    /// Text mode says what the page says, tables included, without refs, hidden rows or a password.
    func testTextModeKeepsTables() async throws {
        let path = "/agent/reach-text"
        fixtureServer.registerRoute(path) { _ in .html(Self.pricesPage(rows: 40, words: 2_000)) }
        let tab = try await openAgentTab(path: path, title: "Prices")
        let text = try await agentDriver.read(id(tab), mode: .text, ref: nil).text
        for line in ["# Prices", "## Limits by plan", "| Plan | Seats |", "| Plan 1 | 10 |", "| Plan 40 | 400 |", "Email: ann@example.com"] {
            XCTAssertTrue(text.contains("\n\(line)\n"), "no line \(line): \(text.suffix(900))")
        }
        XCTAssertTrue(text.contains("Read the terms first. word"), "a link stays in its sentence")
        XCTAssertTrue(text.contains("END-OF-TEXT"))
        XCTAssertFalse(text.contains("Secret plan") || text.contains("hunter2") || text.contains("Jobs"), text)
        XCTAssertTrue(text.contains("(left out: banner, contentinfo"), String(text.suffix(300)))
        XCTAssertTrue(refs(in: text.split(separator: "\n").dropFirst().joined(separator: "\n")).isEmpty)
        let table = try await agentDriver.read(id(tab), mode: .text, ref: try await agentDriver.named("table \"Limits\"", as: .area, in: id(tab), allowedFrameOrigins: nil)).text
        XCTAssertTrue(table.contains("| Plan 40 | 400 |") && !table.contains("END-OF-TEXT"), table)
    }

    /// Code keeps its lines and their indents.
    func testTextModeKeepsTheLinesOfCode() async throws {
        fixtureServer.registerRoute("/agent/reach-code") { _ in
            .html("<!doctype html><title>Code</title><h1>Install</h1><p>Run<br>this:</p><pre>def f(x):\n    if x:\n        return 1\n</pre>")
        }
        let tab = try await openAgentTab(path: "/agent/reach-code", title: "Code")
        let text = try await agentDriver.read(id(tab), mode: .text, ref: nil).text
        XCTAssertTrue(text.contains("Run this:\ndef f(x):\n    if x:\n        return 1"), text)
    }

    /// Long text is cut only where the page is long.
    func testAShortPageIsNotCut() async throws {
        let path = "/agent/reach-short"
        fixtureServer.registerRoute(path) { _ in .html(Self.pricesPage(rows: 5, words: 200)) }
        let tab = try await openAgentTab(path: path, title: "Prices")
        let read = try await overview(tab)
        XCTAssertTrue(read.contains("END-OF-TEXT") && !read.contains("(more: "), read)
    }

    /// (2026-12-24) A short page's lists are shown whole; a long list, or a page that gets long by it, still folds.
    func testAShortPageDoesNotFold() async throws {
        func page(_ items: Int, _ words: Int) -> String {
            let text = String(repeating: "word ", count: words)
            return "<!doctype html><html><head><title>Agenda</title></head><body><main><h1>Agenda</h1><ul>"
                + (1...items).map { "<li><a href=\"/e/\($0)\">Event \($0).</a> \(text)</li>" }.joined() + "</ul><a href=\"/next\">Next</a></main></body></html>"
        }
        for (items, words, isWhole) in [(23, 0, true), (130, 0, false), (60, 35, false)] {
            let path = "/agent/reach-agenda-\(items)"
            let html = page(items, words)
            fixtureServer.registerRoute(path) { _ in .html(html) }
            let tab = try await openAgentTab(path: path, title: "Agenda")
            for mode in [AgentSnapshotMode.overview, .interactive] where mode == .overview || words == 0 {
                let read = try await agentDriver.read(id(tab), mode: mode, ref: nil).text
                XCTAssertEqual(read.contains("Event \(items)."), isWhole, "\(items) items, \(mode): \(read.prefix(400))")
                XCTAssertEqual(read.contains("\(items) items, showing 8 (more: L"), !isWhole, "\(items) items, \(mode)")
                if isWhole {
                    let numbers = refs(in: read.split(separator: "\n").dropFirst().joined(separator: "\n")).compactMap { Int($0.dropFirst()) }
                    let first = numbers.first ?? 0
                    XCTAssertEqual(numbers, Array(first..<(first + items + 2)), "no gap, as if an item were missing")
                }
            }
        }
    }

    /// (2026-12-24) What a text shown whole needs comes first, and a page that is written twice loses nothing.
    func testAListDoesNotCutTheTextBesideIt() async throws {
        let folders = (1...60).map { "<li><a href=\"/f/\($0)\">Folder \($0).</a></li>" }.joined()
        let mail = "<main><h1>Trip</h1><p>\(String(repeating: "word ", count: 1_350))END-OF-MAIL</p></main>"
        fixtureServer.registerRoute("/agent/reach-mail") { _ in
            .html("<!doctype html><html><head><title>Mail</title></head><body><nav><ul>\(folders)</ul></nav>\(mail)</body></html>")
        }
        let mailTab = try await openAgentTab(path: "/agent/reach-mail", title: "Mail")
        let read = try await overview(mailTab)
        XCTAssertTrue(read.contains("END-OF-MAIL") && read.contains("60 items, showing 8"), String(read.prefix(600)))

        let cards = (1...20).map { "<li><a href=\"/c/\($0)\">Card \($0).</a></li>" }.joined()
        fixtureServer.registerRoute("/agent/reach-board") { _ in
            .html("""
            <!doctype html><html><head><title>Board</title></head><body><section aria-label="In progress 3">
            <div draggable="true"><p>In progress</p><p>3</p></div><ul>\(cards)</ul></section></body></html>
            """)
        }
        let board = try await overview(try await openAgentTab(path: "/agent/reach-board", title: "Board"))
        XCTAssertTrue(board.contains("Card 20.") && board.contains("item \"In progress 3\" draggable"), board)
    }

    /// (2026-12-24) A grid of buttons (a seat map) says what each is; in other tables a cell stays what it shows.
    func testRowsNameTheButtonsOfAGrid() async throws {
        func seat(_ row: Int, _ letter: String, _ taken: Bool) -> String {
            "<td><button aria-label=\"Seat \(row)\(letter), exit row\(taken ? ", occupied" : "")\">\(taken ? "X" : letter)</button></td>"
        }
        let seats = (1...3).map { "<tr><th scope=\"row\">\($0)</th>\(seat($0, "A", $0 == 2))\(seat($0, "B", false))</tr>" }.joined()
        let prices = (1...3).map { row in
            "<tr><th scope=\"row\">\(row)</th><td><button aria-label=\"Seat \(row)A, \(row == 1 ? "occupied" : "available, 30 dollars")\">"
                + "\(row == 1 ? "X" : "$30")</button></td><td><button aria-label=\"Seat \(row)B, available, 30 dollars\">$30</button></td></tr>"
        }.joined()
        let orders = (1...3).map { "<tr><td><a href=\"/o/\($0)\" aria-label=\"Open order \($0)\">\($0)</a></td><td><button aria-label=\"Change quantity, now \($0 * 2)\">\($0 * 2)</button></td><td>Paid</td></tr>" }.joined()
        fixtureServer.registerRoute("/agent/rows-seats") { _ in
            .html("""
            <!doctype html><html><head><title>Seats</title></head><body>
            <table aria-label="Seats"><tr><th>Row</th><th>A</th><th>B</th></tr>\(seats)</table>
            <table aria-label="Prices"><tr><th>Row</th><th>A</th><th>B</th></tr>\(prices)</table>
            <table aria-label="Orders"><tr><th>Order</th><th>Items</th><th>Status</th></tr>\(orders)</table></body></html>
            """)
        }
        let tab = try await openAgentTab(path: "/agent/rows-seats", title: "Seats")
        func named(_ name: String) async throws -> [[String: String]] {
            try await rows(tab, try await agentDriver.named(name, as: .area, in: id(tab), allowedFrameOrigins: nil)).rows
        }
        let map = try await named("table \"Seats\"")
        XCTAssertEqual(map.count, 3)
        XCTAssertEqual(map.first, ["Row": "1", "A": "A (Seat 1A, exit row)", "B": "B (Seat 1B, exit row)"])
        XCTAssertEqual(map.dropFirst().first?["A"], "X (Seat 2A, exit row, occupied)", "the mark stays")
        let priced = try await named("table \"Prices\"")
        XCTAssertEqual(priced.first, ["Row": "1", "A": "X (Seat 1A, occupied)", "B": "$30"], "one taken seat among prices")
        let list = try await named("table \"Orders\"")
        XCTAssertEqual(list.map { $0["Order"] }, ["1", "2", "3"], "a number stays one")
        XCTAssertEqual(list.last?["Items"], "6")
    }

    /// Tables, lists and text files as rows; which one when there are several.
    func testRowsFromTablesListsAndFiles() async throws {
        fixtureServer.registerRoute("/agent/rows-table") { _ in .html(Self.pricesPage(rows: 40, words: 5)) }
        let table = try await openAgentTab(path: "/agent/rows-table", title: "Prices")
        let plans = try await rows(table).rows
        XCTAssertEqual(plans.count, 40, "every row, but no hidden one")
        XCTAssertEqual(plans.last?["Plan"], "Plan 40")
        XCTAssertEqual(plans.last?["Seats"], "400")
        XCTAssertEqual(plans.last?["url"]?.hasSuffix("/plan/40"), true, "\(plans.last ?? [:])")

        fixtureServer.registerRoute("/agent/rows-two") { _ in
            .html("""
            <!doctype html><html><head><title>Two</title></head><body><nav><ul><li>Home</li><li>Help</li></ul></nav>
            <table aria-label="Paid" aria-rowcount="900"><tr><th>Name</th><th>Name</th></tr><tr><td>Ann</td><td>Lee</td></tr></table>
            <table aria-label="Open"><tr><th>Name</th></tr><tr><td>Bo</td></tr></table>
            <ul aria-label="Files"><li><a href="/f/1">One.pdf</a> <span>2 MB</span></li><li><a href="/f/2">Two.pdf</a></li></ul></body></html>
            """)
        }
        let two = try await openAgentTab(path: "/agent/rows-two", title: "Two")
        let several = await agentErrorOf("two tables") { _ = try await self.rows(two) }
        XCTAssertTrue(several?.nextStep?.contains("table \"Paid\"") == true && several?.nextStep?.contains("table \"Open\"") == true, "\(String(describing: several))")
        func named(_ name: String) async throws -> AgentRef {
            try await agentDriver.named(name, as: .area, in: id(two), allowedFrameOrigins: nil)
        }
        let paid = try await rows(two, try await named("table \"Paid\""))
        XCTAssertEqual(paid.rows, [["Name": "Ann", "Name 2": "Lee"]])
        XCTAssertTrue(paid.note?.contains("900") == true, "it says that the page holds only some of them")
        let read = try await agentDriver.read(id(two), mode: .full, ref: nil).text
        XCTAssertTrue(read.contains("(the page holds 2 of 900 rows now)"), "a read says so too: \(read.prefix(600))")
        let files = try await rows(two, try await named("list \"Files\"")).rows
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files[0]["text"]?.contains("One.pdf") == true && files[0]["url"]?.hasSuffix("/f/1") == true, "\(files)")

        fixtureServer.registerRoute("/agent/rows.csv") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/plain", body: Data("Vendor;Amount;Note\r\n\"Nim;bus\";12,50;\"said \"\"hi\"\"\"\r\nBo;2;\r\n".utf8))
        }
        let csv = try await openAgentTab(path: "/agent/rows.csv", title: nil)
        let vendors = try await rows(csv).rows
        XCTAssertEqual(vendors, [["Vendor": "Nim;bus", "Amount": "12,50", "Note": "said \"hi\""], ["Vendor": "Bo", "Amount": "2", "Note": ""]])

        fixtureServer.registerRoute("/agent/rows.json") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/plain", body: Data(#"{"total":2,"items":[{"id":12345678901234567890},{"id":7}]}"#.utf8))
        }
        let json = try await openAgentTab(path: "/agent/rows.json", title: nil)
        let items = try await agentDriver.read(id(json), mode: .rows, ref: nil).text
        XCTAssertTrue(items.contains(#""rows":[{"id":"12345678901234567890"},{"id":7}]"#), "a long id keeps its digits: \(items)")

        fixtureServer.registerRoute("/agent/rows-none") { _ in .html("<!doctype html><title>None</title><p>Only words</p>") }
        let none = try await openAgentTab(path: "/agent/rows-none", title: "None")
        let nothing = await agentErrorOf("no table") { _ = try await self.rows(none) }
        XCTAssertEqual(nothing?.code, .invalidArguments)
    }

    /// Merged cells, headers in two rows, a hidden cell and a total: every value under its own column.
    func testRowsOfTablesWithMergedCells() async throws {
        fixtureServer.registerRoute("/agent/rows-merged") { _ in
            .html("""
            <!doctype html><html><head><title>Merged</title></head><body><table>
            <thead><tr><th rowspan="2">Region</th><th rowspan="2">City</th><th colspan="2">2024</th></tr><tr><th>Q1</th><th>Q2</th></tr></thead>
            <tbody><tr><td rowspan="2">North</td><td>Oslo</td><td>5</td><td>6</td></tr><tr><td>Bergen</td><td>7</td><td>8</td></tr>
            <tr><td>South</td><td style="visibility:hidden">secret city</td><td>9</td><td>10</td></tr></tbody>
            <tfoot><tr><td colspan="2">Total</td><td>21</td><td>24</td></tr></tfoot></table></body></html>
            """)
        }
        let tab = try await openAgentTab(path: "/agent/rows-merged", title: "Merged")
        let merged = try await rows(tab)
        XCTAssertEqual(merged.rows, [["Region": "North", "City": "Oslo", "2024 Q1": "5", "2024 Q2": "6"],
                                     ["Region": "North", "City": "Bergen", "2024 Q1": "7", "2024 Q2": "8"],
                                     ["Region": "South", "City": "", "2024 Q1": "9", "2024 Q2": "10"]])
        XCTAssertTrue(merged.note?.contains("Total | 21 | 24") == true, "a total is told, never one of the rows")
    }

    /// A row's own header names no column, a line break keeps words apart, a cell with only a field in it is that field's value,
    /// and a header that is a table of its own names the columns of the one below.
    func testRowsKeepTheirHeadersAndWordsApart() async throws {
        fixtureServer.registerRoute("/agent/rows-side") { _ in
            .html("""
            <!doctype html><html><head><title>Side</title></head><body><table>
            <tr></tr><tr><th>Time</th><th>Ship<br>to</th><th>Seats</th></tr>
            <tr><th scope="row">9:00</th><td></td><td></td></tr>
            <tr><th scope="row">10:00</th><td>1 Main St<br>Oslo</td><td><input aria-label="Seats" value="3"></td></tr></table></body></html>
            """)
        }
        let side = try await openAgentTab(path: "/agent/rows-side", title: "Side")
        let times = try await rows(side).rows
        XCTAssertEqual(times, [["Time": "9:00", "Ship to": "", "Seats": ""], ["Time": "10:00", "Ship to": "1 Main St Oslo", "Seats": "3"]])
        fixtureServer.registerRoute("/agent/rows-sticky") { _ in
            .html("""
            <!doctype html><html><head><title>Sticky</title></head><body><table style="width:300px"><thead><tr><th>Name</th><th>Amount</th></tr></thead></table>
            <table style="width:300px"><tbody><tr><td>Ann</td><td>5</td></tr><tr><td>Bo</td><td>6</td></tr></tbody></table></body></html>
            """)
        }
        let sticky = try await openAgentTab(path: "/agent/rows-sticky", title: "Sticky")
        let people = try await rows(sticky).rows
        XCTAssertEqual(people, [["Name": "Ann", "Amount": "5"], ["Name": "Bo", "Amount": "6"]])
    }

    /// Titles over a table, a column without a name, trailing commas in a file; and a table that is empty now is never answered
    /// with something else on the page.
    func testRowsKeepTheirNames() async throws {
        fixtureServer.registerRoute("/agent/rows-names") { _ in
            .html("""
            <!doctype html><html><head><title>Names</title></head><body><table>
            <tr><td colspan="2">Files</td></tr><tr><td colspan="2">As of May</td></tr><tr><th>File</th><th></th></tr>
            <tr><td>a.txt</td><td>Delete</td></tr></table></body></html>
            """)
        }
        let files = try await rows(try await openAgentTab(path: "/agent/rows-names", title: "Names"))
        XCTAssertEqual(files.rows, [["File": "a.txt", "col2": "Delete"]])
        XCTAssertTrue(files.note?.contains("Files") == true && files.note?.contains("As of May") == true, files.note ?? "no note")
        fixtureServer.registerRoute("/agent/rows-empty") { _ in
            .html("""
            <!doctype html><html><head><title>Empty</title></head><body>
            <table style="width:300px"><thead><tr><th>Order</th><th>Total</th></tr></thead><tbody></tbody></table>
            <table style="width:300px"><tr><td>Need help?</td><td>Call 555 0100</td></tr></table><ul><li>Archive</li><li>Help</li></ul></body></html>
            """)
        }
        let orders = try await rows(try await openAgentTab(path: "/agent/rows-empty", title: "Empty")).rows
        XCTAssertEqual(orders, [])
        fixtureServer.registerRoute("/agent/rows-commas.csv") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/plain", body: Data("Name,Amount\nAnn,5,\nBo,6,\nCy,7,\n".utf8))
        }
        let commas = try await rows(try await openAgentTab(path: "/agent/rows-commas.csv", title: nil)).rows
        XCTAssertEqual(commas.map { $0["Name"] }, ["Ann", "Bo", "Cy"])
        XCTAssertEqual(commas.first?["Amount"], "5")
    }

    /// A grid that reuses its rows has them in any order in the page; a second part that counts from 1 again has rows of its own.
    func testRowsOfAGridComeInItsOrder() async throws {
        let row = { (at: Int, name: String) in
            "<div role=\"row\" aria-rowindex=\"\(at)\"><div role=\"gridcell\">\(name)</div><div role=\"gridcell\">\(at)</div></div>"
        }
        fixtureServer.registerRoute("/agent/rows-grid") { _ in
            .html("""
            <!doctype html><html><head><title>Grid</title></head><body><div role="grid" aria-label="People">
            <div role="rowgroup"><div role="row" aria-rowindex="1"><div role="columnheader">Name</div><div role="columnheader">Place</div></div></div>
            <div role="rowgroup">\(row(3, "Cy"))\(row(1, "Ann"))\(row(2, "Bo"))</div></div></body></html>
            """)
        }
        let tab = try await openAgentTab(path: "/agent/rows-grid", title: "Grid")
        let people = try await rows(tab).rows
        XCTAssertEqual(people, [["Name": "Ann", "Place": "1"], ["Name": "Bo", "Place": "2"], ["Name": "Cy", "Place": "3"]])
    }

    /// A table inside a frame counts when the page's own part has none; one in a frame the user hasn't allowed is named.
    func testRowsInAFrame() async throws {
        fixtureServer.registerRoute("/agent/rows-inner") { _ in .html(Self.pricesPage(rows: 3, words: 5)) }
        fixtureServer.registerRoute("/agent/rows-outer") { _ in
            .html("<!doctype html><title>Outer</title><h1>Report</h1><iframe src=\"/agent/rows-inner\" width=\"600\" height=\"400\"></iframe>")
        }
        let tab = try await openAgentTab(path: "/agent/rows-outer", title: "Outer", frames: 1)
        let plans = try await rows(tab).rows
        XCTAssertEqual(plans.count, 3)
        XCTAssertEqual(plans.first?["Plan"], "Plan 1")
    }

    /// What a password or card field holds is in nothing a read says, also when it stands in another control's label.
    func testASecretFieldInsideALabelIsNotInItsName() async throws {
        let path = "/agent/reach-label"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Label</title></head><body><main><h1>Keys</h1>
            <table><caption>Key <input type="password" value="hunter2-value"></caption><tr><th>Use</th></tr>
            <tr><td><label><input type="checkbox"> Use key <input type="password" value="hunter2-value"></label></td></tr></table>
            <label><input type="radio"> Card <input autocomplete="cc-number" value="4111111111111111"></label></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Label")
        for mode in AgentSnapshotMode.allCases {
            let read = try await agentDriver.readWhole(id(tab), mode: mode, ref: nil, allowedFrameOrigins: nil)
            for text in [read.text, read.whole ?? ""] {
                XCTAssertFalse(text.contains("hunter2") || text.contains("4111"), "\(mode): \(text)")
            }
            XCTAssertTrue(read.text.contains("Use"), "\(mode): \(read.text)")
        }
    }

    /// The rest of a long text leaves out what a code or password editor in it holds.
    func testTheRestOfATextLeavesOutASecretEditor() async throws {
        let path = "/agent/reach-editor"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Editor</title></head><body><main>
            <div>Row key \(String(repeating: "word ", count: 80))<span contenteditable autocomplete="one-time-code">998877</span></div>
            <p>\(String(repeating: "pad ", count: 2_500))</p></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Editor")
        let read = try await overview(tab)
        let more = try XCTUnwrap(read.firstMatch(of: #/more: (x\d+)/#)?.1, read)
        let rest = try await agentDriver.read(id(tab), mode: .overview, ref: AgentRef(rawValue: String(more))).text
        XCTAssertTrue(rest.contains("Row key word") && rest.contains("(hidden)"), rest)
        XCTAssertFalse(read.contains("998877") || rest.contains("998877"), rest)
    }

    /// Long names, values and addresses are whole too in what a script gets.
    func testAScriptGetsLongAddresses() async throws {
        let path = "/agent/reach-long", tail = String(repeating: "q", count: 200) + "-end"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Long</title></head><body><main><a href="/file/\(tail)">Report</a>
            <label>Note <input value="\(String(repeating: "v", count: 300))-value-end"></label></main></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Long")
        let read = try await agentDriver.readWhole(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        XCTAssertTrue(read.whole?.contains(tail) == true && read.whole?.contains("-value-end") == true, read.whole ?? "nil")
        XCTAssertFalse(read.text.contains(tail), read.text)
    }
}
