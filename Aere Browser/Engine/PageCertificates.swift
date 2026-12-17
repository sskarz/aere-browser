//
//  PageCertificates.swift
//  Aere Browser
//
//  (Pages 2026-12-13) The certificate error card's "Show details" and "Visit anyway (not safe)".
//  • `CertificateProblem`: what was wrong with a site's certificate, in plain words (expired, not valid yet, made for
//    another site, self-signed, issuer not trusted, revoked), who issued it and until when it is valid. Read from the
//    `SecTrust` WebKit puts in the failure (`NSURLErrorFailingURLPeerTrustErrorKey`), off the main thread (checking a
//    certificate may ask the network about revocation).
//  • `CertificateExceptions`: the hosts the user chose to visit anyway, per profile, in memory only (gone at quit),
//    each tied to the exact certificate they saw: a different certificate for the same host asks again. Never for an
//    agent-controlled tab. `WebKitTab`'s server-trust challenge answers `URLCredential(trust:)` only for these.
//  • (Bundle fixes 2026-12-13) Exceptions are per host AND port (another port is another server). A host that must
//    always be visited securely (HSTS: it said so, or its top-level domain is preloaded; `StrictTransportHosts`) gets
//    no "Visit anyway" (RFC 6797 §12.1): the card says why, `visitDespiteCertificate` refuses, and an exception made
//    before the host said so is no longer answered.
//

import CryptoKit
import Foundation
import Security

/// What was wrong with a site's certificate.
nonisolated struct CertificateProblem: Equatable, Sendable {
    enum Reason: String, Sendable {
        case expired, notYetValid, wrongHost, selfSigned, untrustedIssuer, revoked, other

        /// The reason in plain words (the card's "Problem" line).
        var plainText: String {
            switch self {
            case .expired: "The certificate has expired."
            case .notYetValid: "The certificate isn't valid yet (check your Mac's date and time)."
            case .wrongHost: "The certificate was made for a different website."
            case .selfSigned: "The site signed its own certificate, so nobody vouches for it."
            case .untrustedIssuer: "The certificate comes from an issuer your Mac doesn't trust."
            case .revoked: "The certificate was withdrawn by its issuer."
            case .other: "Aere couldn't confirm this certificate is genuine."
            }
        }
    }

    var host: String
    var reason: Reason
    /// (Bundle fixes 2026-12-13) The port of the failed address (443 when it names none): exceptions are per port.
    var port: Int = 443
    /// (Bundle fixes 2026-12-13) The host must always be visited securely (HSTS): no way past the warning.
    var isStrictTransport = false
    /// Who issued it ("Let's Encrypt", or the site's own name for a self-signed one).
    var issuer: String
    var validFrom: Date?
    var validUntil: Date?
    /// SHA-256 of the leaf certificate (DER), hex: "Visit anyway" holds for this certificate only.
    var leafSHA256: String

    /// (Bundle fixes 2026-12-13) Why an HSTS host's card has no "Visit anyway".
    static let strictTransportNote = "This site asks to always be visited securely, so Aere can't let you continue."

    /// The details block of the card, one fact per line.
    var detailText: String {
        var lines = ["Problem: \(reason.plainText)", "Issued by: \(issuer.isEmpty ? "unknown" : issuer)"]
        if let validUntil {
            let date = validUntil.formatted(date: .abbreviated, time: .omitted)
            lines.append(reason == .expired ? "Expired on: \(date)" : "Valid until: \(date)")
        }
        if reason == .notYetValid, let validFrom {
            lines.append("Valid from: \(validFrom.formatted(date: .abbreviated, time: .omitted))")
        }
        if isStrictTransport { lines.append("\n" + Self.strictTransportNote) }
        return lines.joined(separator: "\n")
    }
}

/// A `SecTrust` handed between threads (it is safe to use from any thread; Swift can't tell).
nonisolated struct SendableTrust: @unchecked Sendable {
    let trust: SecTrust
}

