import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import CoreGraphics
import Foundation
import XCTest
#if canImport(UserNotifications)
import UserNotifications
#endif

final class PhonePolishTests: XCTestCase {
    private let chat = UUID(), project = UUID(), otherProject = UUID()

    @MainActor private func makeMacs(_ mac: FakeMac, alerts: Bool = true) throws -> PhoneMacs {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey()
        var kept = PhoneMac(mac.link)
        if alerts {
            let alertKey = mac.identity.alertKey(for: "phone")
            mac[\.offer] = RemoteAlertOffer(isPossible: true, key: alertKey)
            kept.alertKey = alertKey.name
        }
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try JSONEncoder().encode([kept]).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return PhoneMacs(file: file, world: mac.world(keys))
    }

    private func makeAlert(
        _ mac: FakeMac,
        title: String = "Claude Code needs your approval",
        line: String = "It wants to do something in \u{201C}Site\u{201D}.",
        project: UUID? = nil,
        chat: UUID? = nil,
        ask: String? = "perm-1",
        deny: String? = "no",
        quickAllow: Bool? = true,
        isTruncated: Bool? = false
    ) -> PhoneAlert {
        PhoneAlert(
            RemoteAlert(
                title: title,
                line: line,
                project: project ?? self.project,
                chat: chat ?? self.chat,
                ask: ask,
                deny: deny,
                quickAllow: quickAllow,
                isTruncated: isTruncated
            ),
            key: mac.identity.alertKey(for: "phone").name,
            id: "alert-1"
        )
    }

    private static let testAllowedKind = "explicit_safe_test_kind"
    private static let testAllowedKinds: Set<String> = [testAllowedKind]

    /// Explicitly typed test fixture for exercising the allowOnce pipeline with a test-only allowlist.
    /// Production `RemoteAlert.quickAllowToolKinds` is intentionally empty so unknown/`other`/title-only actions require in-app review.
    private func makeAllowlistedAsk(
        id: String = "perm-1",
        kind: String = testAllowedKind,
        title: String = "Confirm step",
        options: [RemoteAsk.Option] = [
            .init(id: "always", name: "Always allow", kind: "allow_always"),
            .init(id: "once", name: "Allow once", kind: "allow_once"),
            .init(id: "no", name: "Don\u{2019}t allow", kind: "reject_once"),
        ]
    ) -> RemoteAsk {
        let tool = RemoteTool(id: "tool-1", title: title, kind: kind, status: "pending")
        return RemoteAsk(id: id, tool: tool, options: options)
    }

    /// Generic title-only `other` request — must NEVER be quick-approved under the default positive allowlist.
    private func makeTitleOnlyOtherAsk(
        id: String = "perm-1",
        title: String = "Confirm step"
    ) -> RemoteAsk {
        makeAllowlistedAsk(id: id, kind: "other", title: title)
    }

    private func makeExecuteAsk(
        id: String = "perm-1",
        command: String = "ls -la",
        options: [RemoteAsk.Option] = [
            .init(id: "always", name: "Always allow ls", kind: "allow_always"),
            .init(id: "once", name: "Allow once", kind: "allow_once"),
            .init(id: "no", name: "Don\u{2019}t allow", kind: "reject_once"),
        ]
    ) -> RemoteAsk {
        var tool = RemoteTool(id: "tool-1", title: command, kind: "execute", status: "pending")
        tool.input = #"{"command":"\#(command)"}"#
        return RemoteAsk(id: id, tool: tool, options: options)
    }

    private func makeChat(project: UUID? = nil, with ask: RemoteAsk?) -> RemoteChat {
        let state = RemoteChatState(title: "Grid", agent: "claude", agentName: "Claude Code", status: ask == nil ? "ready" : "needsYou", ask: ask)
        return RemoteChat(id: chat, project: project ?? self.project, revision: 1, state: state, entries: [])
    }

    private func sentAnswers(in mac: FakeMac) -> [RemoteRequest] {
        mac.requests.filter { if case .answer = $0 { true } else { false } }
    }

    // MARK: - Notification Allow Once

