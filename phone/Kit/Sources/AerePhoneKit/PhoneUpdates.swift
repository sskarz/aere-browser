//
//  PhoneUpdates.swift
//  AerePhoneKit
//
//  (Update from the phone, 2026-12-26) A newer Aere for a Mac, started from here (docs/features/iphone-app.md). That Mac finds and checks
//  it; from here goes only "that one, now" or "once nothing is in the way".
//
//  While it restarts the line is cut, as when Aere there was closed. For five minutes the app says that it updates, tries again every
//  few seconds and keeps what is pressed. It went well when that Mac says it runs the build it was asked for, and not before.
//

import AereAgentKit
import Foundation

/// What a Mac's card shows about it.
public enum PhoneUpdate: Equatable, Sendable {
    case ready(RemoteUpdate.Version)
    /// For nothing to be in the way.
    case waits(RemoteUpdate.Version)
    case goes(RemoteUpdate.Version, progress: Double)
    case done(RemoteUpdate.Version)
}

extension PhoneLink {
    struct Updating {
        var to: RemoteUpdate.Version
        /// The build that ran before.
        var from: String?
        var progress = 0.0
        /// That Mac says so. Until then the person was only faster.
        var isGoing = false
        /// The line went, and that Mac may have had the press.
        var wasCut = false
        /// It should have been back.
        var isLate = false
        /// The last sign of it.
        var since = Date()
    }
    static let updateSeconds = 300.0
    static let didntGoIn = "The update didn\u{2019}t go in. Try again."

    public var updateCard: PhoneUpdate? {
        if let updated { return .done(updated) }
        if let updating { return updating.isLate || trouble != nil ? nil : .goes(updating.to, progress: updating.progress) }
        guard isOn, let update, let offer = update.offer else { return nil }
        return (wantsToWait ?? update.waits ?? false) ? .waits(offer) : .ready(offer)
    }

    /// Aere there restarts for an update, or is about to.
    public var isUpdating: Bool { updating?.isLate == false }
    /// It is away for that, or goes in a moment: what is sent there waits. Not while it is only downloaded.
    public var isAwayForUpdate: Bool { isUpdating && trouble == nil && (!isOn || (updating?.progress ?? 0) >= 0.8) }
    /// It should have been back by now.
    public var isUpdateLate: Bool { updating?.isLate == true }

    /// What the person has to know before it goes in at once.
    public var updateEnds: [RemoteUpdate.Other] { (update?.others ?? []).compactMap(RemoteUpdate.Other.init) }

    /// And something that this app is too old to have words for.
    public var updateEndsMore: Bool { (update?.others ?? []).count > updateEnds.count }

    /// That Mac's card says something about it.
    public var hasUpdateToShow: Bool { updateCard != nil || (isOn && updateProblem != nil) || !updatableAgents.isEmpty }

    /// Nothing has to be stopped for it, as far as is known here.
    public var updateIsInNobodysWay: Bool { update?.stops.isEmpty != false && !updateEndsMore && updateEnds.allSatisfy { $0 == .sheet } }

    /// What it waits for, in words.
    public var updateWaitsFor: String {
        let count = update?.stops.count ?? 0
        if count > 0 { return count == 1 ? "Waits for 1 agent" : "Waits for \(count) agents" }
        return switch updateEnds.first {
        case .page: "Waits for a page with something typed in it"
        case .draft: "Waits for a message that isn\u{2019}t sent"
        case .download: "Waits for a download"
        case .window: "Waits for a window that wouldn\u{2019}t come back"
        case .sound: "Waits until a page was read out"
        case .guest: "Waits for another app\u{2019}s agent"
        case .sheet: "Waits for something open on \(name)"
        case .person: "Waits until nobody uses \(name)"
        case nil: "Waits for a quiet moment"
        }
    }

    /// The same for what it would end.
    public func updateWouldEnd(_ other: RemoteUpdate.Other) -> String? {
        switch other {
        case .page: "What is typed in a page"
        case .draft: "A message that isn\u{2019}t sent"
        case .download: "A download"
        case .window: "A window that doesn\u{2019}t come back"
        case .sound: "A page being read out"
        case .guest: "Another app\u{2019}s agent in the browser"
        case .person: "Someone is using \(name)"
        case .sheet: nil
        }
    }

    /// The person looks at that Mac's card.
    public func lookForUpdate() {
        guard isOn, update != nil, updating == nil else { return }
        press({ .update(id: $0, .look) }) { _ in }
    }

    public func updateWhenDone() { setWaits(true) }
    public func dontUpdate() { setWaits(false) }

    private func setWaits(_ waits: Bool) {
        guard let offer = update?.offer, updating == nil else { return }
        updateProblem = nil
        wantsToWait = waits
        press({ .update(id: $0, waits ? .whenDone(build: offer.build) : .cancel) }) { [weak self] problem in
            guard let self else { return }
            // What it says from here on counts. Mostly it has by now.
            if problem == nil, self.update?.waits ?? false == waits || self.updating != nil { self.wantsToWait = nil }
            if let problem {
                self.wantsToWait = nil
                // Else that Mac says whether it had it.
                if problem != self.unsure { self.updateProblem = problem }
            }
        }
    }

