//
//  ArtifactDesignUnitTests.swift
//  Aere BrowserUnitTests
//
//  What a design's design.json says, what its dials do to a page, and the person's changes put onto what an agent saved meanwhile. The cases
//  are the canvas's own (Canvas/design-cases.json), so both read the file alike. Runs on Linux too (phone/Kit).
//

@testable import AereAgentKit
import Foundation
import XCTest

final class ArtifactDesignUnitTests: XCTestCase {
    private func cases() throws -> [String: Any] {
        var root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("Aere Browser/Agents/Artifacts/Canvas/design-cases.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    private func list(_ name: String) throws -> [[String: Any]] {
        let found = try XCTUnwrap(cases()[name] as? [[String: Any]])
        XCTAssertFalse(found.isEmpty)
        return found
    }

    private func data(_ value: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: XCTUnwrap(value)) }

    func testTheCanvasAndAereReadADesignAlike() throws {
        for one in try list("designs") {
            let design = ArtifactDesign(reading: try data(one["given"]))
            XCTAssertEqual(String(decoding: design.data, as: UTF8.self).components(separatedBy: "\n"), one["written"] as? [String], "\(one["name"] ?? "")")
            XCTAssertEqual(ArtifactDesign(reading: design.data), design)
        }
        for broken in ["", "{", "[]", "3", "null", "{\"frames\":{}}", "{\"frames\":[3,null,[]]}"] {
            XCTAssertEqual(ArtifactDesign(reading: Data(broken.utf8)), ArtifactDesign())
        }
    }

    func testDialsDoTheSameToAPageAsOnTheCanvas() throws {
        for one in try list("dials") {
            let found = ArtifactDesign(reading: try data(["dials": one["dials"]])).dialled
            XCTAssertEqual(found.css, one["css"] as? String, "\(one["name"] ?? "")")
            XCTAssertEqual(found.attributes, one["attributes"] as? [String: String], "\(one["name"] ?? "")")
        }
    }

