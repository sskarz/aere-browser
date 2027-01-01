@testable import Aere_Browser
import AppKit
import XCTest

/// Unit tests for the `a20` v3 Option A Spaces overhaul:
/// - 48 cohesive hand-drawn ink icons across 3 paged rows + strict SVG path/arc validation + legacy SF Symbol aliases
/// - Real `BrowserWindowController.buildSpaceItemMenu` (3 items, final-Space delete guard, incognito nil)
/// - Unified `SpaceEditorCard` (Live Tinted Studio Card, embedded Scribble colour picker, no static theme pills,
///   paged 48-icon grid, inline `+ New` profile creation wired to real `Workspace.createProfile`)
final class SpaceEditorAndMenuUnitTests: WindowTabsTestCase {
    // MARK: - 48-Icon Catalog, Strict SVG Arc Validation & Backwards Compatibility

    @MainActor
    func testFortyEightIconCatalogPagingAndLegacyAliases() {
        XCTAssertEqual(SpaceIcon.symbols.count, 47, "47 hand-drawn ink symbols")
        XCTAssertEqual(SpaceIcon.gridItems.count, 48, "Dot + 47 symbols = 48 grid items")
        XCTAssertEqual(SpaceIcon.gridItems.first, SpaceIcon.dotToken)
        XCTAssertEqual(SpaceIcon.pageCount, 3, "3 pages of 16")
        XCTAssertTrue(SpaceIcon.pages.allSatisfy { $0.count == 16 })
        XCTAssertEqual(Set(SpaceIcon.gridItems).count, 48, "No duplicate icon IDs")

        // Every symbol has valid SVG path data (no zero-length arcs, no clamped arcs), a label, and a non-empty CGPath.
        for name in SpaceIcon.symbols {
            let data = SpaceIcon.inkPath(for: name)
            XCTAssertNotNil(data, "Missing SVG path for \(name)")
            if let data { assertValidSVGPath(data, name: name) }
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

    // MARK: - Consolidated 3-Item Space Menu (Real Menu Factory)

    @MainActor
    func testConsolidatedSpaceMenuIsStrictlyThreeItemsAndGuardsFinalSpaceAndIncognito() throws {
        var didEdit = false, didShare = false, didDelete = false
        let multi = BrowserWindowController.buildSpaceItemMenu(
            visibleSpaceCount: 2,
            isIncognito: false,
            onEdit: { didEdit = true },
            onShare: { didShare = true },
            onDelete: { didDelete = true }
        )
        let menu = try XCTUnwrap(multi)
        XCTAssertNil(menu.rename, "Rename Space is consolidated into Edit Space…")
        XCTAssertNil(menu.close)
        XCTAssertEqual(menu.own.count, 2)
        XCTAssertEqual(menu.delete.count, 1)
        let built = try XCTUnwrap(menu.build())
        let ids = built.items.filter { !$0.isSeparatorItem }.compactMap { $0.identifier?.rawValue }
        XCTAssertEqual(ids, ["aere.menu.editSpace", "aere.menu.shareSpace", "aere.menu.deleteSpace"])
        XCTAssertTrue(built.items.contains { $0.isSeparatorItem }, "Delete Space is separated")
        if case .action(let edit) = menu.own[0] { edit.handler() }
        if case .action(let share) = menu.own[1] { share.handler() }
        menu.delete[0].handler()
        XCTAssertTrue(didEdit && didShare && didDelete)

        // Final Space guard: Delete Space is omitted.
        let single = try XCTUnwrap(BrowserWindowController.buildSpaceItemMenu(
            visibleSpaceCount: 1,
            isIncognito: false,
            onEdit: {},
            onShare: {},
            onDelete: {}
        ))
        let singleIDs = try XCTUnwrap(single.build()).items.filter { !$0.isSeparatorItem }.compactMap { $0.identifier?.rawValue }
        XCTAssertEqual(singleIDs, ["aere.menu.editSpace", "aere.menu.shareSpace"])
        XCTAssertTrue(single.delete.isEmpty)

        // Private window: no Space menu.
        XCTAssertNil(BrowserWindowController.buildSpaceItemMenu(
            visibleSpaceCount: 2,
            isIncognito: true,
            onEdit: {},
            onShare: {},
            onDelete: {}
        ))
    }

    // MARK: - Unified SpaceEditorCard (Option A) with Real Workspace Profile Creation

    @MainActor
    func testSpaceEditorCardUsesOptionAControlsAndRealWorkspaceProfileCreation() throws {
        let initialSpace = workspace.spaces[0]
        let initialProfiles = workspace.visibleProfiles.map { (id: $0.id, name: $0.name) }
        var previewedColors: [SpaceColor?] = []

        let card = SpaceEditorCard(
            title: "Edit Space",
            name: "Design Lab",
            theme: initialSpace.theme,
            color: SpaceColor.presetPages[0][7].color,
            icon: SpaceIcon.symbolValue("music.note"),
            profileID: initialSpace.profileID,
            profiles: initialProfiles,
            canDelete: true
        )
        card.onPreviewColor = { _, color, _ in previewedColors.append(color) }
        card.onCreateProfile = { [weak workspace] raw in
            guard let workspace else { throw WorkspaceError.notFound }
            let profile = try workspace.createProfile(name: raw)
            return (id: profile.id, name: profile.name)
        }

        // No static theme text pills (Paper / Ink / Red / Blue / Moss / Custom).
        for legacyTheme in ["paper", "ink", "red", "blue", "green", "custom"] {
            XCTAssertNil(findView(identifier: "aere.spaceThemeOption.\(legacyTheme)", in: card),
                         "Option A must not show static theme pill \(legacyTheme)")
        }

        // Key Option A studio card controls exist.
        XCTAssertNotNil(findView(identifier: "aere.spaceHeroPreview", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceHeroIconButton", in: card))
        XCTAssertEqual(card.nameField.stringValue, "Design Lab")
        XCTAssertNotNil(findView(identifier: "aere.spaceColorPad", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceColorEyedropper", in: card))
        XCTAssertNotNil(findView(identifier: "aere.spaceColorHex", in: card))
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

        // Inline `+ New` profile creation wired to real Workspace persistence and validation.
        card.profileBar.setCreating(true)
        XCTAssertTrue(card.profileBar.isCreating)
        card.profileBar.onAddProfile?(initialProfiles[0].name)
        XCTAssertFalse(card.errorLabel.isHidden, "Duplicate profile refused by Workspace")
        XCTAssertTrue(card.profileBar.isCreating)

        card.profileBar.onAddProfile?("Studio")
        let studio = try XCTUnwrap(workspace.profile(named: "Studio"))
        XCTAssertEqual(card.profileID, studio.id)
        XCTAssertFalse(card.profileBar.isCreating, "Successful creation closes inline bar")
        XCTAssertTrue(card.errorLabel.isHidden)
        XCTAssertEqual(findView(identifier: "aere.spaceProfileOption.Studio", in: card)?.accessibilityValue() as? String, "selected")

        try workspace.updateSpace(initialSpace.id, name: "Design Lab", theme: initialSpace.theme, profileID: studio.id)
        XCTAssertEqual(workspace.space(initialSpace.id)?.profileID, studio.id)

        // Colour preset updates live preview callback.
        card.colorControls.applyColor(SpaceRGB(hex: 0x3A7BD5))
        XCTAssertEqual(previewedColors.count, 1)
        XCTAssertNotNil(previewedColors.first ?? nil)
    }

    // MARK: - Command Bar Aliases

    func testCommandBarKeepsEditSpaceAndColourAliases() {
        XCTAssertEqual(AppCommand.editSpace.title, "Edit Space")
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("edit space"))
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("rename space"))
        XCTAssertTrue(AppCommand.editSpace.keywords.contains("space icon"))
        XCTAssertEqual(AppCommand.spaceColor.title, "Edit Space Colour")
        XCTAssertTrue(AppCommand.spaceColor.keywords.contains("space colour"))
        XCTAssertTrue(AppCommand.spaceColor.keywords.contains("space color"))
    }

    // MARK: - Helpers

    private func assertValidSVGPath(_ data: String, name: String) {
        var at = CGPoint.zero, start = CGPoint.zero, command: Character = "M", numbers: [Double] = []
        var token = ""
        func step() {
            switch command {
            case "M" where numbers.count == 2:
                at = CGPoint(x: numbers[0], y: numbers[1]); start = at; command = "L"
            case "L" where numbers.count == 2:
                at = CGPoint(x: numbers[0], y: numbers[1])
            case "H" where numbers.count == 1:
                at.x = numbers[0]
            case "V" where numbers.count == 1:
                at.y = numbers[0]
            case "C" where numbers.count == 6:
                at = CGPoint(x: numbers[4], y: numbers[5])
            case "A" where numbers.count == 7:
                let rx = numbers[0], ry = numbers[1]
                let end = CGPoint(x: numbers[5], y: numbers[6])
                let half = hypot(Double(end.x - at.x), Double(end.y - at.y)) / 2
                XCTAssertEqual(rx, ry, accuracy: 0.001, "Icon \(name) uses elliptical arc")
                XCTAssertGreaterThan(half, 0.001, "Icon \(name) has zero-length arc")
                XCTAssertGreaterThanOrEqual(rx, half - 0.001, "Icon \(name) has clamped arc r=\(rx) < half=\(half)")
                at = end
            default:
                return
            }
            numbers.removeAll(keepingCapacity: true)
        }
        func flush() {
            if let value = Double(token) { numbers.append(value); step() }
            token.removeAll(keepingCapacity: true)
        }
        for ch in data {
            switch ch {
            case "0"..."9": token.append(ch)
            case ".": if token.contains(".") { flush() }; token.append(ch)
            case "-": if !token.isEmpty { flush() }; token.append(ch)
            case " ", ",", "\n", "\t": flush()
            case "Z", "z": flush(); at = start
            default: flush(); command = ch; numbers.removeAll(keepingCapacity: true)
            }
        }
        flush()
        XCTAssertTrue(numbers.isEmpty, "Icon \(name) has trailing unparsed numbers: \(numbers)")
    }

    private func findView(identifier: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == identifier || root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let found = findView(identifier: identifier, in: child) { return found }
        }
        return nil
    }
}
