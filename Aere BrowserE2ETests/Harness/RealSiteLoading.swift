@testable import Aere_Browser
import Foundation
import XCTest

/// Loading a real public website in the opt-in tests (`RealSitesE2ETests` and its siblings).
extension AereE2ETestCase {
    /// Network trouble on this Mac (not the app's fault): the test skips.
    static func isNetworkProblem(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(failure.code)
    }

    /// A bot check or block page instead of the site (`more`: words a test also counts).
    static func looksLikeBotWall(_ title: String, also more: [String] = []) -> Bool {
        let lower = title.lowercased()
        let words = ["just a moment", "attention required", "access denied", "are you a robot", "verify you are human",
                     "unusual traffic", "request blocked", "403 forbidden", "too many requests"]
        return (words + more).contains { lower.contains($0) }
    }

    /// Waits until the tab settles (loaded with a title, failed or crashed). Skips on network trouble, bot
    /// checks and sites that never finish; fails on crashes and other errors.
    func waitForRealLoad(of tab: BrowserTabHandle, url: URL, timeout: TimeInterval = 45,
                         alsoWalls: [String] = []) async throws {
        let host = url.host() ?? url.absoluteString
        // Settled = loaded (after the load was seen running, or with a title), failed or crashed. Some pages
        // have no <title> at all (get.webgl.org), so a title can't be required.
        var sawLoading = false
        var settled = false
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if tab.state.isLoading { sawLoading = true }
            if tab.state.isCrashed || tab.state.navigationFailure != nil
                || (!tab.state.isLoading && tab.state.url != nil && (sawLoading || !tab.state.title.isEmpty)) {
                settled = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if settled, tab.state.title.isEmpty, tab.state.navigationFailure == nil {
            _ = await waitUntil(timeout: 3) { !tab.state.title.isEmpty }
        }
        // Bot checks such as "Just a moment…" solve themselves in a real browser after a few seconds.
        if Self.looksLikeBotWall(tab.state.title, also: alsoWalls) {
            _ = await waitUntil(timeout: 20, pollIntervalMilliseconds: 200) {
                !Self.looksLikeBotWall(tab.state.title, also: alsoWalls) && !tab.state.isLoading
            }
        }
        if let failure = tab.state.navigationFailure, Self.isNetworkProblem(failure) {
            throw XCTSkip("\(host) is unreachable from this Mac: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        if Self.looksLikeBotWall(tab.state.title, also: alsoWalls) {
            throw XCTSkip("\(host) answered with a bot check (\"\(tab.state.title)\"), not the site")
        }
        if !settled {
            throw XCTSkip("\(host) didn't finish loading within \(Int(timeout)) s")
        }
        XCTAssertFalse(tab.state.isCrashed, "\(host): the web content process crashed")
        XCTAssertNil(tab.state.navigationFailure, "\(host): \(tab.state.navigationFailure?.title ?? "")")
    }
}
