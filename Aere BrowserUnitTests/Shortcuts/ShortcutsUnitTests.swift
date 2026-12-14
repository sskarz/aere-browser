@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The default shortcuts never share a key or take one macOS keeps. From `ShortcutsE2ETests`, whose tests
/// with real key presses stay in the E2E tier.
@MainActor
final class ShortcutsUnitTests: AereUnitTestCase {
    /// (Beta 26) No two shortcuts share a default key, and no default is a key macOS keeps for itself: a new
    /// shortcut (⌘J "Show Tabs or Agents", #75) can't quietly take another's key.
    func testDefaultShortcutsNeverShareAKeyOrUseAReservedOne() {
        var owners: [KeyCombo: [String]] = [:]
        for shortcut in BrowserShortcut.all {
            for combo in shortcut.defaultCombos {
                owners[combo, default: []].append(shortcut.title)
                XCTAssertNil(ShortcutBindings.reserved[combo], "\(shortcut.title): \(combo.display) is kept by macOS")
                XCTAssertTrue(combo.hasRequiredModifier, "\(shortcut.title): \(combo.display) needs ⌘ or ⌃")
            }
        }
        for (combo, titles) in owners where titles.count > 1 {
            XCTFail("\(combo.display) is the default for \(titles.joined(separator: " and "))")
        }
    }
}
