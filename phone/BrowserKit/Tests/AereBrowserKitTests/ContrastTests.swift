import Foundation
import Testing
@testable import AereBrowserKit

/// Every word can be read on what is behind it, light and dark: 4.5 to 1, as WCAG asks. The colors are the app's own (phone/Shared/Colors.xcassets).
struct ContrastTests {
    private static func color(_ name: String, dark: Bool) throws -> SpaceRGB {
        struct Set: Decodable {
            struct One: Decodable {
                struct Color: Decodable { let components: [String: String] }
                struct Appearance: Decodable { let value: String }
                let color: Color
                let appearances: [Appearance]?
            }
            let colors: [One]
        }
        let phone = (0..<4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let all = try JSONDecoder().decode(Set.self, from: Data(contentsOf: phone.appending(path: "Shared/Colors.xcassets/\(name).colorset/Contents.json"))).colors
        let one = try #require(all.first { ($0.appearances?.contains { $0.value == "dark" } ?? false) == dark })
        func part(_ name: String) throws -> Double {
            let text = try #require(one.color.components[name])
            return Double(try #require(UInt8(text.dropFirst(2), radix: 16))) / 255
        }
        return SpaceRGB(r: try part("red"), g: try part("green"), b: try part("blue"))
    }

    @Test(arguments: [false, true]) func wordsOnPaper(dark: Bool) throws {
        for ground in ["Paper", "Card"] {
            for ink in ["Ink", "InkSoft", "Signal"] {
                let contrast = try Self.color(ink, dark: dark).contrast(with: Self.color(ground, dark: dark))
                #expect(contrast >= 4.5, "\(ink) on \(ground), dark \(dark): \(contrast)")
            }
        }
    }

    /// The icons in Settings, cut out of their stamps.
    @Test(arguments: [false, true]) func paperOnStamps(dark: Bool) throws {
        for stamp in ["Ink", "Web", "Moss"] {
            let contrast = try Self.color("Card", dark: dark).contrast(with: Self.color(stamp, dark: dark))
            #expect(contrast >= 4.5, "Card on \(stamp), dark \(dark): \(contrast)")
        }
    }

    /// Over a page the bar has the Space's color, an ink edge and a thin line of card around that. On any page one of the two is seen: 3 to 1, as WCAG asks of what is pressed.
    @Test(arguments: [false, true]) func theEdgeOfTheAddressOnAnyPage(dark: Bool) throws {
        let ink = try Self.color("Ink", dark: dark), card = try Self.color("Card", dark: dark)
        for step in 0...20 {
            let page = SpaceRGB(r: Double(step) / 20, g: Double(step) / 20, b: Double(step) / 20), best = max(ink.contrast(with: page), card.contrast(with: page))
            #expect(best >= 3, "grey \(step), dark \(dark): \(best)")
        }
    }

    /// Only a Space nobody gave a color is the phone's own paper: there the address is black on a light page and white on a dark one.
    @Test func plainSpaces() {
        #expect(PhoneLook(theme: "paper", color: nil, icon: nil).isPlain)
        #expect(!PhoneLook(theme: PhoneSpace.privateTheme, color: nil, icon: nil).isPlain)
        for paint in PhoneSpaceColor.allCases { #expect(!paint.look.isPlain) }
    }

    /// A Space can have any color. (`softOnSpace` in BrowserRoot.swift. Grey and red are too weak there: red stands on a card.)
    @Test(arguments: [false, true]) func wordsOnEverySpace(dark: Bool) throws {
        let stops = stride(from: 0.0, to: 360, by: 15).flatMap { hue in [0.25, 0.6, 1].map { SpaceColor.Stop(hue: hue, saturation: $0) } }
        for strength in [1, 0.8] {
            let ink = try Self.color("Ink", dark: dark)
            var worst = (contrast: 99.0, name: "")
            for stop in stops {
                for tone in SpaceColor(stops: [stop], intensity: 1).tints(dark: dark) {
                    let contrast = tone.mixed(with: ink, strength).contrast(with: tone)
                    if contrast < worst.contrast { worst = (contrast, "\(stop)") }
                }
            }
            #expect(worst.contrast >= 4.5, "\(strength), dark \(dark): \(worst)")
        }
    }
}
