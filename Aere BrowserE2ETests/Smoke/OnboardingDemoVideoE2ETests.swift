@testable import Aere_Browser
import AppKit
import AVFoundation
import Foundation
import XCTest

/// (M8) Records the onboarding demo video to `dist/onboarding-demo.mp4` (gitignored). Opt-in, because it takes
/// a minute or two and writes into the repository:
///
///     TEST_RUNNER_AERE_RECORD_ONBOARDING_DEMO=1 xcodebuild test … \
///       -only-testing:"Aere BrowserE2ETests/OnboardingDemoVideoE2ETests"
///
/// The walkthrough runs off screen on the manual clock against generated fake Chrome and Arc profiles (never the
/// real ~/Library). Frames are pulled back out of the finished file to /tmp/aere-e2e-snapshots/m8-video-frame-*.png.
@MainActor
final class OnboardingDemoVideoE2ETests: AereE2ETestCase {
    private var fakeHome: FakeBrowserHome?

    override func tearDownWithError() throws {
        fakeHome?.remove()
        fakeHome = nil
        try super.tearDownWithError()
    }

    func testRecordOnboardingDemoVideo() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_RECORD_ONBOARDING_DEMO"] == "1",
                          "Set TEST_RUNNER_AERE_RECORD_ONBOARDING_DEMO=1 to record dist/onboarding-demo.mp4")
        let home = try FakeBrowserHome.make()
        fakeHome = home
        _ = try home.addChrome()
        try home.addArc()
        let controller = try launchOnboarding(extraArguments: [home.launchArgument])
        XCTAssertFalse(controller.timeline.reduceMotion, "The demo shows the full motion")

        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let output = repository.appendingPathComponent("dist").appendingPathComponent(E2EPaths.demoVideoName)
        let recorder = try OnboardingDemoRecorder(controller: controller, output: output)
        let summary = try await recorder.recordWalkthrough()

        print("DEMO: \(summary.url.path) frames=\(summary.frames) duration=\(summary.duration)s " +
              "pixels=\(Int(summary.pixelSize.width))x\(Int(summary.pixelSize.height))")
        for mark in summary.marks { print(String(format: "DEMO: mark %@ at %.2fs", mark.name, mark.time)) }
        XCTAssertTrue((45...75).contains(summary.duration), "Demo length \(summary.duration) s")
        XCTAssertEqual(summary.marks.map(\.name), OnboardingScene.allCases.map(\.id) + ["browser"])
        XCTAssertNotNil(AereAppController.shared.currentBrowser, "The walkthrough ends in the browser window")
        let space = try XCTUnwrap(AereAppController.shared.workspace?.defaultSpace)
        XCTAssertEqual(space.name, "Studio")
        XCTAssertEqual(space.theme, .green)
        XCTAssertEqual(AereSettings.shared.searchEngine, .kagi)

        // Read the file back: real H.264 at the expected size and length.
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, summary.pixelSize)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, summary.duration, accuracy: 0.1)
        let bytes = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.intValue ?? 0
        print("DEMO: file size \(bytes) bytes, asset duration \(duration)s, track \(Int(size.width))x\(Int(size.height))")

        // Frames to look at: a moment into each scene, mid-import, and the browser at the end.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 1440, height: 900)
        var times: [(String, TimeInterval)] = []
        let marks = Dictionary(summary.marks.map { ($0.name, $0.time) }, uniquingKeysWith: { first, _ in first })
        let offsets: [String: [TimeInterval]] = [
            "welcome": [1.4, 3.2, 4.6, 6.0], "spaces": [3.4, 4.6], "split": [3.6], "peek": [3.2, 4.2],
            "littleArc": [4.3], "import": [2.8, 4.4, 8.8], "tabs": [1.9], "customize": [2.6, 5.4, 7.6], "done": [3.4], "browser": [0.2, 2.4],
        ]
        for scene in OnboardingScene.allCases.map(\.id) + ["browser"] {
            guard let start = marks[scene] else { continue }
            for offset in offsets[scene] ?? [] { times.append(("\(scene)-\(String(format: "%.1f", offset))", start + offset)) }
        }
        try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        for (index, (name, time)) in times.enumerated() where time < duration {
            let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
            let rep = NSBitmapImageRep(cgImage: image)
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            let file = Self.snapshotDirectory.appendingPathComponent(String(format: "m8-video-frame-%02d-%@.png", index, name))
            try data.write(to: file)
            print(String(format: "DEMO: frame %@ at %.2fs", file.lastPathComponent, time))
        }
    }
}
