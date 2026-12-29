@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp QA) Connection life: a hello that never comes, 17 connections, a client that disappears
/// mid-call, Agents switched off mid-call, rapid reconnects, and a stale / hostile file at the socket path.
extension AgentBridgeE2ETests {
    /// Reads from `fd` until end of file or `timeout` (off the main actor); returns what came and whether it ended.
    private func drain(_ fd: Int32, timeout: TimeInterval) async -> (text: String, ended: Bool) {
        await Task.detached { () -> (String, Bool) in
            var data = Data()
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&item, 1, 100)
                if ready > 0 {
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                    if count <= 0 { return (String(decoding: data, as: UTF8.self), true) }
                    data.append(contentsOf: chunk[0..<count])
                }
            }
            return (String(decoding: data, as: UTF8.self), false)
        }.value
    }

    private func attach(_ fd: Int32) -> AgentBridgeClient {
        let box = AgentBridgeClientBox()
        let connection = AgentBridgeConnection(fd: fd) { event in
            DispatchQueue.main.async { MainActor.assumeIsolated { box.client?.handle(event) } }
        }
        let client = AgentBridgeClient(connection: connection, server: AgentBridgeServer.shared, caller: nil)
        box.client = client
        connection.start()
        return client
    }

    /// A connection that never says hello (or trickles half of one) is closed after the deadline; a real hello in time
    /// keeps the connection open well past it.
    func testQAHelloDeadline() async throws {
        AgentBridgeClient.helloTimeout = 0.4
        for partial in [nil, #"{"hello":{"protocol":1,"mo"#] as [String?] {
            var pair: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
            let client = attach(pair[0])
            if let partial { _ = partial.withCString { Darwin.write(pair[1], $0, strlen($0)) } }
            let result = await drain(pair[1], timeout: 5)
            XCTAssertTrue(result.ended, "the silent connection is closed (partial hello: \(partial != nil))")
            XCTAssertTrue(result.text.contains("No hello arrived in time"), result.text)
            if case .closed = client.mode {} else { XCTFail("the client is closed") }
            Darwin.close(pair[1])
        }
        // A hello in time: the deadline doesn't touch the connection.
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let client = attach(pair[0])
        let hello = Data((#"{"hello":{"protocol":1,"mode":"mcp","parent":"qa"}}"# + "\n").utf8)
        _ = hello.withUnsafeBytes { Darwin.write(pair[1], $0.baseAddress, $0.count) }
        let result = await drain(pair[1], timeout: 1.2)
        XCTAssertTrue(result.text.contains("ready"), result.text)
        XCTAssertFalse(result.ended, "still open after the deadline passed")
        client.end(forced: false)
        Darwin.close(pair[1])
        AgentBridgeClient.helloTimeout = 10
    }

    /// With room for 16, 16 helpers connect; the 17th is told it is busy; when some leave a new one gets in.
    func testQAConnectionLimit() async throws {
        let most = AgentBridgeLimits.maxConnections
        AgentBridgeLimits.maxConnections = 16
        addTeardownBlock { AgentBridgeLimits.maxConnections = most }
        try await startAgents()
        var clients: [BridgeMCPClient] = []
        for _ in 0..<16 { clients.append(try mcpClient()) }
        let full = await waitUntil(timeout: 30) { AgentBridgeServer.shared.connectionCount == 16 }
        XCTAssertTrue(full, "16 connected (\(AgentBridgeServer.shared.connectionCount))")
        let extra = try launchHelper(["mcp"])
        _ = await waitUntil(timeout: 10) { AgentBridgeServer.shared.refusedBusy == 1 }
        XCTAssertEqual(AgentBridgeServer.shared.refusedBusy, 1)
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 16)
        _ = await waitUntil(timeout: 10) { extra.stderrText.contains("already has 16") }
        XCTAssertTrue(extra.stderrText.contains("already has 16"), extra.stderrText)
        // The refused helper still answers as the offline fallback.
        let fallback = BridgeMCPClient(helper: extra)
        let init1 = await fallback.initialize()
        XCTAssertNotNil(init1?["result"])
        for client in clients.prefix(4) { client.helper.closeInput() }
        let freed = await waitUntil(timeout: 15) { AgentBridgeServer.shared.connectionCount == 12 }
        XCTAssertTrue(freed, "closing four frees four (\(AgentBridgeServer.shared.connectionCount))")
        let again = try mcpClient()
        let reply = await again.initialize()
        XCTAssertNotNil(reply?["result"], "a new helper gets in")
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 13)
        AereSettings.shared.setAgentsEnabled(false)
        for client in clients { _ = await waitForExit(client.helper, timeout: 15) }
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 0)
    }

    /// The agent vanishes while a call runs (process killed): the call and the session end, Aere keeps serving.
    /// Agents switched off mid-call: same, and the helper exits 0.
    func testQADisconnectAndSwitchOffMidCall() async throws {
        allowAlways("claude code", name: "Claude Code")
        try await startAgents()
        try await grantFixtureOrigin()
        let victim = try mcpClient()
        _ = await victim.initialize()
        _ = await victim.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString])
        fake.holds["find"] = 20
        victim.send("tools/call", ["name": "find", "arguments": ["query": "slow"]], id: 9)
        _ = await waitUntil(timeout: 10) { self.fake.calls.contains("find slow") }
        XCTAssertEqual(openSessionIDs.count, 1)
        victim.helper.process.terminate()  // SIGTERM: the helper dies without a goodbye
        let closed = await waitUntil(timeout: 10) { self.openSessionIDs.isEmpty }
        XCTAssertTrue(closed, "the session ends with the connection")
        XCTAssertEqual(AgentBridgeServer.shared.connectionCount, 0)
        XCTAssertTrue(AgentMCPServer.liveServers.isEmpty, "no server left behind")
        XCTAssertFalse(fake.completed.contains("find slow"), "the call was cancelled")

        fake.holds = [:]
        let next = try mcpClient()
        _ = await next.initialize()
        let navigate = await next.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString])
        XCTAssertNotNil(navigate, "Aere serves the next agent")

        fake.holds["find"] = 20
        next.send("tools/call", ["name": "find", "arguments": ["query": "slower"]], id: 10)
        _ = await waitUntil(timeout: 10) { self.fake.calls.contains("find slower") }
        AereSettings.shared.setAgentsEnabled(false)
        let code = await waitForExit(next.helper, timeout: 15)
        XCTAssertEqual(code, 0)
        XCTAssertNil(next.helper.takeLine { $0["id"] as? Int == 10 }, "no answer is sent after Agents went off")
        _ = await waitUntil(timeout: 10) { self.openSessionIDs.isEmpty }
        XCTAssertEqual(openSessionIDs, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    /// 15 connect / call / vanish cycles leave no connection, session or server behind.
    func testQARapidReconnects() async throws {
        allowAlways("claude code", name: "Claude Code")
        try await startAgents()
        try await grantFixtureOrigin()
        for round in 0..<15 {
            let client = try mcpClient()
            _ = await client.initialize()
            let tabs = await client.call("tabs")
            XCTAssertNotNil(tabs, "round \(round)")
            if round % 2 == 0 { client.helper.process.terminate() } else { client.helper.closeInput() }
        }
        let clean = await waitUntil(timeout: 20) {
            AgentBridgeServer.shared.connectionCount == 0 && self.openSessionIDs.isEmpty && AgentMCPServer.liveServers.isEmpty
        }
        XCTAssertTrue(clean, "connections \(AgentBridgeServer.shared.connectionCount), sessions \(openSessionIDs.count), servers \(AgentMCPServer.liveServers.count)")
    }

    // MARK: The path

    private func prepareFolder() throws -> String {
        let folder = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// A regular file, a symlink (to a victim file, dangling) at the socket path is never replaced or written through:
    /// start fails with an error and nothing listens. A stale socket file (no listener) is replaced.
    func testQAStalePathsAtStart() async throws {
        _ = try prepareFolder()
        let victim = tempHome.appendingPathComponent("victim.txt")
        try "keep me".write(to: victim, atomically: true, encoding: .utf8)

        for kind in ["file", "symlink", "dangling", "directory"] {
            switch kind {
            case "file": try "not a socket".write(toFile: socketPath, atomically: true, encoding: .utf8)
            case "symlink": try FileManager.default.createSymbolicLink(atPath: socketPath, withDestinationPath: victim.path)
            case "dangling": try FileManager.default.createSymbolicLink(atPath: socketPath, withDestinationPath: tempHome.appendingPathComponent("nowhere").path)
            default: try FileManager.default.createDirectory(atPath: socketPath, withIntermediateDirectories: false)
            }
            AereSettings.shared.setAgentsEnabled(true)
            let failed = await waitUntil(timeout: 5) { AgentBridgeFeature.lastStartError != nil }
            XCTAssertTrue(failed, "\(kind): start refused")
            XCTAssertFalse(AgentBridgeServer.shared.isRunning, "\(kind): nothing listens")
            XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep me", "\(kind): nothing written through")
            var info = stat()
            XCTAssertEqual(lstat(socketPath, &info), 0, "\(kind): the thing is still there")
            if kind == "file" { XCTAssertEqual(try String(contentsOfFile: socketPath, encoding: .utf8), "not a socket") }
            // The helper pointed at it says Aere isn't reachable (and never launches anything).
            let helper = try await runCLI(["tabs"], env: environment(socket: socketPath, ["AERE_HELPER_NO_LAUNCH": "1"]))
            XCTAssertEqual(helper.code, 3, "\(kind): \(helper.stderr)")
            AereSettings.shared.setAgentsEnabled(false)
            try? FileManager.default.removeItem(atPath: socketPath)
            AgentBridgeFeature.resetForTests()
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: launchMarker.path), "no launcher ran")

        // A stale socket (bound once, nobody listening) is replaced.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        Darwin.close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath), "a stale socket file")
        try await startAgents()
        XCTAssertTrue(AgentBridgeServer.shared.isRunning)
        XCTAssertNil(AgentBridgeFeature.lastStartError)
        let client = try mcpClient()
        let reply = await client.initialize()
        XCTAssertNotNil(reply?["result"], "a helper connects to the replaced socket")
    }

    /// The helper's own view of a bad `AERE_SOCKET`: a directory, a regular file, a dangling link, a 300-character path,
    /// `--socket` without a path; a symlink to the live socket works.
    func testQAHelperSocketPaths() async throws {
        allowAlways(cliClientID, name: "x")
        try await startAgents()
        let noLaunch = ["AERE_HELPER_NO_LAUNCH": "1"]
        let file = tempHome.appendingPathComponent("plain.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let dangling = tempHome.appendingPathComponent("dangling.sock")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: tempHome.appendingPathComponent("gone"))
        for path in [tempHome.path, file.path, dangling.path, "/" + String(repeating: "a", count: 300), "/nonexistent/dir/x.sock"] {
            let result = try await runCLI(["tabs"], env: environment(socket: path, noLaunch))
            XCTAssertEqual(result.code, 3, "\(path.prefix(40)): \(result.stderr)")
            XCTAssertTrue(result.stderr.contains("isn't reachable"), result.stderr)
        }
        let noValue = try await runCLI(["--socket"])
        XCTAssertEqual(noValue.code, 64)
        let link = tempHome.appendingPathComponent("live.sock")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: socketPath))
        try await grantFixtureOrigin()
        let viaLink = try await runCLI(["tabs"], env: environment(socket: link.path, noLaunch))
        XCTAssertEqual(viaLink.code, 0, viaLink.stderr)
        // Agents off: a command line start with the launcher unavailable exits 3 quickly (and says what to do).
        AereSettings.shared.setAgentsEnabled(false)
        let off = try await runCLI(["tabs"], env: environment(noLaunch))
        XCTAssertEqual(off.code, 3)
        XCTAssertTrue(off.stderr.contains("Let coding agents use Aere"), off.stderr)
    }
}
