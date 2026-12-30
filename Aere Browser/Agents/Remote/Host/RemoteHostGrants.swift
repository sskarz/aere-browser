//
//  RemoteHostGrants.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) What each device may do on this Mac besides its projects (`RemoteGrants`): use a terminal, see or
//  use the screen. It is off until the person here says yes, in Settings or on the card that comes up when the device asks
//  (`RemoteGrantCardView`), and it can be taken back at any time: what is open ends at once.
//
//  The list of devices is a setting any program of this user could write, so each yes is signed with this Mac's key, and all of them again after each
//  change: what somebody kept of the list from before doesn't count any more. What a device may is
//  looked up again at every message of a stream (`RemoteBytesDesk.mayUse`).
//

import AereAgentKit
import AppKit

@MainActor
final class RemoteHostGrants {
    static let shared = RemoteHostGrants()

    /// What this Mac has to offer at all.
    static let offers: [RemoteBytesKind] = [.screen, .terminal]
    /// The screen can be used too, not only looked at (`ScreenHands`).
    static let hasControl = true

    struct Asking: Equatable {
        var device: String, name: String
        /// What it called itself when it was let in, where that was something else.
        var oldName: String?
        var isPhone: Bool
        var ask: RemoteGrantAsk
        /// What the card begins with: what it has, and what it asks for.
        var picked: RemoteGrants
    }

    private(set) var asking: Asking?
    private(set) var shownCard: RemoteGrantCardView?
    private var timeout: DispatchWorkItem?
    /// While the card is up: which window is in front.
    private var observers: [NSObjectProtocol] = []
    private var saidNo: [String: RemoteGrantAsk] = [:]
    /// Questions of a device that got no yes, and until when it may not ask again: a device somebody else holds could go on asking
    /// until a card is pressed by mistake.
    private var refusals: [String: (count: Int, quietUntil: Date)] = [:]
    static let maxRefusals = 3
    static var coolDown: TimeInterval = 10
    static var answerTimeout: TimeInterval = 300

    private var host: RemoteHost { .shared }

    private init() {}

    // MARK: What a device may

    private var verified: [String: (grants: RemoteGrants, voucher: String, result: RemoteGrants)] = [:]

    func grants(of device: String) -> RemoteGrants {
        guard AereSettings.shared.agentsEnabled, host.isStillAllowed(device), let known = host.devices.first(where: { $0.id == device }),
              let grants = known.grants, let voucher = known.grantVoucher, let identity = RemoteMac.loadedIdentity, let stamp = RemoteMac.loadedGrantStamp else { return .none }
        if let done = verified[device], done.grants == grants, done.voucher == voucher { return done.result }
        let result = identity.grants(of: device, grants, voucher, stamp: stamp)
        verified[device] = (grants, voucher, result)
        return result
    }

    func state(for device: String) -> RemoteGrantState {
        RemoteGrantState(grants(of: device), offers: Self.offers, asking: asking?.device == device ? asking?.ask : nil, saidNo: saidNo[device],
                         work: RemoteHostWork.shared.state(for: device))
    }

    /// The person here decided, in Settings or on the card.
    func set(_ grants: RemoteGrants, for device: String) {
        guard RemoteMac.loadedIdentity != nil else {
            // Only until the Keychain was read once.
            Task { @MainActor in if await RemoteMac.identity() != nil { self.set(grants, for: device) } }
            return
        }
        guard host.devices.contains(where: { $0.id == device }) else { return }
        saidNo[device] = nil
        refusals[device] = nil
        // They answered it that way.
        if asking?.device == device { settle() }
        let had = self.grants(of: device).screen
        sign(device, grants)
        if !grants.terminal { MacTerminals.shared.closeAll(of: device) }
        if grants.screen != .off { MacScreen.askSystem() }
        if grants.screen == .control, had != .control { ScreenHands.askSystem() }
        MacScreen.shared.grantsChanged()
    }

    /// Every yes there is anew, and this one. Nothing signed before counts from here on.
    private func sign(_ changed: String?, _ grants: RemoteGrants = .none) {
        guard let identity = RemoteMac.loadedIdentity else { return }
        var list = host.devices
        let old = RemoteMac.loadedGrantStamp
        let now = list.map { known in
            known.id == changed ? grants : old.map { identity.grants(of: known.id, known.grants, known.grantVoucher, stamp: $0) } ?? .none
        }
        let stamp = RemoteMac.newGrantStamp()
        for (index, may) in now.enumerated() {
            list[index].grants = may == .none ? nil : may
            list[index].grantVoucher = may == .none ? nil : identity.voucher(for: list[index].id, may, stamp: stamp)
        }
        verified = [:]
        host.setDevices(list)
    }

    // MARK: A device asks

