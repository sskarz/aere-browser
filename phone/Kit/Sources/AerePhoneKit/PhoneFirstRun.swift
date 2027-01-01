//
//  PhoneFirstRun.swift
//  AerePhoneKit
//
//  (First run, 2026-12-24) Which page of Aere Agents' first run is on screen, and where each button leads
//  (docs/features/iphone-first-run.md). No views in here, so every path is tried in tests: the app gives it the network and what was kept.
//
//  The same pages connect another Mac later.
//

import AereAgentKit
import Foundation
import Observation

/// What the first run needs of the app.
@MainActor
public struct PhoneFirstRunWorld {
    public var macs: PhoneMacs
    public var finder: any PhoneLooking
    /// Whether iOS would still ask about notifications, and that Mac can send some.
    public var canOfferAlerts: (PhoneLink) async -> Bool
    /// Why not, in words. Nil: they are on, or the person said no to iOS.
    public var turnOnAlerts: (PhoneLink) async -> String?
    /// This phone is on Tailscale now.
    public var hasTailscale: () -> Bool
    /// VoiceOver reads a page: it doesn't go on by itself.
    public var waitsForPerson: () -> Bool
    /// `PhoneFirstRun.place`, over a restart.
    public var keep: (String) -> Void
    /// How long a second of waiting takes.
    public var second: Double

    public init(macs: PhoneMacs, finder: any PhoneLooking,
                canOfferAlerts: @escaping (PhoneLink) async -> Bool, turnOnAlerts: @escaping (PhoneLink) async -> String?,
                hasTailscale: @escaping () -> Bool, waitsForPerson: @escaping () -> Bool = { false }, keep: @escaping (String) -> Void = { _ in }, second: Double = 1) {
        self.macs = macs
        self.finder = finder
        self.canOfferAlerts = canOfferAlerts
        self.turnOnAlerts = turnOnAlerts
        self.hasTailscale = hasTailscale
        self.waitsForPerson = waitsForPerson
        self.keep = keep
        self.second = second
    }
}

@MainActor @Observable
public final class PhoneFirstRun {
    /// `whole`: the first time. `mac`: a Mac to connect, later.
    public enum Part: Sendable { case whole, mac }

    public enum Page: Equatable, Sendable {
        case hello
        /// Nothing found yet.
        case find
        /// `chosen` is there.
        case mac
        case several
        /// Both show them; the person here says whether they are the same.
        case digits
        /// They said yes, or scanned the code: now it is the Mac's turn.
        case wait
        case ready, alerts
        case help, scan
        case trouble(Trouble)
        case done
    }

    public enum Trouble: Equatable, Sendable {
        /// iOS doesn't let the app look for the Mac.
        case refused
        /// Nobody pressed Allow there.
        case nobody
        /// The person here said that the numbers differ.
        case differs
        /// It left the network.
        case gone
        /// The line broke off, and the Mac is still there.
        case dropped
        /// It is on this network, or its code was scanned, and nothing gets through to it.
        case apart(RemoteWhere.Apart)
        /// The Mac answers, Aere there doesn't.
        case notOpen
        case old
        /// Anything else, in its own words.
        case other(PhoneTroubleText)
        /// What was scanned or pasted is no code, or one that ran out.
        case code(PhoneTroubleText)
    }

    public enum End: Equatable, Sendable {
        case connected
        /// To the pretend Mac.
        case lookAround
        /// Not Now, where a Mac was to be added.
        case left
    }

    public let part: Part
    public private(set) var page: Page { didSet { if page != oldValue { pageChanged(from: oldValue) } } }
    /// Those that can be connected and aren't yet.
    public private(set) var macs: [PhoneFoundMac] = []
    public private(set) var chosen: PhoneFoundMac?
    public private(set) var link: PhoneLink?
    /// The digits as they were last on screen: while a page leaves they stay in it.
    public private(set) var digits = ""
    /// A button was pressed, and it isn't done yet.
    public private(set) var isBusy = false
    /// Why alerts couldn't be turned on.
    public private(set) var alertProblem: String?
    public private(set) var end: End?