nonisolated enum CertificateInspector {
    /// The trust of a certificate failure, if WebKit attached one.
    static func trust(in error: Error) -> SecTrust? {
        guard let any = (error as NSError).userInfo[NSURLErrorFailingURLPeerTrustErrorKey] else { return nil }
        let value = any as AnyObject
        guard CFGetTypeID(value) == SecTrustGetTypeID() else { return nil }
        return (value as! SecTrust)  // swiftlint:disable:this force_cast
    }

    /// SHA-256 (hex) of the trust's leaf certificate.
    static func leafHash(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
    }

    /// Checks `trust` again (off the main thread) and says what is wrong; nil if it turns out fine or has no leaf.
    static func inspect(_ box: SendableTrust, host: String, now: Date = Date()) async -> CertificateProblem? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: inspectNow(box.trust, host: host, now: now))
            }
        }
    }

    /// The synchronous check (never on the main thread: evaluation may wait for the network).
    static func inspectNow(_ trust: SecTrust, host: String, now: Date = Date()) -> CertificateProblem? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              let hash = leafHash(of: trust) else { return nil }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return nil }
        let validFrom = SecCertificateCopyNotValidBeforeDate(leaf) as Date?
        let validUntil = SecCertificateCopyNotValidAfterDate(leaf) as Date?
        let details = (SecTrustCopyResult(trust) as? [String: Any])?["TrustResultDetails"] as? [[String: Any]] ?? []
        func failed(_ key: String) -> Bool { details.contains { ($0[key] as? Bool) == false } }
        let selfSigned = chain.count == 1 && isSelfIssued(leaf)
        let reason: CertificateProblem.Reason
        if failed("Revocation") {
            reason = .revoked
        } else if failed("SSLHostname") {
            reason = .wrongHost
        } else if let validUntil, now > validUntil {
            reason = .expired
        } else if let validFrom, now < validFrom {
            reason = .notYetValid
        } else if failed("AnchorTrusted") || failed("AnchorCertificate") || failed("MissingIntermediate") {
            reason = selfSigned ? .selfSigned : .untrustedIssuer
        } else {
            reason = selfSigned ? .selfSigned : .other
        }
        let issuer = chain.count > 1 ? (SecCertificateCopySubjectSummary(chain[1]) as String? ?? "") : issuerName(of: leaf)
        return CertificateProblem(host: host, reason: reason, issuer: PageText.singleLine(issuer, limit: 120),
                                  validFrom: validFrom, validUntil: validUntil, leafSHA256: hash)
    }

    private static func isSelfIssued(_ certificate: SecCertificate) -> Bool {
        guard let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data?,
              let subject = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data? else { return false }
        return issuer == subject
    }

    /// The issuer's organisation, else its common name (read from the certificate itself).
    private static func issuerName(of certificate: SecCertificate) -> String {
        let keys = [kSecOIDX509V1IssuerName] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let issuer = values[kSecOIDX509V1IssuerName as String] as? [String: Any],
              let parts = issuer[kSecPropertyKeyValue as String] as? [[String: Any]] else {
            return SecCertificateCopySubjectSummary(certificate) as String? ?? ""
        }
        func part(_ oid: String) -> String? {
            parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == oid }?[kSecPropertyKeyValue as String] as? String
        }
        return part("2.5.4.10") ?? part("2.5.4.3") ?? (SecCertificateCopySubjectSummary(certificate) as String? ?? "")
    }
}

/// Hosts (and ports) whose bad certificate the user accepted ("Visit anyway"), per profile, for this run of Aere only.
@MainActor
enum CertificateExceptions {
    /// profile → "host:port" (lower-case host) → leaf certificate hashes accepted for it.
    private static var allowed: [UUID: [String: Set<String>]] = [:]

    /// The key of a host and port (no port, or 0: https's 443).
    static func key(host: String, port: Int?) -> String {
        let port = port.flatMap { $0 > 0 ? $0 : nil } ?? 443
        return "\(host.lowercased()):\(port)"
    }

    static func allow(profileID: UUID, host: String, port: Int?, leafSHA256: String) {
        allowed[profileID, default: [:]][key(host: host, port: port), default: []].insert(leafSHA256)
    }

    static func isAllowed(profileID: UUID, host: String, port: Int?, leafSHA256: String) -> Bool {
        allowed[profileID]?[key(host: host, port: port)]?.contains(leafSHA256) == true
    }

    /// The host and port have an accepted certificate in this profile (the address bar's "Not secure").
    static func hasException(profileID: UUID, host: String?, port: Int?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return !(allowed[profileID]?[key(host: host, port: port)]?.isEmpty ?? true)
    }

    /// A profile (a private window's) went away.
    static func forget(profileID: UUID) { allowed[profileID] = nil }

    /// Forget This Site.
    static func forget(site: String, profileID: UUID) {
        allowed[profileID] = allowed[profileID]?.filter { key, _ in
            !SiteIdentity.host(String(key[..<(key.lastIndex(of: ":") ?? key.endIndex)]), isWithin: site)
        }
    }

    /// Tests: every exception goes, as at quit.
    static func removeAll() { allowed.removeAll() }

    /// The credential for a server-trust challenge: only for an accepted host and port whose certificate is the one
    /// accepted, and never for a host that must always be visited securely (it may have said so after the click).
    static func credential(for challenge: URLAuthenticationChallenge, profileID: UUID) -> URLCredential? {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let hash = CertificateInspector.leafHash(of: trust),
              isAllowed(profileID: profileID, host: space.host, port: space.port, leafSHA256: hash),
              !StrictTransportHosts.current.isStrict(host: space.host, profileID: profileID) else { return nil }
        return URLCredential(trust: trust)
    }
}
