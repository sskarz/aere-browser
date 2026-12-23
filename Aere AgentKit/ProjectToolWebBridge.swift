//
//  ProjectToolWebBridge.swift
//  AereAgentKit
//
//  (Project tools, 2026-12-22) A project's tool at a web address, for an agent that talks to it over stdin and stdout:
//  MCP's "Streamable HTTP" transport (specification 2025-11-25, transports). Each line the agent writes is one POST; an
//  answer is one JSON message, or a stream of them (server-sent events). Doing this in Aere's helper rather than handing
//  the address to the agent keeps the key out of the agent's hands (Antigravity saves the headers it is given, in plain
//  text), and makes every agent work with every such server the same way.
//
//    - The session id and the protocol version the server names in its answer to `initialize` go with every later POST.
//    - `initialize` and notifications are sent one after the other, before anything that follows them; requests run
//      side by side, as the agent sent them.
//    - A server that forgot the session (404) gets a new one, once, and the request is sent again.
//    - A request that can't be answered gets an error of its own, in words, so an agent never waits for ever.
//    - A redirect to another site isn't followed: the key would go with it.
//    - A sign-in that ran out (401) is renewed by Aere, once for each request, and the request is sent again: Aere alone has
//      what renews it (`ProjectToolAccount`), so this side only ever has the token of the moment.
//    - When `initialize` doesn't work, the agent has a server with no tools here that says why, as for a program that
//      can't start (HelperProjectTool.swift): a tool never stops a chat.
//
//  Not done: the separate GET stream (a server's messages outside any request) and picking a broken stream up again.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Server-sent events, a chunk at a time: gives the `data` of each finished event.
nonisolated public struct ServerSentEventParser: Sendable {
    public static let maxEventBytes = 32 * 1024 * 1024
    private var line = Data()
    private var data: [Data] = []
    private var dataBytes = 0
    private var lastWasReturn = false

    public init() {}

    public mutating func add(_ chunk: Data) -> [Data] {
        var events: [Data] = []
        for byte in chunk {
            // A line ends with \n, \r or \r\n.
            if byte == 0x0A, lastWasReturn { lastWasReturn = false; continue }
            lastWasReturn = byte == 0x0D
            if byte == 0x0A || byte == 0x0D {
                if let event = endLine() { events.append(event) }
            } else if line.count < Self.maxEventBytes {
                line.append(byte)
            }
        }
        return events
    }

    private mutating func endLine() -> Data? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            defer { data.removeAll(); dataBytes = 0 }
            let event = Data(data.joined(separator: [0x0A]))
            return event.isEmpty ? nil : event
        }
        let field = Data("data:".utf8)
        guard line.starts(with: field), dataBytes + line.count <= Self.maxEventBytes else { return nil }
        var value = line.dropFirst(field.count)
        if value.first == 0x20 { value = value.dropFirst() }
        data.append(Data(value))
        dataBytes += value.count
        return nil
    }
}

