@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 integration) Sessions pass the session's readable origins to `find`, `batch` and (through `setFrameFilter`)
/// every action, so an ungranted cross-origin frame's text never reaches the agent, even on a tab that was never
/// read. Real `AgentSessionManager` + real `AgentSafety` + the REAL `AgentDriver` on real WebKit frames.
extension AgentSafetyE2ETests {
    /// Real sessions, real safety and the real driver; Agents on. A granted agent tab on A's `/agent/int-frames`
    /// (an iframe from B, never granted, that holds "Frame secret one" and turns "calm" into SECRET-AFTER on Poke).
    private func realDriverFrameTab(level: AgentGrantLevel) async throws -> (AgentSession, WebKitTab) {
        registerSafetyRoutes()
        AgentDriverFixtures.registerIntegration(on: fixtureServer)
        AgentSessionManager.resetForTests()
        AgentSafety.resetForTests()
        let savedDriver = AgentServices.shared.driver
        AgentServices.shared.driver = AgentDriver.shared
        AgentSafety.wireDriver(AgentDriver.shared)
        addTeardownBlock { @MainActor in
            AgentDriver.shared.resetForTests()
            AgentServices.shared.driver = savedDriver
            AgentSafety.resetForTests()
        }
        AereSettings.shared.setAgentsEnabled(true)
        AgentGrantCardView.answerGuardDelay = 0.05
        let session = try await openAgentSession()
        grantDirectly(originA, level, to: session)
        let tab = try await navigateAgent(session, "/agent/int-frames")
        let loaded = await waitUntil(timeout: 10) {
            tab.state.title == "Int Frames" && (AgentDriver.shared.state(of: tab)?.frames.count ?? 0) >= 1
        }
        XCTAssertTrue(loaded, "the page and its cross-origin frame loaded and said hello")
        return (session, tab)
    }

    private func snapshotText(_ result: AgentToolResult) -> String {
        switch result {
        case .snapshot(let snapshot): snapshot.text
        case .reply(let reply): reply.effect + "\n" + (reply.diff ?? "")
        default: ""
        }
    }

