@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, #1691) Long-lived driver bookkeeping stays bounded: the snapshot script's ref descriptions
/// are pruned with its refs (the newest 5,000 kept for stale-ref answers), and the gate observer drops events below the
/// lowest mark still in use.
extension AgentDriverE2ETests {
    func testReviewRefDescriptionsArePrunedWithTheirRefs() async throws {
        let buttons = (0..<10).map { "<button>Old \($0)</button>" }.joined()
        fixtureServer.registerRoute("/agent/review-desc") { _ in
            .html("<!doctype html><html><head><title>Review Desc</title></head><body><div id=\"old\">\(buttons)</div></body></html>")
        }
        let tab = try await openAgentTab(path: "/agent/review-desc", title: "Review Desc")
        let first = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let oldRef = try XCTUnwrap(ref(of: "Old 3", in: first.text), first.text)
        let described = try await agentWorld("return globalThis.__aereAgent.describe('\(oldRef.rawValue)')", in: tab) as? String
        XCTAssertEqual(described, "\(oldRef.rawValue) button \"Old 3\"")

        // Many refs later (hidden elements given refs directly), a new set of buttons is read.
        _ = try await agentWorld("""
            document.getElementById('old').remove();
            const box = document.createElement('div'); box.hidden = true; box.id = 'many'; document.body.appendChild(box);
            for (let i = 0; i < 16500; i++) { const d = document.createElement('div'); box.appendChild(d); globalThis.__aereAgent.refFor(d); }
            const fresh = document.createElement('div'); fresh.id = 'new';
            for (let i = 0; i < 10; i++) { const b = document.createElement('button'); b.textContent = 'New ' + i; fresh.appendChild(b); }
            document.body.appendChild(fresh);
            return true
            """, in: tab)
        let second = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let newRef = try XCTUnwrap(ref(of: "New 3", in: second.text), second.text)
        // The new buttons go; more refs push the map past 20,000, which prunes it.
        _ = try await agentWorld("""
            document.getElementById('new').remove();
            const box = document.getElementById('many');
            for (let i = 0; i < 5000; i++) { const d = document.createElement('div'); box.appendChild(d); globalThis.__aereAgent.refFor(d); }
            return true
            """, in: tab)
        let oldAfter = try await agentWorld("return globalThis.__aereAgent.describe('\(oldRef.rawValue)')", in: tab) as? String
        XCTAssertEqual(oldAfter, oldRef.rawValue, "a long-gone ref's description was pruned with it")
        let newAfter = try await agentWorld("return globalThis.__aereAgent.describe('\(newRef.rawValue)')", in: tab) as? String
        XCTAssertEqual(newAfter, "\(newRef.rawValue) button \"New 3\"", "a recent gone ref still names what it was")
    }

    func testReviewGateObserverTrimsBelowTheLowestLiveMark() async throws {
        let opened = try await openTabAndWait(fixtureURL("/agents-blank"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let observer = AgentGateObserver.shared
        func fire(_ count: Int) {
            for index in 0..<count {
                let request = AgentNavigationRequest(kind: .navigation, url: URL(string: "http://127.0.0.1/\(index)"), pageURL: nil,
                                                     isMainFrame: true, sourceFrame: nil, targetFrame: nil, navigationType: nil,
                                                     httpMethod: nil, userInitiated: false)
                AgentNavigationHooks.didDecide?(tab, request, true)
            }
        }
        let first = observer.begin()
        XCTAssertEqual(first, 0)
        fire(3)
        let second = observer.begin()
        XCTAssertEqual(second, 3)
        fire(2)
        XCTAssertEqual(observer.events(for: tab.id, from: first).count, 5)
        observer.end(first)
        XCTAssertEqual(observer.events.count, 2, "events below the lowest live mark were dropped")
        XCTAssertEqual(observer.base, 3)
        XCTAssertEqual(observer.events(for: tab.id, from: second).count, 2, "the live action still sees its own events")
        fire(1)
        XCTAssertEqual(observer.mark, 6, "marks stay absolute")
        XCTAssertEqual(observer.events(for: tab.id, from: second).count, 3)
        observer.end(second)
        let restored = observer.begin()
        XCTAssertEqual(restored, 0, "a new first action starts over")
        observer.end(restored)
    }
}
