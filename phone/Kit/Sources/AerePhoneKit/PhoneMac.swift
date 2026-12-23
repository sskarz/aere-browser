//
//  PhoneMac.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) A Mac this phone was let in by, as it is kept on the phone.
//

import AereAgentKit
import Foundation

public struct PhoneMac: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Its id (`RemoteIdentity.id`): no other Mac is taken for it.
    public var host: String
    public var route: RemoteOwnKeyRoute
    /// As it last said, to show while it can't be reached.
    public var projects: [RemoteProject]
    /// When that was last true.
    public var seen: Date?
    /// The name of the key its alerts open with (`RemoteAlertKey.name`). Nil: it sends this phone none.
    public var alertKey: String?

    public init(id: UUID = UUID(), name: String, host: String, route: RemoteOwnKeyRoute, projects: [RemoteProject] = [], seen: Date? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.route = route
        self.projects = projects
        self.seen = seen
    }

    public init(_ link: RemoteSetupLink) {
        self.init(name: link.name, host: link.host, route: RemoteOwnKeyRoute(user: link.user, addresses: link.addresses, hostKey: link.hostKey))
    }

    static let identityKey = "identity"
    /// The name its SSH key is kept under.
    var keyName: String { "ssh:" + id.uuidString.lowercased() }
}

/// A thread (or a project's coordinator) that waits for the person.
public struct PhoneNeed: Equatable, Identifiable, Sendable {
    public var mac: UUID
    public var project: RemoteProject
    public var thread: RemoteThread
    public var id: UUID { thread.id }
}

extension RemoteProject {
    /// Its coordinator first.
    public var chats: [RemoteThread] { (coordinator.map { [$0] } ?? []) + threads }

    /// "needs you", "2 working", "1 to review", "idle".
    public var shortLine: String {
        func count(_ group: String) -> Int { chats.filter { $0.group == group }.count }
        if chats.contains(where: { $0.group == "needsYou" }) { return "needs you" }
        if count("working") > 0 { return "\(count("working")) working" }
        if count("review") > 0 { return "\(count("review")) to review" }
        return "idle"
    }
}
