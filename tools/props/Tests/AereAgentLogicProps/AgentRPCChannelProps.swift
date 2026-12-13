import Foundation
import Testing
import TearPBT
import TearPBTSwiftTesting
@testable import AereAgentLogic

// Properties of "Aere AgentKit/AgentRPCChannel.swift" (symlinked into AereAgentLogic; the program behind it is the
// FakeAgentChatProcess stub, which never answers on its own).

/// How one request ended.
enum Outcome: Sendable, Equatable, CustomStringConvertible {
    case result(Int?)
    case rpcError(Int)
    case timedOut
    case closed
    case other(String)

    var description: String {
        switch self {
        case .result(let v): "result(\(v.map(String.init) ?? "nil"))"
        case .rpcError(let c): "rpcError(\(c))"
        case .timedOut: "timedOut"
        case .closed: "closed"
        case .other(let s): "other(\(s))"
        }
    }
}

func outcome(of body: () async throws -> AgentJSON?) async -> Outcome {
    do {
        let value = try await body()
        return .result((value?.value as? NSNumber)?.intValue)
    } catch let error as AgentRPCError {
        return .rpcError(error.code)
    } catch AgentChatError.closed {
        return .closed
    } catch AgentChatError.protocolError(let text) where text.contains("took longer than") {
        return .timedOut
    } catch {
        return .other("\(error)")
    }
}

final class Outcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Outcome] = []
    func add(_ o: Outcome) { lock.withLock { list.append(o) } }
    var all: [Outcome] { lock.withLock { list } }
    var count: Int { lock.withLock { list.count } }
}

// MARK: - Timeouts always fire (the timer-ordering bug fixed in 362eae2)

/// A burst of concurrent requests with tiny timeouts; the agent answers some of them (by id) at the same time.
struct Burst: Sendable, CustomStringConvertible {
    var timeouts: [Double]
    var answers: [Int]
    var description: String { "timeouts \(timeouts) answers \(answers)" }

    static let gen = Gen.record { d in
        let timeouts = try d.draw(Gen.array(Gen.constantFrom([0, 0, 0, 0.001, 0.002]), minLength: 1, maxLength: 48))
        let answers = try d.draw(Gen.array(Gen.int(in: 1...timeouts.count), maxLength: timeouts.count / 3))
        return Burst(timeouts: timeouts, answers: answers)
    }
}

/// Every request with a timeout resolves (by its answer or its timeout) well within the limit. Before 362eae2 the
/// timer Task started before the request was in `pending`; a timer that fired first found nothing to fail and the
/// request hung until the program exited. Swift's scheduler isn't under tear's control, so this is a stress
/// property: a failure is statistical, and replaying its token re-runs the same burst, not the same interleaving.
@Test(.tearProperty(maxRuns: 400))
func timedRequestsAlwaysResolve() async throws {
    try await checkPropertyAsync(Burst.gen) { cx, burst in
        let channel = AgentRPCChannel(sendsVersionMember: true)
        let outcomes = Outcomes()
        let hung = Outcomes()
        let n = burst.timeouts.count
        await withTaskGroup(of: Void.self) { group in
            for (index, timeout) in burst.timeouts.enumerated() {
                group.addTask {
                    outcomes.add(await outcome { try await channel.request("probe", ["i": index], timeout: timeout) })
                }
            }
            group.addTask {
                for id in burst.answers {
                    channel.complete(id: id, result: AgentJSON(id), error: nil)
                    await Task.yield()
                }
            }
            group.addTask {
                let deadline = ContinuousClock.now + .seconds(2)
                while outcomes.count < n, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                if outcomes.count < n {
                    for _ in 0..<(n - outcomes.count) { hung.add(.other("hung")) }
                    channel.failAll(AgentChatError.closed)  // frees the stuck ones so the group can end
                }
            }
        }
        cx.collect(hung.count == 0 ? "all resolved" : "hung")
        try cx.assert(hung.count == 0, "\(hung.count) of \(n) timed requests never resolved (timeouts ≤ 2 ms, waited 2 s)")
        let all = outcomes.all
        try cx.assert(all.count == n, "\(all.count) outcomes for \(n) requests")
        var seen = Set<Int>()
        for o in all {
            switch o {
            case .timedOut: break
            case .result(let id?):
                try cx.assert(burst.answers.contains(id), "result \(id) was never sent")
                try cx.assert(seen.insert(id).inserted, "answer \(id) resolved two requests")
            default: try cx.fail("unexpected outcome \(o)")
            }
        }
    }
}

