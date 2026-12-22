@testable import Aere_Browser
import Foundation
import XCTest

/// (M18 Phase 2, grants-enforcement) The activity log: one row per call and per gate decision, no typed text in any
/// column, read / page / export / clear, 30-day pruning.
extension AgentSafetyE2ETests {
    /// Audited the way a session would: through the checker the contract gives it, with real authorizations.
    func testAuditRowsHoldNoTypedTextAnywhere() async throws {
        let session = try startSafety()
        let driver = SafetyFakeDriver()
        AgentServices.shared.driver = driver
        let rig = try await makeRig(urlA("/safety/fields"), session: session)
        preGrant(originA, .act, session: session)
        driver.targets["b1"] = AgentTargetInfo(ref: "b1", frameOrigin: originA, isMainFrame: true, fieldKind: .text)
        driver.targets["b2"] = AgentTargetInfo(ref: "b2", frameOrigin: originA, isMainFrame: true, fieldKind: .text)
        driver.targets["b3"] = AgentTargetInfo(ref: "b3", frameOrigin: originA, isMainFrame: true, fieldKind: .text)
        driver.targets["b9"] = AgentTargetInfo(ref: "b9", frameOrigin: originA, isMainFrame: true, fieldKind: .password)
        let checker = try XCTUnwrap(AgentSafetyServices.checker)
        let secret = "s3cr3t-Typed-Text-9f2"

        func call(_ step: AgentStep) async {
            do {
                let auth = try await checker.authorize(step, on: rig.tab, session: session)
                checker.audit(step, on: rig.tab, session: session, decision: "allowed", authorization: auth)
            } catch let error as AgentError {
                checker.audit(step, on: rig.tab, session: session, decision: "denied:\(error.code.rawValue)", authorization: nil)
            } catch {
                XCTFail("\(error)")
            }
        }
        var type = AgentStep(tool: .type)
        type.ref = "b1"
        type.text = secret
        await call(type)
        var fill = AgentStep(tool: .fill)
        fill.fields = ["b1", "b2", "b3"].map { AgentFillField(ref: AgentRef(rawValue: $0), value: secret) }
        await call(fill)
        var secretField = AgentStep(tool: .type)
        secretField.ref = "b9"
        secretField.text = secret
        await call(secretField)
        var navigate = AgentStep(tool: .navigate)
        navigate.url = "\(originA)/safety/home?token=\(secret)&q=1#\(secret)"
        await call(navigate)
        var find = AgentStep(tool: .find)
        find.query = secret
        await call(find)
        var run = AgentStep(tool: .run)
        run.js = "window.k='\(secret)'"
        await call(run)
        var click = AgentStep(tool: .click)
        click.ref = "b1"
        await call(click)

        let rows = await auditRows(session: session)
        XCTAssertEqual(rows.count, 7)
        let actions = rows.map(\.action)
        XCTAssertTrue(actions.contains("type b1 len=\(secret.count) field=text"), "\(actions)")
        XCTAssertTrue(actions.contains("fill 3 fields (text, text, text)"), "\(actions)")
        XCTAssertTrue(actions.contains("navigate \(originA)/safety/home"), "\(actions)")
        XCTAssertTrue(actions.contains("click b1"), "\(actions)")
        XCTAssertTrue(rows.contains { $0.action == "type b9 len=\(secret.count) field=password" && $0.decision == "denied:blocked" }, "\(actions)")
        XCTAssertTrue(rows.allSatisfy { $0.agent == "Claude Code" && $0.sessionID == session.id && $0.profileID == session.profileID })
        XCTAssertTrue(rows.allSatisfy { $0.origin == originA }, "\(rows.map { $0.origin ?? "nil" })")
        XCTAssertTrue(rows.contains { $0.grantScope == .session })
        let raw = try await rawAuditText()
        XCTAssertFalse(raw.isEmpty)
        XCTAssertFalse(raw.contains(secret), "typed text, queries and fragments must not be in any column")
        XCTAssertFalse(raw.contains("token="), "no query string")
        XCTAssertFalse(raw.contains("4111"), "no field values")
    }