    /// The Mac's name, wherever a page says it.
    public var name: String { link?.name ?? chosen?.name ?? "your Mac" }
    /// The kind for its picture. Nil: not known yet.
    public var kind: RemoteMachineKind? { chosen?.kind ?? (link?.isAdded == true ? link?.mac.picture : nil) }
    /// The first time is over without these pages: a Mac is there that they didn't connect (added on the page for another Mac, or read
    /// once the phone was unlocked). What they still find nearby is another one.
    public var isOvertaken: Bool { part == .whole && link == nil && !world.macs.links.isEmpty }
    /// It goes on by itself, unless something reads it to the person.
    public private(set) var hasContinue = false

    @ObservationIgnored private let world: PhoneFirstRunWorld
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var going: Task<Void, Never>?
    /// What iOS says about looking is believed once it has said it for a moment: it first says yes in any case.
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// `chosen` comes from a code: it may never be seen on this network.
    @ObservationIgnored private(set) var isFromCode = false
    /// The person was told that iOS doesn't let the app look: the other ways are open to them all the same.
    @ObservationIgnored private var knowsRefused = false
    /// The page says why the Mac doesn't answer and the Mac is gone from the network: when it is back, that page is over.
    @ObservationIgnored private var hasVanished = false
    /// Since when this page is on screen.
    @ObservationIgnored private var since = Date()
    @ObservationIgnored private var tracking = 0
    /// Not This One: offered again once it went away and came back.
    @ObservationIgnored private var passed: Set<String> = []
    /// Don't Allow was pressed: that Mac asks nobody for a while, longer each time (`RemoteHost.quietUntil`).
    @ObservationIgnored private var noes = 0
    @ObservationIgnored private var quietUntil = Date.distantPast

    /// `place`: where it was left the last time (`PhoneFirstRunWorld.keep`).
    public init(_ part: Part, place: String? = nil, world: PhoneFirstRunWorld) {
        self.part = part
        self.world = world
        page = switch part {
        case .mac: .find
        case .whole:
            switch place {
            // Digits are asked for anew, never kept.
            case "mac": world.macs.links.isEmpty ? .find : .ready
            case "alerts": world.macs.links.isEmpty ? .hello : .ready
            default: .hello
            }
        }
        if case .ready = page { link = world.macs.links.last }
    }

    /// Kept with every page. Nil: nothing worth coming back to.
    private var place: String? {
        switch page {
        case .hello: "hello"
        case .find, .mac, .several, .digits, .wait, .help, .scan, .trouble: "mac"
        case .ready, .alerts: "alerts"
        case .done: "done"
        }
    }

    // MARK: The app comes and goes

    /// On screen, with nothing of iOS over it. iOS's own question takes this away, and gives it back with the answer.
    public func active() {
        let wasActive = isActive
        isActive = true
        if !isStarted {
            isStarted = true
            if part == .whole { world.keep(place ?? "") }
            pageChanged(from: nil)
        } else if !wasActive {
            // From iOS's question, or from the Settings app.
            if needsFinder { world.finder.again() }
            // They switched Tailscale on meanwhile.
            if case .trouble(.apart(let why)) = page, let chosen, [.offHere, .offOnBoth].contains(why), world.hasTailscale() { (self.chosen, page) = (newest(chosen), .mac) }
            follow()
        }
    }

    public func inactive() {
        isActive = false
        settling?.cancel()
        settling = nil
    }

    /// The page was closed from outside.
    public func close() {
        if link?.isAdded == false { link?.refuse(); link?.sleep() }
        leave()
    }

    private func leave() {
        [going, settling].forEach { $0?.cancel() }
        tracking += 1
        world.finder.stop()
    }