// MARK: - Sequential model: requests, answers, unknown ids, the program's exit

enum RPCOp: Sendable, CustomStringConvertible {
    case request
    case complete(pick: Int, ok: Bool)
    case completeUnknown
    case exit

    var description: String {
        switch self {
        case .request: "request"
        case .complete(let pick, let ok): "complete(#\(pick), \(ok ? "ok" : "error"))"
        case .completeUnknown: "completeUnknown"
        case .exit: "exit"
        }
    }

    static let gen = Gen.frequency([
        (4, Gen.constantFrom([RPCOp.request])),
        (4, Gen.record { d in RPCOp.complete(pick: try d.draw(Gen.int(in: 0...7)), ok: try d.draw(Gen.bool())) }),
        (1, Gen.constantFrom([RPCOp.completeUnknown])),
        (1, Gen.constantFrom([RPCOp.exit])),
    ])
}

/// The id the channel gave the newest request, read from the line it wrote.
func lastSentID(_ process: AgentChatProcess) -> Int? {
    guard let line = process.sentLines.last,
          let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
    return object["id"] as? Int
}

/// Each request ends with exactly its own answer (result or error answer); unknown ids change nothing; the
/// program's exit (`process` ends, then `failAll(.closed)` as the clients do) ends every open request with
/// `.closed`, and later requests fail with `.closed` at once.
@Test(.tearProperty(maxRuns: 300))
func requestsEndWithTheirOwnAnswer() async throws {
    try await checkPropertyAsync(Gen.array(RPCOp.gen, maxLength: 40)) { cx, ops in
        let channel = AgentRPCChannel(sendsVersionMember: false)
        var tasks: [Int: Task<Outcome, Never>] = [:]
        var expected: [Int: Outcome] = [:]
        var open: [Int] = []
        var exited = false
        for (step, op) in ops.enumerated() {
            switch op {
            case .request:
                if exited {
                    let o = await outcome { try await channel.request("m", [:], timeout: nil) }
                    try cx.assert(o == .closed, "step \(step): a request after exit gave \(o)")
                    continue
                }
                let before = channel.process.sentLines.count
                let task = Task { await outcome { try await channel.request("m", ["step": step], timeout: nil) } }
                let deadline = ContinuousClock.now + .seconds(2)
                while channel.process.sentLines.count == before, ContinuousClock.now < deadline { await Task.yield() }
                guard let id = lastSentID(channel.process), channel.process.sentLines.count > before else {
                    try cx.fail("step \(step): the request was never written")
                    return
                }
                tasks[id] = task
                open.append(id)
            case .complete(let pick, let ok):
                guard !open.isEmpty else { continue }
                let id = open.remove(at: pick % open.count)
                if ok {
                    channel.complete(id: id, result: AgentJSON(id), error: nil)
                    expected[id] = .result(id)
                } else {
                    channel.complete(id: id, result: nil, error: AgentRPCError(code: id, message: "no"))
                    expected[id] = .rpcError(id)
                }
            case .completeUnknown:
                channel.complete(id: 1_000_000 + step, result: AgentJSON(0), error: nil)
            case .exit:
                channel.process.exit()
                channel.failAll(AgentChatError.closed)
                for id in open { expected[id] = .closed }
                open = []
                exited = true
            }
        }
        channel.failAll(AgentChatError.closed)
        for id in open { expected[id] = .closed }
        for (id, task) in tasks.sorted(by: { $0.key < $1.key }) {
            let got = await task.value
            try cx.assert(got == expected[id], "request \(id) ended with \(got), expected \(expected[id].map(\.description) ?? "?")")
        }
    }
}

// MARK: - Parsing lines from the agent

/// A JSON value for message bodies.
indirect enum J: Sendable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([J]), object([String: J])

    var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): b
        case .int(let i): i
        case .double(let d): d
        case .string(let s): s
        case .array(let a): a.map(\.any)
        case .object(let o): o.mapValues(\.any)
        }
    }

    static func gen(depth: Int = 2) -> Gen<J> {
        let leaves: [Gen<J>] = [
            Gen.constantFrom([J.null]),
            Gen.bool().map { J.bool($0) },
            Gen.int(in: -1_000_000...1_000_000).map { J.int($0) },
            Gen.float64(in: -1e9...1e9).map { J.double($0) },
            Gen.string(maxLength: 12, charset: .unicode).map { J.string($0) },
        ]
        guard depth > 0 else { return Gen.oneOf(leaves) }
        return Gen.oneOf(leaves + [
            Gen.array(gen(depth: depth - 1), maxLength: 3).map { J.array($0) },
            Gen.array(Gen.record { d in (try d.draw(Gen.string(maxLength: 6, charset: .alphanumeric)), try d.draw(gen(depth: depth - 1))) }, maxLength: 3)
                .map { J.object(Dictionary($0, uniquingKeysWith: { a, _ in a })) },
        ])
    }
}

