//
//  ProjectToolOAuth.swift
//  AereAgentKit
//
//  (Project sign-in, 2026-12-22) Signing in to a project's tool at a web address, as MCP's authorization specification
//  (2026-07-28) has it for an app on the person's own Mac:
//
//    1. The tool answers 401, usually saying where its description is (`ProjectToolSignInChallenge`).
//    2. `service(for:…)` reads that description (RFC 9728), then the sign-in service's own (RFC 8414, or OpenID's).
//    3. Aere introduces itself there (dynamic client registration, RFC 7591), afresh for each sign-in: nothing about Aere is kept
//       at a service nobody signed in to, and the address the answer comes back to is always the one it was told.
//    4. The person signs in on the service's page. The answer comes back to this Mac only (`AgentLoopbackReceiver`), and counts
//       only with this sign-in's `state`, from the service it was asked of (`iss`, RFC 9207), and with PKCE's S256.
//    5. The code becomes a `ProjectToolAccount`, which `renewed(_:)` keeps alive.
//
//  What a tool says about its sign-in is only its word, so: nothing but https is asked (http only on this Mac or the home
//  network, and those only for a tool that is there itself), the description has to be about the tool's own address, and the
//  service has to name itself as it was named. A token is only ever sent to the address it was made for.
//
//  A service that takes no introductions (Figma, GitHub) can't be signed in to: it lets in only apps it knows, and Aere never
//  passes itself off as one of those.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The person's sign-in to one tool of one project. All of it is kept in the Keychain, and nowhere else.
nonisolated public struct ProjectToolAccount: Codable, Equatable, Sendable, CustomStringConvertible {
    public enum ClientProof: String, Codable, Sendable { case none, post = "client_secret_post", basic = "client_secret_basic" }

    /// Which token this is: another after each renewal. The helper says which one was refused by naming it.
    public var stamp = UUID().uuidString
    /// The tool's web address: the only one the token is sent to.
    public var address: String
    /// What the service knows that address as.
    public var resource: String
    public var issuer: String
    var tokenEndpoint: URL
    var revocationEndpoint: URL?
    var clientID: String
    var clientSecret: String?
    var clientProof: ClientProof
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    /// What was asked for.
    public var scope: String?

    public var header: String { "Bearer \(accessToken)" }

    /// Never prints a token.
    public var description: String { "ProjectToolAccount(\(URL(string: address)?.host() ?? "?"))" }

    /// As the Keychain keeps it (`ProjectToolKeyStore`).
    public var fields: [String: String] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return ["account": String(decoding: data, as: UTF8.self)]
    }

    public init?(fields: [String: String]) {
        guard let text = fields["account"], let account = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
        self = account
    }

    init(address: String, service: ProjectToolOAuth.Service, client: ProjectToolOAuth.Client, scope: String?, token: AgentTokenResponse, now: Date) {
        self.address = address
        resource = service.resource
        issuer = service.issuer
        tokenEndpoint = service.token
        revocationEndpoint = service.revocation
        clientID = client.id
        clientSecret = client.secret
        clientProof = client.proof
        accessToken = token.accessToken
        refreshToken = token.refreshToken
        expiresAt = token.expiresIn.map { now.addingTimeInterval($0) }
        self.scope = scope
    }
}

nonisolated public enum ProjectToolSignInError: LocalizedError, Equatable, Sendable {
    /// The tool wants something, but has no sign-in page Aere can find.
    case noPage(String)
    /// The service lets in only apps it knows.
    case onlyKnownApps(String)
    /// It can't be trusted, or doesn't do what an app has to insist on.
    case unsafe(String)
    /// The sign-in is over: the person has to do it again.
    case signedOut(String)
    case cancelled
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noPage(let host): "\(host) wants a key, and has no sign-in page Aere can find."
        case .onlyKnownApps(let host): "\(host) only lets in apps it knows, and Aere isn’t one of them yet."
        case .unsafe(let why): why
        case .signedOut(let host): "\(host) wants you to sign in again."
        case .cancelled: "The sign-in was cancelled."
        case .timedOut: "Nobody signed in, so Aere stopped waiting."
        case .failed(let why): why
        }
    }
}

