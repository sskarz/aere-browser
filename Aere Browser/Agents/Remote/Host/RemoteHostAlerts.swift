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
    /// False: it didn't get there.
    func send(_ post: RemoteAlertPost, id: String) async -> Bool
    func withdraw(_ ids: [String]) async -> Bool
    /// Those left over from before Aere was closed: their questions are gone with it.
    func withdrawAll(startingWith prefix: String) async
}

struct RemoteAlertProblem: Error, Equatable { var words: String }

@MainActor
final class RemoteHostAlerts {
    static let shared = RemoteHostAlerts()
    static let notPossible = "Notifications travel through your own iCloud, and this version of Aere on that Mac can\u{2019}t use it yet. A later one will."

    /// Nil: this Aere can't send any.
    var carrier: (any RemoteAlertCarrier)? = AgentCredentials.isRealApp && RemoteAlertCloud.isAvailable ? RemoteAlertCloud() : nil
    /// (Tests) Whether the person is at this Mac.
    var isPersonHere: () -> Bool = RemoteHostAlerts.isAtThisMac
    /// How long the person has to lock the phone before a try comes.
    var tryDelay: Duration = .seconds(8)
    /// iCloud needs a moment before it reaches a phone that has only just turned them on: a try sent 24 seconds after it got lost on a real iPhone, one after 95 arrived (2026-12-29).
    var firstTryDelay: Duration = .seconds(45)
    private var turnedOn: [String: ContinuousClock.Instant] = [:]

    private var identity: RemoteIdentity?
    /// One for all phones: each alert is for every one that wants them. Nil: not running.
    private var plan: RemoteAlertPlan?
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
    /// Whether this Mac currently has alert forwarding enabled for at least one opted-in iPhone.
    var canForwardAlerts: Bool { isWanted }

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
        guard let identity, plan != nil else { return }
        var waiting: [String: AgentPaneChat] = [:]
        for chat in ProjectSpaces.allChats {
            // (Of a private window, or an archived project, no phone hears.)
            guard let request = chat.pendingPermission, case .live(let shown) = RemoteHostChats.find(chat.projectKey), shown === chat,
                  chat.projectSpaceID.map(ProjectSpaces.isMuted) != true else { continue }
            waiting["\(chat.projectKey.uuidString)|\(request.id)"] = chat
        }
        let isHere = !waiting.isEmpty && isPersonHere()
        let seen = isHere ? Set(waiting.keys) : Set(waiting.filter { _, chat in RemoteHost.shared.connections.contains { $0.watches(chat.projectKey) } }.keys)
        guard let step = plan?.update(waiting: Set(waiting.keys), seen: seen, now: now) else { return }
        withdraw(step.withdraw)
        for (key, id) in step.send { if let alert = waiting[key].flatMap(Self.alert) { send(alert, id: id, to: phones, from: identity) } }
        look(at: step.next, from: now)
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

    /// Forwards an agent's `notify_person` alert to connected iPhone(s) that opted into alerts, with a deep-link back to `chat`.
    /// Respects sharing, alert opt-in, project mute, and private/archived visibility rules — rechecked AFTER awaiting the
    /// queue immediately before constructing and sending the post.
    @discardableResult
    func sendPersonNotification(for chat: AgentPaneChat, title: String, message: String,
                                isChatVisible: (@MainActor () -> Bool)? = nil,
                                stillValid: (@MainActor () -> Bool)? = nil) async -> Bool {
        func isEligible() -> Bool {
            guard isWanted,
                  chat.phase != .closed,
                  chat.projectSpaceID.map(ProjectSpaces.isMuted) != true,
                  stillValid?() ?? true else { return false }
            if let isChatVisible { return isChatVisible() }
            guard case .live(let shown) = RemoteHostChats.find(chat.projectKey), shown === chat else { return false }
            return true
        }
        guard isEligible(), carrier != nil else { return false }
        let resolvedIdentity: RemoteIdentity?
        if let cached = identity {
            resolvedIdentity = cached
        } else {
            let fetched = await RemoteMac.identity()
            if let fetched, self.identity == nil { self.identity = fetched }
            resolvedIdentity = fetched
        }
        guard let resolvedIdentity, isEligible() else { return false }
        let before = work
        let onQueueEntered = onQueueEnteredForTests
        let sent = Task { @MainActor in
            onQueueEntered?()
            await before?.value
            // Recheck live visibility, sharing, mute, and recipient opt-in right before sending.
            guard isEligible(), let carrier = self.carrier else { return false }
            let currentDevices = self.phones
            guard !currentDevices.isEmpty else { return false }
            let cleanTitle = AgentMessageReply.stripMarkdown(title)
            let cleanMessage = AgentMessageReply.stripMarkdown(message)
            let alert = RemoteAlert(title: AgentAttentionCaption.singleLine(cleanTitle.isEmpty ? title : cleanTitle, limit: RemoteAlert.maxTitleCharacters),
                                    line: AgentAttentionCaption.singleLine(cleanMessage.isEmpty ? message : cleanMessage, limit: RemoteAlert.maxLineCharacters),
                                    project: chat.projectSpaceID ?? RemoteWire.noProject,
                                    chat: chat.projectKey)
            let id = RemoteIdentity.alertPrefix(of: resolvedIdentity.id) + UUID().uuidString.lowercased()
            guard let post = RemoteAlertPost(alert, for: currentDevices.map(resolvedIdentity.alertKey), id: id) else { return false }
            return await carrier.send(post, id: id)
        }
        work = Task { _ = await sent.value }
        return await sent.value
    }