func encodeJSON(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]) }

/// What a string looks like after a trip through JSONSerialization. Foundation drops a string value that starts with
/// U+FEFF (`"\u{FEFF}"` reads back as `""`; macOS 27.2 Foundation, not Aere), so expectations go through this.
func viaFoundation(_ text: String) -> String {
    let data = encodeJSON([text])
    return ((try? JSONSerialization.jsonObject(with: data)) as? [String])?.first ?? "<lost>"
}

@Test(.tearProperty(maxRuns: 3000))
func parseNeverCrashesAndNonObjectsAreInvalid() throws {
    let gen = Gen.oneOf([
        Gen.bytes(maxLength: 64),
        Gen.string(maxLength: 40, charset: .unicode).map { Data($0.utf8) },
        J.gen().map { encodeJSON($0.any) },
    ])
    try checkProperty(gen) { cx, data in
        let message = AgentRPCChannel.parse(data)
        let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if !(parsed is [String: Any]) {
            guard case .invalid = message else { try cx.fail("non-object \(String(decoding: data, as: UTF8.self)) parsed as \(message)"); return }
        }
    }
}

/// A response the channel's own `encode` could carry: integer id, result or error.
@Test(.tearProperty(maxRuns: 3000))
func responsesKeepTheirIdResultAndError() throws {
    let gen = Gen.record { d in
        (id: try d.draw(Gen.int(in: 0...Int(Int32.max))), isError: try d.draw(Gen.bool()), body: try d.draw(J.gen()),
         code: try d.draw(Gen.int(in: -40000...40000)), message: try d.draw(Gen.string(maxLength: 20, charset: .unicode)),
         version: try d.draw(Gen.bool()))
    }
    try checkProperty(gen) { cx, v in
        var object: [String: Any] = ["id": v.id]
        if v.version { object["jsonrpc"] = "2.0" }
        if v.isError { object["error"] = ["code": v.code, "message": v.message] } else { object["result"] = v.body.any }
        let message = AgentRPCChannel.parse(AgentRPCChannel.encode(object))
        guard case .response(let id, let result, let error) = message else { try cx.fail("parsed as \(message)"); return }
        try cx.assert(id == v.id, "id \(id) != \(v.id)")
        if v.isError {
            try cx.assert(error == AgentRPCError(code: v.code, message: viaFoundation(v.message)), "error \(String(describing: error))")
            try cx.assert(result == nil, "an error answer carried a result")
        } else {
            try cx.assert(error == nil, "a result answer carried an error")
            // The body as Foundation itself reads it back (e.g. -0.0 is written "-0" and read as 0).
            let reread = (try? JSONSerialization.jsonObject(with: encodeJSON([v.body.any]))) as? [Any]
            let expected = (try? JSONSerialization.data(withJSONObject: reread ?? [], options: [.sortedKeys]))
            let got = (try? JSONSerialization.data(withJSONObject: [result?.value ?? NSNull()], options: [.sortedKeys]))
            try cx.assert(expected == got, "result changed")
        }
    }
}

/// Requests and notifications from the agent: a method plus an id that is text or a number (never a boolean), or
/// no id / null for a notification.
@Test(.tearProperty(maxRuns: 3000))
func requestsAndNotificationsFromTheAgent() throws {
    let gen = Gen.record { d in
        (method: try d.draw(Gen.string(maxLength: 16, charset: .unicode)), id: try d.draw(Gen.oneOf([J.gen(depth: 0), Gen.constantFrom([J.null])]).map { Optional($0) }),
         hasID: try d.draw(Gen.bool()), params: try d.draw(J.gen()))
    }
    try checkProperty(gen) { cx, v in
        var object: [String: Any] = ["method": v.method, "params": v.params.any]
        if v.hasID, let id = v.id { object["id"] = id.any }
        let message = AgentRPCChannel.parse(encodeJSON(object))
        switch (v.hasID ? v.id : nil) {
        case nil, .null?:
            guard case .notification(let method, _) = message else { try cx.fail("expected a notification, got \(message)"); return }
            try cx.assert(method == viaFoundation(v.method), "method changed")
        case .bool?:
            guard case .invalid = message else { try cx.fail("a boolean id gave \(message)"); return }
        default:
            guard case .request(_, let method, _) = message else { try cx.fail("expected a request, got \(message)"); return }
            try cx.assert(method == viaFoundation(v.method), "method changed")
        }
    }
}