    #if canImport(UserNotifications)
    func testAllowOnceNotificationActionRequiresAuthentication() {
        XCTAssertEqual(PhoneAlertNote.allowOnceOptions, [.authenticationRequired])
        XCTAssertTrue(PhoneAlertNote.allowOnceOptions.contains(.authenticationRequired))
        XCTAssertFalse(PhoneAlertNote.allowOnceOptions.contains(.foreground))
        XCTAssertFalse(PhoneAlertNote.allowOnceOptions.contains(.destructive))

        let categories = PhoneAlertNote.categories()
        let permission = categories.first { $0.identifier == PhoneAlertNote.permission }
        XCTAssertNotNil(permission)
        XCTAssertEqual(permission?.actions.map(\.identifier), [PhoneAlertNote.allowOnceAction, PhoneAlertNote.denyAction])
        XCTAssertEqual(permission?.actions.first?.options, [.authenticationRequired])
        XCTAssertEqual(permission?.actions.last?.options, [.destructive])

        let review = categories.first { $0.identifier == PhoneAlertNote.permissionReview }
        XCTAssertNotNil(review)
        XCTAssertEqual(review?.actions.map(\.identifier), [PhoneAlertNote.denyAction])

        let plain = categories.first { $0.identifier == PhoneAlertNote.plain }
        XCTAssertNotNil(plain)
        XCTAssertTrue(plain?.actions.isEmpty == true)
    }

    func testFillAssignsCategoryBasedOnExplicitHostFlags() {
        let mac = FakeMac()

        let eligible = UNMutableNotificationContent()
        PhoneAlertNote.fill(eligible, with: makeAlert(mac, quickAllow: true, isTruncated: false))
        XCTAssertEqual(eligible.categoryIdentifier, PhoneAlertNote.permission)

        let legacyHost = UNMutableNotificationContent()
        PhoneAlertNote.fill(legacyHost, with: makeAlert(mac, quickAllow: nil, isTruncated: nil))
        XCTAssertEqual(legacyHost.categoryIdentifier, PhoneAlertNote.permissionReview)

        let ineligible = UNMutableNotificationContent()
        PhoneAlertNote.fill(ineligible, with: makeAlert(mac, quickAllow: false, isTruncated: false))
        XCTAssertEqual(ineligible.categoryIdentifier, PhoneAlertNote.permissionReview)

        let truncated = UNMutableNotificationContent()
        PhoneAlertNote.fill(truncated, with: makeAlert(mac, quickAllow: true, isTruncated: true))
        XCTAssertEqual(truncated.categoryIdentifier, PhoneAlertNote.permissionReview)

        let question = UNMutableNotificationContent()
        PhoneAlertNote.fill(question, with: makeAlert(mac, title: "Claude Code has a question", line: "\u{201C}Which?\u{201D}", deny: nil, quickAllow: false, isTruncated: false))
        XCTAssertEqual(question.categoryIdentifier, PhoneAlertNote.plain)
    }
    #endif

