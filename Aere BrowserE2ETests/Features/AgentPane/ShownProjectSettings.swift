@testable import Aere_Browser
import AppKit
import XCTest

/// What a project's settings show now. (Each card that is opened from them is followed by new ones, so this looks again each time.)
@MainActor
struct ShownProjectSettings {
    let controller: BrowserWindowController
    var card: ProjectSettingsCard? { controller.projectSettingsCard }
    var isShown: Bool { card != nil }

    var pluginRows: [ProjectPluginRowView] { card?.pluginRows ?? [] }
    var toolRows: [ProjectToolRowView] { card?.toolRows ?? [] }
    var skillRows: [ProjectSkillRowView] { card?.skillRows ?? [] }
    var folderRows: [ProjectFolderRowView] { card?.folderRows ?? [] }
    var allowedRows: [ProjectAllowedRowView] { card?.allowedRows ?? [] }
    var memoryRows: [ProjectMemoryRowView] { card?.memoryRows ?? [] }
    var sharedRows: [ProjectSharedToolRowView] { card?.sharedTools.rows ?? [] }
    var tidyLine: String? { card?.tidyLine }
}

extension BrowserE2ETestCase {
    /// Opens the settings of the open project at a page, in a window wide enough for the panel beside the chat.
    @discardableResult
    func showProjectSettings(_ controller: BrowserWindowController, _ window: NSWindow, at section: ProjectSettingsCard.Section) -> ShownProjectSettings {
        controller.refreshProjectDesk()
        if let card = controller.projectSettingsCard { card.select(section) } else { controller.showProjectSettings(at: .init(section: section)) }
        window.layoutIfNeeded()
        XCTAssertEqual(controller.projectSettingsCard?.section, section)
        return ShownProjectSettings(controller: controller)
    }
}
