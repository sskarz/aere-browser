//
//  ContentBlockingE2ETests+Determinism.swift
//  Aere BrowserE2ETests
//
//  (Fix round 2026-12-08, follow-up) The plan cache names compiled shards by the hash of their rule text, so converting
//  the same list text again (the next launch) must give the same shards, byte for byte. SafariConverterLib emits
//  domain-specific hiding rules in a varying order; on cce184a+plan cache this test failed with "same rules in another
//  order" and `testRealScaleLaunchWindowWithListsAlreadyOnDisk` compiled a shard again at about one launch in six.
//

@testable import Aere_Browser
import Foundation
import XCTest

extension ContentBlockingE2ETests {
    func testConvertingTheSameListsAgainGivesTheSameShards() async throws {
        let inputs: [(String, [String])] = [
            ("scale 60k", [Self.scaleList(fixture: Self.realPathList, networkLines: 60_000)]),
            ("real syntax + easyprivacy", [Self.realPathList, Self.easyPrivacy]),
        ]
        for (name, texts) in inputs {
            let runs = await Task.detached(priority: .userInitiated) { () -> [FilterListConverter.ShardPlan] in
                (0..<5).map { _ in FilterListConverter.plan(FilterListConverter.merge(texts.map { FilterListConverter.convert($0) })) }
            }.value
            let first = runs[0]
            XCTAssertFalse(first.hashes.isEmpty, "\(name): converted into shards")
            for (index, run) in runs.enumerated().dropFirst() {
                for (shard, (a, b)) in zip(first.shards, run.shards).enumerated() where a != b {
                    print("DET-DIFF \(name) run \(index) shard \(shard): \(a.count)/\(b.count) rules, "
                          + "same rules in another order \(a.sorted() == b.sorted())")
                }
                XCTAssertEqual(run.hashes, first.hashes, "\(name): run \(index) converted the same text into different shards")
                XCTAssertTrue(FilterListManager.sameRules(run, first), "\(name): run \(index) has different advanced rules")
            }
        }
    }
}
