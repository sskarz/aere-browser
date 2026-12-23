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

    /// (2026-12-23) A page that builds its controls anew on every change: the ref of a field or a choice goes on to the same one
    /// drawn again, never to one that only looks like it, and a button's never moves.
    func testARefStaysWithItsFieldWhenThePageDrawsItAgain() async throws {
        let path = "/agent/reach-redraw"
        fixtureServer.registerRoute(path) { _ in
            .html("""
            <!doctype html><html><head><title>Redraw</title></head><body><main><h1>Seats</h1>
            <fieldset><legend>Choose a seat for</legend><div id="who"></div></fieldset>
            <button id="seat" onclick="taken++; drawWho()">24F</button>
            <table><tbody id="orders"></tbody></table><p id="out"></p></main><script>
            var taken = 0;
            function say(what) { document.getElementById('out').textContent = what }
            function drawWho() {
              document.getElementById('who').innerHTML = ['Jordan', 'Sam'].map(function (n) {
                return '<label><input type="radio" name="who" onclick="say(\\'' + n + ' \\' + taken)">' + n + '</label>' }).join('');
            }
            function drawOrders(orders) {
              document.getElementById('orders').innerHTML = orders.map(function (o) {
                return '<tr><td>Dec 4</td><td>' + o + '</td><td><input type="checkbox" aria-label="Pick" onclick="say(\\'picked ' + o + '\\')">'
                  + '<button onclick="say(\\'deleted ' + o + '\\')">Delete</button></td></tr>' }).join('');
            }
            drawWho(); drawOrders(['INV-1']);
            </script></body></html>
            """)
        }
        let tab = try await openAgentTab(path: path, title: "Redraw")
        let text = try await overview(tab)
        let sam = try actRef("radio \"Sam\"", in: text), seat = try actRef("button \"24F\"", in: text)
        let pick = try actRef("checkbox \"Pick\"", in: text), delete = try actRef("button \"Delete\"", in: text)
        func said() async throws -> String { try await pageString("document.getElementById('out').textContent", in: tab) }
        for round in 1...2 {
            _ = try await agentDriver.click(id(tab), ref: seat)
            _ = try await agentDriver.click(id(tab), ref: sam)
            let now = try await said()
            XCTAssertEqual(now, "Sam \(round)", "the ref from the first read still means Sam")
        }
        // The one row there is now is another invoice's; then two that can't be told apart.
        for orders in ["['INV-2']", "['INV-1', 'INV-1']"] {
            _ = try await pageString("drawOrders(\(orders)); ''", in: tab)
            for ref in [pick, delete] {
                let gone = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: ref) }
                XCTAssertEqual(gone.code, .staleRef, "\(ref) with \(orders)")
            }
        }
        // The same row again: the choice is found, a button still isn't.
        _ = try await pageString("drawOrders(['INV-1']); ''", in: tab)
        let button = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: delete) }
        XCTAssertEqual(button.code, .staleRef)
        let before = try await said()
        XCTAssertEqual(before, "Sam 2", "nothing was picked or deleted")
        _ = try await agentDriver.click(id(tab), ref: pick)
        let after = try await said()
        XCTAssertEqual(after, "picked INV-1")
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
            <a href="/m">Main</a><button>Delete (3 selected)</button><button>Upgrade (30 days free then 99)</button>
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
        for other in ["Delete", "Upgrade"] {
            let missing = try await failure { try await named("button \"\(other)\"") }
            XCTAssertEqual(missing.code, .staleRef, "\(other) is not the button with more to its name")
        }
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
}
