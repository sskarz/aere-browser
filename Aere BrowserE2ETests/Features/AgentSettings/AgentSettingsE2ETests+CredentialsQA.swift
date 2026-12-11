import AereAgentKit
@testable import Aere_Browser
import Darwin
import Foundation
import os
import XCTest

// MARK: - Raw loopback client (no URLSession: the QA tests send things a browser never would)

nonisolated enum RawLoopback {
    /// Connects, optionally sends `bytes`, reads the answer until the peer closes or `readSeconds` pass. Nil when the
    /// connection was refused (nothing listens).
    static func exchange(port: UInt16, bytes: Data, readSeconds: Double = 2, hostAddress: UInt32 = 0x7f000001) -> String? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: hostAddress.bigEndian)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return nil }
        var timeout = timeval(tv_sec: Int(readSeconds), tv_usec: Int32((readSeconds - Double(Int(readSeconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        if !bytes.isEmpty {
            bytes.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let n = send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    if n <= 0 { break }
                    sent += n
                }
            }
        }
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            reply.append(buffer, count: n)
        }
        return String(decoding: reply, as: UTF8.self)
    }

    static func get(port: UInt16, target: String, extraHeaders: String = "", method: String = "GET") -> String? {
        exchange(port: port, bytes: Data("\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n\(extraHeaders)\r\n".utf8))
    }

    /// "400" from "HTTP/1.1 400 Bad Request…".
    static func status(_ reply: String?) -> String? {
        guard let reply, reply.hasPrefix("HTTP/1.1 ") else { return nil }
        return String(reply.dropFirst(9).prefix(3))
    }

    /// A non-loopback IPv4 address of this Mac (host byte order), nil without a network interface.
    static func nonLoopbackIPv4() -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let flags = Int32(entry.pointee.ifa_flags)
            if let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET), flags & IFF_LOOPBACK == 0, flags & IFF_UP != 0 {
                let value = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                if value != 0 { return value }
            }
            cursor = entry.pointee.ifa_next
        }
        return nil
    }

    /// Opens `count` connections that send nothing; returns their descriptors.
    static func openIdle(port: UInt16, count: Int) -> [Int32] {
        var fds: [Int32] = []
        for _ in 0..<count {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr = in_addr(s_addr: UInt32(0x7f000001).bigEndian)
            let ok = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if ok == 0 { fds.append(fd) } else { close(fd) }
        }
        return fds
    }
}

/// A store that holds every save for a while (a Keychain write that is slow), to race it against a profile deletion.
final class SlowSaveStore: AgentCredentialStore, @unchecked Sendable {
    let base = InMemoryAgentCredentialStore()
    let delay: UInt64
    init(delayMilliseconds: UInt64) { delay = delayMilliseconds * 1_000_000 }
    func credential(provider: AgentProvider, account: String, profileID: UUID) async -> AgentCredential? {
        await base.credential(provider: provider, account: account, profileID: profileID)
    }
    func save(_ credential: AgentCredential, provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        try? await Task.sleep(nanoseconds: delay)
        return await base.save(credential, provider: provider, account: account, profileID: profileID)
    }
    func remove(provider: AgentProvider, account: String, profileID: UUID) async -> Bool {
        await base.remove(provider: provider, account: account, profileID: profileID)
    }
    func accounts(profileID: UUID) async -> [AgentAccountInfo] { await base.accounts(profileID: profileID) }
    func removeAll(profileID: UUID) async { await base.removeAll(profileID: profileID) }
}

/// A store whose secret read waits (a confirmation card nobody has answered yet).
final class SlowAuthorizer: AgentSecretAuthorizer, @unchecked Sendable {
    let nanoseconds: UInt64
    init(milliseconds: UInt64) { nanoseconds = milliseconds * 1_000_000 }
    func authorize(reason: String) async -> Bool {
        try? await Task.sleep(nanoseconds: nanoseconds)
        return true
    }
}

