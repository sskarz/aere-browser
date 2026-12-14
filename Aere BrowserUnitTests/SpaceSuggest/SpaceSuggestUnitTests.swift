@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) "Move to Space" suggestions' pure rules: scoring, the bounded memory and the text an embedder sees.
/// From `SpaceSuggestE2ETests`, whose window and real-tab tests stay in the E2E tier.
@MainActor
final class SpaceSuggestUnitTests: AereUnitTestCase {
    func testScoringRules() {
        let a = UUID(), b = UUID(), c = UUID()
        let t = SpaceSuggestThresholds.forEmbedder(minimumScore: 0.2)
        func score(_ id: UUID, _ cosine: Float?, _ learned: Int = 0) -> SpaceSuggestScore {
            SpaceSuggestScore(spaceID: id, cosine: cosine, learned: learned)
        }
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.1), score(b, 0.8)], t), b, "a clear win")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.7), score(b, 0.75)], t), "a small win is noise")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, 0.15)], t), "below the bar")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.9), score(b, 0.1)], t), "the current Space is best")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.1), score(b, 0.5), score(c, 0.7)], t), c, "best of several")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, nil), score(b, 0.25)], t),
                     "a current Space that can't be judged is held to the bar plus the margin")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, nil), score(b, 0.5)], t), b)
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, nil, 2)], t), b,
                       "a host moved there twice is evidence on its own, even without an embedding")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.5), score(b, nil, 2)], t),
                     "but not against a Space that matches well")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, nil, 1)], t),
                     "one move alone is not enough")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.05), score(b, 0.3, 3)], t), b, "what was learned adds up")
        let real = SpaceSuggestThresholds.forEmbedder(minimumScore: 0.8)
        XCTAssertEqual(real.minimumScore, 0.91, "the real embedder's own 0.8 is too low a bar for 'belongs there'")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.90), score(b, 0.93)], real), "a lead of 0.03 is noise")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.80), score(b, 0.88)], real), "below the bar")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.88), score(b, 0.94)], real), b)
    }

    func testMemoryIsBoundedAndSafe() {
        var memory = SpaceSuggestMemory()
        let space = UUID()
        for index in 0..<650 { memory.recordMove(host: "host\(index).example", to: space) }
        memory.recordNever("never.example")
        XCTAssertLessThanOrEqual(memory.recent.count, SpaceSuggestMemory.maxHosts)
        XCTAssertEqual(memory.learned(host: "host0.example", spaceID: space), 0, "the oldest hosts are forgotten")
        XCTAssertEqual(memory.learned(host: "host649.example", spaceID: space), 1)
        XCTAssertTrue(memory.isNever("never.example"))
        for _ in 0..<200 { memory.recordMove(host: "busy.example", to: space) }
        XCTAssertEqual(memory.learned(host: "busy.example", spaceID: space), SpaceSuggestMemory.maxCount)
        let round = SpaceSuggestMemory.decode(memory.json)
        XCTAssertEqual(round, memory)
        XCTAssertLessThan(memory.json?.utf8.count ?? .max, SpaceSuggestMemory.maxStoredBytes, "fits the stored-size guard")

        var small = SpaceSuggestMemory()
        let other = UUID()
        small.recordMove(host: "a.example", to: space)
        small.recordMove(host: "a.example", to: other)
        small.drop(spacesNotIn: [space])
        XCTAssertEqual(small.learned(host: "a.example", spaceID: other), 0, "a deleted Space is forgotten")
        small.undoMove(host: "a.example", from: space)
        XCTAssertNil(small.moves["a.example"])

        XCTAssertEqual(SpaceSuggestMemory.decode("not json"), SpaceSuggestMemory())
        XCTAssertEqual(SpaceSuggestMemory.decode(String(repeating: "x", count: 300_000)), SpaceSuggestMemory())
        let hostile = #"{"moves":{"x":{"\#(space.uuidString)":-5,"b":999999}},"never":["y"],"recent":["x"]}"#
        let decoded = SpaceSuggestMemory.decode(hostile)
        XCTAssertEqual(decoded.learned(host: "x", spaceID: space), 0)
        XCTAssertFalse(decoded.isNever("y"), "a host not in the recent list is ignored")
    }

    func testTextNeverCarriesMoreThanTitleAndHostWords() {
        let url = URL(string: "https://www.Example.com/secret/path?token=abc#frag")!
        let host = SpaceSuggestText.normalizedHost(url)
        XCTAssertEqual(host, "example.com")
        XCTAssertEqual(SpaceSuggestText.text(title: "Swift bug", host: host ?? ""), "Swift bug — example")
        XCTAssertEqual(SpaceSuggestText.text(title: "Swift bug", host: "127.0.0.1"), "Swift bug", "an address says nothing")
        XCTAssertNil(SpaceSuggestText.text(title: "", host: "localhost"))
        XCTAssertNil(SpaceSuggestText.normalizedHost(URL(string: "file:///tmp/a")!))
        XCTAssertEqual(SpaceSuggestText.text(title: String(repeating: "a", count: 1000), host: "x.org")?.count, SpaceSuggestText.maxTitleCharacters)
    }
}
