@testable import AerePhoneKit
import XCTest

final class PhoneToolsMenuItemsTests: XCTestCase {
    func testCoordinatorToolsMenuIncludesTerminalScreenAndSettingsWithoutUsage() {
        let items = PhoneToolsMenuItems.topBarItems(
            hasTerminal: true,
            hasScreen: true,
            isOnline: true,
            hasProjectSettings: true
        )
        XCTAssertEqual(items, [.terminal, .screen, .projectSettings])
        XCTAssertEqual(items.map(\.title), ["Terminal", "Screen", "Project Settings"])
        XCTAssertEqual(items.map(\.group), [.machine, .machine, .project])
        XCTAssertFalse(items.contains { $0.title.localizedCaseInsensitiveContains("usage") })
        XCTAssertEqual(
            items.map(\.accessibilityIdentifier),
            ["aere.tools.menu.terminal", "aere.tools.menu.screen", "aere.tools.menu.projectSettings"]
        )
    }

    func testToolsMenuOmitsUnavailableItemsAndHidesWhenEmpty() {
        // Offline Mac hides Screen even when hasScreen is true, keeps Terminal if offered.
        let offlineWithTerminal = PhoneToolsMenuItems.topBarItems(
            hasTerminal: true,
            hasScreen: true,
            isOnline: false,
            hasProjectSettings: true
        )
        XCTAssertEqual(offlineWithTerminal, [.terminal, .projectSettings])

        // Online Mac with hasScreen == false omits Screen cleanly.
        let noScreen = PhoneToolsMenuItems.topBarItems(
            hasTerminal: true,
            hasScreen: false,
            isOnline: true,
            hasProjectSettings: false
        )
        XCTAssertEqual(noScreen, [.terminal])

        // Online Mac with hasTerminal == false keeps Screen and Settings.
        let noTerminal = PhoneToolsMenuItems.topBarItems(
            hasTerminal: false,
            hasScreen: true,
            isOnline: true,
            hasProjectSettings: true
        )
        XCTAssertEqual(noTerminal, [.screen, .projectSettings])

        // Offline Mac with no Terminal and no Project Settings yields empty menu (hides •••).
        let empty = PhoneToolsMenuItems.topBarItems(
            hasTerminal: false,
            hasScreen: true,
            isOnline: false,
            hasProjectSettings: false
        )
        XCTAssertTrue(empty.isEmpty)

        // Plain chat without folder/terminal/screen yields empty menu.
        let plainEmpty = PhoneToolsMenuItems.topBarItems(
            hasTerminal: false,
            hasScreen: false,
            isOnline: true,
            hasProjectSettings: false
        )
        XCTAssertTrue(plainEmpty.isEmpty)
    }

    func testThreadMenuAppendsMachineToolsBelowA10ActionsWithoutUsage() {
        let sections = PhoneToolsMenuItems.threadSections(
            title: "Wire Always allow",
            hasTasks: true,
            canPin: true,
            isPinned: false,
            hasThreadLabel: true,
            canEdit: true,
            isResolved: false,
            machineName: "Sanskar\u{2019}s Mac Mini",
            hasTerminal: true,
            hasScreen: true,
            isOnline: true
        )
        XCTAssertEqual(sections.count, 4)
        XCTAssertEqual(sections[0], PhoneThreadMenuSection(header: "Wire Always allow", actions: [.tasks]))
        XCTAssertEqual(sections[1], PhoneThreadMenuSection(actions: [.pin(isPinned: false), .copyID, .rename]))
        XCTAssertEqual(sections[2], PhoneThreadMenuSection(actions: [.resolve(isResolved: false)]))
        XCTAssertEqual(sections[3], PhoneThreadMenuSection(header: "Sanskar\u{2019}s Mac Mini", actions: [.terminal, .screen]))

        let allActions = sections.flatMap(\.actions)
        XCTAssertEqual(
            allActions.map(\.title),
            ["Tasks", "Pin", "Copy ID", "Rename thread", "Resolve thread", "Terminal", "Screen"]
        )
        XCTAssertFalse(allActions.contains { $0.title.localizedCaseInsensitiveContains("usage") })
        XCTAssertEqual(
            allActions.map(\.accessibilityIdentifier),
            [
                "aere.thread.menu.tasks",
                "aere.thread.menu.pin",
                "aere.thread.menu.copyID",
                "aere.thread.menu.rename",
                "aere.thread.menu.resolve",
                "aere.thread.menu.terminal",
                "aere.thread.menu.screen",
            ]
        )
    }