    /// (Tests) Seeds cached identity and/or a blocking queue item to verify post-queue rechecks deterministically.
    var onQueueEnteredForTests: (@MainActor () -> Void)?
    func setIdentityForTests(_ identity: RemoteIdentity?) { self.identity = identity }
    func enqueueWorkForTests(_ work: Task<Void, Never>) {
        let before = self.work
        self.work = Task { @MainActor in
            await before?.value
            await work.value
        }
    }

    private func send(_ alert: RemoteAlert, id: String, to devices: [String], from identity: RemoteIdentity) {
        guard let carrier, let post = RemoteAlertPost(alert, for: devices.map(identity.alertKey), id: id) else { return }
        let before = work
        work = Task { @MainActor in
            await before?.value
            guard await !carrier.send(post, id: id) else { return }
            self.plan?.failed(id)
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
        let words = wordsWithTruncation(request, in: chat)
        let title = AgentAttentionCaption.singleLine(words.title, limit: RemoteAlert.maxTitleCharacters)
        let line = AgentAttentionCaption.singleLine(words.line, limit: RemoteAlert.maxLineCharacters)
        let rawTitle = words.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLine = words.line.trimmingCharacters(in: .whitespacesAndNewlines)
        let call = request.toolCall
        let isTruncated = words.isTruncated
            || title.count < rawTitle.count
            || line.count < rawLine.count
            || call.isInputCut
            || call.areChangesCut
            || call.goesFurther
            || call.title.count >= 299
        let quickAllow = !isTruncated && isContextFreeForQuickAllow(request)
        return RemoteAlert(
            title: title,
            line: line,
            project: chat.projectSpaceID ?? RemoteWire.noProject,
            chat: chat.projectKey,
            ask: request.id,
            deny: request.question == nil ? request.options.first { $0.kind == "reject_once" }?.id : nil,
            quickAllow: quickAllow,
            isTruncated: isTruncated
        )
    }

    /// Positive allowlist check: only explicitly typed operations in `RemoteAlert.quickAllowToolKinds`
    /// whose lock-screen notification carries all material approval context may opt into `Allow Once`.
    /// Unknown, generic (`other`), and title-only actions always require foreground review.
    static func isContextFreeForQuickAllow(_ request: AgentChatPermissionRequest) -> Bool {
        let call = request.toolCall
        guard RemoteAlert.quickAllowToolKinds.contains(call.kind.lowercased()),
              request.question == nil,
              request.machine == nil,
              !request.isHeld,
              call.plan == nil,
              !call.isInputCut,
              !call.areChangesCut,
              !call.goesFurther,
              call.diffs.isEmpty,
              call.paths.isEmpty else {
            return false
        }
        let input = (call.input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (call.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyValues: Set<String> = ["", "{}", "[]", "null", "\"\""]
        guard emptyValues.contains(input), emptyValues.contains(detail) else { return false }
        let once = request.options.filter { $0.kind == "allow_once" }
        guard once.count == 1, !once[0].name.lowercased().contains("always") else { return false }
        return true
    }

    /// This Mac's own notifications say the same (`ProjectInbox.questionWaiting`).
    static func words(_ request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> (title: String, line: String) {
        let built = wordsWithTruncation(request, in: chat)
        return (built.title, built.line)
    }

    /// Same as `words`, also reporting whether any shortening step (including quoted chat names) truncated text.
    static func wordsWithTruncation(_ request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> (title: String, line: String, isTruncated: Bool) {
        let agent = chat.choice.displayName, name = ProjectSpaces.title(of: chat), call = request.toolCall
        // An MCP server's question already says who asks in its title.
        if let question = request.question {
            let quoted = RemoteAskText.quotedWithTruncation(question.source == nil ? question.text : call.title, limit: 200)
            return ("\(agent) has a question", quoted.text, quoted.isTruncated)
        }
        if let machine = request.machine {
            let quoted = RemoteAskText.quotedWithTruncation(name)
            return ("\(agent) wants to work on \(RemoteAskText.visible(machine))", quoted.text.isEmpty ? "Open it to answer." : "In \(quoted.text).", quoted.isTruncated)
        }
        if call.plan != nil {
            let quoted = RemoteAskText.quotedWithTruncation(name)
            return ("\(agent) has a plan for you", quoted.text.isEmpty ? "Open it to read it." : "Read it in \(quoted.text).", quoted.isTruncated)
        }
        return RemoteAskText.noticeWithTruncation(agent: agent, kind: call.kind, what: AgentPanePermissionText.aereAsk(call), isHeld: request.isHeld, chat: name)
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
                guard own == account else { return "This iPhone and \(RemoteMac.name) use different Apple Accounts for iCloud. Notifications only get to the same one." }
            }
        }
        guard RemoteHost.shared.setAlerts(on, for: device) else { return "This iPhone isn\u{2019}t allowed there any more." }
        turnedOn[device] = on ? .now : nil
        return nil
    }

    func tryOut(on device: String) async -> String? {
        guard carrier != nil else { return Self.notPossible }
        guard phones.contains(device), let identity = await RemoteMac.identity() else { return "Turn notifications on first." }
        guard trying.insert(device).inserted else { return nil }
        Task { @MainActor in
            try? await Task.sleep(for: self.tryDelay)
            // They may be turned off and on again meanwhile.
            while let on = self.turnedOn[device], case let left = self.firstTryDelay - (ContinuousClock.now - on), left > .zero { try? await Task.sleep(for: left) }
            self.trying.remove(device)
            guard self.phones.contains(device) else { return }
            let id = RemoteIdentity.alertPrefix(of: identity.id) + UUID().uuidString.lowercased()
            self.send(RemoteAlert(title: "Notifications work", line: "This is how \(RemoteMac.name) tells you that an agent needs you."), id: id, to: [device], from: identity)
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
        firstTryDelay = .seconds(45)
        turnedOn = [:]
        work = nil
        trying = []
        leftOver = []
        isStarting = false
        onQueueEnteredForTests = nil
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
