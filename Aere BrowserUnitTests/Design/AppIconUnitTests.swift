import Foundation
import XCTest

/// The Mac's icon files (`tools/make-aere-browser-icon.sh`): dark needs its own paper, its own mark and no dots. That
/// the build carries the dark mark is checked in the app (`DesignSystemE2ETests`).
final class AppIconUnitTests: XCTestCase {
    private struct Icon: Decodable {
        struct Look<Value: Decodable>: Decodable {
            var appearance: String?
            var value: Value
        }
        struct Fill: Decodable {
            var solid: String?
            var gradient: [String]?
            enum CodingKeys: String, CodingKey { case solid, gradient = "linear-gradient" }
        }
        struct Layer: Decodable {
            var name: String
            var images: [Look<String>]?
            var opacities: [Look<Double>]?
            enum CodingKeys: String, CodingKey {
                case name, images = "image-name-specializations", opacities = "opacity-specializations"
            }
        }
        struct Group: Decodable { var layers: [Layer] }
        var fills: [Look<Fill>]
        var groups: [Group]
        enum CodingKeys: String, CodingKey { case fills = "fill-specializations", groups }
    }

    func testBothMacIconsHaveADarkLook() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["AppIcon", "AppIconDev"] {
            let folder = root.appendingPathComponent("Aere Browser/\(name).icon")
            let icon = try JSONDecoder().decode(Icon.self, from: Data(contentsOf: folder.appendingPathComponent("icon.json")))
            XCTAssertEqual(icon.fills.first { $0.appearance == "dark" }?.value.gradient?.count, 2, "\(name): dark paper")

            let layers = icon.groups.flatMap(\.layers)
            let mark = try XCTUnwrap(layers.first { $0.name == "mark" }?.images, name)
            XCTAssertEqual(mark.first { $0.appearance == "dark" }?.value, "mark-dark.png", name)
            for image in mark {
                let file = folder.appendingPathComponent("Assets/\(image.value)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(name): \(image.value)")
            }
            let dots = try XCTUnwrap(layers.first { $0.name == "dots" }?.opacities, name)
            XCTAssertEqual(dots.first { $0.appearance == "dark" }?.value, 0, "\(name): no dots in the dark")
        }
    }
}