    func testTheDialsGoBeforeThePage() throws {
        let design = ArtifactDesign(reading: Data(#"{"dials":[{"id":"card","kind":"switch","value":false},{"id":"round","kind":"range","value":9,"unit":"px"}]}"#.utf8))
        XCTAssertEqual(design.dialledHTML, #"<html data-card="off"><style data-aere-own>:root:root:root{--round:9px}</style>"#)
        XCTAssertEqual(ArtifactDesign().dialledHTML, "")
    }

    func testOnlyPagesOfItsOwnAreFrames() throws {
        let files = try XCTUnwrap(cases()["files"] as? [String: [String]])
        for name in try XCTUnwrap(files["yes"]) { XCTAssertTrue(ArtifactDesign.isFile(name), name) }
        for name in try XCTUnwrap(files["no"]) { XCTAssertFalse(ArtifactDesign.isFile(name), name) }
    }

    func testThePersonsChangesAndTheAgentsBothStay() throws {
        for one in try list("merges") {
            let theirs = try data(one["theirs"]), mine = try data(one["mine"])
            var files = [ArtifactDesign.file: theirs]
            for name in ["a", "b", "c"] { files["\(name).html"] = Data() }
            let result = ArtifactDesign.applying(.init(design: mine), base: try data(one["base"]), to: files)
            XCTAssertEqual(result[ArtifactDesign.file], ArtifactDesign(reading: try data(one["result"])).data, "\(one["name"] ?? "")")
        }
    }

    func testAChangeToTheNewestVersionIsTakenAsItIs() throws {
        let files = ["page.html": Data("old".utf8), "logo.png": Data([1]), ArtifactDesign.file: ArtifactDesign.files(page: Data())[ArtifactDesign.file]!]
        var design = ArtifactDesign(reading: files[ArtifactDesign.file])
        design.add("pay.html")
        design.frames[0].x = 40
        let change = ArtifactDesign.Change(design: design.data, files: ["page.html": Data("new".utf8), "pay.html": Data("pay".utf8), "../x.html": Data(), "logo.png": nil])
        let result = ArtifactDesign.applying(change, base: files[ArtifactDesign.file], to: files)
        XCTAssertEqual(result, ["page.html": Data("new".utf8), "pay.html": Data("pay".utf8), "logo.png": Data([1]), ArtifactDesign.file: design.data])
        // A frame whose page was deleted goes with it.
        let less = ArtifactDesign.applying(.init(design: design.data, files: ["pay.html": nil]), base: design.data, to: result)
        XCTAssertNil(less["pay.html"])
        XCTAssertEqual(ArtifactDesign(reading: less[ArtifactDesign.file]).frames.map(\.file), ["page.html"])
    }

    func testWhatBothDidAtOnceStays() throws {
        func design(_ frames: String, _ notes: String = "") -> Data { Data("{\"frames\":[\(frames)],\"notes\":[\(notes)]}".utf8) }
        let a = #"{"id":"a","name":"A","file":"a.html","width":100,"x":0,"y":0}"#, b = #"{"id":"b","name":"B","file":"b.html","width":100,"x":200,"y":0}"#
        func note(_ x: Int, _ text: String) -> String { "{\"id\":\"note\",\"x\":\(x),\"y\":0,\"width\":100,\"height\":100,\"text\":\"\(text)\"}" }
        let base = design(a + "," + b), page = Data("p".utf8)
        // A frame that waits for its page stays when the person moves something.
        let waits = ArtifactDesign.applying(.init(design: design(a + "," + b.replacingOccurrences(of: "200", with: "300"))), base: base, to: ["a.html": page, ArtifactDesign.file: base])
        XCTAssertEqual(ArtifactDesign(reading: waits[ArtifactDesign.file]).frames.map(\.x), [0, 300])
        // The agent took a frame away while the person wrote in it: it stays. One they only moved goes.
        let less = [ArtifactDesign.file: design(a), "a.html": page]
        let written = ArtifactDesign.applying(.init(design: base, files: ["b.html": Data("mine".utf8)]), base: base, to: less)
        XCTAssertEqual(ArtifactDesign(reading: written[ArtifactDesign.file]).frames.map(\.file), ["a.html", "b.html"])
        XCTAssertEqual(written["b.html"], Data("mine".utf8))
        let moved = ArtifactDesign.applying(.init(design: design(a + "," + b.replacingOccurrences(of: "200", with: "300"))), base: base, to: less)
        XCTAssertEqual(ArtifactDesign(reading: moved[ArtifactDesign.file]).frames.map(\.file), ["a.html"])
        // Two new notes by the same name are two; the same one told twice is one.
        let theirs = design(a, note(10, "theirs")), files = [ArtifactDesign.file: theirs, "a.html": page]
        let two = ArtifactDesign(reading: ArtifactDesign.applying(.init(design: design(a, note(500, "mine"))), base: design(a), to: files)[ArtifactDesign.file]).notes
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: two.map { ($0.id, $0.text) }), ["note": "mine", "note-2": "theirs"])
        let one = ArtifactDesign(reading: ArtifactDesign.applying(.init(design: design(a, note(10, "theirs, and more"))), base: design(a), to: files)[ArtifactDesign.file]).notes
        XCTAssertEqual(one.map(\.text), ["theirs, and more"])
    }

    func testAFrameWithoutAPageWaitsForItsWidth() {
        let listed = Data(#"{"frames":[{"file":"pay.html"},{"file":"wide.html","width":1280}]}"#.utf8)
        var design = ArtifactDesign(handedOver: [ArtifactDesign.file: listed])
        XCTAssertEqual(design.frames.map(\.awaitsWidth), [true, false])
        XCTAssertEqual(design.frames.map(\.width), [1_280, 1_280])
        // It waits on through other changes, until the page is there.
        design.add("home.html")
        let page = Data(#"<meta name="viewport" content="width=390">"#.utf8)
        design = ArtifactDesign(handedOver: [ArtifactDesign.file: design.data, "pay.html": page, "wide.html": page])
        XCTAssertEqual(design.frames.map(\.width), [390, 1_280, 1_280])
        XCTAssertEqual(ArtifactDesign(reading: design.data).frames.map(\.width), [390, 1_280, 1_280])
    }

    func testFramesBesideOneThatWaitsStandClear() {
        let listed = Data(#"{"frames":[{"file":"pay.html"},{"file":"done.html"},{"file":"far.html","x":9000}]}"#.utf8)
        let stored = [ArtifactDesign.file: ArtifactDesign(handedOver: [ArtifactDesign.file: listed]).data]
        func places(_ files: [String: Data], _ width: Int) -> [Double] {
            let page = Data("<meta name=\"viewport\" content=\"width=\(width)\">".utf8)
            let design = ArtifactDesign(handedOver: files.merging(["pay.html": page]) { $1 })
            return ArtifactDesign(reading: design.data).frames.map(\.x)
        }
        XCTAssertEqual(places(stored, 1_920), [0, 2_016, 9_000])
        XCTAssertEqual(places(stored, 390), [0, 486, 9_000])
        // The person does something else on the canvas, which writes all it shows: they still wait.
        var shown = ArtifactDesign(reading: stored[ArtifactDesign.file])
        shown.notes = [.init(id: "note", x: 0, y: 900, width: 240, height: 180, text: "Hello")]
        let noted = ArtifactDesign.applying(.init(design: shown.data), base: stored[ArtifactDesign.file], to: stored)
        XCTAssertEqual(places(noted, 390), [0, 486, 9_000])
        // They pick "Computer" for it, which is as wide as it is drawn: that is a width given.
        var picked = shown
        picked.frames[0].height = 800
        let chosen = ArtifactDesign.applying(.init(design: picked.data), base: stored[ArtifactDesign.file], to: stored)
        XCTAssertEqual(ArtifactDesign(handedOver: chosen).frames[0].awaitsWidth, false)
        // They move the one that waits: the other stays where they see it.
        shown.frames[0].x = 3_000
        let moved = ArtifactDesign.applying(.init(design: shown.data), base: stored[ArtifactDesign.file], to: stored)
        XCTAssertEqual(ArtifactDesign(reading: moved[ArtifactDesign.file]).frames.map(\.x), [3_000, 1_376, 9_000])
        XCTAssertEqual(places(moved, 390), [3_000, 1_376, 9_000])
    }

    func testANewPageStandsToTheRightOfTheOthers() {
        var design = ArtifactDesign(reading: ArtifactDesign.files(page: Data())[ArtifactDesign.file])
        XCTAssertEqual(design.frames.map(\.name), ["Page"])
        XCTAssertTrue(design.add("screens/pay.html", width: 390, height: 844))
        XCTAssertFalse(design.add("screens/pay.html"))
        XCTAssertFalse(design.add("notes.txt"))
        XCTAssertEqual(design.frames[1], .init(id: "pay", name: "Pay", file: "screens/pay.html", width: 390, x: 1_376, y: 0, height: 844))
    }

    func testPagesWithoutADesignFileAreAsWideAsTheySayAndStartWithTheFirst() {
        let page = { (content: String) in Data("<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"\(content)\"></head><body>Hi</body></html>".utf8) }
        var design = ArtifactDesign(reading: nil)
        design.add(pages: ["menu.html": page("width=390"), "start.html": page("initial-scale=1, width=390"), "about.html": page("width=device-width, initial-scale=1"), "look.css": Data()])
        XCTAssertEqual(design.frames.map(\.name), ["Start", "About", "Menu"])
        XCTAssertEqual(design.frames.map(\.width), [390, 1_280, 390])
        XCTAssertEqual(design.frames.map(\.x), [0, 390 + ArtifactDesign.gap, 390 + 1_280 + 2 * ArtifactDesign.gap])
        XCTAssertNil(ArtifactDesign.width(of: page("min-width=390")))
        XCTAssertNil(ArtifactDesign.width(of: page("width=20")))
        XCTAssertNil(ArtifactDesign.width(of: Data("<p>width=390</p>".utf8)))
    }

    func testMixedAndOutOfRangePageAssignmentsFallbackToFirstTab() {
        // Legacy frames without "page" alongside 2+ declared tabs fall back deterministically to pages[0].
        let mixed = Data(#"""
        {
          "pages": ["Mac", "iPhone"],
          "frames": [
            {"id": "legacy", "name": "Legacy", "file": "legacy.html", "width": 1280, "x": 0, "y": 0},
            {"id": "ios", "name": "Phone", "file": "ios.html", "width": 393, "x": 0, "y": 0, "page": "iPhone"}
          ]
        }
        """#.utf8)
        let parsedMixed = ArtifactDesign(reading: mixed)
        XCTAssertEqual(parsedMixed.pages, ["Mac", "iPhone"])
        XCTAssertEqual(parsedMixed.frames(on: "Mac").map(\.id), ["legacy"])
        XCTAssertEqual(parsedMixed.frames(on: "iPhone").map(\.id), ["ios"])
        XCTAssertEqual(parsedMixed.page(of: parsedMixed.frames[0]), "Mac")
        XCTAssertEqual(ArtifactDesign(reading: parsedMixed.data).frames(on: "Mac").map(\.id), ["legacy"])

        // Overflow frame labels beyond Most.pages (24) also fall back to pages[0] instead of vanishing.
        let framesJSON = (0..<26).map { idx in
            #"{"id":"f\#(idx)","name":"F\#(idx)","file":"f\#(idx).html","width":800,"x":0,"y":0,"page":"Tab \#(idx)"}"#
        }.joined(separator: ",")
        let overflow = ArtifactDesign(reading: Data(#"{"pages":[],"frames":[\#(framesJSON)]}"#.utf8))
        XCTAssertEqual(overflow.pages.count, ArtifactDesign.Most.pages)
        let allDisplayed = Set(overflow.pages.flatMap { overflow.frames(on: $0).map(\.id) })
        XCTAssertEqual(allDisplayed.count, 26, "no frame should be silently hidden across tabs")
        XCTAssertTrue(overflow.frames(on: "Tab 0").contains { $0.id == "f24" })
        XCTAssertTrue(overflow.frames(on: "Tab 0").contains { $0.id == "f25" })

        // Single-page design stays non-tabbed.
        let single = ArtifactDesign(reading: Data(#"{"pages":["Only"],"frames":[{"id":"a","name":"A","file":"a.html","width":1280,"x":0,"y":0}]}"#.utf8))
        XCTAssertFalse(single.showsPageTabs)
        XCTAssertNil(single.page(of: single.frames[0]))
        XCTAssertEqual(single.frames(on: nil).map(\.id), ["a"])
    }

    func testDroppedKeysAreReportedSorted() throws {
        for one in try list("droppedKeys") {
            let dropped = ArtifactDesign.droppedKeys(in: try data(one["given"]))
            XCTAssertEqual(dropped, one["dropped"] as? [String], "\(one["name"] ?? "")")
        }
        XCTAssertEqual(ArtifactDesign.droppedKeys(in: nil), [])
        XCTAssertEqual(ArtifactDesign.droppedKeys(in: Data("{".utf8)), [])
    }

    func testOverlappingFramesAreDetectedPerPage() throws {
        for one in try list("overlaps") {
            let design = ArtifactDesign(reading: try data(one["given"]))
            let found = design.overlappingFrames()
            let expected = try XCTUnwrap(one["groups"] as? [[String: Any]])
            XCTAssertEqual(found.count, expected.count, "\(one["name"] ?? "")")
            for (actual, exp) in zip(found, expected) {
                XCTAssertEqual(actual.page, exp["page"] as? String, "\(one["name"] ?? "")")
                XCTAssertEqual(actual.files, exp["files"] as? [String], "\(one["name"] ?? "")")
                XCTAssertEqual(actual.x, (exp["x"] as? NSNumber)?.doubleValue, "\(one["name"] ?? "")")
                XCTAssertEqual(actual.y, (exp["y"] as? NSNumber)?.doubleValue, "\(one["name"] ?? "")")
            }
        }
    }
}