nonisolated public final class ProjectToolWebBridge: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// How long a server may be silent in the middle of a request (tools can take minutes), and for the short ones.
    public static let requestSilence: TimeInterval = 600
    public static let shortSilence: TimeInterval = 60
    /// Under the 30 s an agent gets to open a session: some wait for their MCP servers in it.
    public static let helloSilence: TimeInterval = 20
    public static let maxBodyBytes = 64 * 1024 * 1024

    /// Something the person has to know: why it couldn't be opened, or that it wants a sign-in.
    public struct Problem: Equatable, Sendable {
        public var why: String
        /// Signing in would solve it.
        public var signIn: ProjectToolSignInChallenge?
        /// It was open: this is about one of its calls.
        public var isOpen = false

        public init(why: String, signIn: ProjectToolSignInChallenge? = nil, isOpen: Bool = false) {
            self.why = why
            self.signIn = signIn
            self.isOpen = isOpen
        }
    }

    /// What came of asking for the next sign-in.
    public enum Renewal: Equatable, Sendable {
        /// The headers with it.
        case headers([String: String])
        /// There is none: the person has to sign in again.
        case over
        /// It didn't work this time, and that says nothing about the sign-in: why, in a sentence.
        case later(String)
    }

    /// What one POST carries and what came back so far. Unchecked: one owner at a time touches it (its task's delegate
    /// calls, which come in order, then the reopening queue); `isSettled` is under `lock`.
    private final class Exchange: @unchecked Sendable {
        let body: Data
        /// The request's id as JSON text (nil: a notification, or the agent's answer to a request of the server).
        let id: Any?
        let isInitialize: Bool
        /// The session's opening again after the server forgot it: its answer isn't the agent's.
        let isReopening: Bool
        var mayRetry: Bool
        var sessionID: String?
        var status = 0
        var isStream = false
        var received = Data()
        var parser = ServerSentEventParser()
        var answered = false
        /// Its answer is out (or won't come): nobody waits for it any more, also when the server keeps the stream open.
        var isSettled = false
        /// Where the server sent the request on to, when that wasn't followed.
        var redirect: URL?
        /// Where the server sent the request on to, when that is followed: the same request goes there next.
        var next: URL?
        var hops = 0
        var isRunning = false
        /// The service's `WWW-Authenticate`.
        var wants: String?
        /// Which headers it went with, and whether it is on its second ones.
        var headersCount = 0
        var hasNewHeaders = false
        /// Its sign-in couldn't be renewed just now.
        var later: String?
        var startedAt = Date()
        let done = DispatchSemaphore(value: 0)

        init(body: Data, id: Any?, isInitialize: Bool, isReopening: Bool, mayRetry: Bool) {
            self.body = body
            self.id = id
            self.isInitialize = isInitialize
            self.isReopening = isReopening
            self.mayRetry = mayRetry
        }
    }

    private let url: URL
    private let output: @Sendable (Data) -> Void
    /// Once per `initialize` that failed, and once for each kind of sign-in that a call turned out to need.
    private let failed: @Sendable (Problem) -> Void
    /// Asks for the next sign-in. Only for a tool the person signed in to.
    private let renew: (@Sendable () -> Renewal)?
    private let lock = NSLock()
    private var headers: [String: String]
    private var headersCount = 0
    /// The last try that brought no headers: also the answer for the requests that were under way with the same ones.
    private var notRenewed: (headersCount: Int, at: Date, why: Renewal)?
    /// The person was told of it: a sign-in it wants (false), one that allows more (true).
    private var askedFor: Set<Bool> = []
    private var exchanges: [Int: Exchange] = [:]
    private var sessionID: String?
    private var protocolVersion: String?
    private var initializeBody: Data?
    /// Why `initialize` didn't work: the agent then has a server with no tools here, which stops no chat.
    private var failure: String?
    private let running = DispatchGroup()
    /// One session is opened again at a time.
    private let reopening = DispatchQueue(label: "aere.project-tool.reopen")
    private let renewing = DispatchQueue(label: "aere.project-tool.renew")
    private var session: URLSession!

    /// `output` gets one JSON message at a time, without a newline; it may be called from any thread, never twice at once.
    public init(url: URL, headers: [String: String], renew: (@Sendable () -> Renewal)? = nil,
                failed: @escaping @Sendable (Problem) -> Void = { _ in },
                output: @escaping @Sendable (Data) -> Void) {
        self.url = url
        self.headers = headers
        self.renew = renew
        self.failed = failed
        let gate = NSLock()
        self.output = { line in
            gate.lock()
            defer { gate.unlock() }
            output(line)
        }
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 16
        configuration.timeoutIntervalForRequest = Self.requestSilence
        configuration.timeoutIntervalForResource = 24 * 3600
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: From the agent

    /// One line of the agent's. Returns once it may send the next one.
    public func send(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return write(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error."]])
        }
        let method = message["method"] as? String
        let id = method == nil ? nil : message["id"].flatMap { $0 is NSNull ? nil : $0 }
        let isInitialize = method == "initialize"
        if isInitialize { lock.withLock { initializeBody = line; sessionID = nil; protocolVersion = nil; failure = nil } }
        if !isInitialize, let failure = lock.withLock({ failure }) { return answerWithout(method: method, id: id, failure) }
        let exchange = Exchange(body: line, id: id, isInitialize: isInitialize, isReopening: false, mayRetry: !isInitialize)
        start(exchange)
        // (In order, as the protocol wants it; but a server that never ends its answer to a notification can't hold the rest.)
        if isInitialize { exchange.done.wait() } else if id == nil { _ = exchange.done.wait(timeout: .now() + 10) }
    }

    /// The agent is done: waits a little for what still runs, and tells the server the session is over.
    public func finish(waiting seconds: TimeInterval) {
        _ = running.wait(timeout: .now() + seconds)
        if let id = lock.withLock({ sessionID }) {
            var request = URLRequest(url: url, timeoutInterval: 2)
            request.httpMethod = "DELETE"
            apply(to: &request, sessionID: id)
            let done = DispatchSemaphore(value: 0)
            session.dataTask(with: request) { _, _, _ in done.signal() }.resume()
            _ = done.wait(timeout: .now() + 2)
        }
        session.invalidateAndCancel()
    }

    // MARK: Requests

    private func apply(to request: inout URLRequest, sessionID: String?) {
        for (name, value) in lock.withLock({ headers }) { request.setValue(value, forHTTPHeaderField: name) }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version = lock.withLock({ protocolVersion }) { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
    }

    private func start(_ exchange: Exchange, at address: URL? = nil) {
        if !exchange.isRunning { running.enter() }
        exchange.isRunning = true
        exchange.startedAt = Date()
        var request = URLRequest(url: address ?? url, timeoutInterval: exchange.isInitialize ? Self.helloSilence : exchange.id == nil ? Self.shortSilence : Self.requestSilence)
        request.httpMethod = "POST"
        request.httpBody = exchange.body
        (exchange.sessionID, exchange.headersCount) = lock.withLock { (sessionID, headersCount) }
        apply(to: &request, sessionID: exchange.sessionID)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        lock.withLock { exchanges[task.taskIdentifier] = exchange }
        task.resume()
    }

    private func exchange(of task: URLSessionTask) -> Exchange? { lock.withLock { exchanges[task.taskIdentifier] } }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let sameSite = request.url.map { $0.host()?.lowercased() == url.host()?.lowercased() && $0.port == url.port
            && ($0.scheme == url.scheme || $0.scheme == "https") } ?? false
        // Never by `URLSession` itself: it would turn some into a GET, which loses the message, and whether the headers go
        // along would be its choice.
        if let exchange = exchange(of: task) {
            if sameSite, [301, 302, 307, 308].contains(response.statusCode), exchange.hops < 3 {
                exchange.next = request.url
            } else {
                exchange.redirect = request.url
            }
        }
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let exchange = exchange(of: dataTask), let http = response as? HTTPURLResponse {
            exchange.status = http.statusCode
            exchange.wants = http.value(forHTTPHeaderField: "WWW-Authenticate")
            exchange.isStream = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("text/event-stream")
                && (200..<300).contains(http.statusCode)
            if exchange.isInitialize, let id = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !id.isEmpty {
                lock.withLock { sessionID = id }
            }
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let exchange = exchange(of: dataTask) else { return }
        if exchange.isStream {
            for event in exchange.parser.add(data) { take(event, for: exchange) }
        } else if exchange.received.count + data.count <= Self.maxBodyBytes {
            exchange.received.append(data)
        } else {
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let exchange = lock.withLock({ exchanges.removeValue(forKey: task.taskIdentifier) }) else { return }
        // (`URLSession` answers one task's calls in order, so nothing else touches `exchange` now.)
        if let next = exchange.next, error == nil {
            exchange.next = nil
            exchange.hops += 1
            exchange.received = Data()
            return start(exchange, at: next)
        }
        if exchange.status == 404, exchange.mayRetry, exchange.sessionID != nil {
            exchange.mayRetry = false
            reopening.async { [self] in
                if lock.withLock({ sessionID == exchange.sessionID }) { reopen() }
                start(again: exchange)
            }
            return
        }
        if exchange.status == 401, renew != nil, !exchange.hasNewHeaders {
            exchange.hasNewHeaders = true
            renewing.async { [self] in
                guard hasNewerHeaders(than: exchange) else { return conclude(exchange, error) }
                exchange.received = Data()
                exchange.status = 0
                exchange.hops = 0
                start(exchange)
            }
            return
        }
        conclude(exchange, error)
    }

    /// One after the other: of several requests that were refused together, the first gets the next sign-in for all.
    private func hasNewerHeaders(than exchange: Exchange) -> Bool {
        if lock.withLock({ headersCount > exchange.headersCount }) { return true }
        var renewal = lock.withLock { notRenewed.flatMap { $0.headersCount == headersCount && $0.at > exchange.startedAt ? $0.why : nil } }
        if renewal == nil { renewal = renew?() }
        switch renewal ?? .over {
        case .headers(let fresh):
            lock.withLock { headers = fresh; headersCount += 1; askedFor = [] }
            return true
        case .later(let why):
            exchange.later = why
        case .over:
            break
        }
        lock.withLock { notRenewed = (headersCount, Date(), renewal ?? .over) }
        return false
    }

    /// Whether a sign-in is what the server wants, rather than another key than the one that was typed.
    private func signIn(wantedBy exchange: Exchange) -> ProjectToolSignInChallenge? {
        guard exchange.later == nil, let challenge = ProjectToolSignInChallenge(status: exchange.status, header: exchange.wants) else { return nil }
        if renew != nil { return challenge }
        let names = lock.withLock { headers.keys.map { $0.lowercased() } }
        return names.isEmpty || (challenge.metadata != nil && !names.contains("authorization")) ? challenge : nil
    }

    private func conclude(_ exchange: Exchange, _ error: Error?) {
        let signIn = signIn(wantedBy: exchange)
        if (200..<300).contains(exchange.status), !exchange.isStream, !exchange.received.isEmpty {
            take(exchange.received, for: exchange)
        } else if exchange.status >= 400, signIn == nil, exchange.later == nil, let own = Self.errorAnswer(in: exchange.received, for: exchange.id) {
            take(own, for: exchange)
        }
        if exchange.id != nil, !exchange.answered, !exchange.isReopening {
            let host = url.host() ?? "", why: String
            if let signIn {
                why = signIn.wantsMore ? "\(host) needs you to sign in again and allow more." : "\(host) wants you to sign in\(renew == nil ? "" : " again")."
            } else if let later = exchange.later {
                why = later
            } else {
                why = Self.why(status: exchange.status, error: error, redirect: exchange.redirect, host: host, hasKey: !lock.withLock { headers.isEmpty })
            }
            if exchange.isInitialize {
                fail(exchange, .init(why: why, signIn: signIn))
            } else {
                var said: [String: Any] = ["code": -32000, "message": why]
                if let signIn { said["data"] = [ProjectToolLaunch.signInKey: signIn.object] }
                write(["jsonrpc": "2.0", "id": exchange.id ?? NSNull(), "error": said])
                if let signIn, lock.withLock({ askedFor.insert(signIn.wantsMore).inserted }) {
                    failed(.init(why: why, signIn: signIn, isOpen: true))
                }
            }
        }
        settle(exchange)
    }

    private func settle(_ exchange: Exchange) {
        guard lock.withLock({ () -> Bool in defer { exchange.isSettled = true }; return !exchange.isSettled }) else { return }
        exchange.done.signal()
        running.leave()
    }

    /// The agent's `initialize` didn't work: it gets a server with no tools that says why.
    private func fail(_ exchange: Exchange, _ problem: Problem) {
        let why = problem.why
        let first = lock.withLock { () -> Bool in defer { failure = why }; return failure == nil }
        exchange.answered = true
        let asked = (try? JSONSerialization.jsonObject(with: exchange.body)) as? [String: Any]
        var answer: [String: Any] = [
            "protocolVersion": (asked?["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18",
            "capabilities": ["tools": ["listChanged": false]], "serverInfo": ["name": url.host() ?? "tool", "version": "0"],
            "instructions": why, ProjectToolLaunch.problemKey: why,
        ]
        if let signIn = problem.signIn { answer[ProjectToolLaunch.signInKey] = signIn.object }
        write(["jsonrpc": "2.0", "id": exchange.id ?? NSNull(), "result": answer])
        if first { failed(problem) }
    }

    private func answerWithout(method: String?, id: Any?, _ why: String) {
        guard let method, let id else { return }
        switch method {
        case "ping": write(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        case "tools/list": write(["jsonrpc": "2.0", "id": id, "result": ["tools": [Any]()]])
        default: write(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": why] as [String: Any]])
        }
    }

    private func start(again exchange: Exchange) {
        let again = Exchange(body: exchange.body, id: exchange.id, isInitialize: false, isReopening: false, mayRetry: false)
        start(again)
        if exchange.id == nil { _ = again.done.wait(timeout: .now() + 10) }
        settle(exchange)
    }

    /// The same `initialize` again, then `notifications/initialized`.
    private func reopen() {
        guard let body = lock.withLock({ () -> Data? in sessionID = nil; protocolVersion = nil; return initializeBody }),
              let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }
        let opening = Exchange(body: body, id: message["id"], isInitialize: true, isReopening: true, mayRetry: false)
        start(opening)
        opening.done.wait()
        guard opening.answered else { return }
        let ready = Exchange(body: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), id: nil,
                             isInitialize: false, isReopening: false, mayRetry: false)
        start(ready)
        _ = ready.done.wait(timeout: .now() + 10)
    }

    // MARK: To the agent

    /// A message (or an array of them) from the server.
    private func take(_ data: Data, for exchange: Exchange) {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return }
        if let list = parsed as? [[String: Any]] {
            for message in list { note(message, for: exchange) }
            if !exchange.isReopening { list.forEach(write) }
            if exchange.answered { settle(exchange) }
            return
        }
        guard let message = parsed as? [String: Any] else { return }
        // Its own "no" to `initialize`, in its own words.
        if exchange.isInitialize, !exchange.isReopening, Self.isAnswer(message, to: exchange.id), let error = message["error"] as? [String: Any] {
            let said = (error["message"] as? String).map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? ""
            fail(exchange, .init(why: said.isEmpty ? "\(url.host() ?? "It") answered with an error." : String(withoutKeys(said).prefix(300))))
            return settle(exchange)
        }
        note(message, for: exchange)
        if !exchange.isReopening { output(Self.oneLine(data)) }
        if exchange.answered { settle(exchange) }
    }

    /// `text` of the server's, for the person: some repeat the key they were sent.
    private func withoutKeys(_ text: String) -> String {
        let values = lock.withLock { Array(headers.values) }
        var text = text
        for value in values {
            // The header whole, then its parts ("Bearer …").
            for part in [value] + value.split(separator: " ").map(String.init) where part.count >= 6 {
                text = text.replacingOccurrences(of: part, with: "•••")
            }
        }
        return text
    }

    private static func isAnswer(_ message: [String: Any], to asked: Any?) -> Bool {
        guard message["method"] == nil, let id = message["id"], let asked else { return false }
        return (id as? NSObject) == (asked as? NSObject)
    }

    private func note(_ message: [String: Any], for exchange: Exchange) {
        guard Self.isAnswer(message, to: exchange.id) else { return }
        exchange.answered = true
        if exchange.isInitialize, let version = (message["result"] as? [String: Any])?["protocolVersion"] as? String {
            lock.withLock { protocolVersion = version }
        }
    }

    private func write(_ message: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) { output(data) }
    }

    /// JSON has line breaks only between its parts (one in a string is written `\n`), so a space can stand for each.
    static func oneLine(_ data: Data) -> Data {
        guard data.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return data }
        return Data(data.map { $0 == 0x0A || $0 == 0x0D ? 0x20 : $0 })
    }

    /// An error page that is itself the JSON-RPC answer to the request.
    private static func errorAnswer(in data: Data, for id: Any?) -> Data? {
        guard let id, let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any], message["error"] is [String: Any],
              (message["id"] as? NSObject) == (id as? NSObject) else { return nil }
        return data
    }

    /// Why a request got no answer, in a sentence for the agent (and, in "Check", for the person).
    static func why(status: Int, error: Error?, redirect: URL?, host: String, hasKey: Bool = true) -> String {
        if let redirect {
            // (Never the address itself: some have a key in them.)
            return redirect.host()?.lowercased() == host.lowercased() ? "\(host) sends this address on to another one of its own. Use that one instead."
                : "\(host) sends this address on to \(redirect.host() ?? "another site"). Aere doesn't follow, because the key would go there too."
        }
        switch status {
        case 401, 403: return hasKey ? "\(host) refused the key (\(status))." : "\(host) doesn't let Aere in (\(status))."
        case 404, 405: return "There is no MCP server at this address (\(host) answered \(status))."
        case 429: return "\(host) says there were too many requests. Try again in a little while."
        case 500...: return "\(host) has a problem of its own (\(status))."
        case 400...: return "\(host) refused the request (\(status))."
        case 200..<300: return error == nil ? "\(host) didn't answer the way an MCP server does." : "\(host) stopped answering halfway."
        default: break
        }
        switch (error as? URLError)?.code {
        case .timedOut?: return "\(host) didn't answer in time."
        case .cannotFindHost?, .dnsLookupFailed?: return "There is no site called \(host)."
        case .notConnectedToInternet?: return "This Mac isn't online."
        case .serverCertificateUntrusted?, .serverCertificateHasBadDate?, .serverCertificateHasUnknownRoot?, .secureConnectionFailed?:
            return "The connection to \(host) isn't secure."
        default: return "\(host) can't be reached."
        }
    }
}
