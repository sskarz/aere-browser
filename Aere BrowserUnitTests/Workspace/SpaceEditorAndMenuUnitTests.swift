@testable import Aere_Browser
import AppKit
import XCTest

/// Unit tests for the `a20` v3 Option A Spaces overhaul:
/// - 48 cohesive hand-drawn ink icons across 3 paged rows + backwards compatibility for legacy SF Symbol names
/// - Consolidated 3-item Space right-click menu (`Edit Space…`, `Share Space…`, `Delete Space…`)
/// - Unified `SpaceEditorCard` (Live Tinted Studio Card, embedded Scribble colour picker with no static theme pills,
///   paged 48-icon grid, inline `+ New` profile creation, live preview callback)
final class SpaceEditorAndMenuUnitTests: XCTestCase {
    // MARK: - 48-Icon Catalog & Backwards Compatibility

    @MainActor
    func testFortyEightIconCatalogPagingAndLegacyAliases() {
        XCTAssertEqual(SpaceIcon.symbols.count, 47, "47 hand-drawn ink symbols")
        XCTAssertEqual(SpaceIcon.gridItems.count, 48, "Dot + 47 symbols = 48 grid items")
        XCTAssertEqual(SpaceIcon.gridItems.first, SpaceIcon.dotToken)
        XCTAssertEqual(SpaceIcon.pageCount, 3, "3 pages of 16")
        XCTAssertTrue(SpaceIcon.pages.allSatisfy { $0.count == 16 })
        XCTAssertEqual(Set(SpaceIcon.gridItems).count, 48, "No duplicate icon IDs")

        // Every symbol has SVG path data, a non-empty display name, a valid CGPath, and clean round-trip.
        for name in SpaceIcon.symbols {
            XCTAssertNotNil(SpaceIcon.inkPath(for: name), "Missing SVG path for \(name)")
            let cg = SpaceIcon.cgPath(for: name)
            XCTAssertNotNil(cg, "Missing CGPath for \(name)")
            XCTAssertFalse(cg?.isEmpty ?? true, "Empty CGPath for \(name)")
            XCTAssertFalse(SpaceIcon.displayName(for: name).isEmpty, "Missing label for \(name)")
            XCTAssertEqual(SpaceIcon.clean(SpaceIcon.symbolValue(name)), SpaceIcon.symbolValue(name))
            let page = SpaceIcon.page(containing: name)
            XCTAssertTrue((0..<SpaceIcon.pageCount).contains(page))
            XCTAssertTrue(SpaceIcon.pages[page].contains(name))
        }

        // Backwards compatibility for all 5 renamed legacy SF Symbols.
        let expectedLegacy: [(String, String)] = [
            ("hammer", "wrench"),
            ("gamecontroller", "gamepad"),
            ("music.note", "music"),
            ("cart", "bag"),
            ("graduationcap", "gradcap"),
        ]
        for (old, canonical) in expectedLegacy {
            let stored = SpaceIcon.symbolValue(old)
            XCTAssertEqual(SpaceIcon.clean(stored), stored, "Legacy \(old) stays valid when cleaned")
            XCTAssertEqual(SpaceIcon.symbolName(of: stored), old)
            XCTAssertEqual(SpaceIcon.inkID(for: old), canonical)
            XCTAssertEqual(SpaceIcon.inkPath(for: old), SpaceIcon.inkPath(for: canonical))
            XCTAssertEqual(SpaceIcon.page(containing: old), SpaceIcon.page(containing: canonical))
            XCTAssertNotNil(SpaceIcon.cgPath(for: old))
        }

        // Invalid values rejected, valid emojis accepted.
        XCTAssertEqual(SpaceIcon.clean("🌱"), "🌱")
        XCTAssertEqual(SpaceIcon.clean("  \u{202E}🚀  "), "🚀")
        XCTAssertNil(SpaceIcon.clean("sf:doesnotexist"))
        XCTAssertNil(SpaceIcon.clean("hello"))
        XCTAssertNil(SpaceIcon.clean("😀😀"))
    }

    // MARK: - Unified SpaceEditorCard (Option A)

