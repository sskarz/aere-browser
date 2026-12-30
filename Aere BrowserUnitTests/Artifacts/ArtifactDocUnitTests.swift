//
//  ArtifactDocUnitTests.swift
//  The person and an agent change one doc at the same time. Runs on Linux too (phone/Kit).
//

import AereAgentKit
import XCTest

final class ArtifactDocUnitTests: XCTestCase {
    private let base = "# Plan\n\nThe sale runs in January.\n\n- cups\n- kettles\n\nEnd."

    private func merged(_ mine: (String, String), _ theirs: (String, String)) -> String {
        ArtifactDoc.merged(base: base, mine: base.replacingOccurrences(of: mine.0, with: mine.1), theirs: base.replacingOccurrences(of: theirs.0, with: theirs.1))
    }

    func testChangesInTwoPlacesBothStand() {
        XCTAssertEqual(merged(("# Plan", "# My plan"), ("End.", "The end.\n\nMore.")), "# My plan\n\nThe sale runs in January.\n\n- cups\n- kettles\n\nThe end.\n\nMore.")
        XCTAssertEqual(merged(("- cups\n", ""), ("- kettles", "- kettles\n- spoons")), "# Plan\n\nThe sale runs in January.\n\n- kettles\n- spoons\n\nEnd.")
        XCTAssertEqual(merged(("x", "x"), ("End.", "Else")), base.replacingOccurrences(of: "End.", with: "Else"))
        XCTAssertEqual(merged(("End.", "Else"), ("End.", "Else")), base.replacingOccurrences(of: "End.", with: "Else"))
    }

    func testOnTheSameLineThePersonsStands() {
        let line = "The sale runs in January."
        XCTAssertEqual(merged((line, "The sale runs in May."), (line, "The sale runs in June.")), base.replacingOccurrences(of: line, with: "The sale runs in May."))
        // What the agent added beside it stays.
        XCTAssertEqual(merged((line, "The sale runs in May."), (line, "First of all.\n\nThe sale runs in June.\n\nPrices follow.")),
                       base.replacingOccurrences(of: line, with: "First of all.\n\nThe sale runs in May.\n\nPrices follow."))
        // Taken out by the person: it stays out.
        XCTAssertFalse(merged((line + "\n\n", ""), (line, "The sale runs in June.")).contains("sale"))
    }

    func testShortLinesTheSameWay() {
        XCTAssertEqual(merged(("- cups", "- mugs"), ("- cups", "- bowls")), base.replacingOccurrences(of: "cups", with: "mugs"))
        XCTAssertEqual(merged(("- cups", "- mugs"), ("- cups", "- cups\n- bowls")), base.replacingOccurrences(of: "- cups", with: "- mugs\n- bowls"))
        XCTAssertEqual(merged(("- cups\n- kettles\n\n", ""), ("- cups", "- bowls")), "# Plan\n\nThe sale runs in January.\n\nEnd.")
        XCTAssertEqual(merged(("- cups", "- cups, large and small"), ("- cups\n", "")), base.replacingOccurrences(of: "- cups", with: "- cups, large and small"))
    }

