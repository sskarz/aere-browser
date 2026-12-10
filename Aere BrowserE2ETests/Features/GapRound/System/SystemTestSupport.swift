//
//  SystemTestSupport.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, system integration) Shared by the App Intents, Focus filter and Spotlight tests: small
//  builders. The app controller calls the `SystemServices` hooks itself at every session start / end, so no test does.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
extension AereE2ETestCase {
    var systemHub: SystemIntegration { SystemIntegration.shared }

    var spotlightSink: RecordingSpotlightSink? { systemHub.spotlight?.sink as? RecordingSpotlightSink }

    /// A second Space in the front window's profile.
    @discardableResult
    func addSpace(_ name: String, in browser: BrowserWindowController) throws -> Space {
        try browser.workspace.createSpace(name: name, theme: .blue, profileID: browser.currentSpace.profileID)
    }

    func todayURLs(in space: Space, workspace: Workspace) -> [URL] {
        workspace.todayItems(in: space).compactMap { $0.url }
    }
}