    private func refOn(_ needle: String, in text: String) -> String? {
        let regex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9])(?:f\\d+)?[abtcrsomgLxdhie]\\d+(?![A-Za-z0-9])")
        for line in text.split(separator: "\n") where line.contains(needle) && !line.hasPrefix("- ") {
            let string = String(line)
            if let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)),
               let range = Range(match.range, in: string) { return String(string[range]) }
        }
        return nil
    }

    /// `find` through a session on a tab never read: no text of the ungranted frame; the unfiltered driver (control)
    /// does find it on the same page.
    func testSessionFindNeverReturnsUngrantedFrameText() async throws {
        let (session, tab) = try await realDriverFrameTab(level: .read)
        var step = AgentStep(tool: .find)
        step.query = "secret"
        let found = snapshotText(try await session.perform(step))
        XCTAssertFalse(found.localizedCaseInsensitiveContains("Frame secret one"), "frame text leaked:\n\(found)")
        XCTAssertTrue(found.contains("(not granted)"), "the frame is a placeholder:\n\(found)")
        step.query = "Frame button"
        let button = snapshotText(try await session.perform(step))
        XCTAssertFalse(button.contains("button \"Frame button\""), "a ref into the frame leaked:\n\(button)")

        // Control: the page really has the text (driver without a filter, outside any session).
        let control = try await AgentDriver.shared.find(AgentTabID(tab.id), query: "secret", allowedFrameOrigins: nil)
        XCTAssertTrue(control.text.contains("Frame secret one"), control.text)
    }

    /// A granted frame goes on to a site that isn't, and a read that still has the old frame in hand reaches it there.
    func testAFrameThatWentOnToAnotherSiteIsNotReadAsTheOldOne() async throws {
        let (_, tab) = try await realDriverFrameTab(level: .read)
        let webView = try XCTUnwrap(tab.webView), state = try XCTUnwrap(AgentDriver.shared.state(of: tab))
        func frame(from origin: String) -> AgentFrame? {
            state.frames.values.first { AgentDriver.normalizedOrigin($0.info.securityOrigin) == origin }
        }
        func show(_ origin: String) async throws -> AgentFrame {
            _ = try await evaluateJavaScript("document.getElementById('f').src = '\(origin)/agent/int-frame?again'", in: webView)
            let there = await waitUntil(timeout: 10) { frame(from: origin) != nil && state.frames.count == 1 }
            XCTAssertTrue(there, origin)
            return try XCTUnwrap(frame(from: origin))
        }
        let id = AgentTabID(tab.id)
        let granted = try await show(originA)
        let read = try await AgentDriver.shared.read(id, mode: .full, ref: nil, allowedFrameOrigins: [originA])
        XCTAssertTrue(read.text.contains("Frame secret one"), "a granted frame is read:\n\(read.text)")

        // As if the read had begun before the new page said hello.
        let moved = try await show(originB)
        state.frames = [moved.id: AgentFrame(id: moved.id, info: granted.info, path: moved.path)]
        let after = try await AgentDriver.shared.read(id, mode: .full, ref: nil, allowedFrameOrigins: [originA])
        let told = after.text.split(separator: "\n").filter { $0.contains("Frame secret one") }
        XCTAssertFalse(told.isEmpty, "what was read before is gone:\n\(after.text)")
        XCTAssertTrue(told.allSatisfy { $0.hasPrefix("- ") }, after.text)
        state.frames = [moved.id: AgentFrame(id: moved.id, info: granted.info, path: moved.path)]
        let found = try await AgentDriver.shared.find(id, query: "secret", allowedFrameOrigins: [originA])
        XCTAssertFalse(found.text.contains("Frame secret one"), found.text)
    }

    /// `batch` and a single `click` through a session on a tab never read: their diffs leave the frame's new text out.
    func testSessionBatchAndClickDiffsLeaveUngrantedFrameOut() async throws {
        let (session, tab) = try await realDriverFrameTab(level: .act)
        var find = AgentStep(tool: .find)
        find.query = "Poke"
        let found = snapshotText(try await session.perform(find))
        let poke = try XCTUnwrap(refOn("button \"Poke\"", in: found), found)

        var click = AgentStep(tool: .click)
        click.ref = AgentRef(rawValue: poke)
        var batch = AgentStep(tool: .batch)
        batch.steps = [click]
        let batchText = snapshotText(try await session.perform(batch))
        for leaked in ["SECRET-AFTER", "Frame secret one", "Frame button"] {
            XCTAssertFalse(batchText.contains(leaked), "\(leaked) leaked in the batch reply:\n\(batchText)")
        }
        let changed = await waitUntilAsync(timeout: 4) {
            let full = try? await AgentDriver.shared.find(AgentTabID(tab.id), query: "SECRET-AFTER", allowedFrameOrigins: nil)
            return full?.text.contains("1 match") == true
        }
        XCTAssertTrue(changed, "control: the frame did change")

        // A single click on a fresh agent tab (never read): its diff is filtered by the session as well.
        let second = try await navigateAgent(session, "/agent/int-frames")
        let ready = await waitUntil(timeout: 10) {
            second !== tab && second.state.title == "Int Frames" && (AgentDriver.shared.state(of: second)?.frames.count ?? 0) >= 1
        }
        XCTAssertTrue(ready, "a second agent tab")
        let foundAgain = snapshotText(try await session.perform(find))
        var secondClick = AgentStep(tool: .click)
        secondClick.ref = AgentRef(rawValue: try XCTUnwrap(refOn("button \"Poke\"", in: foundAgain), foundAgain))
        secondClick.tab = AgentTabID(second.id)
        let clickText = snapshotText(try await session.perform(secondClick))
        for leaked in ["SECRET-AFTER", "Frame secret one", "Frame button"] {
            XCTAssertFalse(clickText.contains(leaked), "\(leaked) leaked in the click reply:\n\(clickText)")
        }
        let filter = AgentDriver.shared.state(of: second)?.allowedFrameOrigins
        XCTAssertNotNil(filter, "the session put a filter in effect before the click")
        XCTAssertFalse(filter?.contains(originB) ?? true, "B is left out")
    }

    /// With the recording driver: find, batch and every diffing action get the session's set (never nil).
    func testSessionPassesReadableOriginsToFindBatchAndActions() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        _ = try await formTab(session, level: .act)
        var find = AgentStep(tool: .find)
        find.query = "go"
        _ = try await session.perform(find)
        let findSet = try XCTUnwrap(fake.findAllowedOrigins.last ?? nil, "find gets a filter")
        XCTAssertTrue(findSet.contains(originA))
        XCTAssertFalse(findSet.contains(originB))

        _ = try await session.perform(agentStep(.click, ref: "b1"))
        let clickSet = try XCTUnwrap(fake.actionFrameFilters.last ?? nil, "an action sets the filter first")
        XCTAssertEqual(clickSet, [originA])

        var batch = AgentStep(tool: .batch)
        batch.steps = [agentStep(.click, ref: "b1")]
        _ = try await session.perform(batch)
        let batchSet = try XCTUnwrap(fake.batchAllowedOrigins.last ?? nil, "batch gets a filter")
        XCTAssertEqual(batchSet, [originA])

        // Screenshot, console and network don't touch the filter.
        let before = fake.actionFrameFilters.count
        _ = try await session.perform(agentStep(.screenshot))
        XCTAssertEqual(fake.actionFrameFilters.count, before)
    }
}