    func testAllowsQuickAllowRequiresExplicitHostEligibilityAndNoTruncation() {
        let eligible = RemoteAlert(
            title: "Claude Code needs your approval",
            line: "It wants to confirm a step.",
            project: project,
            chat: chat,
            ask: "perm-1",
            deny: "no",
            quickAllow: true,
            isTruncated: false
        )
        XCTAssertTrue(PhoneAlertNote.allowsQuickAllow(eligible))
        XCTAssertEqual(PhoneAlertNote.categoryIdentifier(for: eligible), PhoneAlertNote.permission)

        let rejected: [RemoteAlert] = [
            RemoteAlert(title: "Approval", line: "Legacy host", project: project, chat: chat, ask: "l-1", deny: "no", quickAllow: nil, isTruncated: nil),
            RemoteAlert(title: "Approval", line: "Missing truncated flag", project: project, chat: chat, ask: "l-2", deny: "no", quickAllow: true, isTruncated: nil),
            RemoteAlert(title: "Approval", line: "Missing quickAllow flag", project: project, chat: chat, ask: "l-3", deny: "no", quickAllow: nil, isTruncated: false),
            RemoteAlert(title: "Approval", line: "Host disallowed", project: project, chat: chat, ask: "d-1", deny: "no", quickAllow: false, isTruncated: false),
            RemoteAlert(title: "Approval", line: "Host marked truncated", project: project, chat: chat, ask: "t-1", deny: "no", quickAllow: true, isTruncated: true),
            RemoteAlert(title: "Question", line: "Pick one.", project: project, chat: chat, ask: "q-1", deny: nil, quickAllow: true, isTruncated: false),
            RemoteAlert(title: "Approval", line: "No project", project: nil, chat: chat, ask: "n-1", deny: "no", quickAllow: true, isTruncated: false),
            RemoteAlert(title: "Approval", line: "No chat", project: project, chat: nil, ask: "n-2", deny: "no", quickAllow: true, isTruncated: false),
            RemoteAlert(title: "Approval", line: "No ask", project: project, chat: chat, ask: nil, deny: "no", quickAllow: true, isTruncated: false),
        ]
        for alert in rejected {
            XCTAssertFalse(PhoneAlertNote.allowsQuickAllow(alert), "Expected rejection for: \(alert.title) | \(alert.line)")
            XCTAssertNotEqual(PhoneAlertNote.categoryIdentifier(for: alert), PhoneAlertNote.permission)
        }
    }

    func testNoticeAndQuotedReportTruncationForLongChatNames() {
        let short = RemoteAskText.quotedWithTruncation("Site")
        XCTAssertFalse(short.isTruncated)
        XCTAssertEqual(short.text, "\u{201C}Site\u{201D}")

        let exact = RemoteAskText.quotedWithTruncation(String(repeating: "a", count: 60))
        XCTAssertFalse(exact.isTruncated)

        let longName = String(repeating: "a", count: 61)
        let longQuoted = RemoteAskText.quotedWithTruncation(longName)
        XCTAssertTrue(longQuoted.isTruncated)
        XCTAssertTrue(longQuoted.text.contains("\u{2026}"))

        let shortNotice = RemoteAskText.noticeWithTruncation(agent: "Claude Code", kind: "other", chat: "Site")
        XCTAssertFalse(shortNotice.isTruncated)

        let longNotice = RemoteAskText.noticeWithTruncation(agent: "Claude Code", kind: "other", chat: longName)
        XCTAssertTrue(longNotice.isTruncated)
        XCTAssertTrue(longNotice.line.contains("\u{2026}"))

        // A long chat name must disqualify quick-allow even if the final line stays under RemoteAlert.maxLineCharacters.
        XCTAssertLessThan(longNotice.line.count, RemoteAlert.maxLineCharacters)
    }

