@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Perception: snapshot coverage, modes, refs, revisions and diffs, frames, find, subtree reads, screenshots, the
/// zero-scripts rule and metrics.
extension AgentDriverE2ETests {
    // MARK: Coverage

    /// The offline coverage test: every fixture's critical elements and texts are all in the default snapshot, the
    /// interactive mode keeps the controls, nothing forbidden (a password, the page behind a modal) shows.
    func testSnapshotCoverageOfEveryFixture() async throws {
        var found = 0, wanted = 0
        for fixture in AgentDriverFixtures.all {
            let tab = try await openAgentTab(fixture)
            let overview = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
            XCTAssertNil(overview.baseRevision, "a first read is a full snapshot")
            XCTAssertTrue(overview.text.hasPrefix("page r"), overview.text)
            for needle in fixture.critical {
                wanted += 1
                if overview.text.contains(needle) { found += 1 } else {
                    XCTFail("\(fixture.path): overview misses \(needle)\n\(overview.text)")
                }
            }
            for needle in fixture.forbidden {
                XCTAssertFalse(overview.text.contains(needle), "\(fixture.path): overview shows \(needle)")
            }
            let interactive = try await agentDriver.read(id(tab), mode: .interactive, ref: nil)
            XCTAssertTrue(interactive.text.contains("(interactive)"), interactive.text)
            for needle in fixture.interactive {
                XCTAssertTrue(interactive.text.contains(needle), "\(fixture.path): interactive misses \(needle)\n\(interactive.text)")
            }
            XCTAssertLessThanOrEqual(interactive.text.count, overview.text.count + 40, fixture.path)
            print("AGENT-METRIC coverage \(fixture.path) overview=\(overview.text.count)ch interactive=\(interactive.text.count)ch")
            await agentDriver.detach(id(tab))
        }
        print("AGENT-METRIC coverage critical=\(found)/\(wanted)")
        XCTAssertEqual(found, wanted)
    }

