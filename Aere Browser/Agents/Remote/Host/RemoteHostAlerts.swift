//
//  RemoteHostAlerts.swift
//  Aere Browser
//
//  (iPhone, 2026-12-23) Tells the phones that asked for it when an agent waits for the person
//  (docs/features/iphone-app.md, "Alerts"). `RemoteAlertPlan` says which questions and when; here is what waits on this Mac,
//  whether the person is at it, the words, and the way out through their own iCloud (`RemoteAlertCloud`).
//
//  Nothing runs here until a phone asked for alerts.
//

import AereAgentKit
import AppKit
import CoreGraphics

/// What brings sealed alerts to the phones.
@MainActor
protocol RemoteAlertCarrier: AnyObject {
    /// Whose it is (`RemoteAlertAccount.word`), or why it can't be used, in words for the person.
    func account() async -> Result<String, RemoteAlertProblem>
    /// `address`: the name of the key it is for. False: it didn't get there.
    func send(_ sealed: Data, to address: String, id: String) async -> Bool
    func withdraw(_ ids: [String]) async -> Bool
    /// Those left over from before Aere was closed: their questions are gone with it.
    func withdrawAll(startingWith prefix: String) async
}

struct RemoteAlertProblem: Error, Equatable { var words: String }

@MainActor
final class RemoteHostAlerts {
    static let shared = RemoteHostAlerts()
    static let notPossible = "Alerts travel through your own iCloud, and this version of Aere on that Mac can\u{2019}t use it yet. A later one will."

    /// Nil: this Aere can't send any.
    var carrier: (any RemoteAlertCarrier)? = AgentCredentials.isRealApp && RemoteAlertCloud.isAvailable ? RemoteAlertCloud() : nil
    /// (Tests) Whether the person is at this Mac.
    var isPersonHere: () -> Bool = RemoteHostAlerts.isAtThisMac
    /// How long the person has to lock the phone before a try comes.
    var tryDelay: Duration = .seconds(8)

    private var identity: RemoteIdentity?
    /// One for each phone. Nil: not running.
    private var plans: [String: RemoteAlertPlan]?
    /// Alerts that couldn't be taken back yet.
    private var leftOver: Set<String> = []
    private var isStarting = false
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var lookScheduled = false
    /// One after the other: an alert is never taken back before it went out.
    private var work: Task<Void, Never>?
    private var isWithdrawingLater = false
    private var trying: Set<String> = []

    private init() {}

    private var phones: [String] { RemoteHost.shared.devices.filter { $0.isPhone && $0.alerts == true }.map(\.id) }
    private var isWanted: Bool { carrier != nil && AereSettings.shared.agentsEnabled && RemoteHost.shared.isSharing && !phones.isEmpty }

    /// Starts or stops with the switches and the list of devices.
    func follow() {
        guard isWanted else { return stop() }
        guard plans == nil else { return lookSoon() }
        guard !isStarting, let carrier else { return }
        isStarting = true
        Task { @MainActor in
            let identity = await RemoteMac.identity()
            if let identity { await carrier.withdrawAll(startingWith: RemoteIdentity.alertPrefix(of: identity.id)) }
            self.isStarting = false
            guard let identity, self.isWanted, self.plans == nil else { return }
            self.identity = identity
            self.plans = [:]
            self.observer = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { RemoteHostAlerts.shared.lookSoon() }
            }
            self.look()
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        guard let plans else { return }
        self.plans = nil
        withdraw(plans.values.flatMap { plan in
            var plan = plan
            return plan.update(waiting: [], seen: []).withdraw
        })
    }

