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
    /// Over SSH, with a key of this phone's own. Nil: it is reached directly.
    public var route: RemoteOwnKeyRoute?
    /// Where it is reached directly.
    public var direct: RemoteDirectRoute?
    /// What it looks like (`RemoteMachineKind`). Nil: it hasn't said.
    public var kind: String?
    /// As it last said, to show while it can't be reached.
    public var projects: [RemoteProject]
    /// Its chats outside projects, the one used last first. Nil: its Aere doesn't say them to a phone yet.
    var chats: [RemoteThread]?
    /// Its agents, and what can be picked for a new chat with each, as it last said: the page of a new chat is whole at once.
    var agents: [RemoteAgent]?
    var options: [String: [RemoteOption]]?
    /// What "/" offers in a new chat with each: known before the line is there, none of them is sent as a message.
    var commands: [String: [RemoteAgentCommand]]?
    /// What each agent said last about its limits. Nil: its Aere doesn't say that to a phone yet.
    var usage: [String: RemoteUsage]?
    /// What its agents made, by project (`RemoteEvent.artifacts`), as it last said. Nil: its Aere doesn't say that to a phone yet.
    var artifacts: [String: [RemoteArtifactItem]]?
    /// Photos and files can go with a message there, as it last said.
    var takesFiles: Bool?
    var startsThreads: Bool?
    var makesProjects: Bool?
    /// Only their names and icons. Nil: its Aere doesn't say them to a phone yet.
    var archived: [RemoteProject]?
    /// It has terminals to offer, as it last said.
    var hasTerminal: Bool?
    var hasScreen: Bool?
    /// When that was last true.
    public var seen: Date?
    /// The name of the key its alerts open with (`RemoteAlertKey.name`). Nil: it sends this phone none.
    public var alertKey: String?
    /// What the person wrote and didn't send yet, by chat (`PhoneLink.draft`).
    var drafts: [String: String]?
    var draftFiles: [String: [PhoneFile]]?
    /// Messages that aren't on that Mac.
    var unsent: [PhoneLink.Outgoing]?
    /// New chats whose first message didn't arrive and is being changed (it is in `drafts`), and how they are to start.
    var unstarted: [String: PhoneLink.Start]?
    /// What was refused in each chat and waits here instead, or was taken away here (`PhoneLink.inVainHere`).
    var inVain: [String: Set<Int>]?
    /// (`PhoneLink.saidAgain`)
    var saidAgain: [String: [String]]?

    public init(id: UUID = UUID(), name: String, host: String, route: RemoteOwnKeyRoute? = nil, direct: RemoteDirectRoute? = nil, kind: RemoteMachineKind? = nil,
                projects: [RemoteProject] = [], seen: Date? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.route = route
        self.direct = direct
        self.kind = kind?.rawValue
        self.projects = projects
        self.seen = seen
    }

    public init(_ link: RemoteSetupLink) {
        self.init(name: link.name, host: link.host, route: RemoteOwnKeyRoute(user: link.user, addresses: link.addresses, hostKey: link.hostKey))
    }

    /// The same Mac and the same person's account on it: its Aere may have a new id after a reset.
    func isSame(as setup: RemoteSetupLink) -> Bool { host == setup.host || (route != nil && route?.hostKey == setup.hostKey && route?.user == setup.user) }

    /// It said where it can be reached now. Names on Tailscale stay while it has none, since it may only be off for the moment.
    mutating func take(addresses: [String]) {
        guard var route else { return }
        let new = addresses.prefix(RemoteSetupLink.maxAddresses).filter { RemoteTarget(route.user + "@" + $0).map { $0.port == nil } ?? false }
        guard !new.isEmpty else { return }
        let old = new.contains(where: RemoteWhere.isTailscale) ? [] : route.addresses.filter(RemoteWhere.isTailscale)
        route.addresses = Array((new + old).prefix(RemoteSetupLink.maxAddresses))
        self.route = route
    }

    /// One that was just found. Its key is known once it was asked.
    init(_ found: PhoneFoundMac, known: PhoneMac?) {
        self.init(name: found.name, host: known?.host ?? "", direct: found.route.keepingTailscale(of: known?.direct), kind: found.kind)
    }

    public var picture: RemoteMachineKind { RemoteMachineKind(said: kind) }

    static let identityKey = "identity"
    /// The name its SSH key is kept under.
    var keyName: String { "ssh:" + id.uuidString.lowercased() }
}

/// A thread, a project's coordinator or a chat outside projects that waits for the person.
public struct PhoneNeed: Equatable, Identifiable, Sendable {
    public var mac: UUID
    /// Nil: outside projects.
    public var project: RemoteProject?
    public var thread: RemoteThread
    public var id: UUID { thread.id }
    /// What its chat is sent to and watched with.
    public var projectID: UUID { project?.id ?? RemoteWire.noProject }
    /// It has a page of its own to answer on. Otherwise (it stopped with an error, or its browser waits for a site) the chat says more.
    public var isQuestion: Bool { thread.question != nil }
}

extension RemoteProject {
    /// Its coordinator first.
    public var chats: [RemoteThread] { (coordinator.map { [$0] } ?? []) + threads }
}
