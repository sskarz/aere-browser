//
//  PageAudio.swift
//  Aere Browser
//
//  (M13a) Muting a tab from the sidebar and knowing whether it is making sound. WebKit has no public API for
//  either. Safari uses WKWebView's private `_setPageMuted:` / `_mediaMutedState` (mutes every frame and Web
//  Audio, and the page can't see or undo it) and the KVO-observable `_isPlayingAudio`. Each is looked up with
//  `class_getInstanceMethod` / `responds(to:)` first; without them the tab falls back to the page script's
//  `<audio>` / `<video>` `muted` (main frame only) and its "playing" report. See
//  docs/features/m13a-sidebar-and-layout.md.
//

import AppKit
import Foundation
import ObjectiveC
import WebKit

@MainActor
enum PageAudio {
    private static let setMutedSelector = NSSelectorFromString("_setPageMuted:")
    private static let mutedStateSelector = NSSelectorFromString("_mediaMutedState")
    nonisolated static let playingAudioKey = "_isPlayingAudio"
    /// `_WKMediaAudioMuted`; the other bits (camera, microphone, screen capture) are never touched.
    static let audioMutedBit: UInt = 1

    /// Whether this WebKit can mute a page (`_setPageMuted:`).
    static func canMutePage(_ webView: WKWebView) -> Bool { webView.responds(to: setMutedSelector) }

    /// Sets or clears the page's audio-muted bit. False if WebKit has no page mute.
    @discardableResult
    static func setPageMuted(_ muted: Bool, in webView: WKWebView) -> Bool {
        guard canMutePage(webView), let method = class_getInstanceMethod(type(of: webView), setMutedSelector) else {
            return false
        }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        let current = mutedState(of: webView) ?? 0
        let wanted = muted ? current | audioMutedBit : current & ~audioMutedBit
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, setMutedSelector, wanted)
        return true
    }

    /// The page's `_WKMediaMutedState` bits, if WebKit reports them.
    static func mutedState(of webView: WKWebView) -> UInt? {
        guard webView.responds(to: mutedStateSelector),
              let method = class_getInstanceMethod(type(of: webView), mutedStateSelector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, mutedStateSelector)
    }
}

/// KVO on WKWebView's private `_isPlayingAudio` (true while any frame of the page makes sound and isn't muted).
/// Nil when WebKit doesn't have the property: observing a key that doesn't exist would throw.
nonisolated final class PlayingAudioObserver: NSObject, @unchecked Sendable {
    private weak var webView: WKWebView?
    private let handler: @MainActor @Sendable (Bool) -> Void
    private var isObserving = false

    @MainActor
    init?(webView: WKWebView, handler: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard webView.responds(to: NSSelectorFromString(PageAudio.playingAudioKey)) else { return nil }
        self.webView = webView
        self.handler = handler
        super.init()
        webView.addObserver(self, forKeyPath: PageAudio.playingAudioKey, options: [.initial, .new], context: nil)
        isObserving = true
    }

    @MainActor
    func invalidate() {
        guard isObserving else { return }
        isObserving = false
        webView?.removeObserver(self, forKeyPath: PageAudio.playingAudioKey)
        webView = nil
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        guard keyPath == PageAudio.playingAudioKey else { return }
        let playing = (change?[.newKey] as? NSNumber)?.boolValue ?? false
        if Thread.isMainThread {
            MainActor.assumeIsolated { handler(playing) }
        } else {
            DispatchQueue.main.async { [handler] in MainActor.assumeIsolated { handler(playing) } }
        }
    }
}