    @MainActor func testQuickAllowOptionUsesPositiveAllowlistAndRejectsUnknownTitleOnlyAsks() async throws {
        // Production allowlist is intentionally empty: generic `other`, unknown, and title-only requests must go to in-app review.
        XCTAssertTrue(RemoteAlert.quickAllowToolKinds.isEmpty)
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeTitleOnlyOtherAsk(title: "Confirm step")))
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeAllowlistedAsk(kind: "unknown_future_kind", title: "Delete prod DB")))
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeExecuteAsk()))

        // End-to-end check with default allowlist: unknown title-only action returns needsReview with zero answers sent.
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(with: makeAllowlistedAsk(kind: "unknown_future_kind", title: "Confirm step"))]
        let macs = try makeMacs(mac)
        let unknownOutcome = await macs.allowOnce(makeAlert(mac), within: 5, requiresOwnerConfirmation: false)
        guard case .needsReview = unknownOutcome else { return XCTFail("Expected needsReview for unknown title-only ask, got \(unknownOutcome)") }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // With an explicit positive allowlist, only the allowlisted kind (with no omitted context) qualifies.
        let allowed = makeAllowlistedAsk()
        XCTAssertEqual(PhoneMacs.quickAllowOption(for: allowed, allowedKinds: Self.testAllowedKinds)?.id, "once")

        // Unlisted kinds (`other`, unknown, commands, file/network actions) are rejected even when testAllowedKinds is non-empty.
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeTitleOnlyOtherAsk(), allowedKinds: Self.testAllowedKinds))
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeAllowlistedAsk(kind: "unknown_future_kind"), allowedKinds: Self.testAllowedKinds))
        XCTAssertNil(PhoneMacs.quickAllowOption(for: makeExecuteAsk(), allowedKinds: Self.testAllowedKinds))
        for kind in ["execute", "edit", "delete", "move", "read", "search", "fetch"] {
            var ask = makeAllowlistedAsk()
            ask.tool.kind = kind
            XCTAssertNil(PhoneMacs.quickAllowOption(for: ask, allowedKinds: Self.testAllowedKinds), "Expected nil for kind: \(kind)")
        }

        // Any non-empty input, detail, changes, or paths omits context from notification.
        var withInput = makeAllowlistedAsk()
        withInput.tool.input = #"{"target":"prod"}"#
        XCTAssertNil(PhoneMacs.quickAllowOption(for: withInput, allowedKinds: Self.testAllowedKinds))

        var withDetail = makeAllowlistedAsk()
        withDetail.tool.detail = "Deletes cached data"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: withDetail, allowedKinds: Self.testAllowedKinds))

        var withPaths = makeAllowlistedAsk()
        withPaths.tool.paths = ["/etc/hosts"]
        XCTAssertNil(PhoneMacs.quickAllowOption(for: withPaths, allowedKinds: Self.testAllowedKinds))

        var withChanges = makeAllowlistedAsk()
        withChanges.tool.changes = [.init(path: "a.swift", old: "1", new: "2")]
        XCTAssertNil(PhoneMacs.quickAllowOption(for: withChanges, allowedKinds: Self.testAllowedKinds))

        // Only allow_always -> never pick it.
        let alwaysOnly = makeAllowlistedAsk(options: [
            .init(id: "always", name: "Always allow", kind: "allow_always"),
            .init(id: "no", name: "Don\u{2019}t allow", kind: "reject_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: alwaysOnly, allowedKinds: Self.testAllowedKinds))

        // Ambiguous multiple allow_once options -> require in-app review.
        let ambiguous = makeAllowlistedAsk(options: [
            .init(id: "once-a", name: "Allow once", kind: "allow_once"),
            .init(id: "once-b", name: "Allow in chat", kind: "allow_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: ambiguous, allowedKinds: Self.testAllowedKinds))

        // Mislabelled allow_once containing "always" -> require in-app review.
        let trickyName = makeAllowlistedAsk(options: [
            .init(id: "once", name: "Always allow in folder", kind: "allow_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: trickyName, allowedKinds: Self.testAllowedKinds))

        // Plan, held back, remote machine, cut, and question -> nil.
        var planAsk = makeAllowlistedAsk()
        planAsk.tool.plan = "# Plan\n1. Step"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: planAsk, allowedKinds: Self.testAllowedKinds))

        var heldAsk = makeAllowlistedAsk()
        heldAsk.isHeld = true
        XCTAssertNil(PhoneMacs.quickAllowOption(for: heldAsk, allowedKinds: Self.testAllowedKinds))

        var machineAsk = makeAllowlistedAsk()
        machineAsk.machine = "Mac Studio"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: machineAsk, allowedKinds: Self.testAllowedKinds))

        var cutAsk = makeAllowlistedAsk()
        cutAsk.tool.isCut = true
        XCTAssertNil(PhoneMacs.quickAllowOption(for: cutAsk, allowedKinds: Self.testAllowedKinds))

        var questionAsk = makeAllowlistedAsk()
        questionAsk.question = AgentChatQuestion(text: "Which?", options: [.init(label: "A", detail: nil)], allowsOther: false)
        XCTAssertNil(PhoneMacs.quickAllowOption(for: questionAsk, allowedKinds: Self.testAllowedKinds))

        // Codex permission grants (valid and with unknown key) -> nil.
        var grantTool = RemoteTool(id: "g-1", title: "Permissions", kind: "other", status: "pending")
        grantTool.input = #"{"fileSystem":{"write":["/tmp"]}}"#
        XCTAssertNil(PhoneMacs.quickAllowOption(for: RemoteAsk(id: "g-1", tool: grantTool, options: [.init(id: "once", name: "Allow", kind: "allow_once")]), allowedKinds: Self.testAllowedKinds))

        var unknownGrantTool = grantTool
        unknownGrantTool.input = #"{"network":{"enabled":true},"futureField":1}"#
        XCTAssertNil(PhoneMacs.quickAllowOption(for: RemoteAsk(id: "g-2", tool: unknownGrantTool, options: [.init(id: "once", name: "Allow", kind: "allow_once")]), allowedKinds: Self.testAllowedKinds))
    }

    @MainActor func testAllowOnceOwnerConfirmationDefaultOptOutAndCancel() async throws {
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(with: makeAllowlistedAsk())]
        let macs = try makeMacs(mac)

        // Enabled confirmation in background refuses without waking the Mac or sending anything.
        let bgOutcome = await macs.allowOnce(
            makeAlert(mac),
            within: 5,
            requiresOwnerConfirmation: true,
            isForeground: false,
            confirmOwner: { _ in XCTFail("Should not prompt in background"); return .yes },
            allowedKinds: Self.testAllowedKinds
        )
        guard case .needsReview = bgOutcome else { return XCTFail("Expected needsReview, got \(bgOutcome)") }
        XCTAssertEqual(mac.connections, 0)
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Default requires owner confirmation and fails closed with zero answers sent.
        let defaultOutcome = await macs.allowOnce(makeAlert(mac), within: 5, allowedKinds: Self.testAllowedKinds)
        guard case .needsReview = defaultOutcome else { return XCTFail("Expected needsReview, got \(defaultOutcome)") }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Cancelled confirmation (.no) -> zero answers sent.
        let cancelled = await macs.allowOnce(
            makeAlert(mac),
            within: 5,
            requiresOwnerConfirmation: true,
            isForeground: true,
            confirmOwner: { _ in .no },
            allowedKinds: Self.testAllowedKinds
        )
        guard case .needsReview = cancelled else { return XCTFail("Expected needsReview, got \(cancelled)") }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Missing passcode (.noPasscode) -> zero answers sent.
        let noPasscode = await macs.allowOnce(
            makeAlert(mac),
            within: 5,
            requiresOwnerConfirmation: true,
            isForeground: true,
            confirmOwner: { _ in .noPasscode },
            allowedKinds: Self.testAllowedKinds
        )
        guard case .needsReview = noPasscode else { return XCTFail("Expected needsReview, got \(noPasscode)") }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Successful confirmation -> zero answers sent BEFORE confirmOwner returns .yes, then sends allow_once.
        var sawConfirm = false
        let confirmed = await macs.allowOnce(
            makeAlert(mac),
            within: 5,
            requiresOwnerConfirmation: true,
            isForeground: true,
            confirmOwner: { [weak self] _ in
                guard let self else { return .no }
                sawConfirm = true
                XCTAssertTrue(self.sentAnswers(in: mac).isEmpty, "No answer may reach the Mac before confirmation succeeds")
                return .yes
            },
            allowedKinds: Self.testAllowedKinds
        )
        XCTAssertTrue(sawConfirm)
        XCTAssertEqual(confirmed, .allowed)
        XCTAssertEqual(sentAnswers(in: mac).count, 1)
        guard case .answer(_, let to, "perm-1", "once", nil)? = sentAnswers(in: mac).last else {
            return XCTFail("Expected single-use allow_once answer, got: \(mac.requests)")
        }
        XCTAssertEqual(to, chat)
        XCTAssertEqual(macs.links[0].state, .off)

        // Explicit opt-out skips confirmOwner and sends single-use allow_once.
        var optOutCalledConfirm = false
        let optedOut = await macs.allowOnce(
            makeAlert(mac),
            within: 5,
            requiresOwnerConfirmation: false,
            isForeground: false,
            confirmOwner: { _ in optOutCalledConfirm = true; return .no },
            allowedKinds: Self.testAllowedKinds
        )
        XCTAssertFalse(optOutCalledConfirm)
        XCTAssertEqual(optedOut, .allowed)
        XCTAssertEqual(sentAnswers(in: mac).count, 2)
    }

    @MainActor func testAllowOnceFailsClosedForWrongProjectChangedGoneUnreachableAndWrongKey() async throws {
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(project: project, with: makeAllowlistedAsk())]
        let macs = try makeMacs(mac)

        // Legacy/ineligible/truncated alerts blocked without waking the link.
        for badAlert in [
            makeAlert(mac, quickAllow: nil, isTruncated: nil),
            makeAlert(mac, quickAllow: false, isTruncated: false),
            makeAlert(mac, quickAllow: true, isTruncated: true),
        ] {
            guard case .needsReview = await macs.allowOnce(badAlert, within: 0.3, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
                return XCTFail("Expected needsReview for ineligible alert")
            }
        }
        XCTAssertEqual(mac.connections, 0)

        // Wrong key (spoofed Mac).
        let stranger = PhoneAlert(makeAlert(mac).alert, key: "wrong", id: "x")
        guard case .failed = await macs.allowOnce(stranger, within: 0.3, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected failed for wrong key")
        }

        // Unreachable Mac.
        mac[\.reachable] = false
        guard case .failed = await macs.allowOnce(makeAlert(mac), within: 0.3, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected failed when unreachable")
        }
        mac[\.reachable] = true

        // Wrong project ID (notification project != watched chat's project) -> needsReview, zero answers sent.
        guard case .needsReview = await macs.allowOnce(makeAlert(mac, project: otherProject), within: 5, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected needsReview for mismatched project ID")
        }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Request ID changed on host -> needsReview, zero answers sent.
        mac[\.chats] = [chat: makeChat(with: makeAllowlistedAsk(id: "perm-2"))]
        guard case .needsReview = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected needsReview when request changed")
        }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Live shell command -> needsReview, zero answers sent.
        mac[\.chats] = [chat: makeChat(with: makeExecuteAsk(id: "perm-1"))]
        guard case .needsReview = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected needsReview for live execute command")
        }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Request already gone -> failed, zero answers sent.
        mac[\.chats] = [chat: makeChat(with: nil)]
        guard case .failed = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5, requiresOwnerConfirmation: false, allowedKinds: Self.testAllowedKinds) else {
            return XCTFail("Expected failed when request is gone")
        }
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)
    }

    @MainActor func testAllowOnceExpiryBeforeSendVsAwaitingAck() async throws {
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(with: makeAllowlistedAsk())]
        let macs = try makeMacs(mac)

        // Expiry BEFORE send (pre-cancelled task): confirmed unsent (.failed), didStartSending == false, zero answers sent.
        let beforeSend = PhoneMacs.QuickAllowSendState()
        let cancelledTask = Task { @MainActor in
            await macs.allowOnce(
                makeAlert(mac),
                within: 5,
                requiresOwnerConfirmation: false,
                sendState: beforeSend,
                allowedKinds: Self.testAllowedKinds
            )
        }
        cancelledTask.cancel()
        let preResult = await cancelledTask.value
        guard case .failed = preResult else { return XCTFail("Expected confirmed .failed before send, got \(preResult)") }
        XCTAssertFalse(beforeSend.didStartSending)
        XCTAssertTrue(sentAnswers(in: mac).isEmpty)

        // Expiry / connection drop WHILE awaiting ack: unknown outcome (.uncertain), didStartSending == true.
        mac[\.answersPresses] = false
        let awaitingAck = PhoneMacs.QuickAllowSendState()
        let inFlight = Task { @MainActor in
            await macs.allowOnce(
                makeAlert(mac),
                within: 5,
                requiresOwnerConfirmation: false,
                sendState: awaitingAck,
                allowedKinds: Self.testAllowedKinds
            )
        }
        let deadline = Date().addingTimeInterval(3)
        while !awaitingAck.didStartSending, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(awaitingAck.didStartSending)
        mac.drop(.lost)
        let ackResult = await inFlight.value
        guard case .uncertain = ackResult else { return XCTFail("Expected .uncertain while awaiting ack, got \(ackResult)") }
    }

    // MARK: - Appearance preference

    func testAppearancePreferenceDefaultsAndRoundTrips() {
        let suite = "com.sanskarthapa.aere.tests.appearance.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("Missing defaults suite") }
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(PhoneAppearance.storageKey, "appearance")
        XCTAssertEqual(PhoneAppearance.allCases.map(\.title), ["System", "Light", "Dark"])
        XCTAssertEqual(PhoneAppearance.load(from: defaults), .system)

        defaults.set("invalid", forKey: PhoneAppearance.storageKey)
        XCTAssertEqual(PhoneAppearance.load(from: defaults), .system)

        for choice in PhoneAppearance.allCases {
            choice.save(to: defaults)
            XCTAssertEqual(PhoneAppearance.load(from: defaults), choice)
        }
    }

    // MARK: - Top Bar Layout Math

    func testTopBarLayoutAlignsDuoOpenedVerticalWithoutClipping() {
        // Small corner (e.g. maxY = 42, minY = 0): old formula pushed barTop to -5 pt (clipped!).
        let small = PhoneTopBarLayout.placement(safeTop: 42, rowHeight: 42, rowCenterY: 21, hasStrip: false, isBelow: false)
        XCTAssertEqual(small.barTop(safeTop: 42), PhoneTopBarLayout.minCornerTopPadding)
        XCTAssertEqual(small.barCenterY(safeTop: 42), PhoneTopBarLayout.minCornerTopPadding + PhoneTopBarLayout.barHeight / 2)
        XCTAssertGreaterThanOrEqual(small.barTop(safeTop: 42), 8)

        // Tall corner (maxY = 72, minY = 0 -> centerY = 36): aligns directly to status center.
        let tall = PhoneTopBarLayout.placement(safeTop: 72, rowHeight: 72, rowCenterY: 36, hasStrip: false, isBelow: false)
        XCTAssertEqual(tall.barCenterY(safeTop: 72), 36)
        XCTAssertEqual(tall.barTop(safeTop: 72), 10)
        XCTAssertEqual(tall.topPadding, 0)
        XCTAssertEqual(tall.up, 62)

        // Corner with non-zero minY (minY = 18, maxY = 58 -> centerY = 38).
        let offset = PhoneTopBarLayout.placement(safeTop: 58, rowHeight: 58, rowCenterY: 38, hasStrip: false, isBelow: false)
        XCTAssertEqual(offset.barCenterY(safeTop: 58), 38)
        XCTAssertEqual(offset.barTop(safeTop: 58), 12)

        // Larger safeTop than corner height.
        let largerSafe = PhoneTopBarLayout.placement(safeTop: 59, rowHeight: 42, rowCenterY: 21, hasStrip: false, isBelow: false)
        XCTAssertEqual(largerSafe.barTop(safeTop: 59), PhoneTopBarLayout.minCornerTopPadding)
        XCTAssertEqual(largerSafe.up, 59 - PhoneTopBarLayout.minCornerTopPadding)
    }

    func testTopBarLayoutRegularIPhoneStripAndBelowCases() {
        // Regular iPhone (no corner, no strip).
        let iphone = PhoneTopBarLayout.placement(safeTop: 59, rowHeight: nil, hasStrip: false, isBelow: false)
        XCTAssertEqual(iphone.up, 0)
        XCTAssertEqual(iphone.topPadding, PhoneTopBarLayout.standardTopPadding)
        XCTAssertEqual(iphone.barTop(safeTop: 59), 59 + PhoneTopBarLayout.standardTopPadding)

        // Duo vertical strip posture.
        let strip = PhoneTopBarLayout.placement(safeTop: 0, rowHeight: 0, hasStrip: true, isBelow: false)
        XCTAssertEqual(strip.up, 0)
        XCTAssertEqual(strip.topPadding, PhoneTopBarLayout.standardTopPadding)

        // Explicitly pushed below corner when title has no room between buttons.
        let below = PhoneTopBarLayout.placement(safeTop: 50, rowHeight: 50, rowCenterY: 25, hasStrip: false, isBelow: true)
        XCTAssertEqual(below.up, 0)
        XCTAssertEqual(below.topPadding, 0)
        XCTAssertEqual(below.barTop(safeTop: 50), 50)
    }
}
