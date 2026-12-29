//
//  RemoteHostUpdates.swift
//  Aere Browser
//
//  (Update from the phone, 2026-12-26) What an allowed phone sees and may do about a newer Aere here (docs/features/iphone-app.md,
//  "What a phone may do"). It may start the update this Mac found itself, by the number it was shown, and nothing else: Sparkle
//  downloads and checks it as after a press here.
//
//  Two ways. "Once nothing is in the way" waits as `QuietUpdate` does. "Now" is held to what the phone told its person: an agent that
//  began meanwhile, or a page with something typed in it, and nothing happens but that the phone hears of it.
//
//  The press is answered before the restart. What devices ask for from then on is held: done in the last second, its answer could
//  get lost, and the next Aere would do it once more.
//

import AereAgentKit
import AppKit

@MainActor
final class RemoteHostUpdates {
    static let shared = RemoteHostUpdates()

    private enum Wish {
        case whenDone(build: String)
        case now(build: String, stopping: Set<UUID>, others: Set<String>)

        var build: String {
            switch self {
            case .whenDone(let build), .now(let build, _, _): build
            }
        }
    }

    static let changedMeanwhile = "Something else began there meanwhile."
    static let aPageHolds = "An open page there would lose something."
    static let notThatOne = "That update isn\u{2019}t the newest any more."
    static let isUpdating = "Aere is updating there."
    static let hasASheet = "Something open on that Mac has to be closed there first."
    static let calledOff = "The update was stopped there."
    static let didNotQuit = "Aere stayed open there. Something on that Mac may be waiting for an answer."

    private var wish: Wish?
    /// The phone that pressed last. Its wish goes with it.
    private var wisher: String?
    /// Those that wait for the same update: for them it goes in once nothing is in the way.
    private var waiting: Set<String> = []
    private var problem: String? { didSet { (problemAt, problemBuild) = (Self.time, center.newer?.build) } }
    private var problemAt: TimeInterval = 0, problemBuild: String?
    /// Those who pressed have seen it by then.
    private static let problemSeconds: TimeInterval = 600
    /// A page wouldn't come back as it is. Known only once one was asked.
    private var pageHolds = false { didSet { pageHeldAt = Self.time } }
    private var pageHeldAt: TimeInterval = 0
    private static var time: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private enum Leaving {
        case no
        /// The phone's press was answered, and Aere restarts in a moment.
        case soon
        /// Sparkle has been told to restart.
        case now
    }

    private var leaving = Leaving.no
    /// Which restart was the last to be a moment away.
    private var restart = 0
    var isLeaving: Bool { leaving != .no }
    /// "Now" asks the pages: when they last had nothing to lose, and whether they are being asked again.
    private var pagesAskedAt: TimeInterval?, isAskingPages = false
    private var held: [(connection: RemoteHostConnection, request: RemoteRequest)] = []
    private var timer: Timer?
    private var sayPending = false

    private var center: AereUpdateCenter { .shared }
    private(set) lazy var agents = RemoteHostAgentUpdates { [weak self] in self?.changed() }
    /// Tests drive the update card without Sparkle.
    var speaksInTests = false
    /// (Tests) What the open pages answer.
    var pagesInTests: (() async -> Bool)?
    private var isPossible: Bool { speaksInTests || AereAppController.shared.updater.isActive }

    // MARK: What a phone is told

    /// Nil: this Aere doesn't update itself.
    func now() -> RemoteUpdate? {
        guard isPossible else { return nil }
        // About an earlier one, or from long ago.
        if problem != nil, Self.time - problemAt > Self.problemSeconds || center.newer.map({ $0.build != problemBuild }) ?? false { problem = nil }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        var update = RemoteUpdate(running: .init(name: AereUpdateCenter.runningName(build: build), build: build), problem: problem)
        update.agents = agents.all.isEmpty ? nil : agents.all
        guard let newer = center.newer else { return update }
        update.offer = .init(name: newer.name, build: newer.build)
        update.progress = progress
        guard update.progress == nil else { return update }
        if case .whenDone = wish { update.waits = true }
        let look = QuietUpdate.shared.look(), chats = chats()
        update.working = chats.working.isEmpty ? nil : chats.working
        update.asking = chats.asking.isEmpty ? nil : chats.asking
        let others = others(look)
        update.others = others.isEmpty ? nil : others.map(\.rawValue)
        return update
    }

    private var progress: Double? {
        switch center.phase {
        case .downloading(let done): 0.05 + 0.6 * (done ?? 0)
        case .preparing(let done): 0.65 + 0.15 * (done ?? 0)
        case .installing: 0.85
        default: leaving != .no ? 0.8 : isAskingPages ? 0.79 : nil
        }
    }

    private func chats() -> (working: [RemoteUpdate.Chat], asking: [RemoteUpdate.Chat]) {
        var working: [RemoteUpdate.Chat] = [], asking: [RemoteUpdate.Chat] = []
        for chat in ProjectSpaces.allChats where KeepWorking.isAtWork(chat) {
            let one = RemoteUpdate.Chat(id: chat.projectKey, title: ProjectSpaces.title(of: chat), agent: chat.choice.kind.rawValue)
            if ProjectSpaces.status(of: chat).kind == .needsYou { asking.append(one) } else { working.append(one) }
        }
        return (working, asking)
    }