/// (M18 Phase 4, credentials stream QA) Adversarial tests: the loopback receiver under hostile requests, token endpoints
/// that lie, refresh races, the store, credential passing and the Accounts section under rapid and odd input.
extension AgentSettingsE2ETests {
    // MARK: - Loopback receiver

    func testLoopbackReceiverSurvivesHostileRequests() async throws {
        let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "st-good", timeout: 60)
        let port = try await receiver.start()
        let waiter = Task { try await receiver.waitForCode() }
        func status(_ target: String, method: String = "GET", headers: String = "") async -> String? {
            await Task.detached { RawLoopback.status(RawLoopback.get(port: port, target: target, extraHeaders: headers, method: method)) }.value
        }

        try await scenario("anything but a plain GET of the path with the right state is refused and the wait goes on") {
            let post = await status("/cb?code=evil&state=st-good", method: "POST")
            XCTAssertEqual(post, "400")
            let head = await status("/cb?code=evil&state=st-good", method: "HEAD")
            XCTAssertEqual(head, "400")
            let options = await status("/cb?code=evil&state=st-good", method: "OPTIONS")
            XCTAssertEqual(options, "400")
            let lower = await status("/cb?code=evil&state=st-good", method: "get")
            XCTAssertEqual(lower, "400")
            for target in ["/cb/", "//cb", "/cb/../cb", "/CB", "/cb%2F", "/cb/x", "/", "/cb%00"] {
                let answer = await status(target + "?code=evil&state=st-good")
                XCTAssertEqual(answer, "404", target)
            }
            let noState = await status("/cb?code=evil")
            XCTAssertEqual(noState, "400")
            let emptyState = await status("/cb?code=evil&state=")
            XCTAssertEqual(emptyState, "400")
            let upper = await status("/cb?code=evil&state=ST-GOOD")
            XCTAssertEqual(upper, "400", "state is compared exactly")
            let prefix = await status("/cb?code=evil&state=st-goo")
            XCTAssertEqual(prefix, "400")
            let longer = await status("/cb?code=evil&state=st-good-and-more")
            XCTAssertEqual(longer, "400")
            let garbage = await Task.detached { RawLoopback.status(RawLoopback.exchange(port: port, bytes: Data("\u{0}\u{1}\u{2}\r\n\r\n".utf8))) }.value
            XCTAssertEqual(garbage, "400")
        }

        try await scenario("a repeated code or state is ambiguous and refused, whichever comes first") {
            let a = await status("/cb?state=wrong&state=st-good&code=evil")
            XCTAssertEqual(a, "400")
            let b = await status("/cb?state=st-good&state=wrong&code=evil")
            XCTAssertEqual(b, "400", "a good state followed by a second one used to pass")
            let c = await status("/cb?state=st-good&code=one&code=two")
            XCTAssertEqual(c, "400")
        }

        try await scenario("oversized and truncated requests are dropped without ending the wait") {
            let big = "GET /cb?code=x&state=st-good HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 40_000) + "\r\n\r\n"
            let reply = await Task.detached { RawLoopback.exchange(port: port, bytes: Data(big.utf8)) }.value
            XCTAssertTrue(reply == nil || reply == "" || RawLoopback.status(reply) != "200", "an oversized head is never accepted: \(String(describing: reply?.prefix(40)))")
            let huge = await status("/cb?state=st-good&code=" + String(repeating: "c", count: 5_000))
            XCTAssertEqual(huge, "400", "a code beyond 4096 characters is refused")
            let truncated = await Task.detached { RawLoopback.exchange(port: port, bytes: Data("GET /cb?code=x&state=st-good HTT".utf8), readSeconds: 0.3) }.value
            XCTAssertTrue(truncated == nil || truncated == "")
            let noTerminator = await Task.detached { RawLoopback.exchange(port: port, bytes: Data(), readSeconds: 0.3) }.value
            XCTAssertTrue(noTerminator == nil || noTerminator == "")
        }