    @MainActor
    func testSpaceEditorCardUsesOptionAControlsWithoutStaticThemePills() throws {
        let personalID = UUID()
        let workID = UUID()
        var createdName: String?
        var previewedColors: [SpaceColor?] = []

        let card = SpaceEditorCard(
            title: "Edit Space",
            name: "Design Lab",
            theme: .paper,
            color: SpaceColor.presetPages[0][7].color,
            icon: SpaceIcon.symbolValue("music.note"), // legacy name should select canonical `music` on page 2!
            profileID: personalID,
            profiles: [(personalID, "Personal"), (workID, "Work")],
            canDelete: true
        )
        card.onPreviewColor = { _, color, _ in previewedColors.append(color) }
        card.onCreateProfile = { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw WorkspaceError.emptyName }
            guard trimmed.caseInsensitiveCompare("Personal") != .orderedSame else {
                throw WorkspaceError.duplicateName(trimmed)
            }
            createdName = trimmed
            return (id: UUID(), name: trimmed)
        }

        // No static theme text pills (Paper / Ink / Red / Blue / Moss).
        for legacyTheme in ["paper", "ink", "red", "blue", "green", "custom"] {
            XCTAssertNil(findView(identifier: "aere.spaceThemeOption.\(legacyTheme)", in: card),
                         "Option A must not show static theme pill \(legacyTheme)")
        }

        // Key Option A studio card controls exist.
        XCTAssertNotNil(findView(identifier: "aere.spaceHeroPreview", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceHeroIconButton", in: card))
        XCTAssertEqual(card.nameField.stringValue, "Design Lab")
        XCTAssertNotNil(findView(identifier: "aere.spaceColorPad", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceColorIntensity", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceColorGrain", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceIconEmojiField", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceProfileNewButton", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceDeleteButton", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceCancelButton", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceSaveButton", in: card))

        // Legacy `sf:music.note` opens on page 2 (`music` is on page 2 / index 1).
        XCTAssertEqual(card.iconGrid.page, 1)
        XCTAssertEqual(findView(identifier: "aere.spaceIcon.sf.music", in: card)?.accessibilityValue() as? String, "selected")
        card.iconGrid.showPage(0)
        XCTAssertEqual(card.iconGrid.buttons.count, 16)
        XCTAssertEqual(card.iconGrid.buttons.first?.accessibilityIdentifier(), "aere.spaceIconClear")
        card.iconGrid.showPage(2)
        XCTAssertEqual(card.iconGrid.buttons.count, 16)
        XCTAssertNotNil(findView(identifier: "aere.spaceIcon.sf.paperplane", in: card))

        // Inline `+ New` profile creation flow.
        XCTAssertFalse(card.profileBar.isCreating)
        card.profileBar.setCreating(true)
        XCTAssertTrue(card.profileBar.isCreating)
        card.profileBar.onAddProfile?("Personal")
        XCTAssertFalse(card.errorLabel.isHidden, "Duplicate profile shows inline error")
        XCTAssertTrue(card.profileBar.isCreating)

        card.profileBar.onAddProfile?("Studio")
        XCTAssertEqual(createdName, "Studio")
        XCTAssertFalse(card.profileBar.isCreating, "Successful creation closes inline bar")
        XCTAssertTrue(card.errorLabel.isHidden)
        XCTAssertEqual(findView(identifier: "aere.spaceProfileOption.Studio", in: card)?.accessibilityValue() as? String, "selected")

        // Colour preset updates live preview callback.
        card.colorControls.applyColor(SpaceRGB(hex: 0x3A7BD5))
        XCTAssertEqual(previewedColors.count, 1)
        XCTAssertNotNil(previewedColors.first ?? nil)
    }

    // MARK: - Consolidated 3-Item Menu & Command Bar Routing

    func testCommandBarKeepsEditSpaceAndColourAliases() {
        XCTAssertEqual(AppCommand.editSpace.title, "Edit Space")
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("edit space"))
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("rename space"))
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("space icon"))
        XCTAssertEqual(AppCommand.spaceColor.title, "Edit Space Colour")
        XCTAssertTrue(AppCommand.spaceColor.keywords.contains("space colour"))
        XCTAssertTrue(AppCommand.spaceColor.keywords.contains("space color"))
    }

    private func findView(identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier || root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let found = findView(identifier: identifier, in: child) { return found }
        }
        return nil
    }
}