nonisolated public enum ProjectToolOAuth {
    /// How long the page may take: a person may have to find a password, or wait for a code.
    public static let pageTimeout: TimeInterval = 900
    static let callbackPath = "/aere/signed-in"

    /// Where a tool's sign-in is, checked.
    struct Service: Equatable, Sendable {
        var resource: String
        var issuer: String
        var authorize: URL
        var token: URL
        var registration: URL?
        var revocation: URL?
        /// What the tool, then its description, says to ask for.
        var scope: String?
        /// Its answer always says who it is from.
        var alwaysSaysIssuer = false
        var proofs: [String]?
        var host: String { authorize.host() ?? issuer }
    }

    struct Client: Equatable, Sendable {
        var id: String
        var secret: String?
        var proof: ProjectToolAccount.ClientProof
    }

    // MARK: Signing in

    /// The whole of it. `open` shows the service's page to the person; nothing is saved here.
    /// `scope`: what an earlier sign-in asked for, which a new one keeps.
    public static func signIn(to address: URL, challenge: ProjectToolSignInChallenge?, keeping scope: String? = nil, timeout: TimeInterval = pageTimeout,
                              open: @Sendable (URL) async -> Void) async throws -> ProjectToolAccount {
        do {
            let session = AgentOAuthHTTP.makeSession()
            defer { session.finishTasksAndInvalidate() }
            var service = try await service(for: address, challenge: challenge, session: session)
            service.scope = union(service.scope, scope)
            let pkce = AgentPKCE(), state = AgentPKCE.randomToken(bytes: 24)
            let receiver = AgentLoopbackReceiver(path: callbackPath, expectedState: state, timeout: timeout,
                                                 issuer: .init(name: service.issuer, isAlwaysSaid: service.alwaysSaysIssuer))
            let port = try await receiver.start()
            defer { receiver.cancel() }
            let redirect = "http://127.0.0.1:\(port)\(receiver.path)"
            let client = try await register(at: service, redirect: redirect, session: session)
            let page = try page(of: service, client: client, redirect: redirect, challenge: pkce.challenge, state: state)
            try Task.checkCancellation()
            await open(page)
            let code = try await receiver.waitForCode()
            let token = try await ask(service.token, [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect),
                                                      ("code_verifier", pkce.verifier), ("resource", service.resource)],
                                      as: client, host: service.host, session: session)
            return ProjectToolAccount(address: address.absoluteString, service: service, client: client, scope: service.scope, token: token, now: Date())
        } catch let error as ProjectToolSignInError {
            throw error
        } catch is CancellationError {
            throw ProjectToolSignInError.cancelled
        } catch let error as AgentSignInError {
            throw words(for: error)
        }
    }

    static func words(for error: AgentSignInError) -> ProjectToolSignInError {
        switch error {
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        case .denied(let code): code == "access_denied" ? .cancelled : .failed("The sign-in page said no (\(code)).")
        case .couldNotListen: .failed("Aere couldn’t wait for the sign-in page’s answer. Try again.")
        case .badResponse(let why): .failed(why)
        case .refreshRejected, .noRefreshToken, .secretInArguments: .failed("The sign-in didn’t finish. Try again.")
        }
    }

    /// Both lists of scopes, each once.
    static func union(_ first: String?, _ second: String?) -> String? {
        var all: [Substring] = []
        for scope in (first ?? "").split(separator: " ") + (second ?? "").split(separator: " ") where !all.contains(scope) { all.append(scope) }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// The service's page, with what this sign-in is.
    static func page(of service: Service, client: Client, redirect: String, challenge: String, state: String) throws -> URL {
        guard var parts = URLComponents(url: service.authorize, resolvingAgainstBaseURL: false) else { throw ProjectToolSignInError.noPage(service.host) }
        var items = [URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: client.id),
                     URLQueryItem(name: "redirect_uri", value: redirect), URLQueryItem(name: "code_challenge", value: challenge),
                     URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "state", value: state),
                     URLQueryItem(name: "resource", value: service.resource)]
        if let scope = service.scope {
            items.append(URLQueryItem(name: "scope", value: scope))
            // (OpenID: a sign-in that lasts has to be agreed to on the page.)
            if scope.split(separator: " ").contains("offline_access") { items.append(URLQueryItem(name: "prompt", value: "consent")) }
        }
        let own = Set(items.map(\.name))
        parts.queryItems = (parts.queryItems ?? []).filter { !own.contains($0.name) } + items
        // (A form's reader takes a plus for a space.)
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw ProjectToolSignInError.noPage(service.host) }
        return url
    }

    // MARK: Staying signed in

    /// The same sign-in with a new token. Throws `.signedOut` when the service won't have it any more; anything else may pass.
    public static func renewed(_ account: ProjectToolAccount, now: Date = Date()) async throws -> ProjectToolAccount {
        let host = URL(string: account.address)?.host() ?? account.issuer
        guard let refresh = account.refreshToken else { throw ProjectToolSignInError.signedOut(host) }
        let session = AgentOAuthHTTP.makeSession(timeout: 15)
        defer { session.finishTasksAndInvalidate() }
        let token: AgentTokenResponse
        do {
            token = try await ask(account.tokenEndpoint, [("grant_type", "refresh_token"), ("refresh_token", refresh), ("resource", account.resource)],
                                  as: account.client, host: host, session: session)
        } catch let error as AgentSignInError {
            throw words(for: error)
        }
        var fresh = account
        fresh.stamp = UUID().uuidString
        fresh.accessToken = token.accessToken
        // (One that isn't replaced goes on.)
        fresh.refreshToken = token.refreshToken ?? refresh
        fresh.expiresAt = token.expiresIn.map { now.addingTimeInterval($0) }
        return fresh
    }

    /// Tells the service the sign-in is over, when it has a way to. Best effort: Aere forgets it either way.
    public static func end(_ account: ProjectToolAccount) async {
        guard let url = account.revocationEndpoint else { return }
        let session = AgentOAuthHTTP.makeSession(timeout: 10)
        defer { session.finishTasksAndInvalidate() }
        let (token, kind) = account.refreshToken.map { ($0, "refresh_token") } ?? (account.accessToken, "access_token")
        let (fields, headers) = prove(account.client, [("token", token), ("token_type_hint", kind)])
        _ = try? await AgentOAuthHTTP.post(url, contentType: "application/x-www-form-urlencoded", body: AgentOAuthHTTP.formBody(fields), headers: headers,
                                           session: session)
    }

    /// Asks for a token.
    private static func ask(_ url: URL, _ fields: [(String, String)], as client: Client, host: String, session: URLSession) async throws -> AgentTokenResponse {
        let (fields, headers) = prove(client, fields)
        let (data, status) = try await AgentOAuthHTTP.post(url, contentType: "application/x-www-form-urlencoded", body: AgentOAuthHTTP.formBody(fields),
                                                           headers: headers, session: session)
        let said = AgentOAuthHTTP.errorText(data, status: status)
        if ["invalid_grant", "invalid_client", "unauthorized_client"].contains(said) { throw ProjectToolSignInError.signedOut(host) }
        guard (200..<300).contains(status) else { throw ProjectToolSignInError.failed("\(host) didn’t finish the sign-in (\(said)).") }
        return try AgentTokenResponse(data: data)
    }

    /// The fields and headers that say which app is asking.
    static func prove(_ client: Client, _ fields: [(String, String)]) -> (fields: [(String, String)], headers: [String: String]) {
        switch (client.proof, client.secret) {
        case (.basic, let secret?):
            func form(_ text: String) -> String { String(decoding: AgentOAuthHTTP.formBody([("", text)]).dropFirst(), as: UTF8.self) }
            return (fields, ["Authorization": "Basic " + Data("\(form(client.id)):\(form(secret))".utf8).base64EncodedString()])
        case (.post, let secret?):
            return (fields + [("client_id", client.id), ("client_secret", secret)], [:])
        default:
            return (fields + [("client_id", client.id)], [:])
        }
    }

    // MARK: Finding the service

    /// Whether the tool at `server` may send Aere to `url`. A tool out on the internet can't make Aere knock on doors at home.
    static func mayAsk(_ url: URL, for server: URL) -> Bool {
        guard ProjectToolLaunch.isWebAddress(url), url.user() == nil, url.password() == nil, url.fragment() == nil else { return false }
        let isNear = ProjectToolLaunch.isNearby(host: url.host() ?? "")
        if isNear, !ProjectToolLaunch.isNearby(host: server.host() ?? "") { return false }
        if isNear { return true }
        let there = server.host() ?? ""
        return url.scheme?.lowercased() == "https" && (!soundsNear(url.host() ?? "") || soundsNear(there) || ProjectToolLaunch.isNearby(host: there))
    }

    /// A name that only a home or office network has, or another way to write an address of this Mac. (Not where Aere would do without
    /// https: that is `isNearby`.)
    private static func soundsNear(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.contains(":") { return host == "::" || host.hasPrefix("::ffff:") }
        let parts = host.split(separator: ".")
        guard parts.count > 1, let last = parts.last else { return true }
        if ["lan", "internal", "intranet", "home", "corp", "arpa"].contains(last) { return true }
        // (A number at the end: an address, of which only four plain numbers are a usual one.)
        guard last.allSatisfy(\.isNumber) || last.hasPrefix("0x") else { return false }
        let numbers = parts.compactMap { UInt8($0) }
        return numbers.count != 4 || parts.count != 4 || numbers[0] == 0 || (numbers[0] == 100 && (64...127).contains(numbers[1]))
    }

    static func service(for server: URL, challenge: ProjectToolSignInChallenge?, session: URLSession) async throws -> Service {
        let host = server.host() ?? "It"
        guard ProjectToolLaunch.mayReach(server), let origin = origin(of: server) else { throw ProjectToolSignInError.noPage(host) }
        var resource = canonical(server), issuer = origin, scope = challenge?.scope, listed: String?
        // Something on the way couldn't be reached: then nothing is said about whether there is a page.
        var isDown = false
        func read(_ place: URL) async throws -> [String: Any]? {
            switch try await answer(at: place, for: server, session: session) {
            case .document(let document): return document
            case .none: return nil
            case .down:
                isDown = true
                return nil
            }
        }
        // The tool's own description: where it said, else where it belongs.
        let said = challenge?.metadata.flatMap { URL(string: $0) }.flatMap { mayAsk($0, for: server) ? $0 : nil }
        for place in [said].compactMap({ $0 }) + wellKnown("oauth-protected-resource", of: server) {
            guard let document = try await read(place) else { continue }
            if let named = document["resource"] as? String {
                guard covers(named, server) else { throw ProjectToolSignInError.unsafe("\(host) describes the sign-in of another address, so Aere stopped.") }
                resource = named
            }
            let services = (document["authorization_servers"] as? [Any] ?? []).compactMap { $0 as? String }
            if !services.isEmpty {
                guard let first = services.first(where: { URL(string: $0).map { mayAsk($0, for: server) } == true }) else {
                    throw ProjectToolSignInError.unsafe("\(host)’s sign-in page isn’t at a secure address, so Aere stopped.")
                }
                issuer = first
            }
            listed = (document["scopes_supported"] as? [Any])?.compactMap { $0 as? String }.joined(separator: " ")
            break
        }
        // (With no description, the tool is its own service: servers from before there was one.)
        guard let named = URL(string: issuer) else { throw ProjectToolSignInError.noPage(host) }
        for place in servicePlaces(of: named) {
            guard let document = try await read(place), let own = document["issuer"] as? String,
                  // It has to be about the service that was asked for. (A slash at the end is the one difference that is let through:
                  // many write their name both ways, and it names the same place.)
                  trimmed(own) == trimmed(issuer) else { continue }
            func address(_ name: String) -> URL? { (document[name] as? String).flatMap { URL(string: $0) }.flatMap { mayAsk($0, for: server) ? $0 : nil } }
            func list(_ name: String) -> [String]? { (document[name] as? [Any])?.compactMap { $0 as? String } }
            guard let authorize = address("authorization_endpoint"), let token = address("token_endpoint") else {
                throw ProjectToolSignInError.unsafe("\(host)’s sign-in page isn’t at a secure address, so Aere stopped.")
            }
            guard list("code_challenge_methods_supported")?.contains("S256") == true else {
                throw ProjectToolSignInError.unsafe("\(host)’s sign-in lacks a protection Aere insists on (PKCE), so Aere stopped.")
            }
            scope = scope ?? listed.flatMap { $0.isEmpty ? nil : $0 }
            if list("scopes_supported")?.contains("offline_access") == true { scope = union(scope, "offline_access") }
            return Service(resource: resource, issuer: own, authorize: authorize, token: token, registration: address("registration_endpoint"),
                           revocation: address("revocation_endpoint"), scope: scope,
                           alwaysSaysIssuer: document["authorization_response_iss_parameter_supported"] as? Bool ?? false,
                           proofs: list("token_endpoint_auth_methods_supported"))
        }
        if isDown { throw ProjectToolSignInError.failed("\(host)’s sign-in can’t be reached right now. Try again in a little while.") }
        throw ProjectToolSignInError.noPage(host)
    }

    private enum Answer {
        case document([String: Any])
        case none
        /// It didn't answer, or has a problem of its own.
        case down
    }

    /// The JSON object at `url`.
    private static func answer(at url: URL, for server: URL, session: URLSession) async throws -> Answer {
        do {
            let (data, status) = try await AgentOAuthHTTP.get(url, session: session) { mayAsk($0, for: server) }
            if status >= 500 || status == 429 { return .down }
            guard (200..<300).contains(status), let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .none }
            return .document(document)
        } catch AgentSignInError.cancelled {
            throw ProjectToolSignInError.cancelled
        } catch {
            return .down
        }
    }

    private static func trimmed(_ text: String) -> String { text.hasSuffix("/") ? String(text.dropLast()) : text }

    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
        return "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// The path without a slash at its end; "" for the root.
    private static func path(of url: URL) -> String { trimmed(url.path(percentEncoded: true)) }

    /// The name a tool's address goes by: without a query, or a slash at the end.
    static func canonical(_ url: URL) -> String { (origin(of: url) ?? "") + path(of: url) }

    /// Whether the description of `resource` is about `server`: the same site, and its path or one above it.
    static func covers(_ resource: String, _ server: URL) -> Bool {
        guard let named = URL(string: resource), named.fragment() == nil else { return false }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443) }
        guard named.scheme?.lowercased() == server.scheme?.lowercased(), named.host()?.lowercased() == server.host()?.lowercased(),
              port(named) == port(server) else { return false }
        let above = path(of: named), path = path(of: server)
        return path == above || path.hasPrefix(above + "/")
    }

    /// `/.well-known/<name>/path`, then `/.well-known/<name>`.
    private static func wellKnown(_ name: String, of url: URL) -> [URL] {
        let origin = origin(of: url) ?? "", path = path(of: url)
        return (path.isEmpty ? [""] : [path, ""]).compactMap { URL(string: "\(origin)/.well-known/\(name)\($0)") }
    }

    /// Where a service describes itself, in the order the specification has them.
    static func servicePlaces(of issuer: URL) -> [URL] {
        let origin = origin(of: issuer) ?? "", path = path(of: issuer)
        return ["\(origin)/.well-known/oauth-authorization-server\(path)", "\(origin)/.well-known/openid-configuration\(path)"]
            .appending(path.isEmpty ? nil : "\(origin)\(path)/.well-known/openid-configuration").compactMap { URL(string: $0) }
    }

    // MARK: Introducing Aere

    static func register(at service: Service, redirect: String, session: URLSession) async throws -> Client {
        guard let url = service.registration else { throw ProjectToolSignInError.onlyKnownApps(service.host) }
        // An app on a Mac can't keep a secret from the Mac's owner, so it asks for none; a service may insist.
        let known = service.proofs ?? ["none"]
        let proof: ProjectToolAccount.ClientProof = known.contains("none") ? .none : known.contains("client_secret_post") ? .post : .basic
        var about: [String: Any] = ["client_name": "Aere Browser", "redirect_uris": [redirect], "grant_types": ["authorization_code", "refresh_token"],
                                    "response_types": ["code"], "token_endpoint_auth_method": proof.rawValue, "application_type": "native"]
        if let scope = service.scope { about["scope"] = scope }
        let body = try JSONSerialization.data(withJSONObject: about, options: [.withoutEscapingSlashes])
        let (data, status) = try await AgentOAuthHTTP.post(url, contentType: "application/json", body: body, session: session)
        if [401, 403].contains(status) { throw ProjectToolSignInError.onlyKnownApps(service.host) }
        guard (200..<300).contains(status), let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = answer["client_id"] as? String, !id.isEmpty else {
            throw ProjectToolSignInError.failed("\(service.host) didn’t let Aere introduce itself (\(AgentOAuthHTTP.errorText(data, status: status))).")
        }
        let secret = (answer["client_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let given = (answer["token_endpoint_auth_method"] as? String).flatMap { ProjectToolAccount.ClientProof(rawValue: $0) }
        return Client(id: id, secret: secret, proof: secret == nil ? .none : given ?? (proof == .none ? .post : proof))
    }
}

nonisolated private extension ProjectToolAccount {
    var client: ProjectToolOAuth.Client { .init(id: clientID, secret: clientSecret, proof: clientProof) }
}

nonisolated private extension Array {
    func appending(_ element: Element?) -> [Element] { element.map { self + [$0] } ?? self }
}
