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

    // MARK: Undo (Managing things)

    func testRemovingAndResettingAShortcutCanBeUndone() throws {
        let suite = "aere.unit.shortcuts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bindings = ShortcutBindings(defaults: defaults)
        let shortcuts = BrowserShortcut.all.filter { $0.defaultCombos.count == 1 }
        let one = shortcuts[0], two = shortcuts[1]
        let keys = one.defaultCombos

        let removed = try XCTUnwrap(bindings.recordingChange { bindings.unbind(one) })
        XCTAssertTrue(bindings.undo(removed))
        XCTAssertEqual(bindings.combos(for: one), keys)
        XCTAssertFalse(bindings.isCustomised(one), "as if nothing had happened")
        XCTAssertNil(bindings.recordingChange { bindings.reset(one) }, "Nothing to reset, nothing to undo")

        // Its keys went to another shortcut meanwhile: they stay there.
        let again = try XCTUnwrap(bindings.recordingChange { bindings.unbind(one) })
        XCTAssertNil(bindings.bind(keys[0], to: two))
        XCTAssertFalse(bindings.undo(again))
        XCTAssertEqual(bindings.shortcut(for: keys[0]), two)

        let all = try XCTUnwrap(bindings.recordingChange { bindings.resetAll() })
        XCTAssertEqual(bindings.combos(for: one), keys)
        XCTAssertTrue(bindings.undo(all))
        XCTAssertEqual(bindings.combos(for: one), [])
        XCTAssertEqual(bindings.combos(for: two), keys)
        XCTAssertFalse(bindings.undo(all), "Once")
    }
}
