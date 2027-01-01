import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
#if canImport(CoreGraphics)
import CoreGraphics
#endif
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

    // MARK: - Top Bar Layout Math (a15 Option B)

    func testTopBarLayoutAlignsDuoOpenedPortraitAndNeverCollapses() {
        // Real Duo Open Portrait (`669×951`, `safeTop = 83`, flush corner `0..83`):
        // Status cluster (`2:11` + 40 pt ring) sits around `midY = 48.0 pt`, NOT `83 / 2 = 41.5 pt`.
        let duoScreen = CGSize(width: 669, height: 951)
        let flushCorner = PhoneTopBarLayout.cornerRegion(
            from: [CGRect(x: 537, y: 0, width: 132, height: 83)],
            in: duoScreen
        )
        XCTAssertEqual(flushCorner, PhoneTopBarLayout.CornerRegion(minY: 0, maxY: 83, width: 132, isLeading: false))

        let duoPortrait = PhoneTopBarLayout.placement(
            safeTop: 83,
            rowMaxY: flushCorner?.maxY,
            rowMinY: flushCorner?.minY,
            rowCenterY: flushCorner?.centerY,
            hasStrip: false,
            isBelow: false
        )
        XCTAssertEqual(duoPortrait.barCenterY(safeTop: 83), 48)
        XCTAssertEqual(duoPortrait.barTop(safeTop: 83), 22)
        XCTAssertEqual(duoPortrait.pillTop(safeTop: 83), 25)
        XCTAssertEqual(duoPortrait.barBottom(safeTop: 83), 74)
        XCTAssertEqual(duoPortrait.up, 61)
        XCTAssertEqual(duoPortrait.topPadding, 0)
        // Reserved height must NEVER collapse to 0 pt (83 + 11 = 94 pt content start in a15 Option B).
        XCTAssertEqual(duoPortrait.reservedHeight, PhoneTopBarLayout.minReservedHeight)
        XCTAssertEqual(duoPortrait.totalReservedHeight, 11)
        XCTAssertGreaterThan(duoPortrait.totalReservedHeight, 0)

        // Scrim explicitly starts at raw screen y = 0 (`topOffset == -83`) and holds 0.90 opacity through barBottom (74 pt),
        // rather than relying on `ignoresSafeArea` or a proportional stop above the controls.
        let scrim = duoPortrait.scrimGeometry(safeTop: 83, isOver: false)
        XCTAssertEqual(scrim.topOffset, -83)
        XCTAssertEqual(scrim.height, 104)
        XCTAssertEqual(scrim.fadeStartY, 74, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(scrim.fadeStartY, duoPortrait.barBottom(safeTop: 83))

        // ThreadTopBar subtitle row keeps scrim >= 0.90 past both the pill row and the subtitle strip.
        let threadScrim = duoPortrait.scrimGeometry(safeTop: 83, isOver: false, extraContentBelow: 28)
        XCTAssertEqual(threadScrim.topOffset, -83)
        XCTAssertEqual(threadScrim.height, 132)
        XCTAssertEqual(threadScrim.fadeStartY, 122, accuracy: 0.001)

        // Small flush corner (maxY = 42, minY = 0): clamps to `minCornerTopPadding` so bezel never clips.
        let small = PhoneTopBarLayout.placement(safeTop: 42, rowMaxY: 42, rowMinY: 0, rowCenterY: 21, hasStrip: false, isBelow: false)
        XCTAssertEqual(small.barTop(safeTop: 42), PhoneTopBarLayout.minCornerTopPadding)
        XCTAssertEqual(small.barCenterY(safeTop: 42), PhoneTopBarLayout.minCornerTopPadding + PhoneTopBarLayout.barHeight / 2)
        XCTAssertGreaterThanOrEqual(small.barTop(safeTop: 42), 8)
        XCTAssertGreaterThanOrEqual(small.totalReservedHeight, PhoneTopBarLayout.minReservedHeight)

        // Tall flush corner (maxY = 72, minY = 0): optical bottom offset places center at 37 pt (`72 - 35`).
        let tall = PhoneTopBarLayout.placement(safeTop: 72, rowMaxY: 72, rowMinY: 0, rowCenterY: 36, hasStrip: false, isBelow: false)
        XCTAssertEqual(tall.barCenterY(safeTop: 72), 37)
        XCTAssertEqual(tall.barTop(safeTop: 72), 11)
        XCTAssertEqual(tall.pillTop(safeTop: 72), 14)
        XCTAssertEqual(tall.topPadding, 0)
        XCTAssertEqual(tall.up, 61)
        XCTAssertGreaterThanOrEqual(tall.totalReservedHeight, PhoneTopBarLayout.minReservedHeight)

        // Larger safeTop than corner height.
        let largerSafe = PhoneTopBarLayout.placement(safeTop: 59, rowMaxY: 42, rowMinY: 0, rowCenterY: 21, hasStrip: false, isBelow: false)
        XCTAssertEqual(largerSafe.barTop(safeTop: 59), PhoneTopBarLayout.minCornerTopPadding)
        XCTAssertEqual(largerSafe.up, 59 - PhoneTopBarLayout.minCornerTopPadding)
        XCTAssertGreaterThanOrEqual(largerSafe.totalReservedHeight, PhoneTopBarLayout.minReservedHeight)
    }

    func testTopBarCornerProducerHandlesFractionalTightAndRejectsNonCorners() {
        let duoPortrait = CGSize(width: 669, height: 951)

        // Flush corner with fractional origin (`y = 1.5, h = 81.5 -> maxY = 83.0`): `maxY` stays distinct from `height`.
        let fractional = PhoneTopBarLayout.cornerRegion(
            from: [CGRect(x: 537, y: 1.5, width: 132, height: 81.5)],
            in: duoPortrait
        )
        XCTAssertEqual(fractional?.minY, 1.5)
        XCTAssertEqual(fractional?.maxY, 83.0)
        XCTAssertEqual(fractional?.height, 81.5)
        let fracPlacement = PhoneTopBarLayout.placement(
            safeTop: 83,
            rowMaxY: fractional?.maxY,
            rowMinY: fractional?.minY,
            rowCenterY: fractional?.centerY,
            hasStrip: false,
            isBelow: false
        )
        XCTAssertEqual(fracPlacement.barCenterY(safeTop: 83), 48)
        XCTAssertEqual(fracPlacement.barTop(safeTop: 83), 22)

        // Tight non-flush status glyph frame (`y = 28..68`, width = 132 >= 60): now reachable from `Panes.swift` contract.
        let tight = PhoneTopBarLayout.cornerRegion(
            from: [CGRect(x: 537, y: 28, width: 132, height: 40)],
            in: duoPortrait
        )
        XCTAssertEqual(tight, PhoneTopBarLayout.CornerRegion(minY: 28, maxY: 68, width: 132, isLeading: false))
        XCTAssertEqual(tight?.height, 40)
        XCTAssertEqual(tight?.maxY, 68)
        let tightPlacement = PhoneTopBarLayout.placement(
            safeTop: 83,
            rowMaxY: tight?.maxY,
            rowMinY: tight?.minY,
            rowCenterY: tight?.centerY,
            hasStrip: false,
            isBelow: false
        )
        XCTAssertEqual(tightPlacement.barCenterY(safeTop: 83), 48)
        XCTAssertEqual(tightPlacement.barTop(safeTop: 83), 22)
        XCTAssertEqual(tightPlacement.reservedHeight, PhoneTopBarLayout.minReservedHeight)

        // Split tight status cluster (`2:11` + ring in top-right corner) unions into one status region,
        // and its ring must NOT also be misclassified as an isolated side camera.
        let splitFrames = [
            CGRect(x: 556, y: 33, width: 34, height: 24),
            CGRect(x: 601, y: 28, width: 40, height: 40),
        ]
        let splitTight = PhoneTopBarLayout.cornerRegion(from: splitFrames, in: duoPortrait)
        XCTAssertEqual(splitTight, PhoneTopBarLayout.CornerRegion(minY: 28, maxY: 68, width: 113, isLeading: false))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: splitFrames, in: duoPortrait))

        // Unrelated rejected centered flush occlusion must NOT suppress a valid tight corner.
        let mixedFrames = [
            CGRect(x: 318, y: 0, width: 32, height: 24),
            CGRect(x: 537, y: 28, width: 132, height: 40),
        ]
        XCTAssertEqual(
            PhoneTopBarLayout.cornerRegion(from: mixedFrames, in: duoPortrait),
            PhoneTopBarLayout.CornerRegion(minY: 28, maxY: 68, width: 132, isLeading: false)
        )
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: mixedFrames, in: duoPortrait))

        // Isolated side camera hole (`34×34`) must NOT be classified as a status corner, and MUST be returned by `sideCamera`.
        let duoOpenLand = CGSize(width: 951, height: 669)
        let cameraFrames = [CGRect(x: 899, y: 20, width: 34, height: 34)]
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: cameraFrames, in: duoOpenLand))
        let camera = PhoneTopBarLayout.sideCamera(from: cameraFrames, in: duoOpenLand)
        XCTAssertEqual(camera, PhoneTopBarLayout.CornerRegion(minY: 20, maxY: 54, width: 52, isLeading: false))
        XCTAssertEqual(camera?.centerY, 37)

        // Standard iPhone Portrait Dynamic Island (`x = 134.5..258.5`) is rejected by both.
        let iphonePortrait = CGSize(width: 393, height: 852)
        let islandPortrait = [CGRect(x: 134.5, y: 11, width: 124, height: 36)]
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: islandPortrait, in: iphonePortrait))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: islandPortrait, in: iphonePortrait))

        // Standard iPhone Landscape Dynamic Island (`x = 11, y = 134.5..258.5`) is rejected by both.
        let iphoneLand = CGSize(width: 852, height: 393)
        let islandLand = [CGRect(x: 11, y: 134.5, width: 36, height: 124)]
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: islandLand, in: iphoneLand))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: islandLand, in: iphoneLand))

        // Rotation-stale full-width top bar is rejected.
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: [CGRect(x: 0, y: 0, width: 852, height: 59)], in: iphoneLand))

        // Empty frames, lone zero-area frames, null sentinel, zero-size rects, and edge-touching (non-overlapping) status/camera rects.
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: [], in: duoPortrait))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: [], in: duoPortrait))
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: [CGRect.zero], in: duoPortrait))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: [CGRect.zero], in: duoPortrait))
        let zeroAreaSide = [CGRect(x: 0, y: 20, width: 0, height: 0)]
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: zeroAreaSide, in: duoOpenLand))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: zeroAreaSide, in: duoOpenLand))
        let nonFiniteSide = [CGRect(x: -CGFloat.infinity, y: 20, width: 5, height: 5)]
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: nonFiniteSide, in: duoOpenLand))
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: nonFiniteSide, in: duoOpenLand))
        let nullAndCamera = [CGRect.null, CGRect(x: 0, y: 0, width: 0, height: 0), CGRect(x: 899, y: 20, width: 34, height: 34)]
        XCTAssertEqual(
            PhoneTopBarLayout.sideCamera(from: nullAndCamera, in: duoOpenLand),
            PhoneTopBarLayout.CornerRegion(minY: 20, maxY: 54, width: 52, isLeading: false)
        )
        // Edge-touching camera placed right against a leading status corner (x=65) must not be treated as intersecting.
        let edgeTouching = [
            CGRect(x: 0, y: 0, width: 65, height: 60),
            CGRect(x: 65, y: 12, width: 28, height: 28),
        ]
        XCTAssertEqual(
            PhoneTopBarLayout.sideCamera(from: edgeTouching, in: duoOpenLand),
            PhoneTopBarLayout.CornerRegion(minY: 12, maxY: 40, width: 93, isLeading: true)
        )
        // A camera cutout overlapping a *flush* corner (closed iPhone Duo: status row and camera share the corner) is still the camera,
        // because no separate flush status glyph is being passed off as one there.
        let overlappingFlush = [
            CGRect(x: 0, y: 0, width: 65, height: 60),
            CGRect(x: 64, y: 12, width: 28, height: 28),
        ]
        XCTAssertEqual(
            PhoneTopBarLayout.sideCamera(from: overlappingFlush, in: duoOpenLand),
            PhoneTopBarLayout.CornerRegion(minY: 12, maxY: 40, width: 92, isLeading: true)
        )
        // A small glyph overlapping a *tight* status cluster (Wi-Fi ring without a flush corner) must still be excluded as camera.
        let overlappingTight = [
            CGRect(x: 0, y: 20, width: 65, height: 40),
            CGRect(x: 64, y: 24, width: 28, height: 28),
        ]
        XCTAssertEqual(
            PhoneTopBarLayout.cornerRegion(from: overlappingTight, in: duoOpenLand),
            PhoneTopBarLayout.CornerRegion(minY: 20, maxY: 60, width: 92, isLeading: true)
        )
        XCTAssertNil(PhoneTopBarLayout.sideCamera(from: overlappingTight, in: duoOpenLand))
    }

    func testClosedDuoCoverCameraIsNotSwallowedByStatusClustering() {
        let cover = CGSize(width: 466, height: 678)
        // Closed iPhone Duo cover without the side strip: clock + Wi-Fi ring sit in the top-right status row ending left of the
        // 84 pt camera strip, and the isolated camera cutout sits in the right corner.
        let statusAndCamera = [
            CGRect(x: 293, y: 33, width: 34, height: 24),
            CGRect(x: 342, y: 28, width: 40, height: 40),
            CGRect(x: 430, y: 20, width: 34, height: 34),
        ]
        // The status row is not edge-anchored (its right edge is 84 pt from the bezel) and the camera alone is too narrow to be a corner.
        XCTAssertNil(PhoneTopBarLayout.cornerRegion(from: statusAndCamera, in: cover))
        let camera = PhoneTopBarLayout.sideCamera(from: statusAndCamera, in: cover)
        XCTAssertEqual(camera, PhoneTopBarLayout.CornerRegion(minY: 20, maxY: 54, width: 36, isLeading: false))
        XCTAssertEqual(camera?.centerY, 37)

        // Same posture with a flush corner region (status safe area) overlapping the camera cutout: the camera must still be found
        // so the browser keeps the page edge-to-edge and shifts header icons beside it instead of pushing the page below the status bar.
        let flushWithCamera = [
            CGRect(x: 286, y: 0, width: 180, height: 83),
            CGRect(x: 430, y: 20, width: 34, height: 34),
        ]
        XCTAssertEqual(
            PhoneTopBarLayout.cornerRegion(from: flushWithCamera, in: cover),
            PhoneTopBarLayout.CornerRegion(minY: 0, maxY: 83, width: 180, isLeading: false)
        )
        XCTAssertEqual(
            PhoneTopBarLayout.sideCamera(from: flushWithCamera, in: cover),
            PhoneTopBarLayout.CornerRegion(minY: 20, maxY: 54, width: 36, isLeading: false)
        )
    }

    func testTopBarLayoutPosturesMeasuredStripAndBelowCases() {
        // Duo Open Landscape (`951×669`, side strip) with measured camera center at `y = 41 pt` (non-default hardware position).
        let measuredStrip = PhoneTopBarLayout.placement(
            safeTop: 0,
            rowMaxY: nil,
            hasStrip: true,
            stripCenterY: 41,
            isBelow: false,
            isCompactHeight: false
        )
        XCTAssertEqual(measuredStrip.barCenterY(safeTop: 0), 41)
        XCTAssertEqual(measuredStrip.barTop(safeTop: 0), 15)
        XCTAssertEqual(measuredStrip.pillTop(safeTop: 0), 18)

        // Measured side camera very close to top bezel clamps to `minStripTopPadding`.
        let highCamera = PhoneTopBarLayout.placement(
            safeTop: 0,
            rowMaxY: nil,
            hasStrip: true,
            stripCenterY: 20,
            isBelow: false,
            isCompactHeight: true
        )
        XCTAssertEqual(highCamera.barTop(safeTop: 0), PhoneTopBarLayout.minStripTopPadding)
        XCTAssertEqual(highCamera.pillTop(safeTop: 0), 7)

        // Fallback when no side camera is reported (`stripCenterY == nil`): explicit a15 constants.
        let duoOpenLand = PhoneTopBarLayout.placement(safeTop: 0, rowMaxY: nil, hasStrip: true, isBelow: false, isCompactHeight: false)
        XCTAssertEqual(duoOpenLand.up, 0)
        XCTAssertEqual(duoOpenLand.topPadding, PhoneTopBarLayout.stripTopPadding)
        XCTAssertEqual(duoOpenLand.pillTop(safeTop: 0), 14)
        XCTAssertEqual(duoOpenLand.barCenterY(safeTop: 0), 37)
        XCTAssertEqual(duoOpenLand.totalReservedHeight, 69)

        // Duo Cover Portrait (`466×678`, side strip, regular height): matches Duo Open Landscape fallback (`midY = 37 pt`).
        let duoCoverPortrait = PhoneTopBarLayout.placement(safeTop: 0, rowMaxY: 0, hasStrip: true, isBelow: false, isCompactHeight: false)
        XCTAssertEqual(duoCoverPortrait, duoOpenLand)
        let coverOverlayScrim = duoCoverPortrait.scrimGeometry(safeTop: 0, isOver: true)
        XCTAssertEqual(coverOverlayScrim.topOffset, 0)
        XCTAssertEqual(coverOverlayScrim.height, 73)
        XCTAssertEqual(coverOverlayScrim.fadeStartY, 63, accuracy: 0.001)

        // Duo Cover Landscape (`678×466`, side strip, compact height): pill `y = 10..56`, `midY = 33 pt`.
        let duoCoverLand = PhoneTopBarLayout.placement(safeTop: 0, rowMaxY: 0, hasStrip: true, isBelow: false, isCompactHeight: true)
        XCTAssertEqual(duoCoverLand.up, 0)
        XCTAssertEqual(duoCoverLand.topPadding, PhoneTopBarLayout.stripCompactTopPadding)
        XCTAssertEqual(duoCoverLand.pillTop(safeTop: 0), 10)
        XCTAssertEqual(duoCoverLand.barCenterY(safeTop: 0), 33)
        XCTAssertEqual(duoCoverLand.totalReservedHeight, 65)

        // Explicit precedence contract: strip posture wins over `isBelow` because there is no top corner clock to drop below.
        let stripAndBelow = PhoneTopBarLayout.placement(safeTop: 0, rowMaxY: 0, hasStrip: true, isBelow: true, isCompactHeight: false)
        XCTAssertEqual(stripAndBelow, duoOpenLand)

        // Standard iPhone Portrait (Dynamic Island `safeTop = 59`, no corner, no strip): pill `y = 65..111`.
        let iphonePortrait = PhoneTopBarLayout.placement(safeTop: 59, rowMaxY: nil, hasStrip: false, isBelow: false)
        XCTAssertEqual(iphonePortrait.up, 0)
        XCTAssertEqual(iphonePortrait.topPadding, PhoneTopBarLayout.standardTopPadding)
        XCTAssertEqual(iphonePortrait.barTop(safeTop: 59), 62)
        XCTAssertEqual(iphonePortrait.pillTop(safeTop: 59), 65)
        XCTAssertEqual(iphonePortrait.barCenterY(safeTop: 59), 88)
        XCTAssertEqual(iphonePortrait.totalReservedHeight, 61)
        let iphoneScrim = iphonePortrait.scrimGeometry(safeTop: 59, isOver: false)
        XCTAssertEqual(iphoneScrim.topOffset, -59)
        XCTAssertEqual(iphoneScrim.height, 130)
        XCTAssertEqual(iphoneScrim.fadeStartY, 114, accuracy: 0.001)

        // Standard iPhone Landscape (`safeTop = 0`, compact height, no strip): pill `y = 12..58` (+12 pt top margin).
        let iphoneLand = PhoneTopBarLayout.placement(safeTop: 0, rowMaxY: nil, hasStrip: false, isBelow: false, isCompactHeight: true)
        XCTAssertEqual(iphoneLand.up, 0)
        XCTAssertEqual(iphoneLand.topPadding, PhoneTopBarLayout.compactLandscapeTopPadding)
        XCTAssertEqual(iphoneLand.pillTop(safeTop: 0), 12)
        XCTAssertEqual(iphoneLand.barCenterY(safeTop: 0), 35)
        XCTAssertEqual(iphoneLand.totalReservedHeight, 67)

        // Compact landscape with modest safeTop (e.g. `safeTop = 20`): sits cleanly below it.
        let iphoneLandSafe20 = PhoneTopBarLayout.placement(safeTop: 20, rowMaxY: nil, hasStrip: false, isBelow: false, isCompactHeight: true)
        XCTAssertEqual(iphoneLandSafe20.up, 0)
        XCTAssertEqual(iphoneLandSafe20.barTop(safeTop: 20), 23)
        XCTAssertGreaterThan(iphoneLandSafe20.pillTop(safeTop: 20), 20)

        // Explicitly pushed below corner when title has no room between buttons (`isBelow == true`).
        let below = PhoneTopBarLayout.placement(safeTop: 83, rowMaxY: 83, rowMinY: 0, rowCenterY: 41.5, hasStrip: false, isBelow: true)
        XCTAssertEqual(below.up, 0)
        XCTAssertEqual(below.topPadding, 0)
        XCTAssertEqual(below.barTop(safeTop: 83), 83)
        XCTAssertEqual(below.reservedHeight, PhoneTopBarLayout.barHeight + PhoneTopBarLayout.contentBottomGap)
    }

    func testTopBarHorizontalClearanceProtectsDuoStatusCorner() {
        // Duo Open Portrait (`669 pt`), trailing status corner `132 pt`, 1 leading pill, 2 trailing actions (`>_ ≡`).
        let openPortrait = PhoneTopBarLayout.horizontalClearance(
            paneWidth: 669,
            hasStrip: false,
            cornerWidth: 132,
            isCornerLeading: false,
            hasSidebar: false,
            leadingPillCount: 1,
            trailingActionCount: 2,
            isPanel: false,
            hasPanel: false
        )
        XCTAssertEqual(openPortrait.leading, 69)
        XCTAssertEqual(openPortrait.trailing, 245)
        XCTAssertGreaterThan(openPortrait.trailing, 132 + 2 * 44)
        XCTAssertFalse(openPortrait.isFull)

        // Narrow pane with the same corner + pills drops the title below cleanly (`isFull == true`).
        let narrow = PhoneTopBarLayout.horizontalClearance(
            paneWidth: 380,
            hasStrip: false,
            cornerWidth: 132,
            isCornerLeading: false,
            hasSidebar: false,
            leadingPillCount: 1,
            trailingActionCount: 2,
            isPanel: false,
            hasPanel: false
        )
        XCTAssertTrue(narrow.isFull)

        // Side-strip posture moves chrome out of the top row.
        let strip = PhoneTopBarLayout.horizontalClearance(
            paneWidth: 671,
            hasStrip: true,
            cornerWidth: 132,
            isCornerLeading: false,
            hasSidebar: true,
            leadingPillCount: 0,
            trailingActionCount: 2,
            isPanel: false,
            hasPanel: false
        )
        XCTAssertEqual(strip.leading, 0)
        XCTAssertEqual(strip.trailing, 0)
        XCTAssertFalse(strip.isFull)
    }
}
