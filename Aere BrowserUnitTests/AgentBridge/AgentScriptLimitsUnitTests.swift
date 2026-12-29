@testable import Aere_Browser
import Foundation
import XCTest

/// (Security audit SEC-G4) `browser_script` children are capped: each holds one of the bridge's
/// `AgentBridgeLimits.maxConnections` slots for as long as it runs, so a connection runs at most two at once and Aere at
/// most sixteen, whatever the connections.
@MainActor
final class AgentScriptLimitsUnitTests: AereUnitTestCase {
    func testSlotsRefuseBeyondTheirLimitAndComeBack() {
        let slots = AgentScriptSlots(limit: 2)
        XCTAssertTrue(slots.acquire())
        XCTAssertTrue(slots.acquire())
        XCTAssertFalse(slots.acquire(), "a third is refused")
        XCTAssertEqual(slots.running, 2, "a refusal takes nothing")
        slots.release()
        XCTAssertEqual(slots.running, 1)
        XCTAssertTrue(slots.acquire(), "a slot given back can be taken again")
        slots.release()
        slots.release()
        slots.release()
        XCTAssertEqual(slots.running, 0, "never below zero")
        XCTAssertTrue(slots.acquire())
    }

    func testLimitsStayUnderTheBridgesConnections() {
        XCTAssertEqual(AgentMCPServer.maxRunningScripts, 2)
        XCTAssertEqual(AgentScriptRunner.slots.limit, 16)
        XCTAssertLessThan(AgentScriptRunner.slots.limit, AgentBridgeLimits.maxConnections)
        XCTAssertLessThanOrEqual(AgentMCPServer.maxRunningScripts, AgentScriptRunner.slots.limit)
    }

    /// A connection with two scripts running is told to wait: a tool error, at once, and no child is started.
    func testAConnectionsThirdScriptIsRefused() throws {
        var lines: [Data] = []
        let server = AgentMCPServer(send: { make in lines.append(make()) }, close: {})
        XCTAssertTrue(server.scriptSlots.acquire())
        XCTAssertTrue(server.scriptSlots.acquire())
        let globalBefore = AgentScriptRunner.slots.running
        server.receive(Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(AgentMCPTools.scriptTool)","arguments":{"code":"1"}}}"#.utf8))
        XCTAssertEqual(lines.count, 1, "answered at once")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(lines.first)) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 7)
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, AgentMCPServer.scriptBusyMessage)
        XCTAssertEqual(server.scriptSlots.running, 2, "the refusal took no slot")
        XCTAssertEqual(AgentScriptRunner.slots.running, globalBefore, "no child was started")
        server.scriptSlots.release()
        server.scriptSlots.release()
    }
}
