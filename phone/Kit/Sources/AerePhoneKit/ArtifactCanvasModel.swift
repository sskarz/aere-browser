//
//  ArtifactCanvasModel.swift
//  AerePhoneKit
//
//  The layout rules of an artifact's full-screen canvas (`a26`): it takes the whole display on a Duo and never shares it with the chat, and
//  the Duo's 84 pt right strip carries its own Close, Comment, Share and More controls.
//

nonisolated public enum ArtifactCanvasLayout {
    /// The top page is an artifact: it fills the whole display (no half-screen split beside the threads and chat).
    public static func isFullScreen(topIsArtifact: Bool) -> Bool { topIsArtifact }

    /// The sidebar stands beside the page on a wide Duo, except while a full-screen artifact is on top.
    public static func showsSidebar(isWide: Bool, keepsSide: Bool, hasPanel: Bool, topIsArtifact: Bool) -> Bool {
        isWide && keepsSide && !hasPanel && !topIsArtifact
    }

    /// A wide Duo splits the display only when the top page is not a full-screen artifact.
    public static func showsSplit(isWide: Bool, hasPanel: Bool, topIsArtifact: Bool) -> Bool {
        isWide && hasPanel && !topIsArtifact
    }

    /// The Duo's side strip carries the artifact's Close, Comment, Share and More controls.
    public static func stripCarriesArtifactControls(hasStrip: Bool, topIsArtifact: Bool) -> Bool {
        hasStrip && topIsArtifact
    }
}
