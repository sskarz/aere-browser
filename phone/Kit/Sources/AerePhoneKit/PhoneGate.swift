//
//  PhoneGate.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) What stands between this phone and a Mac's terminals or its screen, the same for both: Face ID, the line,
//  the yes of the person at that Mac. As `MachineAccess` on the Mac.
//
//  Whether this phone may is that Mac's to say, at every message (RemoteBytes.swift). Face ID is this phone's own question on top, for whoever
//  holds it.
//

import AereAgentKit
import Foundation
import Observation

@MainActor @Observable
public final class PhoneGate {
    public enum Obstacle: Equatable, Sendable {
        /// Face ID first.
        case locked
        /// The line isn't there yet, or not again.
        case connecting
        /// What is wrong, in words.
        case away(String)
        /// The Aere there can't.
        case cannot
        /// The person at that Mac has to say yes first. `isAsked`: the question is on its screen.
        case asks(isAsked: Bool, saidNo: Bool)
    }

    public let link: PhoneLink
    private let grant: RemoteGrantAsk
    private var kind: RemoteBytesKind { grant == .terminal ? .terminal : .screen }
    /// The person showed who they are, on this visit.
    public private(set) var isUnlocked = false
    /// Something to tell, once.
    public var problem: String?
    /// The question is on its way there, and what that Mac had said before it.
    private var isAsking = false
    @ObservationIgnored private var before: RemoteGrantState?
    /// It asks for the yes by itself once, when the person opened the page.
    @ObservationIgnored private var asksByItself = true

    init(_ link: PhoneLink, _ grant: RemoteGrantAsk) {
        self.link = link
        self.grant = grant
    }

    public var obstacle: Obstacle? {
        guard isUnlocked else { return .locked }
        switch link.state {
        case .on: break
        case .connecting: return .connecting
        default: return link.troubleText.map { .away($0.title) } ?? .connecting
        }
        guard let state = link.grants else { return link.isFresh && !link.offers(kind) ? .cannot : .connecting }
        guard state.offers(kind) else { return .cannot }
        return state.grants.has(grant) ? nil : .asks(isAsked: isAsking || state.asking == grant, saidNo: !isAsking && state.saidNo == grant)
    }

    /// Something changed. True: nothing is in the way.
    func follow() -> Bool {
        // The question is there, or was answered.
        if isAsking, link.grants != before { isAsking = false }
        let obstacle = obstacle
        if case .asks(false, false) = obstacle, asksByItself { ask() }
        // From now on only the person asks again.
        if case .asks(_, true) = obstacle { asksByItself = false }
        guard obstacle == nil else { return false }
        asksByItself = false
        return true
    }

    func unlock() { isUnlocked = true }
    func lock() { isUnlocked = false }

    public func ask() {
        guard !isAsking else { return }
        asksByItself = false
        isAsking = true
        before = link.grants
        Task {
            guard let problem = await link.press({ [grant] in .askGrant(id: $0, grant) }) else {
                if link.grants != before { isAsking = false }
                return
            }
            isAsking = false
            self.problem = problem
        }
    }
}
