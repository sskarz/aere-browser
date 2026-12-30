//
//  RemoteGrants.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) What the person allowed one of their devices on this Mac besides its projects: to see or
//  use its screen, and a terminal. Either is as good as sitting at the Mac, so being connected never includes them: each is off
//  until the person turns it on at that Mac, for that device, and it can only be turned on there.
//

import Foundation

nonisolated public enum RemoteScreenGrant: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case off, look, control

    /// One a newer Aere may say is none this one can hold to.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off
    }
}

nonisolated public struct RemoteGrants: Codable, Equatable, Hashable, Sendable {
    public var screen: RemoteScreenGrant
    public var terminal: Bool
    public init(screen: RemoteScreenGrant = .off, terminal: Bool = false) {
        self.screen = screen
        self.terminal = terminal
    }

    public static let none = RemoteGrants()

    public func allows(_ kind: RemoteBytesKind) -> Bool {
        switch kind {
        case .terminal: terminal
        case .screen: screen != .off
        // That Mac's own rule, for all of them (`RemoteWorkHere`).
        case .ssh: false
        }
    }

    public func has(_ ask: RemoteGrantAsk) -> Bool {
        switch ask {
        case .terminal: terminal
        case .look: screen != .off
        case .control: screen == .control
        }
    }

    /// With a yes to `ask`, and nothing more: to look isn't to control.
    public func adding(_ ask: RemoteGrantAsk) -> RemoteGrants {
        guard !has(ask) else { return self }
        var grants = self
        switch ask {
        case .terminal: grants.terminal = true
        case .look: grants.screen = .look
        case .control: grants.screen = .control
        }
        return grants
    }
}

/// What a device asks the person at that Mac for: one thing, whatever else there is.
nonisolated public enum RemoteGrantAsk: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case look, control, terminal
}

/// What that Mac says of it to the device, at the start and whenever it changed.
nonisolated public struct RemoteGrantState: Codable, Equatable, Sendable {
    public var grants: RemoteGrants
    /// What this Mac can offer at all (`RemoteBytesKind`). One without a screen has none.
    public var offers: [String]
    /// The question is on that Mac's screen now.
    public var asking: RemoteGrantAsk?
    /// The last one got a no.
    public var saidNo: RemoteGrantAsk?
    /// Agents that work on that Mac. Nil: an Aere that has no such thing, or this is a phone.
    public var work: RemoteWorkHere?
    public init(_ grants: RemoteGrants, offers: [RemoteBytesKind], asking: RemoteGrantAsk? = nil, saidNo: RemoteGrantAsk? = nil, work: RemoteWorkHere? = nil) {
        self.grants = grants
        self.offers = offers.map(\.rawValue)
        self.asking = asking
        self.saidNo = saidNo
        self.work = work
    }
    public func offers(_ kind: RemoteBytesKind) -> Bool { offers.contains(kind.rawValue) }
}

extension RemoteIdentity {
    /// This Mac's word that the person gave `device` these. The list of devices is a setting that any program of this user can write; this
    /// needs the key in the Keychain (`voucher(for:)`). `stamp` is there too and is another one after each change, so a word from before
    /// that somebody kept doesn't count again.
    public func voucher(for device: String, _ grants: RemoteGrants, stamp: String) -> String { sign(Self.granted(device, grants, stamp)) }

    /// What `device` may do by that word; nothing where it isn't right.
    public func grants(of device: String, _ grants: RemoteGrants?, _ voucher: String?, stamp: String) -> RemoteGrants {
        guard let grants, let voucher, Self.isSigned(Self.granted(device, grants, stamp), by: id, voucher) else { return .none }
        return grants
    }

    private static func granted(_ device: String, _ grants: RemoteGrants, _ stamp: String) -> Data {
        Data("aere-granted screen=\(grants.screen.rawValue) terminal=\(grants.terminal) \(stamp) \(device)".utf8)
    }
}
