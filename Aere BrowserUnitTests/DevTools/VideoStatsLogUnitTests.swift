@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a benchmark switch that works in a copy somebody browses with.
final class VideoStatsLogUnitTests: AereUnitTestCase {
    func testOnlyTheBenchmarkCopyListensToTheSwitch() {
        let asked = ["/x/Aere", "--skip-onboarding", "--bench-video-stats=/tmp/a b.jsonl"]
        func path(_ arguments: [String], _ id: String) -> String? {
            VideoStatsLog.file(arguments: arguments, bundleIdentifier: id)?.path
        }
        let bench = "com.sanskarthapa.Aere-Browser.dev.bench"
        XCTAssertEqual(path(asked, bench), "/tmp/a b.jsonl")
        for id in ["com.sanskarthapa.Aere-Browser", "com.sanskarthapa.Aere-Browser.dev", "com.sanskarthapa.Aere-Browser.dev.slot2",
                   "com.sanskarthapa.Aere-Browser.dev.bench.x", "com.sanskarthapa.Aere-Browser.devbench", ""] {
            XCTAssertNil(path(asked, id), id)
        }
        for arguments in [["/x/Aere"], ["--bench-video-stats"], ["--bench-video-stats="], ["--bench-video-stats=here.jsonl"]] {
            XCTAssertNil(path(arguments, bench), "\(arguments)")
        }
    }
}