/// KNOWN ISSUE (found by this property, not fixed in the app): a response must name its request by number, but
/// `parse` reads the id with `object["id"] as? Int`, and Foundation bridges a JSON boolean to Int. So
/// `{"id":true,"result":…}` resolves request 1 and `{"id":false,…}` request 0. The request branch already rejects
/// boolean ids (CFBooleanGetTypeID); the response branch doesn't. Shrunk counterexample: `{"id":false,"result":1}`
/// parsed as `.response(id: 0)`. Low severity: it needs an agent that sends a boolean id.
/// When this starts passing, `withKnownIssue` reports it: drop the wrapper then.
@Test(.tearProperty(maxRuns: 500))
func responseIdsAreNeverBooleans() throws {
    withKnownIssue("AgentRPCChannel.parse accepts a boolean response id") {
        try checkProperty(Gen.record { d in (try d.draw(Gen.bool()), try d.draw(Gen.bool())) }) { cx, v in
            let (flag, isError) = v
            let object: [String: Any] = isError ? ["id": flag, "error": ["code": 1, "message": "x"]] : ["id": flag, "result": 1]
            let line = encodeJSON(object)
            if case .response(let id, _, _) = AgentRPCChannel.parse(line) {
                try cx.fail("\(String(decoding: line, as: UTF8.self)) parsed as a response to request \(id)")
            }
        }
    }
}

// MARK: - AgentChatText.line

@Test(.tearProperty(maxRuns: 3000))
func chatLineIsOneCleanShortLine() throws {
    let gen = Gen.oneOf([
        Gen.string(maxLength: 400, charset: .unicode),
        Gen.array(Gen.constantFrom(["a", " ", "\t", "\n", "\r\n", "\u{2028}", "\u{2029}", "\u{200B}", "\u{200D}", "\u{202E}",
                                    "\u{0000}", "\u{0085}", "\u{00A0}", "\u{0301}", "é", "👩‍💻", "  "]), maxLength: 400).map { $0.joined() },
        longWords,
    ])
    try checkProperty(gen) { cx, text in
        let line = AgentChatText.line(text)
        try cx.assert(line.count <= 300, "\(line.count) characters")
        for scalar in line.unicodeScalars {
            let category = scalar.properties.generalCategory
            try cx.assert(![.control, .format, .lineSeparator, .paragraphSeparator].contains(category),
                          "kept U+\(String(scalar.value, radix: 16)) (\(category))")
        }
        try cx.assert(!line.contains("  ") && !line.hasPrefix(" "), "unfolded spaces in \(escaped(line))")
    }
}

/// Text long enough to be cut at 300 characters.
let longWords = Gen.array(Gen.string(minLength: 1, maxLength: 12, charset: .alphanumeric), minLength: 25, maxLength: 80)
    .map { $0.joined(separator: " \n") }

/// KNOWN ISSUE (found by this property, not fixed in the app): `AgentChatText.line` folds whitespace and then cuts
/// to 300 characters, so when the cut lands just after a word the line ends in a space, and cleaning it again
/// changes it. Smallest case: 299 × "a" + " b" gives 299 × "a" + " " (300 characters). The shrunk counterexample
/// tear printed was ~40 short words joined by " \n". Cosmetic: a trailing space in a failure message.
/// When this starts passing, `withKnownIssue` reports it: drop the wrapper then.
@Test(.tearProperty(maxRuns: 1000))
func chatLineNeverEndsInASpace() throws {
    withKnownIssue("AgentChatText.line can end in a space after the 300-character cut") {
        try checkProperty(longWords) { cx, text in
            let line = AgentChatText.line(text)
            try cx.assert(!line.hasSuffix(" "), "ends in a space: \(escaped(line))")
            try cx.assert(AgentChatText.line(line) == line, "not idempotent: \(escaped(line))")
        }
    }
}

func escaped(_ text: String) -> String {
    text.unicodeScalars.map { $0.value >= 0x20 && $0.value < 0x7F ? String($0) : "\\u{\(String($0.value, radix: 16))}" }.joined()
}
