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
    private let chat = UUID(), project = UUID()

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
        line: String = "It wants to run a command in \u{201C}Site\u{201D}.",
        project: UUID? = nil,
        chat: UUID? = nil,
        ask: String? = "perm-1",
        deny: String? = "no"
    ) -> PhoneAlert {
        PhoneAlert(
            RemoteAlert(title: title, line: line, project: project ?? self.project, chat: chat ?? self.chat, ask: ask, deny: deny),
            key: mac.identity.alertKey(for: "phone").name,
            id: "alert-1"
        )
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

    private func makeChat(with ask: RemoteAsk?) -> RemoteChat {
        let state = RemoteChatState(title: "Grid", agent: "claude", agentName: "Claude Code", status: ask == nil ? "ready" : "needsYou", ask: ask)
        return RemoteChat(id: chat, project: project, revision: 1, state: state, entries: [])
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

    func testFillAssignsCategoryBasedOnQuickAllowEligibility() {
        let mac = FakeMac()
        let standard = UNMutableNotificationContent()
        PhoneAlertNote.fill(standard, with: makeAlert(mac))
        XCTAssertEqual(standard.categoryIdentifier, PhoneAlertNote.permission)

        let plan = UNMutableNotificationContent()
        PhoneAlertNote.fill(plan, with: makeAlert(mac, title: "Claude Code has a plan for you", line: "Read it in \u{201C}Site\u{201D}."))
        XCTAssertEqual(plan.categoryIdentifier, PhoneAlertNote.permissionReview)

        let question = UNMutableNotificationContent()
        PhoneAlertNote.fill(question, with: makeAlert(mac, title: "Claude Code has a question", line: "\u{201C}Which?\u{201D}", deny: nil))
        XCTAssertEqual(question.categoryIdentifier, PhoneAlertNote.plain)
    }
    #endif

    func testAllowsQuickAllowPreflightFiltersRiskyAndTruncatedAlerts() {
        let standard = RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command in \u{201C}Site\u{201D}.", project: project, chat: chat, ask: "perm-1", deny: "no")
        XCTAssertTrue(PhoneAlertNote.allowsQuickAllow(standard))
        XCTAssertEqual(PhoneAlertNote.categoryIdentifier(for: standard), PhoneAlertNote.permission)

        let rejected: [RemoteAlert] = [
            RemoteAlert(title: "Claude Code has a question", line: "Pick one.", project: project, chat: chat, ask: "q-1", deny: nil),
            RemoteAlert(title: "Claude Code has a plan for you", line: "Read it in \u{201C}Site\u{201D}.", project: project, chat: chat, ask: "p-1", deny: "no"),
            RemoteAlert(title: "Claude Code held a step back", line: "It wanted to run a command.", project: project, chat: chat, ask: "h-1", deny: "no"),
            RemoteAlert(title: "Claude Code wants to work on Mac Studio", line: "In \u{201C}Site\u{201D}.", project: project, chat: chat, ask: "m-1", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to delete something in \u{201C}Site\u{201D}.", project: project, chat: chat, ask: "d-1", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "Always allow npm install", project: project, chat: chat, ask: "a-1", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command\u{2026}", project: project, chat: chat, ask: "t-1", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command...", project: project, chat: chat, ask: "t-2", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: String(repeating: "a", count: RemoteAlert.maxLineCharacters), project: project, chat: chat, ask: "t-3", deny: "no"),
            RemoteAlert(title: String(repeating: "b", count: RemoteAlert.maxTitleCharacters), line: "It wants to run a command.", project: project, chat: chat, ask: "t-4", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command.", project: nil, chat: chat, ask: "n-1", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command.", project: project, chat: nil, ask: "n-2", deny: "no"),
            RemoteAlert(title: "Claude Code needs your approval", line: "It wants to run a command.", project: project, chat: chat, ask: nil, deny: "no"),
        ]
        for alert in rejected {
            XCTAssertFalse(PhoneAlertNote.allowsQuickAllow(alert), "Expected rejection for: \(alert.title) | \(alert.line)")
            XCTAssertNotEqual(PhoneAlertNote.categoryIdentifier(for: alert), PhoneAlertNote.permission)
        }
    }

    @MainActor func testQuickAllowOptionRejectsUnsafeOrAmbiguousLiveAsks() {
        let standard = makeExecuteAsk()
        XCTAssertEqual(PhoneMacs.quickAllowOption(for: standard)?.id, "once")

        // Only allow_always -> never pick it.
        let alwaysOnly = makeExecuteAsk(options: [
            .init(id: "always", name: "Always allow", kind: "allow_always"),
            .init(id: "no", name: "Don\u{2019}t allow", kind: "reject_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: alwaysOnly))

        // Ambiguous multiple allow_once options -> require in-app review.
        let ambiguous = makeExecuteAsk(options: [
            .init(id: "once-a", name: "Allow once", kind: "allow_once"),
            .init(id: "once-b", name: "Allow in chat", kind: "allow_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: ambiguous))

        // Mislabelled allow_once containing "always" -> require in-app review.
        let trickyName = makeExecuteAsk(options: [
            .init(id: "once", name: "Always allow in folder", kind: "allow_once"),
        ])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: trickyName))

        // Plan -> nil.
        var planAsk = makeExecuteAsk()
        planAsk.tool.plan = "# Plan\n1. Step"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: planAsk))

        // Held back -> nil.
        var heldAsk = makeExecuteAsk()
        heldAsk.isHeld = true
        XCTAssertNil(PhoneMacs.quickAllowOption(for: heldAsk))

        // Remote machine -> nil.
        var machineAsk = makeExecuteAsk()
        machineAsk.machine = "Mac Studio"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: machineAsk))

        // Delete -> nil.
        var deleteAsk = makeExecuteAsk()
        deleteAsk.tool.kind = "delete"
        XCTAssertNil(PhoneMacs.quickAllowOption(for: deleteAsk))

        // Cut / truncated -> nil.
        var cutAsk = makeExecuteAsk()
        cutAsk.tool.isCut = true
        XCTAssertNil(PhoneMacs.quickAllowOption(for: cutAsk))

        // Execute missing input -> nil (PhoneAsk marks it cut).
        var missingInput = makeExecuteAsk()
        missingInput.tool.input = nil
        XCTAssertNil(PhoneMacs.quickAllowOption(for: missingInput))

        // Question -> nil.
        var questionAsk = makeExecuteAsk()
        questionAsk.question = AgentChatQuestion(text: "Which?", options: [.init(label: "A", detail: nil)], allowsOther: false)
        XCTAssertNil(PhoneMacs.quickAllowOption(for: questionAsk))

        // Codex permission grant (valid and with unknown key) -> nil.
        let grantTool = {
            var tool = RemoteTool(id: "g-1", title: "Permissions", kind: "other", status: "pending")
            tool.input = #"{"fileSystem":{"write":["/tmp"]}}"#
            return tool
        }()
        let grantAsk = RemoteAsk(id: "g-1", tool: grantTool, options: [.init(id: "once", name: "Allow", kind: "allow_once")])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: grantAsk))

        var unknownGrantTool = grantTool
        unknownGrantTool.input = #"{"network":{"enabled":true},"futureField":1}"#
        let unknownGrantAsk = RemoteAsk(id: "g-2", tool: unknownGrantTool, options: [.init(id: "once", name: "Allow", kind: "allow_once")])
        XCTAssertNil(PhoneMacs.quickAllowOption(for: unknownGrantAsk))
    }

    @MainActor func testAllowOnceSendsOnlySingleUseAnswerAndClosesLink() async throws {
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(with: makeExecuteAsk())]
        let macs = try makeMacs(mac)

        let outcome = await macs.allowOnce(makeAlert(mac), within: 5)
        XCTAssertEqual(outcome, .allowed)
        guard case .answer(_, let to, "perm-1", "once", nil)? = mac.requests.last(where: { $0.pressID != nil }) else {
            return XCTFail("Expected single-use allow_once answer, got: \(mac.requests)")
        }
        XCTAssertEqual(to, chat)
        XCTAssertEqual(macs.links[0].state, .off)
    }

    @MainActor func testAllowOnceFailsClosedForUnreachablePlanChangedGoneAndWrongKey() async throws {
        let mac = FakeMac()
        mac[\.chats] = [chat: makeChat(with: makeExecuteAsk())]
        let macs = try makeMacs(mac)

        // Preflight blocks plan alert without waking the link.
        let planAlert = makeAlert(mac, title: "Claude Code has a plan for you", line: "Read it in \u{201C}Site\u{201D}.")
        let planPreflight = await macs.allowOnce(planAlert, within: 0.3)
        guard case .needsReview = planPreflight else { return XCTFail("Expected needsReview, got \(planPreflight)") }
        XCTAssertEqual(mac.connections, 0)

        // Wrong key (spoofed Mac).
        let stranger = PhoneAlert(makeAlert(mac).alert, key: "wrong", id: "x")
        guard case .failed = await macs.allowOnce(stranger, within: 0.3) else { return XCTFail("Expected failed for wrong key") }

        // Unreachable Mac.
        mac[\.reachable] = false
        guard case .failed = await macs.allowOnce(makeAlert(mac), within: 0.3) else { return XCTFail("Expected failed when unreachable") }
        mac[\.reachable] = true

        // Request ID changed on host -> needsReview, no answer sent.
        mac[\.chats] = [chat: makeChat(with: makeExecuteAsk(id: "perm-2"))]
        guard case .needsReview = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5) else {
            return XCTFail("Expected needsReview when request changed")
        }
        XCTAssertFalse(mac.requests.contains { if case .answer = $0 { true } else { false } })

        // Live request is a plan -> needsReview, no answer sent.
        var planAsk = makeExecuteAsk(id: "perm-1")
        planAsk.tool.plan = "# Plan"
        mac[\.chats] = [chat: makeChat(with: planAsk)]
        guard case .needsReview = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5) else {
            return XCTFail("Expected needsReview for live plan")
        }
        XCTAssertFalse(mac.requests.contains { if case .answer = $0 { true } else { false } })

        // Request already gone -> failed, no answer sent.
        mac[\.chats] = [chat: makeChat(with: nil)]
        guard case .failed = await macs.allowOnce(makeAlert(mac, ask: "perm-1"), within: 5) else {
            return XCTFail("Expected failed when request is gone")
        }
        XCTAssertFalse(mac.requests.contains { if case .answer = $0 { true } else { false } })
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
