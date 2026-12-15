//
//  ArtifactSurfaceView.swift
//  Aere Browser
//
//  (Agent experience PR C) Shows one version of an artifact in the sandbox (`ArtifactWebView`): a page, a doc, a diagram
//  or an image. Only the content: the toolbar around it is `ArtifactViewerView`'s. Used beside the chat and in a tab.
//

import AppKit
import WebKit

@MainActor
final class ArtifactSurfaceView: NSView {
    private(set) var artifactID: UUID?
    private(set) var shownVersion: Int?
    /// The sandboxed view (nil: nothing shown yet). A new one is made for each version.
    private(set) var webView: WKWebView?
    /// A link in the artifact was clicked: the owner opens it in a normal tab.
    var onLink: ((URL) -> Void)?
    /// The address under the pointer (nil: none), for the status bar.
    var onHoverLink: ((URL?) -> Void)?
    /// The version finished loading.
    var onLoaded: (() -> Void)?
    /// Console errors the shown version logged (also kept in `ArtifactMCPTools.pageErrors`).
    var onErrors: (([String]) -> Void)?
    /// The width the page is laid out at, scaled down to fit (nil: the view's own width).
    var layoutWidth: CGFloat?

    /// Shows `version` (nil: the latest). `keepingScroll`: where the shown version was scrolled to is kept.
    func show(_ id: UUID, version: Int?, keepingScroll: Bool = false) {}

    /// Stops and lets go of the sandboxed view.
    func close() {}
}
