@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (#1408) The owner: "the icons for spaces should also have the color filled into the icon (so if a space was red
/// color themed, then the icon should also be filled in with the same exact color or gradient)". User story: a red
/// Space with the house symbol shows a red house in the sidebar's dots and the Command Bar; a two-colour Space shows
/// both colours in its icon; recolouring the Space recolours the icon; an emoji keeps its own colours.
extension SpaceIconsE2ETests {
    /// Pixels of `view` whose hue is within 0.06 of `hue` and that are clearly coloured.
    private func count(hue: CGFloat, within tolerance: CGFloat = 0.06, in view: NSView) throws -> Int {
        view.layoutSubtreeIfNeeded()
        view.display()
        let rep = try XCTUnwrap(driver.captureBitmap(for: view))
        var hits = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = driver.srgbColor(in: rep, x: x, y: y) else { continue }
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                let distance = min(abs(h - hue), 1 - abs(h - hue))
                if a > 0.5, s > 0.35, b > 0.35, distance < tolerance { hits += 1 }
            }
        }
        return hits
    }

    func testASymbolIconIsFilledWithItsSpacesColourOrGradient() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = try workspace.createSpace(name: "Red", theme: .paper)
        XCTAssertTrue(workspace.updateSpaceIcon(space.id, icon: SpaceIcon.symbolValue("house")))
        let red = SpaceColor(stops: [.init(hue: 0.0, saturation: 0.85)])
        workspace.updateSpaceColor(space.id, theme: .paper, color: red)
        browser.rootView.layoutSubtreeIfNeeded()
        var dot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Red", in: window))
        XCTAssertGreaterThan(try count(hue: 0.0, in: dot), 8, "The house is filled red")
        saveSnapshot(of: dot, "space-icon-fill-red")

        // Two colours: red and blue both show inside the icon.
        let gradient = SpaceColor(stops: [.init(hue: 0.0, saturation: 0.85), .init(hue: 0.62, saturation: 0.85)])
        workspace.updateSpaceColor(space.id, theme: .paper, color: gradient)
        browser.rootView.layoutSubtreeIfNeeded()
        dot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Red", in: window))
        saveSnapshot(of: dot, "space-icon-fill-gradient")
        // Red → blue runs through magenta and violet: count everything coloured, then each end.
        let coloured = try count(hue: 0.5, within: 0.5, in: dot)
        let reds = try count(hue: 0.97, within: 0.08, in: dot), blues = try count(hue: 0.68, within: 0.08, in: dot)
        XCTAssertGreaterThan(coloured, 8, "The gradient fills the icon")
        XCTAssertGreaterThan(reds, 0, "The first colour shows (red end \(reds))")
        XCTAssertGreaterThan(blues, 0, "The second colour shows (blue end \(blues))")

        // Recoloured green: no red left, green instead.
        workspace.updateSpaceColor(space.id, theme: .paper, color: SpaceColor(stops: [.init(hue: 0.33, saturation: 0.8)]))
        browser.rootView.layoutSubtreeIfNeeded()
        dot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Red", in: window))
        XCTAssertGreaterThan(try count(hue: 0.33, in: dot), 8, "Recolouring the Space recolours the icon")
        XCTAssertEqual(try count(hue: 0.0, in: dot), 0)

        // The Command Bar's "Switch to Space" row uses the same fill.
        browser.showCommandBar(.newTab)
        try typeInCommandBar("Red")
        let panel = try XCTUnwrap(commandBarPanel())
        var row: CommandBarRowView?
        _ = await waitUntil(timeout: 5) {
            row = (0..<8).compactMap { self.driver.findView(identifier: "aere.commandBarResult.\($0)", in: panel) as? CommandBarRowView }
                .first { $0.suggestion?.kind == .space && $0.suggestion?.title == "Red" }
            return row != nil
        }
        let found = try XCTUnwrap(row, "Switch to Space row")
        XCTAssertEqual(found.spaceLook?.color, workspace.space(space.id)?.color, "The row knows the Space's colour")
        browser.commandBar.dismiss()

        // An emoji keeps its own colours (no fill drawn over it).
        XCTAssertTrue(workspace.updateSpaceIcon(space.id, icon: "🌱"))
        workspace.updateSpaceColor(space.id, theme: .paper, color: red)
        browser.rootView.layoutSubtreeIfNeeded()
        dot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Red", in: window))
        XCTAssertEqual(try count(hue: 0.0, in: dot), 0, "The seedling isn't painted red")
    }
}
