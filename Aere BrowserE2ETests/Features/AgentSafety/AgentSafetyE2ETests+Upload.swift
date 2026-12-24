@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Sanskar, 2026-12-23) An agent uploads a file from outside the shared folders when the person presses Allow for that file.
/// Real `AgentSessionManager` + real `AgentSafety` + the REAL `AgentDriver` (docs/features/m18-agent-safety.md "Uploads").
extension AgentSafetyE2ETests {
    private func uploadRig() async throws -> (session: AgentSession, tab: WebKitTab, folder: URL) {
        registerSafetyRoutes()
        AgentSessionManager.resetForTests()
        AgentSafety.resetForTests()
        let savedDriver = AgentServices.shared.driver
        AgentServices.shared.driver = AgentDriver.shared
        AgentSafety.wireDriver(AgentDriver.shared)
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("aere-agent-upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { @MainActor in
            AgentDriver.shared.resetForTests()
            AgentServices.shared.driver = savedDriver
            AgentSafety.resetForTests()
            try? FileManager.default.removeItem(at: folder)
        }
        let b = originB
        nonisolated func page(_ title: String, _ label: String, _ more: String = "") -> LocalHTTPFixtureServer.HTTPResponse {
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head><body>
            <label>\(label) <input type="file" id="up"></label>
            <p id="files">none</p>\(more)
            <script>
            for (const input of document.querySelectorAll('input')) input.addEventListener('change', (e) => {
              document.getElementById('files').textContent = Array.from(e.target.files).map((f) => f.name + ':' + f.size).join(',') || 'none';
            });
            </script></body></html>
            """)
        }
        fixtureServer.registerRoute("/upload/form") { _ in page("Upload Form", "Resume", "<label>Photos <input type=\"file\" id=\"many\" multiple></label><iframe src=\"\(b)/upload/inner\" width=\"600\" height=\"200\"></iframe>") }
        fixtureServer.registerRoute("/upload/inner") { _ in page("Upload Inner", "Scan") }
        AereSettings.shared.setAgentsEnabled(true)
        AgentGrantCardView.answerGuardDelay = 0.05
        let session = try await openAgentSession()
        grantDirectly(originA, .act, to: session)
        grantDirectly(originB, .act, to: session)
        let tab = try await navigateAgent(session, "/upload/form")
        let loaded = await waitUntil(timeout: 10) {
            tab.state.title == "Upload Form" && (AgentDriver.shared.state(of: tab)?.frames.count ?? 0) >= 1
        }
        XCTAssertTrue(loaded, "the page and its frame loaded")
        return (session, tab, folder)
    }

    private func file(_ name: String, _ text: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// `select` on the field called `field` with `paths`, as an agent's own call.
    private func upload(_ paths: [URL], into field: String, _ session: AgentSession) -> Task<AgentToolResult, Error> {
        var step = AgentStep(tool: .select)
        step.ref = AgentRef(rawValue: field)  // by its name on the page
        step.values = paths.map(\.path)
        return performTask(session, step)
    }

    private func shownFiles(_ tab: WebKitTab) async throws -> String {
        try await evaluateJavaScript("document.getElementById('files').textContent", in: try XCTUnwrap(tab.webView)) as? String ?? ""
    }

    /// The card shows the file, its folder and the site; Allow covers that one upload; a no uploads nothing.
    func testAnUploadAsksForEachFileAndEachTime() async throws {
        let (session, tab, folder) = try await uploadRig()
        let resume = try file("resume.txt", "hello", in: folder)

        let first = upload([resume], into: "Resume", session)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .upload(origin: originA, file: resume.path))
        let texts = card.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(texts.contains { $0.contains("“resume.txt”") && $0.contains(AgentOrigin.display(originA)) }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.contains(folder.lastPathComponent) }, "the folder is said: \(texts)")
        XCTAssertTrue(driver.findViews(identifier: "aere.agentGrant.always", in: try XCTUnwrap(card.window)).isEmpty)
        let before = try await shownFiles(tab)
        XCTAssertEqual(before, "none", "nothing goes in before the answer")
        try await answerCard("aere.agentGrant.allow")
        guard case .reply(let reply) = try await first.value else { return XCTFail("no reply") }
        XCTAssertTrue(reply.effect.contains("uploaded resume.txt"), reply.effect)
        let after = try await shownFiles(tab)
        XCTAssertEqual(after, "resume.txt:5")

        // The same file again is a new question; no is final for the call.
        _ = try await evaluateJavaScript("document.getElementById('files').textContent = 'none'; 0", in: try XCTUnwrap(tab.webView))
        let second = upload([resume], into: "Resume", session)
        _ = try await waitForCard()
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(second, .notGranted)
        let refused = try await shownFiles(tab)
        XCTAssertEqual(refused, "none")
        let rows = await AereAppController.shared.store?.agentAuditAll(profileID: nil).filter { $0.sessionID == session.id } ?? []
        let asked = rows.filter { $0.action == "card upload resume.txt \(originA)" }.map(\.decision).sorted()
        XCTAssertEqual(asked, ["asked:act", "asked:deny"])

        // Two files: two questions. A field that takes one file is said before anyone is asked.
        let photo = try file("photo.jpg", "jpg", in: folder)
        let both = upload([resume, photo], into: "Photos", session)
        let one = try await waitForCard()
        XCTAssertEqual(one.question, .upload(origin: originA, file: resume.path))
        try await answerCard("aere.agentGrant.allow")
        let two = try await waitForCardChange(from: one)
        XCTAssertEqual(two.question, .upload(origin: originA, file: photo.path))
        try await answerCard("aere.agentGrant.allow")
        _ = try await both.value
        let many = try await shownFiles(tab)
        XCTAssertEqual(many, "resume.txt:5,photo.jpg:3")
        let shown = safety.presenter.shownCount
        await expectFailure(upload([resume, photo], into: "Resume", session), .invalidArguments)
        XCTAssertEqual(safety.presenter.shownCount, shown)
    }

    /// (Review) The answer is kept nowhere, so the card goes when the call that asked is cancelled: an Allow would do nothing.
    func testAnUploadCardGoesWithItsCall() async throws {
        let (session, _, folder) = try await uploadRig()
        let resume = try file("resume.txt", "hello", in: folder)
        let call = upload([resume], into: "Resume", session)
        _ = try await waitForCard()
        call.cancel()
        await expectFailure(call, .cancelled)
        let gone = await waitUntil(timeout: 5) { self.safety.presenter.shownCard == nil && self.safety.presenter.pendingCount == 0 }
        XCTAssertTrue(gone)
        let again = upload([resume], into: "Resume", session)
        _ = try await waitForCard()
        XCTAssertEqual(safety.presenter.pendingCount, 1, "one question, not two")
        try await answerCard("aere.agentGrant.allow")
        _ = try await again.value
    }

    /// (Play-test) A very long name is cut in the middle, its ending kept, so the site still fits in the title.
    func testALongFileNameLeavesRoomForTheSite() {
        let name = String(repeating: "a-very-long-name-", count: 12) + "final.pdf"
        let short = AgentGrantCardView.fileName("/tmp/" + name, limit: 48)
        XCTAssertEqual(short.count, 48)
        XCTAssertTrue(short.hasPrefix("a-very-long") && short.hasSuffix("final.pdf") && short.contains("…"), short)
        XCTAssertEqual(AgentGrantCardView.fileName("/tmp/resume.txt", limit: 48), "resume.txt")
    }

    /// A shared folder's files need no question; a frame of another site is named on the card.
    func testUploadsFromASharedFolderAndIntoAFrame() async throws {
        let (session, tab, folder) = try await uploadRig()
        let scan = try file("scan.txt", "scan", in: folder)
        XCTAssertTrue(AgentSafety.grantUploadFolder(folder, for: session.id))
        _ = try await upload([scan], into: "Resume", session).value
        XCTAssertEqual(safety.presenter.shownCount, 0)
        let shown = try await shownFiles(tab)
        XCTAssertEqual(shown, "scan.txt:4")
        guard case .reply(let inFrame) = try await upload([scan], into: "Scan", session).value else { return XCTFail("no reply") }
        XCTAssertTrue(inFrame.effect.contains("uploaded scan.txt"), inFrame.effect)
        XCTAssertEqual(safety.presenter.shownCount, 0, "a frame of another site takes a shared folder's file without a card too")

        AgentSafety.revokeUploadFolders(for: session.id)
        let framed = upload([scan], into: "Scan", session)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .upload(origin: originB, file: scan.path), "the frame's site gets the file")
        try await answerCard("aere.agentGrant.allow")
        guard case .reply(let reply) = try await framed.value else { return XCTFail("no reply") }
        XCTAssertTrue(reply.effect.contains("uploaded scan.txt"), reply.effect)
    }

    /// What was on the card is what goes in: another file behind the same path, or another page by then, gets nothing.
    func testAnUploadIsForTheFileAndThePageOnTheCard() async throws {
        let (session, tab, folder) = try await uploadRig()
        let secret = try file("secret.txt", "top secret", in: folder)
        let notes = try file("notes.txt", "notes", in: folder)
        let link = folder.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)

        let linked = upload([link], into: "Resume", session)
        let card = try await waitForCard()
        XCTAssertEqual(card.question, .upload(origin: originA, file: secret.path), "a link is asked about as the file it leads to")
        try await answerCard("aere.agentGrant.deny")
        await expectFailure(linked, .notGranted)

        let swapped = upload([notes], into: "Resume", session)
        _ = try await waitForCard()
        try FileManager.default.removeItem(at: notes)
        try FileManager.default.createSymbolicLink(at: notes, withDestinationURL: secret)
        try await answerCard("aere.agentGrant.allow")
        await expectFailure(swapped, .notGranted)
        // Another plain file put in its place.
        try FileManager.default.removeItem(at: notes)
        try Data("notes".utf8).write(to: notes)
        let replaced = upload([notes], into: "Resume", session)
        _ = try await waitForCard()
        try FileManager.default.removeItem(at: notes)
        try FileManager.default.copyItem(at: secret, to: notes)
        try await answerCard("aere.agentGrant.allow")
        await expectFailure(replaced, .notGranted)
        let shown = try await shownFiles(tab)
        XCTAssertEqual(shown, "none")

        let moved = upload([secret], into: "Resume", session)
        _ = try await waitForCard()
        tab.load(fixtureURL("/upload/inner"))
        let other = await waitUntil(timeout: 8) { tab.state.title == "Upload Inner" }
        XCTAssertTrue(other)
        try await answerCard("aere.agentGrant.allow")
        do {
            _ = try await moved.value
            XCTFail("the page is another one by then")
        } catch {}
        let there = try await shownFiles(tab)
        XCTAssertEqual(there, "none")
    }
}