    func testAuditReadPageExportClearAndPrune() async throws {
        let session = try startSafety()
        let store = try XCTUnwrap(AereAppController.shared.store)
        let now = Date()
        for index in 0..<5 {
            safety.writeAudit(session: session, tool: .read, origin: originA, action: "read overview", decision: "allowed", scope: .task,
                              at: now.addingTimeInterval(TimeInterval(-index * 60)))
        }
        safety.writeAudit(session: session, tool: .click, origin: originB, action: "click b1", decision: "denied:notGranted", scope: nil,
                          at: now.addingTimeInterval(-40 * 24 * 3600))
        safety.writeAudit(session: session, tool: .read, origin: originA, action: "read text", decision: "allowed", scope: .folder,
                          at: now.addingTimeInterval(-29 * 24 * 3600))
        let awaited6 = await store.agentAuditCount()
        XCTAssertEqual(awaited6, 7)

        // Retention: 30 days.
        safety.pruneAuditNow(now: now)
        var all = await safety.auditEntries(profileID: nil, before: nil, limit: 100)
        XCTAssertEqual(all.count, 6, "the 40-day-old row is pruned, the 29-day-old one stays")
        XCTAssertFalse(all.contains { $0.action == "click b1" })
        XCTAssertEqual(all.map(\.at), all.map(\.at).sorted(by: >), "newest first")

        // Paging.
        let first = await safety.auditEntries(profileID: nil, before: nil, limit: 3)
        XCTAssertEqual(first.count, 3)
        let second = await safety.auditEntries(profileID: nil, before: first.last?.at, limit: 10)
        XCTAssertEqual(second.count, 3)
        XCTAssertTrue(Set(first.compactMap(\.id)).isDisjoint(with: Set(second.compactMap(\.id))))
        let other = await safety.auditEntries(profileID: UUID(), before: nil, limit: 10)
        XCTAssertTrue(other.isEmpty, "one profile's rows only")

        // Export: JSON Lines, one entry per line, nothing but the entry's own fields.
        let data = await safety.exportAudit(profileID: session.profileID)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 6)
        for line in lines {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertTrue(Set(["profileID", "sessionID", "agent", "at", "tool", "action", "decision"]).isSubset(of: Set(object.keys)))
            XCTAssertEqual(object["agent"] as? String, "Claude Code")
        }
        let empty = await safety.exportAudit(profileID: UUID())
        XCTAssertTrue(empty.isEmpty)

        // Clear Browsing Data's range: rows at or after `since` go.
        await safety.clearAudit(since: now.addingTimeInterval(-90))
        all = await safety.auditEntries(profileID: nil, before: nil, limit: 100)
        XCTAssertEqual(all.count, 4, "the rows from the last 90 seconds are gone (2 of 6)")
        await safety.clearAudit(since: nil)
        let awaited7 = await store.agentAuditCount()
        XCTAssertEqual(awaited7, 0)
    }

    /// Calls and gate decisions both leave a row; the session's own decision text is kept (and bounded to one line).
    func testGateAndCallRowsShareTheLog() async throws {
        let session = try startSafety()
        let rig = try await gatedRig(session: session)
        rig.tab.load(urlA("/safety/redirect-to-b"))
        // (2026-12-18) The hop to another site asks on a card now; Deny writes its row.
        try await answerCard("aere.agentGrant.deny")
        try await settle()
        var step = AgentStep(tool: .read)
        step.mode = .text
        safety.audit(step, on: rig.tab, session: session, decision: "allowed\nsecond line", authorization: nil)
        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("gate navigation \(originA)/safety/redirect-to-b") && $0.decision == "allowed" }, "\(rows.map(\.action))")
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("gate redirect") && $0.decision == "asked:deny" }, "\(rows.map(\.decision))")
        let read = try XCTUnwrap(rows.first { $0.action == "read text" })
        XCTAssertFalse(read.decision.contains("\n"))
        XCTAssertEqual(read.origin, originA)
    }
}