    /// Now. The person saw what `update` says it ends.
    public func updateNow() {
        guard let update, let offer = update.offer, updating == nil else { return }
        updateProblem = nil
        wantsToWait = nil
        updating = Updating(to: offer, from: update.running.build)
        followUpdate()
        press({ .update(id: $0, .now(build: offer.build, stopping: update.stops.map(\.id), others: update.others ?? [])) }) { [weak self] problem in
            guard let self, let problem else { return }
            // It may be on its way there: that Mac will say.
            if problem == self.unsure { return }
            self.endUpdate(problem)
        }
    }

    /// That Mac's agents that have a newer version, and those that were just updated.
    public var updatableAgents: [RemoteUpdate.Agent] {
        guard isOn, !isUpdating else { return [] }
        return (update?.agents ?? []).map { agent in
            guard agentsAsked.contains(agent.id) else { return agent }
            var agent = agent
            (agent.isUpdating, agent.problem) = (true, nil)
            return agent
        }
    }

    public func updateAgent(_ id: String) {
        guard isOn, agentsAsked.insert(id).inserted else { return }
        press({ .update(id: $0, .agent(id)) }) { [weak self] problem in
            guard let self, let problem else { return }
            self.agentsAsked.remove(id)
            if problem == self.unsure { return }
            if let place = self.update?.agents?.firstIndex(where: { $0.id == id }) { self.update?.agents?[place].problem = problem }
        }
    }

    func take(_ new: RemoteUpdate) {
        let old = update
        update = new
        saysUpdates = true
        agentsAsked = agentsAsked.filter { id in new.agents?.contains { $0.id == id && $0.newer != nil && $0.isUpdating != true && $0.problem == nil } ?? false }
        if new.offer == nil || new.waits ?? false == wantsToWait || new.progress != nil { wantsToWait = nil }
        // (What was said about an earlier one, or before it went on, is over.)
        if new.problem != old?.problem || new.running != old?.running || new.offer != old?.offer || new.waits == true || new.progress != nil { updateProblem = new.problem }
        guard let mine = updating else {
            // Begun by itself, there, or on another phone.
            if new.progress != nil, let offer = new.offer {
                updating = Updating(to: offer, from: new.running.build, progress: new.progress ?? 0, isGoing: true)
                followUpdate()
            } else if old?.waits == true, let offer = old?.offer, offer.build == new.running.build { arrived(offer) }
            return
        }
        if mine.to.build == new.running.build { return arrived(mine.to) }
        // An even newer one was there by then.
        if mine.wasCut, let from = mine.from, from != new.running.build { return arrived(new.running) }
        if let progress = new.progress {
            // (A bar doesn't go back.)
            updating = Updating(to: new.offer ?? mine.to, from: mine.from, progress: max(progress, mine.progress), isGoing: true)
            return followUpdate()
        }
        // The press goes there once more over the new line.
        guard !isPressed({ if case .update(_, .now) = $0 { true } else { false } }) else { return }
        if mine.wasCut { endUpdate(new.problem ?? Self.didntGoIn) }
        else if mine.isGoing || new.waits == true || new.offer?.build != mine.to.build || new.problem != old?.problem { endUpdate(new.problem) }
    }

    private func arrived(_ version: RemoteUpdate.Version) {
        endUpdate(nil)
        updated = version
        let seconds = 2 * second
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.updated = nil
        }
    }

    /// The first list of a connection came, and what that Mac says about updates comes with it. It runs an Aere that says nothing if it doesn't.
    func expectUpdate() {
        guard update != nil || updating != nil else { return }
        let seconds = 10 * second, connection = connection
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.isOn, self.connection == connection, !self.saysUpdates else { return }
            self.update = nil
            self.wantsToWait = nil
            self.endUpdate(nil)
        }
    }

    func endUpdate(_ problem: String?) {
        updateClock?.cancel()
        updateClock = nil
        updating = nil
        updateProblem = problem
    }

    /// The line went.
    func updateWasCut() {
        if updating != nil { updating?.wasCut = true }
    }

    /// Counted while the app is on screen: put away for an hour, it still gives that Mac a moment.
    func followUpdate() {
        updateClock?.cancel()
        guard let updating, !updating.isLate else { return }
        let left = max(20 * second, Self.updateSeconds * second - Date().timeIntervalSince(updating.since))
        updateClock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled, let self, self.updating != nil else { return }
            // It says nothing about it any more, though it is there.
            if self.isOn { return self.endUpdate(self.update?.problem ?? Self.didntGoIn) }
            self.updating?.isLate = true
            self.dropOldPresses()
        }
    }

    /// What a Mac that restarts looks like from here.
    func isFromUpdate(_ trouble: RemoteTrouble) -> Bool {
        // (While it is only downloaded nothing there restarts.)
        guard isAdded, isUpdating, !isOffline, updating?.isGoing != true || (updating?.progress ?? 0) >= 0.65 else { return false }
        return switch trouble {
        // (The last: it closed in the middle of a greeting.)
        case .unreachable, .lost, .aereNotOpen, .aereMissing, .nothingAnswers, .tryLater, .other(nil): true
        default: false
        }
    }
}