    private func lookSoon() {
        guard plans != nil, !lookScheduled else { return }
        lookScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                self.lookScheduled = false
                self.look()
            }
        }
    }

    /// Internal for the tests.
    func look(now: Date = Date()) {
        guard var plans, let identity else { return }
        var waiting: [String: AgentPaneChat] = [:]
        for chat in ProjectSpaces.allChats {
            // (Of a private window, or an archived project, no phone hears.)
            guard let request = chat.pendingPermission, case .live(let shown) = RemoteHostChats.find(chat.projectKey), shown === chat,
                  chat.projectSpaceID.map(ProjectSpaces.isMuted) != true else { continue }
            waiting["\(chat.projectKey.uuidString)|\(request.id)"] = chat
        }
        let isHere = !waiting.isEmpty && isPersonHere()
        let seen = isHere ? Set(waiting.keys) : Set(waiting.filter { _, chat in RemoteHost.shared.connections.contains { $0.watches(chat.projectKey) } }.keys)
        let phones = phones
        var over: [String] = [], next: Date?
        // A phone that was removed or wants none any more: what it was told goes.
        for device in plans.keys where !phones.contains(device) {
            over += plans[device]?.update(waiting: [], seen: [], now: now).withdraw ?? []
            plans[device] = nil
        }
        var new: [(alert: RemoteAlert, id: String, device: String)] = []
        for device in phones {
            var plan = plans[device] ?? RemoteAlertPlan(prefix: RemoteIdentity.alertPrefix(of: identity.id))
            let step = plan.update(waiting: Set(waiting.keys), seen: seen, now: now)
            plans[device] = plan
            over += step.withdraw
            next = [next, step.next].compactMap { $0 }.min()
            for (key, id) in step.send { if let alert = waiting[key].flatMap(Self.alert) { new.append((alert, id, device)) } }
        }
        self.plans = plans
        withdraw(over)
        for (alert, id, device) in new { send(alert, id: id, to: device, from: identity) }
        look(at: next, from: now)
    }

    private func look(at next: Date?, from now: Date) {
        timer?.invalidate()
        timer = next.map { next in
            let timer = Timer.scheduledTimer(withTimeInterval: max(0.5, next.timeIntervalSince(now)), repeats: false) { _ in
                MainActor.assumeIsolated { RemoteHostAlerts.shared.look() }
            }
            timer.tolerance = 1
            return timer
        }
    }

    private func send(_ alert: RemoteAlert, id: String, to device: String, from identity: RemoteIdentity) {
        let key = identity.alertKey(for: device)
        guard let carrier, let sealed = key.seal(alert, id: id) else { return }
        let before = work
        work = Task { @MainActor in
            await before?.value
            guard await !carrier.send(sealed, to: key.name, id: id) else { return }
            self.plans?[device]?.failed(id)
            self.lookSoon()
        }
    }

    /// With those that couldn't be taken back before.
    private func withdraw(_ ids: [String]) {
        leftOver.formUnion(ids)
        guard let carrier, !leftOver.isEmpty else { return }
        let before = work
        work = Task { @MainActor in
            await before?.value
            let ids = self.leftOver
            guard !ids.isEmpty else { return }
            if await carrier.withdraw(ids.sorted()) { self.leftOver.subtract(ids) } else { self.withdrawLater() }
        }
    }

    private func withdrawLater() {
        guard !isWithdrawingLater else { return }
        isWithdrawingLater = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            MainActor.assumeIsolated {
                self.isWithdrawingLater = false
                self.withdraw([])
            }
        }
    }

    // MARK: The words

    static func alert(_ chat: AgentPaneChat) -> RemoteAlert? {
        guard let request = chat.pendingPermission else { return nil }
        let name = [ProjectSpaces.threadID(of: chat), ProjectSpaces.title(of: chat)].compactMap { $0 }.joined(separator: ", ")
        return RemoteAlert(title: AgentAttentionCaption.singleLine(name, limit: RemoteAlert.maxTitleCharacters),
                           line: AgentAttentionCaption.singleLine(words(request), limit: RemoteAlert.maxLineCharacters),
                           project: chat.projectSpaceID ?? RemoteWire.noProject, chat: chat.projectKey, ask: request.id,
                           deny: request.question == nil ? request.options.first { $0.kind == "reject_once" }?.id : nil)
    }

    static func words(_ request: AgentChatPermissionRequest) -> String {
        // An MCP server's question already says who asks in its title.
        if let question = request.question { return RemoteAskText.visible(question.source == nil ? "Asks: \(question.text)" : request.toolCall.title) }
        let call = request.toolCall
        if request.isHeld { return RemoteAskText.visible("Held back: \(call.title)") }
        if call.plan != nil { return RemoteAskText.visible(AgentPanePlanText.asked(call)) }
        return AgentPanePermissionText.aereSummary(call) ?? RemoteAskText.line(kind: call.kind, title: call.title, input: call.input ?? call.detail)
    }

    static var isScreenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// They typed or moved something a moment ago, and the screen isn't locked.
    static func isAtThisMac() -> Bool {
        if isScreenLocked { return false }
        guard let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) < RemoteAlertPlan.waitWhenSeen
    }

    // MARK: What a phone asks

    func offer(to device: String, from identity: RemoteIdentity?) -> RemoteAlertOffer {
        guard carrier != nil, let identity else { return RemoteAlertOffer(isPossible: false) }
        return RemoteAlertOffer(isPossible: true, key: phones.contains(device) ? identity.alertKey(for: device) : nil)
    }

    /// Nil: done.
    func set(_ on: Bool, for device: String, account: String?) async -> String? {
        if on {
            guard let carrier else { return Self.notPossible }
            switch await carrier.account() {
            case .failure(let problem): return problem.words
            case .success(let own):
                guard own == account else { return "This iPhone and \(RemoteMac.name) use different Apple Accounts for iCloud. Alerts only get to the same one." }
            }
        }
        guard RemoteHost.shared.setAlerts(on, for: device) else { return "This iPhone isn\u{2019}t allowed there any more." }
        return nil
    }

    func tryOut(on device: String) async -> String? {
        guard carrier != nil else { return Self.notPossible }
        guard phones.contains(device), let identity = await RemoteMac.identity() else { return "Turn alerts on first." }
        guard trying.insert(device).inserted else { return nil }
        Task { @MainActor in
            try? await Task.sleep(for: self.tryDelay)
            self.trying.remove(device)
            let id = RemoteIdentity.alertPrefix(of: identity.id) + UUID().uuidString.lowercased()
            self.send(RemoteAlert(title: "Alerts work", line: "This is how \(RemoteMac.name) tells you that an agent needs you."), id: id, to: device, from: identity)
            try? await Task.sleep(for: .seconds(300))
            self.withdraw([id])
        }
        return nil
    }

    /// (Tests) What was started has gone out.
    func settled() async { await work?.value }

    func resetForTests() {
        stop()
        carrier = nil
        isPersonHere = Self.isAtThisMac
        tryDelay = .seconds(8)
        work = nil
        trying = []
        leftOver = []
        isStarting = false
    }
}

extension RemoteHost {
    /// False: it isn't in the list.
    func setAlerts(_ on: Bool, for device: String) -> Bool {
        var list = devices
        guard let index = list.firstIndex(where: { $0.id == device }) else { return false }
        list[index].alerts = on ? true : nil
        setDevices(list)
        for connection in connections where connection.device == device { connection.offerAlerts() }
        return true
    }
}
