//
//  RemoteHostAlerts.swift
//  Aere Browser
//
//  (iPhone, 2026-12-23) Tells the phones that asked for it when an agent in a project waits for the person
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
    func send(_ data: Data, id: String) async
    func withdraw(_ ids: [String]) async
    /// Those left over from before Aere was closed: their questions are gone with it.
    func withdrawAll(startingWith prefix: String) async
}

struct RemoteAlertProblem: Error, Equatable { var words: String }

@MainActor
final class RemoteHostAlerts {
    static let shared = RemoteHostAlerts()
    static let notPossible = "Aere on that Mac can\u{2019}t send alerts yet. A later version will."

    /// Nil: this Aere can't send any.
    var carrier: (any RemoteAlertCarrier)? = AgentCredentials.isRealApp && RemoteAlertCloud.isAvailable ? RemoteAlertCloud() : nil
    /// (Tests) Whether the person is at this Mac.
    var isPersonHere: () -> Bool = RemoteHostAlerts.isAtThisMac
    /// How long the person has to lock the phone before a try comes.
    var tryDelay: Duration = .seconds(8)

    private var identity: RemoteIdentity?
    private var plan: RemoteAlertPlan?
    private var isStarting = false
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var lookScheduled = false
    /// One after the other: an alert is never taken back before it went out.
    private var work: Task<Void, Never>?
    private var isTrying = false

    private init() {}

    private var phones: [String] { RemoteHost.shared.devices.filter { $0.isPhone && $0.alerts == true }.map(\.id) }
    private var isWanted: Bool { carrier != nil && AereSettings.shared.agentsEnabled && RemoteHost.shared.isSharing && !phones.isEmpty }

    /// Starts or stops with the switches and the list of devices.
    func follow() {
        guard isWanted else { return stop() }
        guard plan == nil else { return lookSoon() }
        guard !isStarting, let carrier else { return }
        isStarting = true
        Task { @MainActor in
            let identity = await RemoteMac.identity()
            if let identity { await carrier.withdrawAll(startingWith: RemoteIdentity.alertPrefix(of: identity.id)) }
            self.isStarting = false
            guard let identity, self.isWanted, self.plan == nil else { return }
            self.identity = identity
            self.plan = RemoteAlertPlan(prefix: RemoteIdentity.alertPrefix(of: identity.id))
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
        guard var plan else { return }
        self.plan = nil
        withdraw(plan.update(waiting: [], seen: []).withdraw)
    }

    private func lookSoon() {
        guard plan != nil, !lookScheduled else { return }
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
        guard var plan, let identity else { return }
        var waiting: [String: AgentPaneChat] = [:]
        for chat in ProjectSpaces.allChats {
            guard let project = chat.projectSpaceID, let request = chat.pendingPermission, chat.phase != .closed, RemoteHostChats.isOpen(project),
                  !ProjectDeletion.isHidden(thread: chat.projectKey), !ProjectSpaces.isMuted(project) else { continue }
            waiting["\(chat.projectKey.uuidString)|\(request.id)"] = chat
        }
        let isHere = !waiting.isEmpty && isPersonHere()
        let seen = isHere ? Set(waiting.keys) : Set(waiting.filter { _, chat in RemoteHost.shared.connections.contains { $0.watches(chat.projectKey) } }.keys)
        let step = plan.update(waiting: Set(waiting.keys), seen: seen, now: now)
        self.plan = plan
        withdraw(step.withdraw)
        for (key, id) in step.send {
            guard let chat = waiting[key], let alert = Self.alert(chat, host: identity.id) else { continue }
            send(alert, id: id, from: identity)
        }
        timer?.invalidate()
        timer = step.next.map { next in
            let timer = Timer.scheduledTimer(withTimeInterval: max(0.5, next.timeIntervalSince(now)), repeats: false) { _ in
                MainActor.assumeIsolated { RemoteHostAlerts.shared.look() }
            }
            timer.tolerance = 1
            return timer
        }
    }

    private func send(_ alert: RemoteAlert, id: String, from identity: RemoteIdentity, to only: String? = nil) {
        let keys = (only.map { [$0] } ?? phones).map(identity.alertKey(for:))
        guard let carrier, !keys.isEmpty else { return }
        let data = RemoteSealedAlert(alert, id: id, for: keys).data, before = work
        work = Task { @MainActor in
            await before?.value
            await carrier.send(data, id: id)
        }
    }

    private func withdraw(_ ids: [String]) {
        guard let carrier, !ids.isEmpty else { return }
        let before = work
        work = Task { @MainActor in
            await before?.value
            await carrier.withdraw(ids)
        }
    }

    // MARK: The words

    static func alert(_ chat: AgentPaneChat, host: String) -> RemoteAlert? {
        guard let request = chat.pendingPermission, let project = chat.projectSpaceID else { return nil }
        let name = [ProjectSpaces.threadID(of: chat), ProjectSpaces.title(of: chat)].compactMap { $0 }.joined(separator: ", ")
        return RemoteAlert(host: host, title: AgentAttentionCaption.singleLine(name, limit: RemoteAlert.maxTitleCharacters),
                           line: AgentAttentionCaption.singleLine(words(request), limit: RemoteAlert.maxLineCharacters),
                           project: project, chat: chat.projectKey, ask: request.id,
                           deny: request.question == nil ? request.options.first { $0.kind == "reject_once" }?.id : nil)
    }

    static func words(_ request: AgentChatPermissionRequest) -> String {
        // An MCP server's question already says who asks in its title.
        if let question = request.question { return question.source == nil ? "Asks: \(question.text)" : request.toolCall.title }
        if let summary = AgentPanePermissionText.aereSummary(request.toolCall) { return summary }
        let verb = switch request.toolCall.kind.lowercased() {
        case "execute": "run"
        case "edit": "change"
        case "delete": "delete"
        case "move": "move"
        case "read": "read"
        case "search": "search for"
        case "fetch": "open"
        default: "do this"
        }
        return "Wants to \(verb): \(request.toolCall.title)"
    }

    /// They typed or moved something a moment ago, and the screen isn't locked.
    static func isAtThisMac() -> Bool {
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { return false }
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
        guard !isTrying else { return nil }
        isTrying = true
        Task { @MainActor in
            try? await Task.sleep(for: self.tryDelay)
            self.isTrying = false
            let id = RemoteIdentity.alertPrefix(of: identity.id) + UUID().uuidString.lowercased()
            self.send(RemoteAlert(host: identity.id, title: "Alerts work", line: "This is how \(RemoteMac.name) tells you that an agent needs you."), id: id, from: identity, to: device)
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
        isTrying = false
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
