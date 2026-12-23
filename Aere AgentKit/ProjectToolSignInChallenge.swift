//
//  ProjectToolSignInChallenge.swift
//  AereAgentKit
//
//  (Project sign-in, 2026-12-22) A project's tool at a web address wants the person to sign in: what it said about that, on
//  its way from its answer (`ProjectToolWebBridge`, in Aere's helper) to Aere, which does the sign-in (`ProjectToolOAuth`).
//

import Foundation

/// What a tool's web address said when it wanted a sign-in.
nonisolated public struct ProjectToolSignInChallenge: Equatable, Sendable {
    /// Where the description of its sign-in is, when it says.
    public var metadata: String?
    /// What to ask for, when it says.
    public var scope: String?
    /// It knows who is asking, and wants more allowed.
    public var wantsMore = false

    public init(metadata: String? = nil, scope: String? = nil, wantsMore: Bool = false) {
        self.metadata = metadata
        self.scope = scope
        self.wantsMore = wantsMore
    }

    /// Nil: the answer is about something else. `header`: its `WWW-Authenticate`.
    public init?(status: Int, header: String?) {
        let said = Self.parameters(in: header ?? "")
        let wantsMore = status == 403 && said["error"]?.lowercased() == "insufficient_scope"
        guard status == 401 || wantsMore else { return nil }
        self.init(metadata: said["resource_metadata"], scope: said["scope"].flatMap { $0.isEmpty ? nil : $0 }, wantsMore: wantsMore)
    }

    /// `name=value` and `name="value"`, the first of each name.
    static func parameters(in header: String) -> [String: String] {
        guard header.utf8.count <= 16_384,
              let pattern = try? NSRegularExpression(pattern: #"([A-Za-z_]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^\s,"]+))"#) else { return [:] }
        var found: [String: String] = [:]
        for match in pattern.matches(in: header, range: NSRange(header.startIndex..., in: header)) {
            func part(_ index: Int) -> String? { Range(match.range(at: index), in: header).map { String(header[$0]) } }
            guard let name = part(1)?.lowercased(), found[name] == nil else { continue }
            found[name] = part(2).map { $0.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression) } ?? part(3) ?? ""
        }
        return found
    }

    /// For the way from Aere's helper to Aere.
    public var object: [String: Any] {
        var object: [String: Any] = ["more": wantsMore]
        if let metadata { object["metadata"] = metadata }
        if let scope { object["scope"] = scope }
        return object
    }

    public init?(object: Any?) {
        guard let object = object as? [String: Any] else { return nil }
        self.init(metadata: object["metadata"] as? String, scope: object["scope"] as? String, wantsMore: object["more"] as? Bool ?? false)
    }
}