    private func others(_ look: QuietUpdate.Look) -> [RemoteUpdate.Other] {
        let all: [(RemoteUpdate.Other, Bool)] = [(.sheet, look.sheets), (.page, pageHolds), (.draft, look.drafts), (.download, look.downloads), (.window, look.passingWindows),
                                                (.sound, look.listening), (.guest, look.guestsWork), (.person, look.isTouched)]
        return all.filter(\.1).map(\.0)
    }

    /// Something about the update, or what stands in its way, changed.
    func changed() {
        // The restart ended without a word: called off at the Mac, or something failed there.
        let cameToNothing = leaving == .now && center.phase != .installing
        if center.newer == nil || cameToNothing {
            switch wish {
            case .now:
                drop()
                problem = Self.calledOff
            case .whenDone where center.newer == nil: drop()
            default: break
            }
        }
        if cameToNothing { stays() }
        guard !sayPending, wish != nil || RemoteHost.shared.connections.contains(where: \.isPhone) else { return }
        sayPending = true
        // (The card passes through several states at once.)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.sayPending = false
                self.step()
                self.say()
            }
        }
    }

    private func say() {
        let phones = RemoteHost.shared.connections.filter { $0.isPhone && $0.device != nil }
        guard !phones.isEmpty else { return }
        let now = now()
        phones.forEach { $0.say(now) }
    }

    // MARK: What a phone may do

    /// Nil: that is done, or begins now.
    func take(_ ask: RemoteUpdateAsk, from device: String) async -> String? {
        guard isPossible else { return RemotePhoneLimits.onlyOnTheMac }
        guard isLetIn(device) else { return RemoteHost.isNotLetIn }
        defer { changed() }
        if case .agent(let kind) = ask {
            // It would end in the middle.
            guard progress == nil else { return Self.isUpdating }
            return agents.update(kind)
        }
        if ask != .look { problem = nil }
        switch ask {
        case .agent: return nil
        case .look:
            // (The phone looks again right after a page was in the way: that it hears.)
            if wish == nil, Self.time - pageHeldAt > 60 { pageHolds = false }
            if !speaksInTests { AereAppController.shared.updater.lookForPhone() }
            if speaksInTests || AereAppController.shared.updater.automaticallyChecksForUpdates { agents.look() }
            return nil
        case .cancel:
            if case .whenDone = wish { drop() }
            return nil
        case .whenDone(let build):
            waits(device, for: build)
            if let problem = problem(with: build) { return problem.words }
            if wish?.build != build { waiting = [] }
            (wish, wisher) = (.whenDone(build: build), device)
            waiting.insert(device)
            pageHolds = false
            follow()
            return nil
        case .now(let build, let stopping, let others):
            waits(device, for: build)
            if let problem = problem(with: build) { return problem.words }
            let stopping = Set(stopping), others = Set(others)
            if let problem = whatCame(besides: stopping, others) { return problem }
            if !others.contains(RemoteUpdate.Other.page.rawValue) {
                let mayGo = await pagesMayGo()
                // The pages took a moment.
                guard isLetIn(device) else { return RemoteHost.isNotLetIn }
                pageHolds = !mayGo
                guard mayGo else { return Self.aPageHolds }
                if let problem = self.problem(with: build) { return problem.words }
                if let problem = whatCame(besides: stopping, others) { return problem }
            }
            pagesAskedAt = Self.time
            if wish?.build != build { waiting = [] }
            (wish, wisher) = (.now(build: build, stopping: stopping, others: others), device)
            return nil
        }
    }

    private func isLetIn(_ device: String) -> Bool { AereSettings.shared.agentsEnabled && RemoteHost.shared.isStillAllowed(device) }

    /// Pressed while another phone's restart is a moment away: if that one is called off, this phone's wish is still there.
    private func waits(_ device: String, for build: String) {
        if leaving == .soon, wish?.build == build { waiting.insert(device) }
    }

    /// `device` is let in no more. Nil: none is.
    func forget(_ device: String? = nil) {
        if let device { waiting.remove(device) } else { waiting = [] }
        guard let wish, device == nil || device == wisher else { return }
        if let next = waiting.first {
            (self.wish, wisher) = (.whenDone(build: wish.build), next)
            follow()
        } else { drop() }
        // Sparkle hasn't been told yet.
        if leaving == .soon { stays() } else { changed() }
    }

    /// `words` nil: nothing is left to do. Itself nil: it is the one that is offered.
    private func problem(with build: String) -> (words: String?, Void)? {
        if build == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String || center.phase == .installing || leaving != .no { return (nil, ()) }
        return center.newer?.build == build ? nil : (Self.notThatOne, ())
    }

    /// What a restart would end and the phone's person wasn't told.
    private func whatCame(besides stopping: Set<UUID>, _ told: Set<String>) -> String? {
        let look = QuietUpdate.shared.look(), chats = chats(), others = others(look)
        if others.contains(.sheet) { return Self.hasASheet }
        let new = Set((chats.working + chats.asking).map(\.id)).subtracting(stopping)
        // (Whoever sits at the Mac sees it restart; it holds up only an update that waits. The pages are asked by themselves.)
        guard new.isEmpty, others.allSatisfy({ [.person, .page].contains($0) || told.contains($0.rawValue) }) else { return Self.changedMeanwhile }
        return nil
    }

    private func pagesMayGo() async -> Bool {
        if let pagesInTests { return await pagesInTests() }
        let tabs = LeavePageGate.tabsThatMayAsk(AereAppController.shared.engine.openTabs)
        return await withCheckedContinuation { continuation in
            var isOver = false
            func end(_ mayGo: Bool) {
                guard !isOver else { return }
                isOver = true
                continuation.resume(returning: mayGo)
            }
            // A page that hangs never answers. The phone waits for this one's.
            DispatchQueue.main.asyncAfter(deadline: .now() + QuietUpdate.answerTime(of: tabs)) { MainActor.assumeIsolated { end(false) } }
            QuietUpdate.pagesMayGo(tabs) { end($0) }
        }
    }

    // MARK: Until it is done

    private func follow() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { RemoteHostUpdates.shared.changed() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func drop() {
        (wish, wisher, waiting) = (nil, nil, [])
        pageHolds = false
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        guard let wish, leaving == .no, !isAskingPages else { return }
        // Another came out while this one waited: that one the person hasn't seen.
        guard center.newer?.build == wish.build else { return drop() }
        if center.phase == .available { return center.downloadOffered() }
        guard center.canInstallWaiting else { return }
        switch wish {
        case .whenDone(let build):
            QuietUpdate.shared.attempt(asked: true) {
                if case .whenDone(build: build) = self.wish { true } else { false }
            }
        case .now(let build, let stopping, let others):
            // It had to be downloaded first, and more has begun: then it waits for that.
            guard whatCame(besides: stopping, others) == nil else {
                self.wish = .whenDone(build: build)
                return follow()
            }
            let leavesPages = others.contains(RemoteUpdate.Other.page.rawValue)
            // Somebody may have typed in one while it was downloaded.
            if !leavesPages, pagesAskedAt.map({ Self.time - $0 > 5 }) ?? true { return askPagesAgain(for: build) }
            pageHolds = false
            leaving = .soon
            restart += 1
            let restart = restart
            // The answer to the press goes out first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated {
                    // (Pressed at the Mac meanwhile.)
                    guard self.leaving == .soon, self.restart == restart else { return }
                    guard self.center.canInstallWaiting else {
                        self.drop()
                        return self.stays()
                    }
                    QuietUpdate.shared.install(pagesGet: leavesPages ? .leave : .stay)
                    // A downloaded one that Sparkle has to open first: Aere works on until then.
                    if self.leaving == .soon { self.stays() }
                }
            }
        }
    }

    private func askPagesAgain(for build: String) {
        isAskingPages = true
        Task {
            let mayGo = await pagesMayGo()
            isAskingPages = false
            guard case .now(build: build, stopping: _, others: _) = wish else { return changed() }
            if mayGo { pagesAskedAt = Self.time } else {
                wish = .whenDone(build: build)
                pageHolds = true
                follow()
            }
            changed()
        }
    }

    /// Sparkle was told, whoever pressed.
    func restarts() { leaving = .now }

    /// Sparkle or a page kept Aere open.
    func didntRestart() {
        // One that waits goes on waiting.
        if case .now = wish {
            let page = pageHolds
            drop()
            pageHolds = page
            problem = page ? Self.aPageHolds : Self.didNotQuit
        }
        stays()
    }

    /// A page there asks somebody whether it may go, and that can take long.
    func isAskedAtTheMac() {
        problem = Self.didNotQuit
        stays()
    }

    func failed(_ words: String) {
        if wish != nil {
            drop()
            problem = words
        }
        stays()
    }

    /// `QuietUpdate`: a page has something that wouldn't come back.
    func wasHeldUp() {
        guard wish != nil else { return }
        pageHolds = true
        changed()
    }

    /// Aere doesn't restart, or nobody knows when: a page asks somebody at the Mac.
    func stays() {
        leaving = .no
        let held = held
        self.held = []
        for one in held {
            guard let device = one.connection.device, isLetIn(device), RemoteHost.shared.isPhone(device) == one.connection.isPhone else { continue }
            one.connection.take(one.request)
        }
        changed()
    }

    /// True: kept until it is certain that Aere stays. If it doesn't, whoever sent it sends it again to the next one.
    func holds(_ request: RemoteRequest, from connection: RemoteHostConnection) -> Bool {
        guard leaving != .no, request.pressID != nil else { return false }
        if case .update = request { return false }
        held.append((connection, request))
        return true
    }

    func resetForTests() {
        drop()
        (problem, leaving, held, speaksInTests, pagesInTests, pagesAskedAt, isAskingPages) = (nil, .no, [], false, nil, nil, false)
    }
}