    private func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds * world.second))
        return !Task.isCancelled
    }

    // MARK: Pages

    private var needsFinder: Bool {
        switch page {
        case .find, .mac, .several, .help, .trouble: true
        // Still there for a Try Again; it asks nobody anything by itself.
        case .digits, .wait, .scan: true
        default: false
        }
    }

    private func pageChanged(from old: Page?) {
        since = Date()
        isBusy = false
        hasContinue = false
        if part == .whole, old != nil, let place { world.keep(place) }
        if needsFinder { world.finder.start() } else { world.finder.stop() }
        switch page {
        case .ready: goOn()
        case .trouble(let trouble):
            hasVanished = false
            if trouble == .refused { knowsRefused = true }
        case .done:
            leave()
            if end == nil { end = link?.isAdded == true ? .connected : .left }
        default: break
        }
        // What is there already may lead on.
        if page != .done { Task { [weak self] in self?.follow() } }
    }

    private func finish() { page = .done }

    /// Not Now: the first time there is nothing to go on to but the first page.
    private func giveUp() { page = part == .whole ? .hello : .done }

    /// For the tests and for pictures.
    func show(_ page: Page) { self.page = page }

    /// The large button.
    public func press() {
        guard !isBusy else { return }
        switch page {
        case .hello: page = .find
        case .mac: if let chosen { connect(newest(chosen)) }
        case .digits:
            // It came up by itself, under a finger that meant Connect.
            guard Date().timeIntervalSince(since) >= 0.7 * world.second else { return }
            link?.allow(digits)
            react()
        case .ready: Task { await afterReady() }
        case .alerts: turnOnAlerts()
        case .help: page = .scan
        case .trouble(let trouble):
            switch trouble {
            // Its button opens the Settings app.
            case .refused: break
            case .code: page = .scan
            case .differs:
                passed = []
                page = .find
            // The code only says where that Mac was then: with Tailscale on now it has another.
            case .apart(let why) where isFromCode && [.offOnBoth, .offThere].contains(why) && !isSeen: page = .scan
            case .nobody, .gone, .dropped, .apart, .notOpen, .old, .other: if let chosen { connect(newest(chosen)) } else { page = .find }
            }
        case .find, .several, .wait, .scan, .done: break
        }
    }

    /// The one below it.
    public func pressOther() {
        guard !isBusy || page == .mac || page == .scan || page == .alerts else { return }
        switch page {
        case .find: page = .help
        case .mac:
            let wasConnecting = isBusy
            dropLink()
            going?.cancel()
            isBusy = false
            if macs.count > 1 { page = .several } else if !wasConnecting {
                if let chosen { passed.insert(chosen.sign) }
                page = .help
            }
        case .digits:
            dropLink()
            page = .trouble(.differs)
        case .wait:
            dropLink()
            page = .find
        case .scan:
            dropLink()
            page = .help
        case .hello:
            end = .lookAround
            finish()
        // There are ways that need no looking.
        case .trouble(.refused): page = .help
        case .several, .help, .trouble: giveUp()
        case .alerts: finish()
        case .ready, .done: break
        }
    }

    private func dropLink() {
        let old = link
        link = nil
        guard let old, !old.isAdded else { return }
        old.refuse()
        old.sleep()
    }

    // MARK: The Mac

    /// Again and again, whenever something this looks at has changed.
    private func follow() {
        tracking += 1
        let current = tracking
        withObservationTracking { react() } onChange: { [weak self] in
            // It says so before the change: the next turn sees it.
            Task { @MainActor in
                // Only the newest one goes on, so they don't add up.
                if let self, self.tracking == current { self.follow() }
            }
        }
    }

    private func react() {
        let found = world.finder.found.filter { isNew($0) }, isRefused = world.finder.isRefused
        if found != macs { macs = found }
        passed.formIntersection(found.map(\.sign))
        lookAtLink()
        switch page {
        case _ where !isRefused: knowsRefused = false
        case _ where hasToSayRefused: return settle()
        default: break
        }
        if page == .trouble(.refused), !isRefused { settle() }
        switch page {
        case .find, .help: if found.contains(where: { !passed.contains($0.sign) }) { show(found) }
        case .several: if found.isEmpty { page = .find }
        case .mac:
            // Not while it is being reached: the line says how that goes.
            guard link == nil, !isFromCode, let chosen, !found.contains(where: { $0.sign == chosen.sign }) else { break }
            self.chosen = nil
            page = found.isEmpty ? .find : .several
        case .trouble(.gone), .trouble(.dropped), .trouble(.apart), .trouble(.notOpen), .trouble(.old):
            guard let chosen else { break }
            guard let now = found.first(where: { $0.sign == chosen.sign }) else { hasVanished = true; break }
            // It is back, or can be reached in a way it couldn't before.
            guard hasVanished || now.route != chosen.route && !isFromCode || now.isOlder != chosen.isOlder else { break }
            (self.chosen, isFromCode) = (now, false)
            page = .mac
        default: break
        }
    }

    /// What was found, once the page it replaces could be read.
    private func show(_ found: [PhoneFoundMac]) {
        let left = 1.2 * world.second - Date().timeIntervalSince(since)
        guard left <= 0 || page == .help else {
            going?.cancel()
            going = Task { [weak self] in
                try? await Task.sleep(for: .seconds(left + 0.001))
                if !Task.isCancelled { self?.follow() }
            }
            return
        }
        if found.count == 1 {
            (chosen, isFromCode) = (found[0], false)
            page = .mac
        } else { page = .several }
    }

    /// Connected already, unless only connecting it again helps: where it is listed, a button leads here.
    private func isNew(_ mac: PhoneFoundMac) -> Bool { world.macs.known(mac.sign).map { $0.troubleText?.help == .setUp } ?? true }

    /// The page waits for a Mac that will never be seen. One that is being reached says itself how that goes, and a code needs no looking.
    private var hasToSayRefused: Bool {
        switch page {
        case .find, .several: true
        case .help: !knowsRefused
        case .mac: link == nil && !isFromCode
        default: false
        }
    }

    /// While iOS still asks, the app isn't active.
    private func settle() {
        guard isActive, settling == nil else { return }
        settling = Task { [weak self] in
            guard await self?.wait(0.8) == true, let self else { return }
            settling = nil
            guard isActive else { return }
            switch page {
            case .trouble(.refused): if !world.finder.isRefused { page = .find }
            default: if world.finder.isRefused, hasToSayRefused { page = .trouble(.refused) }
            }
        }
    }

    /// It is on this network now.
    var isSeen: Bool { world.finder.found.contains { $0.sign == chosen?.sign } }
    /// Where the Mac says it is now, not when it was chosen.
    private func newest(_ mac: PhoneFoundMac) -> PhoneFoundMac {
        guard let now = world.finder.found.first(where: { $0.sign == mac.sign }), !now.isOlder else { return mac }
        // Its code said more than its record does.
        return isFromCode && now.route.addresses.isEmpty ? mac : now
    }

    public func connect(_ mac: PhoneFoundMac) {
        if mac.sign != chosen?.sign { isFromCode = false }
        dropLink()
        chosen = mac
        if page != .mac { page = .mac }
        isBusy = true
        let quiet = quietUntil.timeIntervalSinceNow
        guard quiet > 0 else { return reach(mac) }
        // The person need not know: it takes a moment longer.
        going?.cancel()
        going = Task { [weak self] in
            try? await Task.sleep(for: .seconds(quiet))
            guard !Task.isCancelled, let self, page == .mac, isBusy, chosen == mac, link == nil else { return }
            reach(mac)
        }
    }

    private func reach(_ mac: PhoneFoundMac) {
        link = world.macs.connect(mac)
        follow()
    }

    /// From the camera or the clipboard.
    public func read(_ text: String) {
        guard page == .scan || page == .help, link == nil else { return }
        if let invite = RemoteDirectInvite.read(text) {
            switch invite {
            case .success(let invite):
                let mac = PhoneFoundMac(invite)
                chosen = mac
                isFromCode = true
                connect(mac)
            case .failure(let why): page = .trouble(.code(PhoneTroubleText(why)))
            }
            return
        }
        switch world.macs.setUp(text) {
        case .success(let link):
            chosen = nil
            self.link = link
            isBusy = true
            follow()
        case .failure(let why): page = .trouble(.code(PhoneTroubleText(why)))
        }
    }

    private func lookAtLink() {
        guard let link else { return }
        switch page {
        case .mac, .digits, .wait, .scan, .help: break
        default: return
        }
        if link.isAdded { page = .ready; return }
        if let code = link.digits {
            if digits != code { digits = code }
            page = link.saidYes ? .wait : .digits
        } else if !link.isDirect, case .waiting(let code) = link.state {
            // The code itself said which Mac it is: only that one's person is asked.
            if digits != code { digits = code }
            page = .wait
        } else if let trouble = link.trouble { stopped(trouble) }
        else if page == .digits || page == .wait, link.state.isConnecting || link.state == .off {
            // The app was away: the old digits are over, and the Mac asks with new ones.
            if link.isDirect { page = .mac } else { page = .scan }
            isBusy = true
        }
    }

    private func stopped(_ why: RemoteTrouble) {
        let name = name, isOffline = link?.isOffline == true, isScanned = link?.isDirect == false, text = link?.troubleText ?? PhoneTroubleText(why, name: name)
        // A code's key works for ten minutes only: that try can go on with it (`PhoneLink.wake`), a new one needs a new code.
        dropLink()
        if isScanned { page = .trouble(text.help == .settings ? .refused : .code(text)); return }
        if why == .denied {
            // (A little more than the Mac's own ten seconds.)
            quietUntil = Date().addingTimeInterval(min(10.5 * pow(2, Double(min(noes, 5))), 300) * world.second)
            noes += 1
        }
        page = switch why {
        // Its page there was closed.
        case .notLooking: isFromCode ? .trouble(.notOpen) : .find
        case .denied, .unanswered: .trouble(.nobody)
        case .unreachable where isOffline, .lost where isOffline: .trouble(.other(text))
        case .unreachable where !isFromCode && !isSeen, .lost where !isFromCode && !isSeen: .trouble(.gone)
        case .lost: .trouble(.dropped)
        case .unreachable: unreachable()
        case .nothingAnswers, .aereNotOpen: .trouble(.notOpen)
        case .hostNeedsUpdate: .trouble(.old)
        case .localNetworkOff: .trouble(.refused)
        default: .trouble(.other(text))
        }
    }

    private func unreachable() -> Page {
        guard let chosen else { return .trouble(.gone) }
        let why = newest(chosen).apart(hasTailscale: world.hasTailscale())
        return .trouble(.apart(why))
    }

    // MARK: After it

    private func goOn() {
        guard !world.waitsForPerson() else { hasContinue = true; return }
        going?.cancel()
        going = Task { [weak self] in
            guard await self?.wait(2.2) == true else { return }
            await self?.afterReady()
        }
    }

    private func afterReady() async {
        guard page == .ready, let link else { return }
        let canOffer = await world.canOfferAlerts(link)
        guard page == .ready else { return }
        page = canOffer ? .alerts : .done
    }

    private func turnOnAlerts() {
        guard let link, alertProblem == nil else { return finish() }
        isBusy = true
        Task {
            let problem = await world.turnOnAlerts(link)
            guard page == .alerts else { return }
            isBusy = false
            if let problem { alertProblem = problem } else { finish() }
        }
    }
}
