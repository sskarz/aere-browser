import Foundation
import XCTest

extension AereE2ETestCase {
    /// A "nothing happens" wait with no app constant to wait out: page scripts talk to the app through one message
    /// channel that delivers in milliseconds, so 0.4 s is a generous window for an offer, suggestion or fill that
    /// must NOT appear. (Waits that follow an app guard use the guard's own constant instead.)
    func quietPeriod(_ seconds: TimeInterval = 0.4) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}