        try await scenario("an idle-socket flood (slowloris) cannot keep the real callback out") {
            let fds = await Task.detached { RawLoopback.openIdle(port: port, count: 150) }.value
            XCTAssertGreaterThan(fds.count, 50)
            let ok = await status("/cb?code=hello&state=st-good-wrong")
            XCTAssertEqual(ok, "400", "the receiver still answers while flooded")
            for fd in fds { close(fd) }
        }

        try await scenario("the real callback wins, a code with odd characters comes back decoded, the second finds nothing") {
            let odd = await status("/cb?code=a%20b%2Bc%0Ad%F0%9F%98%80%3D&state=st-good")
            XCTAssertEqual(odd, "200")
            let code = try await waiter.value
            XCTAssertEqual(code, "a b+c\nd😀=")
            let second = await Task.detached { RawLoopback.get(port: port, target: "/cb?code=late&state=st-good") }.value
            // Gone = no HTTP answer: refused (nil) or, under load, a connection the closing listener drops unanswered ("").
            XCTAssertTrue(second == nil || second == "", "the listener is gone: \(String(describing: second))")
        }
    }

    func testLoopbackReceiverLifecycleEdges() async throws {
        try await scenario("a callback after the timeout finds nothing; the wait reports timedOut") {
            let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 0.4)
            let port = try await receiver.start()
            do { _ = try await receiver.waitForCode(); XCTFail("must time out") } catch { XCTAssertEqual(error as? AgentSignInError, .timedOut) }
            let late = await Task.detached { RawLoopback.get(port: port, target: "/cb?code=c&state=s") }.value
            XCTAssertNil(late)
            // A wait asked for after the end gets the stored outcome too.
            do { _ = try await receiver.waitForCode(); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .timedOut) }
        }

        try await scenario("cancel before the callback, cancel before start, start twice") {
            let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
            let port = try await receiver.start()
            receiver.cancel()
            let after = await Task.detached { RawLoopback.get(port: port, target: "/cb?code=c&state=s") }.value
            XCTAssertNil(after)
            do { _ = try await receiver.waitForCode(); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .cancelled) }

            let early = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
            early.cancel()
            do { _ = try await early.start(); XCTFail("a cancelled receiver must not start listening") } catch {
                XCTAssertEqual(error as? AgentSignInError, .couldNotListen)
            }

            let twice = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
            let first = try await twice.start()
            do { _ = try await twice.start(); XCTFail("a second listener would leak") } catch {
                XCTAssertEqual(error as? AgentSignInError, .couldNotListen)
            }
            let still = await Task.detached { RawLoopback.status(RawLoopback.get(port: first, target: "/nope")) }.value
            XCTAssertEqual(still, "404", "the first listener is untouched")
            twice.cancel()
        }

        try await scenario("two waits at once: the second is refused, the first still gets the code") {
            let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: nil, timeout: 30)
            let port = try await receiver.start()
            let first = Task { try await receiver.waitForCode() }
            try await Task.sleep(nanoseconds: 100_000_000)
            do { _ = try await receiver.waitForCode(); XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .cancelled) }
            let ok = await Task.detached { RawLoopback.status(RawLoopback.get(port: port, target: "/cb?code=only")) }.value
            XCTAssertEqual(ok, "200")
            let code = try await first.value
            XCTAssertEqual(code, "only")
        }

        try await scenario("task cancellation ends the wait; the provider's error ends it as denied") {
            let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
            _ = try await receiver.start()
            let task = Task { try await receiver.waitForCode() }
            try await Task.sleep(nanoseconds: 100_000_000)
            task.cancel()
            do { _ = try await task.value; XCTFail() } catch { XCTAssertEqual(error as? AgentSignInError, .cancelled) }

            let denied = AgentLoopbackReceiver(path: "/cb", expectedState: nil, timeout: 30)
            let port = try await denied.start()
            let wait = Task { try await denied.waitForCode() }
            let reply = await Task.detached { RawLoopback.status(RawLoopback.get(port: port, target: "/cb?error=access_denied%3Cscript%3E")) }.value
            XCTAssertEqual(reply, "200")
            do { _ = try await wait.value; XCTFail() } catch {
                XCTAssertEqual(error as? AgentSignInError, .denied("access_denied<script>"))
            }
        }

        try await scenario("a callback racing cancel() has exactly one outcome and never crashes") {
            for round in 0..<40 {
                let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
                let port = try await receiver.start()
                let wait = Task { () -> Result<String, Error> in
                    do { return .success(try await receiver.waitForCode()) } catch { return .failure(error) }
                }
                async let callback = Task.detached { RawLoopback.status(RawLoopback.get(port: port, target: "/cb?code=r\(round)&state=s")) }.value
                if round % 2 == 0 { receiver.cancel() } else { try await Task.sleep(nanoseconds: 1_000_000); receiver.cancel() }
                _ = await callback
                switch await wait.value {
                case .success(let code): XCTAssertEqual(code, "r\(round)")
                case .failure(let error): XCTAssertEqual(error as? AgentSignInError, .cancelled)
                }
            }
        }

        try await scenario("it listens on 127.0.0.1 only, also on a fixed port (the real ChatGPT redirect port is fixed)") {
            // Find a free port, then ask for exactly that one.
            let probe = AgentLoopbackReceiver(path: "/cb", expectedState: nil, timeout: 30)
            let free = try await probe.start()
            probe.cancel()
            var fixed: AgentLoopbackReceiver?
            var fixedPort: UInt16 = 0
            for _ in 0..<40 where fixed == nil {
                let candidate = AgentLoopbackReceiver(path: "/cb", expectedState: nil, port: free, timeout: 30)
                if let port = try? await candidate.start() { fixed = candidate; fixedPort = port } else { try await Task.sleep(nanoseconds: 100_000_000) }
            }
            XCTAssertNotNil(fixed, "a receiver on a fixed port must start (it threw EINVAL before)")
            XCTAssertEqual(fixedPort, free)
            let ok = await Task.detached { RawLoopback.status(RawLoopback.get(port: free, target: "/nope")) }.value
            XCTAssertEqual(ok, "404")
            if let other = RawLoopback.nonLoopbackIPv4() {
                let outside = await Task.detached { RawLoopback.exchange(port: free, bytes: Data("GET /cb?code=x HTTP/1.1\r\n\r\n".utf8), readSeconds: 1, hostAddress: other) }.value
                XCTAssertNil(outside, "reachable from another address than 127.0.0.1")
            }
            fixed?.cancel()
        }

        try await scenario("the reply never echoes the request (HTML-escaped constant text)") {
            let receiver = AgentLoopbackReceiver(path: "/cb", expectedState: "s", timeout: 30)
            let port = try await receiver.start()
            let reply = await Task.detached { RawLoopback.get(port: port, target: "/cb?code=<script>alert(1)</script>&state=bad") }.value
            XCTAssertFalse(reply?.contains("<script>") ?? false)
            XCTAssertTrue(reply?.contains("Referrer-Policy: no-referrer") ?? false)
            XCTAssertTrue(reply?.contains("Cache-Control: no-store") ?? false)
            receiver.cancel()
        }
    }

    // MARK: - PKCE

    func testPKCEMeetsRFC7636() async throws {
        try await scenario("the RFC's own test vector") {
            XCTAssertEqual(AgentPKCE.challenge(forVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                           "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        }
        try await scenario("verifiers: 43–128 unreserved characters, never repeated; challenges have no padding") {
            var seen = Set<String>()
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            for _ in 0..<2000 {
                let pkce = AgentPKCE()
                XCTAssertTrue((43...128).contains(pkce.verifier.count))
                XCTAssertTrue(pkce.verifier.unicodeScalars.allSatisfy(allowed.contains))
                XCTAssertEqual(pkce.challenge.count, 43)
                XCTAssertFalse(pkce.challenge.contains("="))
                XCTAssertFalse(pkce.challenge.contains("+") || pkce.challenge.contains("/"))
                XCTAssertTrue(seen.insert(pkce.verifier).inserted)
            }
        }
    }
}
