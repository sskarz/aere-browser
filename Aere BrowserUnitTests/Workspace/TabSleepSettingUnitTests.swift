@testable import Aere_Browser
import Foundation
import XCTest

/// (Dog-ear) The "Put unused tabs to sleep" choices, launch-flag precedence, and the silent-playback rule.
@MainActor
final class TabSleepSettingUnitTests: XCTestCase {
    func testEachChoiceSetsAllThreeRules() {
        XCTAssertEqual(TabSleepPace.sooner.backgroundTabs.budget, 5)
        XCTAssertEqual(TabSleepPace.sooner.backgroundTabs.glanceHiddenSeconds, 60)
        XCTAssertEqual(TabSleepPace.sooner.idleSeconds, 600)
        XCTAssertEqual(TabSleepPace.normally.backgroundTabs, .appDefault)
        XCTAssertEqual(TabSleepPace.normally.idleSeconds, AereLaunchOptions.defaultHibernationThreshold)
        XCTAssertEqual(TabSleepPace.later.backgroundTabs.budget, 20)
        XCTAssertEqual(TabSleepPace.later.idleSeconds, 7200)
        XCTAssertFalse(TabSleepPace.never.backgroundTabs.isActive)
        XCTAssertEqual(TabSleepPace.never.idleSeconds, 0)
        XCTAssertEqual(TabSleepPace.allCases.map(\.label), ["Sooner", "Normally", "Later", "Never"])
    }

    func testFlagsWinForTheirOwnRuleOnly() {
        let args = ["--background-tab-budget=3", "--glance-visible-seconds=7"]
        let flags = BackgroundTabBudget.Configuration.flags(in: args)
        XCTAssertEqual(flags, .init(budget: true, glanceHidden: false, glanceVisible: true, delay: false))
        XCTAssertEqual(BackgroundTabBudget.Configuration.flags(in: ["--background-tab-budget=x"]), .init())
        let options = AereLaunchOptions.parse(arguments: args, environment: [:], createDirectories: false)
        let sooner = options.backgroundTabs(for: .sooner)
        XCTAssertEqual(sooner.budget, 3, "The flag wins for the budget")
        XCTAssertEqual(sooner.glanceVisibleSeconds, 7)
        XCTAssertEqual(sooner.glanceHiddenSeconds, 60, "…the pick for the rest")
        XCTAssertEqual(options.backgroundTabs(for: nil), options.backgroundTabs, "No pick: the launch's rules")
        XCTAssertEqual(options.hibernationThreshold(for: .later), 7200)
        XCTAssertEqual(options.hibernationThreshold(for: nil), options.hibernationThreshold)
    }

    /// (Cleanup review) The budget / glance flags are Dev-build test hooks, like `--hibernation-threshold-seconds`: a
    /// Release launch ignores them, so the person's Settings choice always applies there.
    func testReleaseIgnoresTheBudgetFlags() {
        let args = ["--background-tab-budget=3", "--glance-visible-seconds=7", "--hibernation-threshold-seconds=5"]
        let release = AereBuildIdentity(flavor: .release, bundleIdentifier: AereBuildIdentity.releaseBundleIdentifier)
        let options = AereLaunchOptions.parse(arguments: args, environment: [:], createDirectories: false, identity: release)
        XCTAssertEqual(options.backgroundTabFlags, .init())
        XCTAssertEqual(options.backgroundTabs, .appDefault)
        XCTAssertFalse(options.hasHibernationFlag)
        XCTAssertEqual(options.backgroundTabs(for: .sooner), TabSleepPace.sooner.backgroundTabs)
    }

    func testOnlyAPageMutedPlayerWithNothingHeardIsSilent() {
        let state = TabWebState()
        state.reportsPlayingAudio = true
        var media = MediaState()
        media.isPlaying = true
        media.isMuted = true
        state.media = media
        XCTAssertTrue(Workspace.isSilentForSure(state), "A muted autoplay preview")
        XCTAssertFalse(Workspace.playsSound(state))

        state.isPlayingAudio = true
        XCTAssertFalse(Workspace.isSilentForSure(state), "WebKit hears something (another frame)")
        XCTAssertTrue(Workspace.playsSound(state))
        state.isPlayingAudio = false

        state.isAudioMuted = true
        XCTAssertTrue(Workspace.playsSound(state), "Muted by the person from the tab's row")
        state.isAudioMuted = false
        state.personMutedMedia = true
        XCTAssertTrue(Workspace.playsSound(state), "Muted by the person with Aere's media card")
        state.personMutedMedia = false

        state.media?.isMuted = false
        XCTAssertTrue(Workspace.playsSound(state), "The page plays it unmuted (no audio track): the media card follows it")
        state.media = nil
        XCTAssertFalse(Workspace.isSilentForSure(state), "Playback only in a frame is never silent for sure")
        state.reportsPlayingAudio = false
        state.media = media
        XCTAssertFalse(Workspace.isSilentForSure(state), "Without WebKit's report nothing is silent")
    }
}
