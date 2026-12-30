@testable import Aere_Browser
import AppKit
import XCTest

/// (Basics, 2026-12-29) Bug class: something every browser does that Aere's window, menus or downloads quietly don't.
/// The keys and clicks on a real page are in `BrowserShellE2ETests+Basics`.
@MainActor
final class BrowserBasicsUnitTests: AereUnitTestCase {
    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    func testCommandArrowsAndTheMousesSideButtonsGoBackAndForward() throws {
        // (Arrow keys carry these two flags of their own.)
        XCTAssertEqual(BrowserWindow.historyStep(for: try key(123, [.command, .function, .numericPad])), .back)
        XCTAssertEqual(BrowserWindow.historyStep(for: try key(124, [.command, .function, .numericPad])), .forward)
        for flags: NSEvent.ModifierFlags in [[], [.command, .shift], [.command, .option], .control] {
            XCTAssertNil(BrowserWindow.historyStep(for: try key(123, flags)), "\(flags.rawValue)")
        }
        XCTAssertNil(BrowserWindow.historyStep(for: try key(126, .command)), "⌘↑ stays the page's: to its top")
        XCTAssertEqual((0...5).map { BrowserWindow.historyStep(forButton: $0) }, [nil, nil, nil, .back, .forward, nil])
    }

    func testFamiliarTabKeysWorkUntilThePersonChangesSomething() throws {
        let suite = "aere.unit.basics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bindings = ShortcutBindings(defaults: defaults)
        func press(_ combo: KeyCombo) throws -> BrowserShortcut? {
            let codes: [String: UInt16] = ["left": 123, "right": 124, "[": 33, "]": 30]
            let text = ["left": "\u{F702}", "right": "\u{F703}"][combo.key] ?? combo.key
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: combo.modifiers.eventFlags,
                                                       timestamp: 0, windowNumber: 0, context: nil, characters: text,
                                                       charactersIgnoringModifiers: text, isARepeat: false,
                                                       keyCode: try XCTUnwrap(codes[combo.key])))
            XCTAssertEqual(KeyCombo(event: event), combo)
            return bindings.shortcut(for: event)
        }
        for (combo, shortcut) in BrowserShortcut.familiarKeys {
            XCTAssertEqual(try press(combo), shortcut, combo.display)
            XCTAssertNil(ShortcutBindings.reserved[combo], combo.display)
            XCTAssertFalse(BrowserShortcut.all.contains { $0.defaultCombos.contains(combo) }, "\(combo.display) is another's default")
        }
        // Another shortcut may have one of them, without a question.
        let right = KeyCombo("right", [.command, .option])
        XCTAssertNil(bindings.bind(right, to: .reader))
        XCTAssertEqual(try press(right), .reader)
        XCTAssertEqual(try press(KeyCombo("]", [.command, .shift])), .nextTab)
        // Next Tab without a key has none.
        bindings.unbind(.nextTab)
        XCTAssertNil(try press(KeyCombo("]", [.command, .shift])))
        XCTAssertEqual(try press(KeyCombo("[", [.command, .shift])), .previousTab)
    }

    func testMisspelledWordsAreMarkedUnlessThePersonTurnedItOff() throws {
        let name = "WebContinuousSpellCheckingEnabled", suite = "aere.unit.spelling.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WebKitTabEngine.registerPageDefaults(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: name))
        XCTAssertNil(defaults.persistentDomain(forName: suite)?[name], "Nothing is written")
        defaults.set(false, forKey: name)
        WebKitTabEngine.registerPageDefaults(in: defaults)
        XCTAssertFalse(defaults.bool(forKey: name))
    }

    func testASelectionBecomesOneLineToSearchFor() {
        XCTAssertEqual(WebKitTab.searchText("  red\n\tpanda  \u{A0}facts "), "red panda facts")
        XCTAssertNil(WebKitTab.searchText(" \n "))
        XCTAssertNil(WebKitTab.searchText(nil))
        XCTAssertEqual(WebKitTab.searchText(String(repeating: "a", count: 50_000))?.count, WebKitTab.maxSearchLength)
    }

    func testOnlyFilesAPageCanShowAreOpened() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("basics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return url
        }
        for name in ["a.html", "b.PDF", "c.png", "d.txt"] { XCTAssertTrue(LocalFiles.canShow(try file(name)), name) }
        for name in ["a.zip", "b.app", "c", "d.docx"] { XCTAssertFalse(LocalFiles.canShow(try file(name)), name) }
        XCTAssertFalse(LocalFiles.canShow(folder.appendingPathComponent("missing.pdf")))
        let site = folder.appendingPathComponent("site.html", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        XCTAssertFalse(LocalFiles.canShow(site), "a folder")
        XCTAssertFalse(LocalFiles.canShow(try XCTUnwrap(URL(string: "https://a.example/a.pdf"))))
        XCTAssertTrue(LocalFiles.extensions.isSuperset(of: AereAppController.openableLocalFileExtensions))
    }
}