    func testThreadMenuHandlesOfflinePinnedResolvedAndFallbackHeader() {
        // Offline Mac hides Screen, keeps Terminal with fallback header when machine name is blank.
        let offline = PhoneToolsMenuItems.threadSections(
            title: "Loop-only fuse",
            hasTasks: false,
            canPin: true,
            isPinned: true,
            hasThreadLabel: false,
            canEdit: true,
            isResolved: true,
            machineName: "   ",
            hasTerminal: true,
            hasScreen: true,
            isOnline: false
        )
        XCTAssertEqual(offline.count, 3)
        XCTAssertEqual(offline[0], PhoneThreadMenuSection(header: "Loop-only fuse", actions: [.pin(isPinned: true), .rename]))
        XCTAssertEqual(offline[1], PhoneThreadMenuSection(actions: [.resolve(isResolved: true)]))
        XCTAssertEqual(offline[2], PhoneThreadMenuSection(header: "This Mac", actions: [.terminal]))
        XCTAssertEqual(offline.flatMap(\.actions).map(\.title), ["Unpin", "Rename thread", "Reopen thread", "Terminal"])

        // When no machine tools apply, machine section is omitted completely while a10 actions remain intact.
        let noMachine = PhoneToolsMenuItems.threadSections(
            title: "Review PR 553",
            hasTasks: true,
            canPin: false,
            isPinned: false,
            hasThreadLabel: true,
            canEdit: false,
            isResolved: false,
            machineName: "Mac Mini",
            hasTerminal: false,
            hasScreen: false,
            isOnline: true
        )
        XCTAssertEqual(noMachine.count, 2)
        XCTAssertEqual(noMachine[0], PhoneThreadMenuSection(header: "Review PR 553", actions: [.tasks]))
        XCTAssertEqual(noMachine[1], PhoneThreadMenuSection(actions: [.copyID]))

        // When nothing applies at all, menu is empty so the ••• button can hide cleanly.
        let empty = PhoneToolsMenuItems.threadSections(
            title: "Empty",
            hasTasks: false,
            canPin: false,
            isPinned: false,
            hasThreadLabel: false,
            canEdit: false,
            isResolved: false,
            machineName: "Mac Mini",
            hasTerminal: false,
            hasScreen: true,
            isOnline: false
        )
        XCTAssertTrue(empty.isEmpty)
    }

    func testResolveActionMatchesActiveOriginAndReturnsContextualRoutes() {
        let mac = UUID(), project = UUID(), chat = UUID()
        let projectOrigin = PhoneToolsMenuOrigin(mac: mac, project: project, chat: nil, isProjectRoot: true)
        let threadOrigin = PhoneToolsMenuOrigin(mac: mac, project: project, chat: chat, isProjectRoot: false)
        let plainOrigin = PhoneToolsMenuOrigin(mac: mac, project: UUID(), chat: chat, isProjectRoot: false)

        // Project/Coordinator root actions preserve exact origin IDs.
        XCTAssertEqual(
            PhoneToolsMenuItems.resolveAction(
                .terminal,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: true,
                hasFolder: false,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            ),
            .openTerminal(mac: mac, project: project, chat: nil)
        )
        XCTAssertEqual(
            PhoneToolsMenuItems.resolveAction(
                .screen,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: true,
                hasFolder: false,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            ),
            .openScreen(mac: mac)
        )
        // Project Settings remains available on an offline/stale snapshot as long as the project still exists.
        XCTAssertEqual(
            PhoneToolsMenuItems.resolveAction(
                .projectSettings,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: false,
                hasFolder: false,
                hasScreen: false,
                isOnline: false,
                projectExists: true
            ),
            .openProjectSettings(mac: mac, project: project)
        )

        // Thread and plain chat actions return exact scoped targets.
        XCTAssertEqual(
            PhoneToolsMenuItems.resolveAction(
                .terminal,
                origin: threadOrigin,
                current: threadOrigin,
                hasTerminal: true,
                hasFolder: true,
                hasScreen: false,
                isOnline: true,
                projectExists: true
            ),
            .openTerminal(mac: mac, project: project, chat: chat)
        )
        XCTAssertEqual(
            PhoneToolsMenuItems.resolveAction(
                .screen,
                origin: plainOrigin,
                current: plainOrigin,
                hasTerminal: false,
                hasFolder: false,
                hasScreen: true,
                isOnline: true,
                projectExists: false
            ),
            .openScreen(mac: mac)
        )
    }

