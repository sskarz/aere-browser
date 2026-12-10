//
//  WindowRestore.swift
//  Aere Browser
//
//  (M9) Multi-window restore. Every open browser window of the persistent workspace is saved as a
//  `WindowRecord` (Space, frame, selected item, sidebar collapsed, full screen; the Space's Split View comes back
//  with its Space) when the app quits, and the set is reopened, front to back, at the next launch. Incognito
//  windows are never saved.
//
//  Closing windows follows Safari: a window closed while others stay open is dropped from the set (it doesn't
//  come back), but closing the last window keeps exactly that one, so quitting afterwards and relaunching
//  reopens it.
//
//  Saved frames are untrusted input (a display may be gone, the file may be edited): `clamped` keeps a window
//  on a screen that exists now, at a sane size.
//

import AppKit
import Foundation

enum WindowRestore {
    static let defaultSize = NSSize(width: 1240, height: 800)
    static let minimumSize = NSSize(width: 560, height: 420)
    /// At least this much of a window (points, each way) must be on a screen for it to stay where it was.
    static let minimumVisible = NSSize(width: 160, height: 100)

    /// `frame` made safe for `screens` (visible frames; the first is the main screen): finite, at least
    /// `minimumSize`, no larger than its screen, and fully on the screen it overlaps most — or centred on the main
    /// screen at its saved (bounded) size if it overlaps none enough.
    static func clamped(_ frame: CGRect, screens: [CGRect]) -> CGRect {
        guard let main = screens.first else { return frame }
        let values = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
        guard values.allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }) else {
            return centered(defaultSize, on: main)
        }
        var rect = frame.standardized
        if rect.width < 1 || rect.height < 1 { rect.size = defaultSize }
        let best = screens.max { overlap(rect, $0) < overlap(rect, $1) } ?? main
        let shared = rect.intersection(best)
        let screen: CGRect
        if shared.isNull || shared.width < min(minimumVisible.width, rect.width)
            || shared.height < min(minimumVisible.height, rect.height) {
            screen = main
            rect = centered(rect.size, on: main)
        } else {
            screen = best
        }
        rect.size.width = min(max(rect.width, minimumSize.width), screen.width)
        rect.size.height = min(max(rect.height, minimumSize.height), screen.height)
        rect.origin.x = min(max(rect.minX, screen.minX), screen.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, screen.minY), screen.maxY - rect.height)
        return CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(),
                      height: rect.height.rounded())
    }

    /// The visible frames of the current screens, main first.
    @MainActor static var currentScreens: [CGRect] {
        let screens = NSScreen.screens
        guard let main = NSScreen.main ?? screens.first else { return [] }
        return [main.visibleFrame] + screens.filter { $0 !== main }.map(\.visibleFrame)
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = a.intersection(b)
        return shared.isNull ? 0 : shared.width * shared.height
    }

    private static func centered(_ size: CGSize, on screen: CGRect) -> CGRect {
        let width = min(max(size.width, minimumSize.width), screen.width)
        let height = min(max(size.height, minimumSize.height), screen.height)
        return CGRect(x: screen.midX - width / 2, y: screen.midY - height / 2, width: width, height: height)
    }
}
