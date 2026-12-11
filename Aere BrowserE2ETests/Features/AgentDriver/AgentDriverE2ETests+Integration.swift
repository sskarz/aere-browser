@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 integration) The frame filter (`read(…, allowedFrameOrigins:)` and its reach into diffs, the speculative
/// snapshot, `find` and `batch`), `target(_:ref:)` and the console switch.
extension AgentDriverE2ETests {
    private var mainOrigin: String { AgentOrigin.string(of: fixtureServer.primaryBaseURL)! }
    private var crossOrigin: String { AgentOrigin.string(of: fixtureServer.secondaryBaseURL)! }

    private func frameID(_ tab: WebKitTab, host: String) throws -> Int {
        try XCTUnwrap(agentDriver.state(of: tab)?.frames.values.first { $0.info.securityOrigin.host == host }?.id)
    }

    // MARK: Frame filter

    func testFilteredReadShowsPlaceholderForUngrantedFrame() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let open = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(open.text.contains("Cross-origin frame text"), "unfiltered read shows every frame")
        let crossID = try frameID(tab, host: "localhost")

        let filtered = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: [mainOrigin])
        XCTAssertNil(filtered.baseRevision, "a changed filter never answers with a diff against the unfiltered read")
        XCTAssertTrue(filtered.text.contains("frame f\(crossID) \(crossOrigin) (not granted)"), filtered.text)
        for leaked in ["Cross-origin frame text", "Cross inner", "Cross field", "inside"] {
            XCTAssertFalse(filtered.text.contains(leaked), "\(leaked) leaked:\n\(filtered.text)")
        }
        XCTAssertTrue(filtered.text.contains("Same-origin frame text"), "the granted frame keeps its text")
        XCTAssertFalse(refs(in: filtered.text).contains { $0.hasPrefix("f\(crossID)") }, "no ref into the ungranted frame")

        let interactive = try await agentDriver.read(id(tab), mode: .interactive, ref: nil, allowedFrameOrigins: [mainOrigin])
        XCTAssertFalse(interactive.text.contains("Cross inner"), interactive.text)
        XCTAssertTrue(interactive.text.contains("(not granted)"))

        // Granting it brings the text back.
        let both = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: [mainOrigin, crossOrigin])
        XCTAssertTrue(both.text.contains("Cross-origin frame text"))
        XCTAssertFalse(both.text.contains("(not granted)"))
    }

    func testUngrantedMainFrameAndRefReads() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let open = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let mainButton = try XCTUnwrap(ref(of: "button \"Main button\"", in: open.text))
        let crossButton = try XCTUnwrap(ref(of: "button \"Cross inner\"", in: open.text))

        for mode in AgentSnapshotMode.allCases {
            let snapshot = try await agentDriver.read(id(tab), mode: mode, ref: nil, allowedFrameOrigins: [])
            XCTAssertTrue(snapshot.text.contains("frame main \(mainOrigin) (not granted)"), "\(mode): \(snapshot.text)")
            XCTAssertFalse(snapshot.text.contains("Main page text"), "\(mode)")
            XCTAssertFalse(snapshot.text.contains("Cross"), "\(mode)")
            XCTAssertTrue(refs(in: snapshot.text.split(separator: "\n").dropFirst().joined(separator: "\n")).isEmpty, "\(mode)")
        }
        // A subtree read by ref inside an ungranted frame (or the ungranted main frame) is refused with a next step.
        for (name, ref, filter) in [("main", mainButton, Set<String>()), ("cross", crossButton, Set([mainOrigin]))] {
            for mode in [AgentSnapshotMode.overview, .text] {
                do {
                    _ = try await agentDriver.read(id(tab), mode: mode, ref: ref, allowedFrameOrigins: filter)
                    XCTFail("\(name) \(mode): read by ref in an ungranted frame must fail")
                } catch let error as AgentError {
                    XCTAssertEqual(error.code, .notGranted, "\(name) \(mode)")
                    XCTAssertNotNil(error.nextStep)
                }
            }
        }
        do {
            _ = try await agentDriver.inspect(id(tab), ref: crossButton)
            XCTFail("inspect follows the filter of the last read")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notGranted)
        }
        // Without a filter everything works again.
        let again = try await agentDriver.read(id(tab), mode: .overview, ref: crossButton)
        XCTAssertTrue(again.text.contains("Cross inner"))
    }

    /// An action's diff (click in the page, click in the ungranted frame, batch) never carries the frame's text.
    func testActionDiffsAndBatchLeaveUngrantedFrameOut() async throws {
        let tab = try await openAgentTab(path: "/agent/int-frames", title: "Int Frames", frames: 1)
        let open = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(open.text.contains("Frame secret one"))
        let poke = try XCTUnwrap(ref(of: "button \"Poke\"", in: open.text))
        let frameButton = try XCTUnwrap(ref(of: "button \"Frame button\"", in: open.text))

        let filtered = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: [mainOrigin])
        XCTAssertFalse(filtered.text.contains("Frame secret one"))
        XCTAssertTrue(filtered.text.contains("(not granted)"))

        let reply = try await agentDriver.click(id(tab), ref: poke)
        let visible = reply.effect + (reply.diff ?? "")
        XCTAssertTrue(visible.contains("Main changed") || reply.diff != nil, "the main page change is reported: \(visible)")
        for leaked in ["SECRET-AFTER", "Frame secret one", "calm", "Frame button"] {
            XCTAssertFalse(visible.contains(leaked), "\(leaked) leaked in the diff: \(visible)")
        }
        let afterRead = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: [mainOrigin])
        XCTAssertFalse(afterRead.text.contains("SECRET-AFTER"), afterRead.text)

        // An action inside the ungranted frame itself (sessions would stop it at `target`; the driver stays polite).
        let inFrame = try await agentDriver.click(id(tab), ref: frameButton)
        XCTAssertFalse((inFrame.diff ?? "").contains("SECRET-AFTER"), inFrame.diff ?? "")

        // batch with its own filter.
        var pokeStep = AgentStep(tool: .click)
        pokeStep.ref = poke
        let batchReply = try await agentDriver.batch(id(tab), steps: [pokeStep], allowedFrameOrigins: [mainOrigin])
        XCTAssertFalse((batchReply.diff ?? "").contains("SECRET-AFTER"), batchReply.diff ?? "")
        XCTAssertFalse(batchReply.effect.contains("SECRET-AFTER"))

        // Control: the same page unfiltered shows the frame's new text.
        let full = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        XCTAssertTrue(full.text.contains("SECRET-AFTER"), full.text)
    }

    /// The speculative snapshot and the diff baselines never cross filters.
    func testSpeculativeSnapshotAndBaselinesRespectFilter() async throws {
        let tab = try await openAgentTab(path: "/agent/act", title: nil)
        let open = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let button = try actRef("button \"Count\"", in: open.text)
        _ = try await agentDriver.click(id(tab), ref: button)  // computes the speculative snapshot (no filter)
        XCTAssertNotNil(agentDriver.state(of: tab)?.actions.speculative)

        let hidden = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: [])
        XCTAssertFalse(agentDriver.lastReadWasSpeculative, "a cached body made without the filter is not served under it")
        XCTAssertTrue(hidden.text.contains("(not granted)"), hidden.text)
        XCTAssertNil(hidden.baseRevision)
        XCTAssertTrue(refs(in: hidden.text.split(separator: "\n").dropFirst().joined(separator: "\n")).isEmpty)

        let back = try await agentDriver.read(id(tab), mode: .overview, ref: nil, allowedFrameOrigins: nil)
        XCTAssertFalse(agentDriver.lastReadWasSpeculative)
        XCTAssertFalse(back.text.contains("(not granted)"))
        XCTAssertNil(back.baseRevision, "the placeholder read is no baseline for the real one")
        XCTAssertFalse(refs(in: back.text.split(separator: "\n").dropFirst().joined(separator: "\n")).isEmpty)
    }

    func testFindHonoursFilter() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let open = try await agentDriver.find(id(tab), query: "inner")
        XCTAssertTrue(open.text.contains("Cross inner"), open.text)

        let filtered = try await agentDriver.find(id(tab), query: "inner", allowedFrameOrigins: [mainOrigin])
        XCTAssertFalse(filtered.text.contains("Cross"), filtered.text)
        XCTAssertTrue(filtered.text.contains("Same inner"), filtered.text)
        XCTAssertTrue(filtered.text.contains("(not granted)"), filtered.text)
        XCTAssertTrue(filtered.text.contains("1 match"), filtered.text)
        // The filter stays for a plain find (it is the tab's filter now).
        let plain = try await agentDriver.find(id(tab), query: "Cross inner")
        XCTAssertTrue(plain.text.contains("0 matches"), plain.text)
        XCTAssertFalse(plain.text.contains("button"), plain.text)
        // Nothing granted: not even the main frame is searched.
        let none = try await agentDriver.find(id(tab), query: "Main", allowedFrameOrigins: [])
        XCTAssertTrue(none.text.contains("0 matches"), none.text)
        XCTAssertTrue(none.text.contains("frame main"), none.text)
    }

    // MARK: target

    func testTargetFieldKindsAndOrigins() async throws {
        let tab = try await openAgentTab(path: "/agent/int-targets", title: "Int Targets")
        try await Task.sleep(for: .milliseconds(150))  // the reveal script flips its type
        let text = try await agentDriver.read(id(tab), mode: .interactive, ref: nil).text
        func kind(_ needle: String, file: StaticString = #filePath, line: UInt = #line) async throws -> AgentTargetInfo {
            let ref = try XCTUnwrap(self.ref(of: needle, in: text), "no ref for \(needle) in\n\(text)", file: file, line: line)
            return try await agentDriver.target(id(tab), ref: ref)
        }
        let expected: [(String, AgentFieldKind)] = [
            ("\"Username\"", .text), ("\"Password\"", .password), ("\"Revealed\"", .password),
            ("\"Card number\"", .card), ("\"Secure thing\"", .card), ("\"CVV\"", .card), ("\"Expiry\"", .card),
            ("\"Sms\"", .oneTimeCode), ("\"Enter your 2FA code\"", .oneTimeCode),
            ("\"Notes\"", .text), ("\"Rich editor\"", .text),
            ("button \"Go ahead\"", .none), ("\"Plain link\"", .none), ("\"Agree\"", .none),
        ]
        for (needle, want) in expected {
            let info = try await kind(needle)
            XCTAssertEqual(info.fieldKind, want, "\(needle) → \(info)")
            XCTAssertTrue(info.isMainFrame, needle)
            XCTAssertEqual(info.frameOrigin, mainOrigin, needle)
        }
    }

    func testTargetFrameOriginsAndStaleRefs() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let text = try await agentDriver.read(id(tab), mode: .interactive, ref: nil).text
        let main = try await agentDriver.target(id(tab), ref: try XCTUnwrap(ref(of: "button \"Main button\"", in: text)))
        XCTAssertTrue(main.isMainFrame)
        XCTAssertEqual(main.frameOrigin, mainOrigin)
        XCTAssertEqual(main.fieldKind, .none)
        let crossRef = try XCTUnwrap(ref(of: "button \"Cross inner\"", in: text))
        let cross = try await agentDriver.target(id(tab), ref: crossRef)
        XCTAssertFalse(cross.isMainFrame)
        XCTAssertEqual(cross.frameOrigin, crossOrigin)
        XCTAssertEqual(cross.ref, crossRef)
        let field = try await agentDriver.target(id(tab), ref: try XCTUnwrap(ref(of: "\"Cross field\"", in: text)))
        XCTAssertEqual(field.fieldKind, .text)
        XCTAssertEqual(field.frameOrigin, crossOrigin)

        // Stale: the document is replaced, the old ref is gone (and a made-up one is too).
        tab.load(fixtureURL("/agent/int-targets"))
        _ = await waitForLoad(of: tab, title: "Int Targets", timeout: 15)
        for stale in [crossRef, AgentRef(rawValue: "b9999"), AgentRef(rawValue: "f77b1")] {
            do {
                _ = try await agentDriver.target(id(tab), ref: stale)
                XCTFail("\(stale) should be stale")
            } catch let error as AgentError {
                XCTAssertEqual(error.code, .staleRef, "\(stale)")
            }
        }
        do {
            _ = try await agentDriver.target(id(tab), ref: AgentRef(rawValue: "not a ref"))
            XCTFail("malformed ref")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .invalidArguments)
        }
    }

    // MARK: Console switch

    func testConsoleSwitchOffCollectsNothingAndDisarms() async throws {
        let settings = AereSettings.shared
        defer { settings.setAgentsConsoleCapture(true) }

        // Off before the page loads: no page-world script at all.
        settings.setAgentsConsoleCapture(false)
        let tab = try await openAgentTab(path: "/agent/act-dev", title: "Act Dev")
        let wrapped = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
        XCTAssertEqual(wrapped, "native", "no capture script with the switch off")
        let text = try await overview(tab)
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Warn and error\"", in: text))
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Throw\"", in: text))
        try await Task.sleep(for: .milliseconds(500))
        let off = try await agentDriver.console(id(tab), since: nil)
        XCTAssertTrue(off.entries.isEmpty, "nothing of the console collected with the switch off: \(off.entries.map(\.text))")

        // On: the next document is captured.
        settings.setAgentsConsoleCapture(true)
        tab.load(fixtureURL("/agent/act-dev"))
        _ = await waitForLoad(of: tab, title: "Act Dev", timeout: 15)
        let wrappedOn = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
        XCTAssertEqual(wrappedOn, "wrapped")
        let text2 = try await overview(tab)
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Warn and error\"", in: text2))
        let deadline = Date().addingTimeInterval(4)
        var on = try await agentDriver.console(id(tab), since: nil)
        while on.entries.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(30))
            on = try await agentDriver.console(id(tab), since: nil)
        }
        XCTAssertFalse(on.entries.isEmpty, "captured with the switch on")

        // Turned off while attached: the running capture is disarmed (the browser's own functions are back).
        settings.setAgentsConsoleCapture(false)
        var native = ""
        let nativeDeadline = Date().addingTimeInterval(4)
        repeat {
            native = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
            if native == "native" { break }
            try await Task.sleep(for: .milliseconds(50))
        } while Date() < nativeDeadline
        XCTAssertEqual(native, "native", "turning the switch off disarms the capture in the current document")
        let before = try await agentDriver.console(id(tab), since: nil).entries.count
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Warn and error\"", in: text2))
        try await Task.sleep(for: .milliseconds(400))
        let afterCount = try await agentDriver.console(id(tab), since: nil).entries.count
        XCTAssertEqual(afterCount, before, "no new console entries after the switch went off")
    }
}