    func testResolveActionRejectsStalePageAndRevokedCapabilities() {
        let mac1 = UUID(), mac2 = UUID(), project1 = UUID(), project2 = UUID(), chat1 = UUID(), chat2 = UUID()
        let projectOrigin = PhoneToolsMenuOrigin(mac: mac1, project: project1, chat: nil, isProjectRoot: true)
        let threadOrigin = PhoneToolsMenuOrigin(mac: mac1, project: project1, chat: chat1, isProjectRoot: false)

        // Mismatched or missing active page (navigation occurred before menu dispatch).
        let stalePages: [PhoneToolsMenuOrigin?] = [
            nil,
            PhoneToolsMenuOrigin(mac: mac2, project: project1, chat: nil, isProjectRoot: true),
            PhoneToolsMenuOrigin(mac: mac1, project: project2, chat: nil, isProjectRoot: true),
            PhoneToolsMenuOrigin(mac: mac1, project: project1, chat: chat1, isProjectRoot: false),
        ]
        for current in stalePages {
            for item in [PhoneToolsMenuItem.terminal, .screen, .projectSettings] {
                XCTAssertNil(
                    PhoneToolsMenuItems.resolveAction(
                        item,
                        origin: projectOrigin,
                        current: current,
                        hasTerminal: true,
                        hasFolder: true,
                        hasScreen: true,
                        isOnline: true,
                        projectExists: true
                    )
                )
            }
        }
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .terminal,
                origin: threadOrigin,
                current: PhoneToolsMenuOrigin(mac: mac1, project: project1, chat: chat2, isProjectRoot: false),
                hasTerminal: true,
                hasFolder: true,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            )
        )

        // Capability loss between menu presentation and selection.
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .screen,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: true,
                hasFolder: true,
                hasScreen: true,
                isOnline: false,
                projectExists: true
            )
        )
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .screen,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: true,
                hasFolder: true,
                hasScreen: false,
                isOnline: true,
                projectExists: true
            )
        )
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .terminal,
                origin: threadOrigin,
                current: threadOrigin,
                hasTerminal: false,
                hasFolder: true,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            )
        )
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .terminal,
                origin: threadOrigin,
                current: threadOrigin,
                hasTerminal: true,
                hasFolder: false,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            )
        )
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .projectSettings,
                origin: projectOrigin,
                current: projectOrigin,
                hasTerminal: true,
                hasFolder: true,
                hasScreen: true,
                isOnline: true,
                projectExists: false
            )
        )
        XCTAssertNil(
            PhoneToolsMenuItems.resolveAction(
                .projectSettings,
                origin: threadOrigin,
                current: threadOrigin,
                hasTerminal: true,
                hasFolder: true,
                hasScreen: true,
                isOnline: true,
                projectExists: true
            )
        )
    }

    func testOfflineProjectStillOffersProjectSettingsWhileOmittingScreen() {
        let items = PhoneToolsMenuItems.topBarItems(
            hasTerminal: false,
            hasScreen: true,
            isOnline: false,
            hasProjectSettings: true
        )
        XCTAssertEqual(items, [.projectSettings])
    }
}