    /// Nil: the person here is asked, or needn't be.
    func ask(_ ask: RemoteGrantAsk, from device: String) -> String? {
        let kind: RemoteBytesKind = ask == .terminal ? .terminal : .screen
        guard host.isStillAllowed(device), let known = host.devices.first(where: { $0.id == device }) else { return RemoteHost.isNotLetIn }
        guard Self.offers.contains(kind), ask != .control || Self.hasControl else { return "That Mac can\u{2019}t do that." }
        let has = grants(of: device)
        guard !has.has(ask) else { return nil }
        if let asking { return asking.device == device && asking.ask == ask ? nil : "That Mac is asking about something else. Answer that first." }
        guard host.asking == nil, host.unconfirmed == nil else { return "That Mac is asking about something else. Answer that first." }
        if let refused = refusals[device] {
            guard refused.count < Self.maxRefusals else { return "Allow it on that Mac, in Settings, Your Machines." }
            guard Date() >= refused.quietUntil else { return "That Mac said no just now. Try again in a moment." }
        }
        saidNo[device] = nil
        asking = Asking(device: device, name: known.name, oldName: known.oldName, isPhone: known.isPhone, ask: ask, picked: has.adding(ask))
        showCard()
        observers = Self.followWindows { RemoteHostGrants.shared.windowsChanged() }
        let work = DispatchWorkItem { MainActor.assumeIsolated { self.answer(nil) } }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout, execute: work)
        changed()
        return nil
    }

    /// Nil: Don't Allow, or nobody answered.
    func answer(_ picked: RemoteGrants?) {
        guard let asking else { return }
        if let picked, picked != grants(of: asking.device) || picked.has(asking.ask) {
            settle()
            return set(picked, for: asking.device)
        }
        settle()
        let count = (refusals[asking.device]?.count ?? 0) + 1
        refusals[asking.device] = (count, Date().addingTimeInterval(Self.coolDown * pow(2, Double(count - 1))))
        saidNo[asking.device] = asking.ask
        changed()
    }

    /// It is removed: a question about it is over, and so is what it opened.
    func forget(_ device: String) {
        if asking?.device == device { settle() }
        saidNo[device] = nil
        refusals[device] = nil
        // (It is off the list already.)
        if RemoteMac.loadedGrantStamp != nil { sign(nil) }
        MacTerminals.shared.closeAll(of: device)
    }

    /// It is back: what it was told before is old.
    func isBack(_ device: String) { saidNo[device] = nil }

    /// Nobody may come in any more.
    func endAll(isOver: Bool) {
        settle()
        if isOver { MacTerminals.shared.closeAll() } else { MacTerminals.shared.closeAllOfDevices() }
    }

    private func changed() {
        host.connections.forEach { $0.followGrants() }
        NotificationCenter.default.post(name: RemoteHost.didChange, object: host)
    }

    private func settle() {
        timeout?.cancel()
        timeout = nil
        asking = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        shownCard?.onAnswer = nil
        shownCard?.removeFromSuperview()
        shownCard = nil
    }

    // MARK: The card

    /// The question is in the window in front, and in the next one that opens where there is none.
    func windowsChanged() { showCard() }

    private func showCard() {
        guard let asking else { return }
        guard let place = Self.frontPlace else {
            shownCard?.removeFromSuperview()
            return
        }
        guard shownCard?.superview !== place else { return }
        // (The same card: what was picked on it stays. Its buttons wait again.)
        let card = shownCard ?? RemoteGrantCardView(asking, offers: Self.offers)
        card.onAnswer = { [weak self] in self?.answer($0) }
        card.restartGuard()
        card.frame = place.bounds
        place.addSubview(card, positioned: .above, relativeTo: nil)
        card.needsLayout = true
        card.layoutSubtreeIfNeeded()
        card.comeIn()
        shownCard = card
    }

    /// Another window may be in front now. (For this question, and for the one whether a device is let in at all.)
    static func followWindows(_ changed: @escaping @MainActor @Sendable () -> Void) -> [NSObjectProtocol] {
        [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification].map {
            // (A moment later: which one is in front then.)
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { changed() } }
            }
        }
    }

    /// Where a question is seen now.
    static var frontPlace: NSView? {
        // (Right after a click the list is still in the old order; the window that has the keys is the one in front.)
        let order = ([NSApp.keyWindow].compactMap { $0 } + NSApp.orderedWindows).filter { $0.isVisible && $0.isOnActiveSpace }
        return place(browser: RemoteHost.browserForCard?.rootView, settings: AereAppController.shared.settingsController?.tabsView, order: order)
    }

    /// Settings stays open after a device was connected, over the browser's window: a question behind it is one nobody sees.
    /// `order`: the windows on the screen, the one in front first.
    static func place(browser: NSView?, settings: NSView?, order: [NSWindow]) -> NSView? {
        guard let settings, let front = order.firstIndex(where: { $0 === settings.window }) else { return browser }
        guard let browser, let behind = order.firstIndex(where: { $0 === browser.window }) else { return settings }
        return front < behind ? settings : browser
    }

    func resetForTests() {
        settle()
        saidNo = [:]
        refusals = [:]
        verified = [:]
        Self.coolDown = 10
        Self.answerTimeout = 300
    }
}
