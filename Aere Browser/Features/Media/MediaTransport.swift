//
//  MediaTransport.swift
//  Aere Browser
//
//  (Media controls 2026-12-13) Skip, seek and track changes shared by the sidebar media card and Now Playing (the
//  miniplayer runs its own scripts on the video it shows, with the same rules). Everything goes through
//  `window.__aereMedia` in Aere's isolated "aere" world: plain DOM media calls, clamped to the media (a live stream:
//  its seekable window, never past the live edge). Previous / next track call the page's Media Session handlers.
//

import Foundation

@MainActor
enum MediaTransport {
    /// Skip back / forward: 10 s, everywhere (media card, miniplayer, Now Playing's skip commands).
    static let skipInterval: Double = 10

    /// Moves the tab's media by `delta` seconds. `completion` gets the new time, or nil when nothing moved.
    static func skip(_ tab: WebKitTab, by delta: Double, completion: (@MainActor (Double?) -> Void)? = nil) {
        guard delta.isFinite else {
            completion?(nil)
            return
        }
        tab.callInAereWorld("return window.__aereMedia ? window.__aereMedia.skip(delta) : 'none';",
                            arguments: ["delta": delta]) { result in
            completion?((result as? NSNumber)?.doubleValue)
        }
    }

    /// Seeks the tab's media to `seconds` (clamped by the page script).
    static func seek(_ tab: WebKitTab, to seconds: Double, completion: (@MainActor (Double?) -> Void)? = nil) {
        guard seconds.isFinite else {
            completion?(nil)
            return
        }
        tab.callInAereWorld("return window.__aereMedia ? window.__aereMedia.seekTo(seconds) : 'none';",
                            arguments: ["seconds": seconds]) { result in
            completion?((result as? NSNumber)?.doubleValue)
        }
    }

    /// Runs the page's Media Session `nexttrack` / `previoustrack` handler. Answers "ok", "unsupported" or "error:…".
    static func changeTrack(_ tab: WebKitTab, next: Bool, completion: (@MainActor (String?) -> Void)? = nil) {
        tab.callInAereWorld("return window.__aereMedia ? window.__aereMedia.sessionAction(action) : 'unsupported';",
                            arguments: ["action": next ? "nexttrack" : "previoustrack"]) { result in
            completion?(result as? String)
        }
    }

    /// "0:07", "12:34", "1:02:03". Negative or unknown times read as 0:00.
    nonisolated static func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The time left, as "-1:05".
    nonisolated static func remaining(_ elapsed: Double, of duration: Double) -> String {
        "-" + clock(max(0, (duration.isFinite ? duration : 0) - (elapsed.isFinite ? elapsed : 0)))
    }
}
