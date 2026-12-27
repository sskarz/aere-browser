//
//  RemotePairing.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) Connecting another Mac: the person pressed Connect here (docs/features/your-machines.md).
//  Both Macs show the same six digits and both people say yes; then each opens the other's projects. A Mac that is known here
//  already, and lets this one in, needs no digits.
//
//  Nothing is kept until both said yes: a Mac that is left halfway is forgotten on both sides.
//

import AereAgentKit
import Foundation
import Network

@MainActor
final class RemotePairing {
    static let shared = RemotePairing()
    static let didChange = Notification.Name("aere.remotePairing.didChange")

    enum State: Equatable {
        case idle
        /// Aere doesn't answer there yet. It goes on when it does (`look`).
        case waits(name: String)
        case reaching(name: String)
        /// `iSaidYes`: now it is the other Mac's turn.
        case asks(name: String, code: String, iSaidYes: Bool)
        case failed(name: String, RemoteTrouble)
        /// The Mac that asked this one went away before its person said yes.
        case left(name: String)
        case done(machine: UUID)
    }
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            if case .asks = state { waitForAnswers() } else { patience?.cancel(); patience = nil }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }
    private(set) var target: RemoteNearbyFinder.Found?
    private var link: RemoteMachineLink?
    private var iSaidYes = false
    private var askedAgain = false
    /// Both said yes, and that Mac is asked whether it is still there.
    private var isFinishing = false
    private var patience: DispatchWorkItem?

    private init() {}

    var isRunning: Bool {
        switch state {
        case .reaching, .asks: true
        default: false
        }
    }

    // MARK: Connect

    func connect(_ found: RemoteNearbyFinder.Found) {
        cancel()
        target = found
        askedAgain = false
        if found.isReady { reach() } else { state = .waits(name: found.name) }
    }

    /// What the page sees now: the Mac this one waits for may be there.
    func look(among found: [RemoteNearbyFinder.Found]) {
        guard case .waits = state, let target, let one = found.first(where: { $0.isReady && $0.isSame(as: target) }) else { return }
        connect(one)
    }

    /// Where it says it is now: Tailscale may have come on there since.
    func tryAgain() { if let target { connect(RemoteNearbyFinder.shared.found.first { $0.sign != nil && $0.sign == target.sign } ?? target) } }

    private func reach() {
        guard let target else { return }
        iSaidYes = false
        state = .reaching(name: target.name)
        let machine = RemoteMachine(name: target.name, direct: target.route, kind: target.kind.rawValue)
        let link = RemoteMachineLink(machine: machine)
        link.pairing = .init(sign: target.sign, place: target.place)
        self.link = link
        link.onChange = { [weak self, weak link] in if let self, let link, self.link === link { self.follow(link) } }
        link.connect()
    }

    private static let isPhone = "It is in the list on this Mac as an iPhone. Remove it from the list, then connect again."

    private func follow(_ link: RemoteMachineLink) {
        guard let target else { return }
        let name = link.machine.name
        switch link.state {
        case .connecting, .off: break
        case .waiting(let code): state = .asks(name: name, code: code, iSaidYes: iSaidYes)
        case .on:
            guard let host = link.machine.host else { return }
            guard !RemoteHost.shared.isPhone(host) else {
                leave(link)
                return stop(.failed(name: name, .other(Self.isPhone)))
            }
            if case .asks(_, let code, _) = state {
                // The other Mac's person was faster.
                if iSaidYes { finish(link, host) } else { state = .asks(name: name, code: code, iSaidYes: false) }
            } else if let identity = link.identity, RemoteHost.shared.isVouched(host, by: identity) {
                finish(link, host)
            } else if askedAgain {
                stop(.failed(name: name, .other(nil)))
            } else {
                // It lets this Mac in, but this one was set up anew or has removed it: it could be anyone. Both are asked again.
                askedAgain = true
                link.onChange = nil
                link.forgetThisMac(.askAgain) { [weak self] in self?.reach() }
                self.link = nil
            }
        case .trouble(let why):
            // Both pressed Connect, and the other Mac's request is the one that goes on: the card here says so.
            if why == .tryLater, let asking = RemoteHost.shared.asking, RemoteDirect.sign(of: asking.device) == target.sign { return stop(.idle) }
            stop(.failed(name: name, why))
        }
    }

    // MARK: The person here

    /// `code`: the digits they saw.
    func allow(code: String) {
        guard case .asks(let name, code, false) = state, let link else { return }
        iSaidYes = true
        state = .asks(name: name, code: code, iSaidYes: true)
        if link.isOn, let host = link.machine.host { finish(link, host) }
    }

    /// Don't Allow, Cancel, or the page was closed.
    func cancel() {
        guard let link else { return stop(.idle) }
        leave(link)
        stop(.idle)
    }

    /// Before `stop`. The other Mac's person may have said yes already: it forgets that. One that is connected here already stays as it was.
    private func leave(_ link: RemoteMachineLink) {
        link.onChange = nil
        guard link.isOn else { return }
        if let host = link.machine.host, let identity = link.identity, RemoteHost.shared.isVouched(host, by: identity) { return }
        link.forgetThisMac {}
    }

    private func stop(_ end: State) {
        let old = link
        link = nil
        old?.onChange = nil
        old?.close()
        iSaidYes = false
        isFinishing = false
        state = end
        if end == .idle { target = nil }
    }

    private func finish(_ link: RemoteMachineLink, _ host: String) {
        guard !isFinishing else { return }
        isFinishing = true
        // It may have fallen asleep since it said yes: what is kept here is kept there.
        link.checkIsThere { [weak self, weak link] isThere in
            guard let self, let link, self.link === link else { return }
            self.isFinishing = false
            guard isThere, let identity = link.identity else { return self.stop(.failed(name: link.machine.name, .lost)) }
            guard RemoteHost.shared.allow(host, name: link.machine.name, by: identity) else {
                self.leave(link)
                return self.stop(.failed(name: link.machine.name, .other(Self.isPhone)))
            }
            link.onChange = nil
            self.link = nil
            link.pairing = nil
            RemoteMachines.shared.add(link.machine, link: link)
            link.saysItIsMutual()
            self.target = nil
            self.state = .done(machine: link.id)
        }
    }

    /// As long as the other Mac asks its person: then the digits are over here too.
    private func waitForAnswers() {
        guard patience == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, case .asks(let name, _, _) = self.state else { return }
                if let link = self.link { self.leave(link) }
                self.stop(.failed(name: name, .unanswered))
            }
        }
        patience = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteHost.answerTimeout + 5, execute: work)
    }

    /// The words on the page were read.
    func dismiss() { if !isRunning { stop(.idle) } }

    // MARK: The other Mac asks

    /// Both people pressed Connect at once. The Mac with the lower key goes on with its own request, and the other's gives way.
    /// False: the one that came in doesn't.
    func yields(to device: String, own: String) -> Bool {
        guard isRunning, target?.sign == RemoteDirect.sign(of: device) else {
            // Busy with a third one.
            return !isRunning
        }
        guard device < own else { return false }
        stop(.idle)
        return true
    }

    /// This Mac goes to sleep.
    func lineIsGone() {
        guard isRunning, let target else { return }
        stop(.failed(name: target.name, .lost))
    }

    func wasLeft(by name: String) { if !isRunning { state = .left(name: name) } }

    func resetForTests() { stop(.idle) }
}

/// "Stay reachable": the one switch about this Mac. It keeps Aere and its agents going when the person closes it, and, on a Mac without a
/// battery, the Mac awake. Turned on with the first Mac that is connected.
@MainActor
enum RemoteReach {
    static let chosenKey = "aere.machines.reachChosen"

    static var isOn: Bool { KeepWorking.shared.isOn }

    static func set(_ on: Bool) {
        AereSettings.shared.defaults.set(true, forKey: chosenKey)
        KeepWorking.shared.set(on)
        // A MacBook sleeps when its person closes it, whatever Aere wants; awake on battery it would only run down.
        RemoteAwake.shared.set(on && !RemoteMac.hasBattery)
    }

    static func wasConnected() {
        RemoteHost.shared.setSharing(true)
        guard !AereSettings.shared.defaults.bool(forKey: chosenKey) else { return }
        set(true)
    }
}
