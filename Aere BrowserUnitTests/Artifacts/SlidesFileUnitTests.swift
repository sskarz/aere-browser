//
//  SlidesFileUnitTests.swift
//  Aere BrowserUnitTests
//
//  Slides as a PowerPoint file: a ZIP that says of itself what it holds, XML that can be read whatever the words are, and the words where they
//  were. Runs on Linux too (phone/Kit), where tools/canvas/powerpoint.mjs makes slides for `testMakesAFile`.
//

@testable import AereAgentKit
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import XCTest

final class SlidesFileUnitTests: XCTestCase {
    /// The files in a ZIP, by its list at the end.
    static func files(_ zip: Data) throws -> [String: Data] {
        func number(_ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(zip[at + $1]) << (8 * $1) } }
        let end = zip.count - 22
        XCTAssertEqual(number(end, 4), 0x0605_4B50)
        var at = number(end + 16, 4), found: [String: Data] = [:]
        for _ in 0..<number(end + 10, 2) {
            XCTAssertEqual(number(at, 4), 0x0201_4B50)
            let (way, sum, small, size) = (number(at + 10, 2), number(at + 16, 4), number(at + 20, 4), number(at + 24, 4))
            let (name, start) = (number(at + 28, 2), number(at + 42, 4))
            let body = start + 30 + number(start + 26, 2)
            XCTAssertEqual(number(start, 4), 0x0403_4B50)
            var data = Data(zip[body..<body + small])
            let title = String(decoding: zip[at + 46..<at + 46 + name], as: UTF8.self)
            #if canImport(Darwin)
            // (Quick Look shows the first slide's picture on every slide where the XML isn't pressed together.)
            XCTAssertEqual(way, title.hasSuffix(".png") ? 0 : 8, title)
            if way == 8 { data = try (data as NSData).decompressed(using: .zlib) as Data }
            #else
            XCTAssertEqual(way, 0, title)
            #endif
            XCTAssertEqual(data.count, size)
            XCTAssertEqual(Int(Zip.sum(data)), sum)
            found[title] = data
            at += 46 + name
        }
        return found
    }

    func testTheSumIsTheOneZIPMeans() {
        XCTAssertEqual(Zip.sum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testEveryPartIsThereAndCanBeRead() throws {
        let words = SlidesFile.Words(x: 80, y: 72, width: 900, height: 68, align: "center", lineHeight: 68, isLine: true, runs: [
            .init(text: "Tea & <kettles>\u{0}\u{1F}", font: "\"Bricolage \\\"Grotesque\", serif", size: 68, isBold: true, colour: [18, 68, 63, 0.5], spacing: -1.36),
            .init(text: "\n"), .init(text: "“ü” 🍵", font: "system-ui", size: .nan, colour: [])])
        let picture = Data([1, 2, 3])
        let all = try Self.files(SlidesFile.powerPoint([.init(name: "A \"b\"", picture: picture, words: [words]), .init(name: "Two", picture: picture, words: [])], title: "Plan <1>"))
        XCTAssertEqual(all["ppt/media/image2.png"], picture)
        for (name, data) in all where !name.hasSuffix(".png") { XCTAssertTrue(XMLParser(data: data).parse(), name) }

        // What the list of contents and the relations name is there.
        let contents = String(decoding: try XCTUnwrap(all["[Content_Types].xml"]), as: UTF8.self)
        let named = contents.matches(of: #/PartName="/([^"]+)"/#).map { String($0.1) }
        XCTAssertTrue(named.contains("ppt/slides/slide2.xml"))
        for name in named { XCTAssertNotNil(all[name], name) }
        for (name, data) in all where name.hasSuffix(".rels") {
            let folder = name.components(separatedBy: "_rels/")[0]
            for match in String(decoding: data, as: UTF8.self).matches(of: #/Target="([^"]+)"/#) {
                XCTAssertNotNil(all[String(URL(string: "http://x/\(folder)\(match.1)")!.standardized.path.dropFirst())], "\(name): \(match.1)")
            }
        }
        let slide = String(decoding: try XCTUnwrap(all["ppt/slides/slide1.xml"]), as: UTF8.self)
        XCTAssertTrue(slide.contains("<a:t>Tea &amp; &lt;kettles&gt;</a:t>"))
        XCTAssertTrue(slide.contains(#"sz="5100" b="1""#) && slide.contains(#"spc="-102""#) && slide.contains(#"<a:srgbClr val="12443F"><a:alpha val="50000"/>"#))
        XCTAssertTrue(slide.contains(#"<a:off x="762000" y="685800"/>"#) && slide.contains(#"algn="ctr""#) && slide.contains(#"wrap="none""#))
    }

    func testFontsEveryComputerHas() {
        XCTAssertEqual(["system-ui, sans-serif", "\"Bricolage Grotesque\", serif", "ui-serif", "monospace", ""].map(SlidesFile.typeface), ["Arial", "Bricolage Grotesque", "Georgia", "Courier New", "Arial"])
    }

    /// (Only where `AERE_SLIDES` says so.) A file for other programs to open.
    func testMakesAFile() throws {
        guard let folder = ProcessInfo.processInfo.environment["AERE_SLIDES"].map({ URL(fileURLWithPath: $0) }) else { throw XCTSkip("AERE_SLIDES isn't set") }
        struct One: Decodable { var name: String, picture: String, words: [SlidesFile.Words] }
        let list = try JSONDecoder().decode([One].self, from: Data(contentsOf: folder.appendingPathComponent("slides.json")))
        let slides = try list.map { SlidesFile.Slide(name: $0.name, picture: try Data(contentsOf: folder.appendingPathComponent($0.picture)), words: $0.words) }
        try SlidesFile.powerPoint(slides, title: "Kettle shop").write(to: folder.appendingPathComponent("slides.pptx"))
    }
}
