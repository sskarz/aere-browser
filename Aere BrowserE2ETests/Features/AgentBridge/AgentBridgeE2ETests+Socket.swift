@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp) The socket follows Settings ▸ Agents; only the embedded helper gets in; the helper starts
/// Aere when nothing listens (a fake launcher here) or explains why it can't; oversize frames close the connection.
extension AgentBridgeE2ETests {
    private func mode(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode
    }

    /// Off: no socket file. On: a socket, 0600, in a 0700 folder; an MCP connection works. Off again: the file is gone
    /// and the live connection is closed (the helper exits).
    func testSocketFollowsTheAgentsSwitch() async throws {
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertFalse(AgentBridgeServer.shared.isRunning, "nothing listens while Agents are off")
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))

        try await startAgents()
        let fileMode = try XCTUnwrap(mode(of: socketPath))
        XCTAssertEqual(fileMode & S_IFMT, S_IFSOCK, "a socket")
        XCTAssertEqual(fileMode & 0o777, 0o600)
        let folderMode = try XCTUnwrap(mode(of: (socketPath as NSString).deletingLastPathComponent))
        XCTAssertEqual(folderMode & 0o777, 0o700)

        let client = try mcpClient()
        let reply = await client.initialize()
        XCTAssertNotNil(reply?["result"], "initialize answered through the helper")
        _ = await waitUntil(timeout: 5) { AgentBridgeServer.shared.connectionCount == 1 }
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 1)

        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath), "the socket file is removed")
        let code = await waitForExit(client.helper)
        XCTAssertEqual(code, 0, "the helper ends when Aere closes the connection")
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 0)
        XCTAssertNil(consent.shownCard, "Agents off: the waiting consent card is gone")

        // On again (same launch): listening again, a stale socket file would have been replaced.
        try await startAgents()
        XCTAssertTrue(AgentBridgeServer.shared.isRunning)
    }

    /// Only Aere's own helper may connect: the test host itself (Aere's own signature, not the helper's) and
    /// /usr/bin/nc (an Apple binary) both get one error line and are closed, before anything they send is read.
    func testForeignPeersAreRefused() async throws {
        try await startAgents()

        // 1. This process connects directly.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(connected, 0)
        let hello = Data(#"{"hello":{"protocol":1,"mode":"cli","parent":"x","argv":["tabs"]}}"#.utf8 + [0x0A])
        _ = hello.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        let received = await Task.detached { () -> String in
            var data = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                data.append(contentsOf: chunk[0..<count])
            }
            return String(decoding: data, as: UTF8.self)
        }.value
        Darwin.close(fd)
        XCTAssertTrue(received.contains("\"notAllowed\""), received)
        XCTAssertTrue(received.contains("Only Aere's own aere helper may connect."), received)
        XCTAssertFalse(received.contains("ready"))
        _ = await waitUntil(timeout: 3) { AgentBridgeServer.shared.refusedPeers == 1 }
        XCTAssertEqual(AgentBridgeServer.shared.refusedPeers, 1)
        XCTAssertEqual(AgentBridgeServer.shared.hellos.count, 0, "the refused peer's hello was never read")

        // 2. A real foreign binary.
        let nc = BridgeHelperProcess(helper: URL(fileURLWithPath: "/usr/bin/nc"), arguments: ["-U", socketPath],
                                     environment: ["HOME": tempHome.path, "PATH": "/usr/bin:/bin"], directory: tempHome)
        try nc.start()
        helpers.append(nc)
        nc.writeLine(["hello": ["protocol": 1, "mode": "mcp", "parent": "nc"]])
        _ = await waitUntil(timeout: 5) { nc.stdoutText.contains("notAllowed") }
        XCTAssertTrue(nc.stdoutText.contains("Only Aere's own aere helper may connect."), nc.stdoutText)
        nc.closeInput()
        _ = await waitUntil(timeout: 3) { AgentBridgeServer.shared.refusedPeers == 2 }
        XCTAssertEqual(AgentBridgeServer.shared.refusedPeers, 2)
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 0)

        // 3. The real helper passes the same check.
        let client = try mcpClient()
        let reply = await client.initialize()
        XCTAssertNotNil(reply?["result"], "the embedded helper is let in")
        XCTAssertEqual(AgentBridgeServer.shared.refusedPeers, 2)
        print("AGENT-METRIC bridge.peerCheck refused=\(AgentBridgeServer.shared.refusedPeers) last=\"\(AgentBridgeServer.shared.lastRefusal ?? "")\"")
    }

    /// Nothing listens: the helper runs the launcher once (the fake one: a marker file, never the app), keeps trying,
    /// and gets in once Aere listens on that path. With AERE_HELPER_NO_LAUNCH=1: no launch, exit 3 for the command
    /// line, and an MCP fallback that says why.
    func testHelperStartsAereWhenNothingListens() async throws {
        try await startAgents()
        allowAlways(cliClientID, name: "Aere Browser Dev (aere command line)")
        let lonelyPath = tempHome.appendingPathComponent("later.sock").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: lonelyPath))

        let started = Date()
        let helper = try launchHelper(["tabs"], env: environment(socket: lonelyPath, ["AERE_HELPER_CONNECT_TIMEOUT": "20"]))
        helper.closeInput()
        let launched = await waitUntil(timeout: 10) { FileManager.default.fileExists(atPath: self.launchMarker.path) }
        XCTAssertTrue(launched, "the helper ran the launcher")
        let marker = try String(contentsOf: launchMarker, encoding: .utf8)
        XCTAssertEqual(marker.trimmingCharacters(in: .whitespacesAndNewlines),
                       Bundle.main.bundleURL.resolvingSymlinksInPath().path, "with the app's path")
        XCTAssertNil(helper.exitCode, "still waiting for Aere")

        // "Aere starts": the bridge listens on the helper's path.
        try AgentBridgeServer.shared.start(path: lonelyPath)
        let code = await waitForExit(helper, timeout: 20)
        XCTAssertEqual(code, 0, helper.stderrText)
        XCTAssertTrue(helper.stdoutText.contains("tabs: none yet"), helper.stdoutText)
        let lines = try String(contentsOf: launchMarker, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1, "launched once")
        print("AGENT-METRIC bridge.launchPath ms=\(Int(Date().timeIntervalSince(started) * 1000))")
        try FileManager.default.removeItem(at: launchMarker)

        // No launch allowed.
        let deadPath = tempHome.appendingPathComponent("dead.sock").path
        let noLaunch = environment(socket: deadPath, ["AERE_HELPER_NO_LAUNCH": "1"])
        let cli = try await runCLI(["read"], env: noLaunch)
        XCTAssertEqual(cli.code, 3)
        XCTAssertTrue(cli.stderr.contains("Aere isn't reachable: open Aere and turn on Settings > Agents > Let coding agents use Aere."),
                      cli.stderr)
        XCTAssertEqual(cli.stdout, "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchMarker.path), "no launch")

        let fallback = try mcpClient(env: noLaunch)
        let initialize = await fallback.initialize(version: "2025-03-26")
        let result = try XCTUnwrap(initialize?["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertTrue((result["instructions"] as? String ?? "").contains("Aere isn't reachable"))
        let list = await fallback.request("tools/list")
        XCTAssertEqual(((list?["result"] as? [String: Any])?["tools"] as? [Any])?.count, 0)
        let call = await fallback.request("tools/call", ["name": "read", "arguments": [:] as [String: Any]])
        let error = try XCTUnwrap(call?["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32002)
        XCTAssertTrue((error["message"] as? String ?? "").contains("Settings > Agents"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchMarker.path), "no launch")
        fallback.helper.closeInput()
        let fallbackCode = await waitForExit(fallback.helper)
        XCTAssertEqual(fallbackCode, 0)

        // Offline basics.
        let help = try await runCLI(["help"], env: noLaunch)
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("navigate <url> [--new-tab]"))
        let bare = try await runCLI([], env: noLaunch)
        XCTAssertEqual(bare.code, 64)
        AgentBridgeServer.shared.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: lonelyPath), "stop removes the socket file")
    }

    /// A frame over 8 MiB is a protocol error: Aere answers -32700 and closes; the helper exits.
    func testOversizeFrameClosesTheConnection() async throws {
        try await startAgents()
        let client = try mcpClient()
        _ = await client.initialize()
        var big = Data(#"{"jsonrpc":"2.0","id":99,"method":"ping","params":{"pad":""#.utf8)
        big.append(Data(repeating: 0x61, count: AgentBridgeLimits.maxLineBytes + 16))
        big.append(Data("\"}}\n".utf8))
        client.helper.write(big)
        let code = await waitForExit(client.helper, timeout: 20)
        XCTAssertEqual(code, 0)
        let error = client.helper.takeLine { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 }
        XCTAssertNotNil(error, "a parse error for the oversize line: \(client.helper.stdoutText.prefix(400))")
        _ = await waitUntil(timeout: 3) { AgentBridgeServer.shared.connectionCount == 0 }
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 0)
    }
}
