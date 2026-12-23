@testable import Aere_Browser
import AppKit
import XCTest

/// (Play-test, #2350, #2352) A view that floats over others keeps a click: the press and the release. AppKit gives a release that
/// nothing takes to the view beneath, but only for a real click, never for one a test sends. So this looks at the views.
final class FloatingViewClicksUnitTests: XCTestCase {
    func testFloatingViewsTakeThePressAndTheRelease() {
        let floating: [NSView.Type] = [
            OverlayCardView.self, OverlayView.self, TabNoticeView.self, FindBarView.self, UndoToastView.self, CueCardView.self,
            ListenPlayerView.self, AskCardView.self, AskAICopyCardView.self, LinkPreviewCardView.self, PeekSummaryPanel.self,
            AgentPanePermissionCard.self, AgentPaneMenuShield.self, ArtifactCommentTray.self, ArtifactViewerView.self,
            ArtifactCommentNoteView.self, AgentConsentCardView.self, AgentGrantCardView.self, RemoteAllowCardView.self,
            ProjectNewThreadCard.self,
        ]
        for view in floating {
            for selector in [#selector(NSResponder.mouseDown(with:)), #selector(NSResponder.mouseUp(with:))] {
                XCTAssertNotEqual(class_getMethodImplementation(view, selector), class_getMethodImplementation(NSView.self, selector),
                                  "\(view) lets \(selector) through to what is beneath")
            }
        }
    }
}