    /// Text mode is the page's readable text (AIPageText), and a ref read in text mode is that element's text.
    func testTextModeAndLongTextMoreRef() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.article)
        let text = try await agentDriver.read(id(tab), mode: .text, ref: nil)
        XCTAssertTrue(text.text.contains("(text)"))
        XCTAssertTrue(text.text.contains("First paragraph with bold words and code inside."), text.text)
        XCTAssertTrue(text.text.contains("THE-END-MARK"), "text mode isn't cut")

        let overview = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let more = try XCTUnwrap(overview.text.firstMatch(of: /more: (x\d+)/).map { AgentRef(rawValue: String($0.output.1)) })
        let full = try await agentDriver.read(id(tab), mode: .overview, ref: more)
        XCTAssertTrue(full.text.contains("THE-END-MARK"), full.text)
        XCTAssertTrue(full.text.hasPrefix("ref \(more) r"))
    }

    // MARK: Refs

    /// Refs stay with their element across snapshots, new elements get new numbers (never reused), a removed element's
    /// ref is stale with the nearest match named, and a new document continues the numbers.
    func testRefsStableNeverReusedAndStale() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.forms)
        let webView = try XCTUnwrap(tab.webView)
        let first = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let second = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertEqual(refs(in: first.text), refs(in: second.text))
        XCTAssertEqual(first.revision, second.revision, "unchanged page, same revision")
        let place = try XCTUnwrap(ref(of: "button \"Place order\"", in: first.text))
        let highest = refs(in: first.text).compactMap { Int($0.dropFirst()) }.max() ?? 0

        // The page adds a twin button and removes the original.
        try await evaluateJavaScript("""
            const b = document.createElement('button'); b.textContent = 'Place order'; document.querySelector('form').appendChild(b);
            document.querySelector('button[type=submit]').remove(); 0
            """, in: webView)
        do {
            _ = try await agentDriver.resolve(place, in: tab)
            XCTFail("a removed element's ref is stale")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .staleRef)
            XCTAssertTrue(error.nextStep?.contains("button \"Place order\"") == true, "\(error)")
        }
        let after = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let newPlace = try XCTUnwrap(ref(of: "button \"Place order\"", in: after.text))
        XCTAssertNotEqual(newPlace, place)
        XCTAssertGreaterThan(Int(newPlace.rawValue.dropFirst()) ?? 0, highest, "a new element never reuses a number")

        // A new document: numbers keep growing, the old refs are stale.
        tab.load(fixtureURL("/agent/table"))
        _ = await waitForLoad(of: tab, title: "Agent Table")
        let table = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertNil(table.baseRevision, "a new document gets a full snapshot")
        let tableRefs = refs(in: table.text).filter { !$0.hasPrefix("r") }.compactMap { Int($0.dropFirst()) }
        XCTAssertFalse(tableRefs.isEmpty)
        XCTAssertGreaterThan(tableRefs.min() ?? 0, Int(newPlace.rawValue.dropFirst()) ?? 0, "\(table.text)")
        do {
            _ = try await agentDriver.resolve(newPlace, in: tab)
            XCTFail("refs of the old document are stale")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .staleRef)
        }
    }

    /// The page world can't see the driver: no `__aereAgent`, no handler, no attributes on elements.
    func testPageWorldCannotSeeTheAgentWorld() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.forms)
        let webView = try XCTUnwrap(tab.webView)
        let read = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertFalse(refs(in: read.text).isEmpty)
        let probe = try await evaluateJavaScript("""
            [typeof window.__aereAgent, typeof globalThis.__aereAgentSeq,
             String(!!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereAgent)),
             String(Array.from(document.querySelectorAll('*')).some(e => e.getAttributeNames().some(n => /aere|ref/i.test(n))))].join(',')
            """, in: webView) as? String
        XCTAssertEqual(probe, "undefined,undefined,false,false")
        // Nor by any other route: own properties and symbols of elements, for-in, the window's and the document's keys.
        let anywhere = try await evaluateJavaScript("""
            (() => {
              const out = [];
              for (const el of document.querySelectorAll('*')) {
                const own = Object.getOwnPropertyNames(el).filter(k => !/^\\d+$/.test(k)).concat(Object.getOwnPropertySymbols(el).map(String));
                if (own.length) out.push(el.localName + ':' + own.join('|'));
                for (const k in el) { if (/^__?aere|^aereAgent|^__aere/i.test(k)) out.push('forin:' + k); }
              }
              for (const k of Object.getOwnPropertyNames(window)) { if (/^__?aere|^aereAgent/i.test(k)) out.push('win:' + k); }
              for (const k of Reflect.ownKeys(document)) { if (/aere/i.test(String(k))) out.push('doc:' + String(k)); }
              out.push('wk:' + String(typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aereAgent)));
              return out.join(';');
            })()
            """, in: webView) as? String
        XCTAssertEqual(anywhere, "wk:undefined", "the page sees nothing of the agent world")
        let inside = try await agentWorld("return typeof globalThis.__aereAgent", in: tab) as? String
        XCTAssertEqual(inside, "object", "the agent world has it")
        // A forged hello from the page world can't reach the handler; shapes are checked natively too.
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [-1]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [1.5]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": Array(repeating: 0, count: 17)]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [0], "extra": 1]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [true]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath("hello"))
        XCTAssertEqual(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [0, 2]]), [0, 2])
    }

    // MARK: Revisions and diffs

    /// A read after a change answers a diff against the last read (base revision set) when it is shorter; an
    /// unchanged page keeps its revision; `snapshotDiff` (used by actions) answers the same way.
    func testRevisionsAndDiffs() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.longList)
        let webView = try XCTUnwrap(tab.webView)
        let first = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        try await evaluateJavaScript("""
            const b = document.createElement('button'); b.textContent = 'Load more'; document.body.appendChild(b);
            document.querySelector('h1').textContent = 'Products (120)'; 0
            """, in: webView)
        let second = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertEqual(second.baseRevision, first.revision)
        XCTAssertEqual(second.revision, first.revision + 1)
        XCTAssertTrue(second.text.hasPrefix("r\(second.revision) Δ r\(first.revision)"), second.text)
        XCTAssertTrue(second.text.contains("+ b") && second.text.contains("button \"Load more\""), second.text)
        XCTAssertTrue(second.text.contains("- h") && second.text.contains("+ h"), second.text)
        XCTAssertLessThan(second.text.count, first.text.count)
        print("AGENT-METRIC diff=\(second.text.count)ch full=\(first.text.count)ch")

        // Actions' diff: nothing changed yet, then one change.
        let unchanged = try await agentDriver.snapshotDiff(tab: tab)
        XCTAssertEqual(unchanged.revision, second.revision)
        XCTAssertTrue(unchanged.diff?.contains("no changes") == true, "\(unchanged)")
        try await evaluateJavaScript("document.querySelector('button:last-of-type').remove(); 0", in: webView)
        let changed = try await agentDriver.snapshotDiff(tab: tab)
        XCTAssertEqual(changed.revision, second.revision + 1)
        XCTAssertTrue(changed.diff?.contains("- b") == true, "\(changed)")

        // A full read of an unchanged page: full text, same revision.
        let again = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertNil(again.baseRevision)
        XCTAssertEqual(again.revision, changed.revision)
    }

    // MARK: Frames

    /// Same-origin and cross-origin (127.0.0.1 vs localhost) frames: each says hello, its snapshot sits under its
    /// iframe line with `f<id>` refs, refs resolve into the frame, inspect reports the frame's offset.
    func testSameAndCrossOriginFrames() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let snapshot = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let cross = try XCTUnwrap(ref(of: "button \"Cross inner\"", in: snapshot.text), snapshot.text)
        let same = try XCTUnwrap(ref(of: "button \"Same inner\"", in: snapshot.text))
        XCTAssertTrue(cross.rawValue.hasPrefix("f"), cross.rawValue)
        XCTAssertTrue(same.rawValue.hasPrefix("f"), same.rawValue)
        XCTAssertNotEqual(cross.rawValue.prefix(2), same.rawValue.prefix(2))
        // Indented under their iframe line.
        let lines = snapshot.text.split(separator: "\n").map(String.init)
        let crossFrameLine = try XCTUnwrap(lines.firstIndex { $0.contains("iframe \"Cross\":") })
        let crossLine = try XCTUnwrap(lines.firstIndex { $0.contains("button \"Cross inner\"") })
        XCTAssertGreaterThan(crossLine, crossFrameLine)
        XCTAssertGreaterThan(lines[crossLine].prefix { $0 == " " }.count, lines[crossFrameLine].prefix { $0 == " " }.count)

        let resolved = try await agentDriver.resolve(cross, in: tab)
        XCTAssertNotEqual(resolved.frame.id, 0)
        XCTAssertEqual(resolved.frame.info?.securityOrigin.host, "localhost")
        let offset = try await agentDriver.frameOffset(resolved.frame, in: tab)
        XCTAssertGreaterThan(offset.x, 40, "cross frame is offset by its iframe (margin-left 50)")
        XCTAssertGreaterThan(offset.y, 100)
        let inspected = try await agentDriver.inspect(id(tab), ref: cross)
        XCTAssertTrue(inspected.hasPrefix(cross.rawValue), inspected)
        XCTAssertTrue(inspected.contains("<button id=\"cross\""), inspected)
        print("AGENT-METRIC frames=\(agentDriver.state(of: tab)?.frames.count ?? 0) crossOffset=\(offset)")

        // A subtree read inside the frame, and find across frames.
        let inner = try await agentDriver.read(id(tab), mode: .overview, ref: cross)
        XCTAssertTrue(inner.text.contains("button \"Cross inner\""), inner.text)
        let found = try await agentDriver.find(id(tab), query: "inner")
        XCTAssertTrue(found.text.contains(cross.rawValue), found.text)
        XCTAssertTrue(found.text.contains(same.rawValue), found.text)
    }

    /// Attaching to a page that is already loaded (frames included) works: the current document gets the scripts now.
    func testAttachToAPageAlreadyLoaded() async throws {
        let opened = try await openTabAndWait(fixtureURL("/agent/frames"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        _ = await waitForLoad(of: tab, title: "Agent Frames")
        try await Task.sleep(nanoseconds: 300_000_000)
        tab.state.agentControl = control()
        agentTabs.append(tab)
        try await agentDriver.attach(id(tab))
        _ = await waitUntil(timeout: 3) { (self.agentDriver.state(of: tab)?.frames.count ?? 0) >= 2 }
        let snapshot = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(snapshot.text.contains("button \"Main button\""), snapshot.text)
        print("AGENT-METRIC attach-loaded immediate=\(agentDriver.injectedImmediately) onDemand=\(agentDriver.injectedOnDemand) frames=\(agentDriver.state(of: tab)?.frames.count ?? 0)")
        if agentDriver.injectedImmediately > 0 {
            XCTAssertTrue(snapshot.text.contains("button \"Cross inner\""), "frames injected at attach: \(snapshot.text)")
        }
    }

    // MARK: Zero scripts outside agent tabs

    /// An ordinary tab has no aere-agent scripts, handler or `__aereAgent`; after detach the scripts are gone for the
    /// next document and the current document is disarmed; reattaching works.
    func testZeroScriptsInOrdinaryTabsAndDetach() async throws {
        let opened = try await openTabAndWait(fixtureURL("/agent/forms"))
        let plain = try XCTUnwrap(opened as? WebKitTab)
        let plainView = try XCTUnwrap(plain.webView)
        func agentScripts(_ webView: WKWebView) -> Int {
            webView.configuration.userContentController.userScripts.filter { $0.source.contains("__aereAgent") }.count
        }
        XCTAssertEqual(agentScripts(plainView), 0)
        XCTAssertFalse(AgentPageFeature.shared.hasHandler(in: plainView.configuration.userContentController))
        let plainProbe = try await plainView.callAsyncJavaScript("return typeof globalThis.__aereAgent", contentWorld: AgentPageScripts.world) as? String
        XCTAssertEqual(plainProbe, "undefined")
        do {
            _ = try await agentDriver.read(id(plain), mode: .overview, ref: nil)
            XCTFail("an ordinary tab can't be read")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notAllowed)
        }

        let tab = try await openAgentTab(AgentDriverFixtures.forms)
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertGreaterThan(agentScripts(webView), 0)
        _ = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        await agentDriver.detach(id(tab))
        XCTAssertFalse(agentDriver.isAttached(tab))
        XCTAssertEqual(agentScripts(webView), 0, "removed for the next document")
        let disarmed = try await webView.callAsyncJavaScript("return typeof globalThis.__aereAgent", contentWorld: AgentPageScripts.world) as? String
        XCTAssertEqual(disarmed, "undefined", "the current document is disarmed")
        tab.reload()
        _ = await waitForLoad(of: tab, title: "Agent Forms")
        let reloaded = try await webView.callAsyncJavaScript("return typeof globalThis.__aereAgent", contentWorld: AgentPageScripts.world) as? String
        XCTAssertEqual(reloaded, "undefined")

        try await agentDriver.attach(id(tab))
        let again = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(again.text.contains("button \"Place order\""), again.text)
    }

    // MARK: Find and subtree reads

    /// Folded lists open by their L ref; find takes text or a /regex/ and answers refs for matches.
    func testFoldedListFindAndSubtreeRead() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.longList)
        let overview = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let fold = try XCTUnwrap(overview.text.firstMatch(of: /more: (L\d+)/).map { AgentRef(rawValue: String($0.output.1)) })
        XCTAssertFalse(overview.text.contains("Product 77"))
        let all = try await agentDriver.read(id(tab), mode: .overview, ref: fold)
        XCTAssertTrue(all.text.contains("link \"Product 77\""), all.text)
        XCTAssertTrue(all.text.contains("link \"Product 120\""))

        let found = try await agentDriver.find(id(tab), query: "Product 77")
        XCTAssertTrue(found.text.contains("1 match"), found.text)
        let link = try XCTUnwrap(ref(of: "link \"Product 77\"", in: found.text), found.text)
        XCTAssertTrue(link.rawValue.hasPrefix("a"))
        let regex = try await agentDriver.find(id(tab), query: "/Product 11\\d\\b/")
        XCTAssertTrue(regex.text.contains("10 matches"), regex.text)
        let text = try await agentDriver.find(id(tab), query: "costs $231")
        XCTAssertTrue(text.text.contains("text \""), text.text)
        do {
            _ = try await agentDriver.find(id(tab), query: "/(/")
            XCTFail("a bad regex is an error")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .invalidArguments)
        }
    }

    // MARK: Screenshots

    /// The visible page (≤ 1,280 px wide), one element cropped, numbered boxes on controls that exist.
    func testScreenshotsCropAndBoxes() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let snapshot = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let full = try await agentDriver.screenshot(id(tab), ref: nil, boxes: false)
        XCTAssertLessThanOrEqual(full.pixelWidth, AgentDriver.maxScreenshotWidth)
        XCTAssertGreaterThan(full.pixelHeight, 100)
        XCTAssertNotNil(NSImage(data: full.png))

        let button = try XCTUnwrap(ref(of: "button \"Main button\"", in: snapshot.text))
        let crop = try await agentDriver.screenshot(id(tab), ref: button, boxes: false)
        XCTAssertLessThan(crop.pixelWidth, full.pixelWidth / 2)
        XCTAssertLessThan(crop.pixelHeight, 100)
        let cross = try XCTUnwrap(ref(of: "button \"Cross inner\"", in: snapshot.text))
        let crossCrop = try await agentDriver.screenshot(id(tab), ref: cross, boxes: false)
        XCTAssertLessThan(crossCrop.pixelHeight, 100, "cropped to the frame's button, not the frame")

        let boxed = try await agentDriver.screenshot(id(tab), ref: nil, boxes: true)
        let boxes = try XCTUnwrap(boxed.boxes)
        XCTAssertTrue(boxes.contains { $0.ref == button }, "\(boxes)")
        XCTAssertTrue(boxes.contains { $0.ref == cross }, "frame controls get boxes too: \(boxes)")
        XCTAssertEqual(boxes.map(\.number), Array(1...boxes.count))
        for box in boxes {
            XCTAssertGreaterThanOrEqual(box.x, -1)
            XCTAssertLessThanOrEqual(box.x + box.width, Double(boxed.pixelWidth) + 1)
        }
        let crossBox = try XCTUnwrap(boxes.first { $0.ref == cross })
        let mainBox = try XCTUnwrap(boxes.first { $0.ref == button })
        XCTAssertGreaterThan(crossBox.y, mainBox.y, "frame offsets applied")
        print("AGENT-METRIC screenshot full=\(full.pixelWidth)x\(full.pixelHeight) \(full.png.count)B crop=\(crop.pixelWidth)x\(crop.pixelHeight) boxes=\(boxes.count)")
    }

    // MARK: Metrics

    /// Snapshot time and size at about 1.5k, 1k, 10k and 50k nodes. Debug build; the time is mostly the page script.
    func testSnapshotMetrics() async throws {
        var fifteenHundred: Double = .infinity
        for n in [1500, 1000, 10_000, 50_000] {
            let tab = try await openAgentTab(path: "/agent/big?n=\(n)", title: nil, timeout: 30)
            _ = await waitUntil(timeout: 10) { tab.state.title.hasPrefix("Big \(n) ") }
            let nodes = tab.state.title.split(separator: " ").last.map(String.init) ?? "?"
            _ = try await agentDriver.read(id(tab), mode: .overview, ref: nil)   // warm
            var times: [Double] = []
            var size = 0
            for _ in 0..<(n >= 50_000 ? 1 : 5) {   // an unchanged page reads in full each time
                let started = Date()
                let read = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
                times.append(Date().timeIntervalSince(started) * 1000)
                size = read.text.count
            }
            let median = times.sorted()[times.count / 2]
            if n == 1500 { fifteenHundred = median }
            print("AGENT-METRIC snapshot nodes=\(nodes) (asked \(n)) ms=\(String(format: "%.1f", median)) chars=\(size) build=Debug")
            await agentDriver.detach(id(tab))
        }
        XCTAssertLessThanOrEqual(fifteenHundred, 100, "1,500-node read (target ≤ 50 ms)")
    }
}