    /// Whatever two do to it: a line only one of them touched is as they left it, and none stands there twice.
    func testAnyTwoChanges() {
        var seed: UInt64 = 7
        func next(_ most: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seed >> 33) % UInt64(most)) }
        for round in 0..<2_000 {
            // (Every other time nearly the same lines.)
            let count = 1 + next(8), rows = (0..<count).map { round % 2 == 0 ? "word\($0) line\($0) text\($0) more\($0)" : "- number\($0) open from 8 to 5" }
            var (mine, theirs, expected) = (rows.map(Optional.some), rows.map(Optional.some), rows.map(Optional.some))
            for index in rows.indices {
                switch next(6) {
                case 0: mine[index]! += " mine"; expected[index] = mine[index]
                case 1: theirs[index]! += " theirs"; expected[index] = theirs[index]
                case 2: (mine[index], expected[index]) = (nil, nil)
                case 3: (theirs[index], expected[index]) = (nil, nil)
                case 4: mine[index]! += " mine"; theirs[index]! += " theirs"; expected[index] = mine[index]
                default: break
                }
            }
            func text(_ rows: [String?]) -> String { rows.compactMap(\.self).joined(separator: round % 2 == 0 ? "\n\n" : "\n") }
            XCTAssertEqual(ArtifactDoc.merged(base: text(rows), mine: text(mine), theirs: text(theirs)), text(expected), "\(round)")
        }
    }

    /// Short ones, written anew: nothing in them says which one it was, only where they stand.
    func testShortNeighboursKeepTheirOrder() {
        func two(_ mine: String, _ theirs: String) -> String { ArtifactDoc.merged(base: "One.\n\nTwo.", mine: mine, theirs: theirs) }
        XCTAssertEqual(two("One.\n\nZwei.", "Eins.\n\nTwo."), "Eins.\n\nZwei.")
        XCTAssertEqual(two("Eins.\n\nTwo.", "One.\n\nZwei."), "Eins.\n\nZwei.")
        XCTAssertEqual(two("One.\n\nZwei.\n\nDrei.", "Eins.\n\nTwo."), "Eins.\n\nZwei.\n\nDrei.")
        XCTAssertEqual(two("One.\n\nZwei.", "Eins.\n\nAnders.\n\nTwo."), "Eins.\n\nAnders.\n\nZwei.")
        XCTAssertEqual(two("One.\n\nZwei.", "Eins.\n\nDeux."), "Eins.\n\nZwei.")
        XCTAssertEqual(two("One.\n\n- Zwei", "Eins.\n\nTwo."), "Eins.\n\n- Zwei")
        XCTAssertEqual(ArtifactDoc.merged(base: "# Plan\n\nOne\n\nTwo\n", mine: "# Plan\n\nOne\n\nTwo?\n", theirs: "# Our plan\n\nOne!\n\nTwo\n"), "# Our plan\n\nOne!\n\nTwo?\n")
        // Another one in its place takes nothing from it: no tick, no sign.
        func tasks(_ mine: String, _ theirs: String) -> String { ArtifactDoc.merged(base: "- [ ] Call Ana\n- [ ] Pay rent", mine: mine + "\n- [ ] Pay rent", theirs: theirs + "\n- [ ] Pay rent") }
        XCTAssertEqual(tasks("- [ ] Buy milk", "- [x] Call Ana"), "- [ ] Buy milk\n- [ ] Pay rent")
        XCTAssertEqual(tasks("- [x] Call Ana", "- [ ] Write report"), "- [x] Call Ana\n- [ ] Pay rent")
        XCTAssertEqual(two("My own\nof two lines.\n\nTwo.", "# Prices\n\nTwo."), "My own\nof two lines.\n\nTwo.")
        // Between them they took every line away: the person's stands.
        XCTAssertEqual(ArtifactDoc.merged(base: "Milk\nEggs\nBread\nTea", mine: "Eggs\nBread", theirs: "Milk\nTea"), "Eggs\nBread")
        var seed: UInt64 = 11
        func next(_ most: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seed >> 33) % UInt64(most)) }
        for round in 0..<2_000 {
            let rows = (0..<(1 + next(7))).map { "w\($0)" }
            var (mine, theirs, expected) = (rows, rows, rows)
            for index in rows.indices {
                let way = next(4)
                if way == 1 || way == 3 { theirs[index] = "t\(index)"; expected[index] = theirs[index] }
                if way == 2 || way == 3 { mine[index] = "m\(index)"; expected[index] = mine[index] }
            }
            func text(_ rows: [String]) -> String { rows.map { round % 2 == 0 ? $0 : "- " + $0 }.joined(separator: round % 2 == 0 ? "\n\n" : "\n") }
            XCTAssertEqual(ArtifactDoc.merged(base: text(rows), mine: text(mine), theirs: text(theirs)), text(expected), "\(round)")
        }
    }

    func testBothAddAtTheSamePlace() {
        XCTAssertEqual(merged(("End.", "End.\n\nMine."), ("End.", "End.\n\nTheirs.")), base + "\n\nMine.\n\nTheirs.")
    }

    func testOtherLineEndsStay() {
        XCTAssertEqual(ArtifactDoc.merged(base: "a\r\nb\r\nc", mine: "A\r\nb\r\nc", theirs: "a\r\nb\r\nC"), "A\r\nb\r\nC")
        XCTAssertEqual(ArtifactDoc.merged(base: "a\r\n\r\nb", mine: "A\r\n\r\nb", theirs: "a\r\n\r\nb\r\n\r\nc"), "A\r\n\r\nb\r\n\r\nc")
    }

    func testALongDocKeepsBoth() {
        let long = (0..<20_000).map { "- line \($0)" }
        XCTAssertEqual(ArtifactDoc.merged(base: long.joined(separator: "\n"), mine: (long + ["- mine"]).joined(separator: "\n"), theirs: (["- theirs"] + long).joined(separator: "\n")),
                       (["- theirs"] + long + ["- mine"]).joined(separator: "\n"))
        // Nothing left of it, or much the same everywhere: it still comes to an end, with the person's words.
        let other = (0..<6_000).map { "- other \($0 % 7)" }.joined(separator: "\n"), mine = (0..<6_000).map { "- mine \($0 % 5)" }.joined(separator: "\n")
        XCTAssertTrue(ArtifactDoc.merged(base: long.joined(separator: "\n"), mine: mine, theirs: other).contains(mine))
    }

    /// Lines that are nearly the same: each keeps its own change.
    func testLinesThatAreMuchAlike() {
        let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"].map { "- \($0) open 8 to 5" }
        func text(_ rows: [String]) -> String { rows.joined(separator: "\n") }
        var mine = days, theirs = days
        mine.remove(at: 0)
        theirs[3] = "- Thursday open 8 to 9"
        XCTAssertEqual(ArtifactDoc.merged(base: text(days), mine: text(mine), theirs: text(theirs)), text(Array(theirs[1...])))
        mine = days; mine[1] = "- Tuesday open 9 to 5"
        theirs = days; theirs.remove(at: 2)
        XCTAssertEqual(ArtifactDoc.merged(base: text(days), mine: text(mine), theirs: text(theirs)), text([days[0], mine[1], days[3], days[4]]))
    }

    /// The person's page writes a list anew: other spaces, other numbers. Only what it says counts.
    func testSpacesAndNumbersAreNoChange() {
        XCTAssertEqual(ArtifactDoc.merged(base: "1. cups\n2. bowls\n3. spoons", mine: "1. new\n2. cups\n3. bowls\n4. spoons", theirs: "1. cups\n2. blue bowls\n3. spoons"),
                       "1. new\n2. cups\n3. blue bowls\n4. spoons")
        XCTAssertEqual(ArtifactDoc.merged(base: "|a|b|\n|-|-|\n|cup|1|\n|pot|2|", mine: "| a | b |\n| --- | --- |\n| cup | 5 |\n| pot | 2 |", theirs: "|a|b|\n|-|-|\n|cup|1|\n|pot|3|\n|jug|4|"),
                       "| a | b |\n| --- | --- |\n| cup | 5 |\n|pot|3|\n|jug|4|")
        XCTAssertEqual(ArtifactDoc.merged(base: "- [ ] order bags\n- [ ] print signs", mine: "- [x] order bags\n- [ ] print signs", theirs: "- [ ] order paper bags\n- [ ] print signs"),
                       "- [x] order paper bags\n- [ ] print signs")
        XCTAssertEqual(ArtifactDoc.merged(base: "# Plan\n\nOne line\nand another.", mine: "## Plan\n\nOne line and another.", theirs: "# My plan\n\nOne line\nand one more."),
                       "## My plan\n\nOne line\nand one more.")
    }

    /// Code and lines that belong together get no empty line in between, and stay in one piece.
    func testCodeAndBrokenLinesStayWhole() {
        let code = "Before.\n\n```js\nlet a = 1;\n\nlet b = 2;\nsell(a, b);\n```\n\nAfter."
        func new(_ one: String, _ other: String) -> String { code.replacingOccurrences(of: one, with: other) }
        XCTAssertEqual(ArtifactDoc.merged(base: code, mine: new("a = 1;", "a = 3;"), theirs: new("sell(a, b);", "sell(a, b);\nstop();")),
                       new("a = 1;", "a = 3;").replacingOccurrences(of: "sell(a, b);", with: "sell(a, b);\nstop();"))
        XCTAssertEqual(ArtifactDoc.merged(base: code, mine: new("let a = 1;\n\nlet b = 2;\nsell(a, b);", "stop();"), theirs: new("let b = 2;", "let b = 4;")),
                       new("let a = 1;\n\nlet b = 2;\nsell(a, b);", "stop();"))
        let address = "Aere\\\nStreet 1\\\nTown\n\nEnd."
        XCTAssertEqual(ArtifactDoc.merged(base: address, mine: address.replacingOccurrences(of: "Street 1", with: "Street 2"), theirs: address.replacingOccurrences(of: "Town", with: "City")),
                       "Aere\\\nStreet 2\\\nCity\n\nEnd.")
        XCTAssertEqual(ArtifactDoc.merged(base: "One.\n\nTwo.", mine: "One.\n\n| a |\n| --- |\n\nTwo.", theirs: "One.\n\n```\nx\n```\n\nTwo."),
                       "One.\n\n| a |\n| --- |\n\n```\nx\n```\n\nTwo.")
    }
}
