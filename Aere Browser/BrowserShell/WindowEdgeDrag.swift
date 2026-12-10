//
//  WindowEdgeDrag.swift
//  Aere Browser
//
//  While the sidebar floats (collapsed or compact) the page card fills the window inside a thin even edge, and that
//  edge is where the window is held: a drag moves the window, a double click does what the system's "Double-click
//  a window's title bar to" setting says (zoom, minimize or nothing), as Arc does with its sidebar hidden.
//  Resizing at the very window edge is the window's own and never reaches the view.
//
//  The real app hands the drag to `NSWindow.performDrag(with:)` (so macOS tiling and snapping work). That call runs
//  its own event loop until the button is released, which a test cannot drive, so under the XCTest host the same
//  drag is tracked here from the events' window coordinates.
//

import AppKit
import Foundation

/// What a double click on the window's drag area does.
enum TitleBarDoubleClickAction: Equatable {
    case zoom
    case minimize
    case none

    /// From `AppleActionOnDoubleClick` ("Maximize" / "Minimize" / "None"; absent = zoom), falling back to the older
    /// `AppleMiniaturizeOnDoubleClick` switch.
    static func current(defaults: UserDefaults = .standard) -> TitleBarDoubleClickAction {
        resolve(action: defaults.string(forKey: "AppleActionOnDoubleClick"),
                legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
    }

    /// The two settings' meaning (a suite also reads the owner's global domain, so tests use this directly).
    static func resolve(action: String?, legacyMinimize: Bool) -> TitleBarDoubleClickAction {
        switch action {
        case "Minimize": return .minimize
        case "None": return TitleBarDoubleClickAction.none
        case "Maximize", "Fill": return .zoom
        default: return legacyMinimize ? .minimize : .zoom
        }
    }
}

/// The edge drag's state and its test hooks.
struct WindowEdgeDrag {
    /// A drag tracked here (test host only): where the press was in window coordinates and the window's origin then.
    var start: (location: NSPoint, origin: NSPoint)?
    /// Reads the system setting (tests replace it).
    var action: () -> TitleBarDoubleClickAction = { .current() }
    /// Performs the action (tests record it instead; nil = the real window call).
    var perform: ((TitleBarDoubleClickAction) -> Void)?
    private(set) var doubleClicks = 0

    mutating func countDoubleClick() { doubleClicks += 1 }
}

extension BrowserRootView {
    func edgeMouseDown(_ event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            edgeDrag.countDoubleClick()
            let action = edgeDrag.action()
            if let perform = edgeDrag.perform { perform(action); return }
            switch action {
            case .zoom: window.zoom(nil)
            case .minimize: window.miniaturize(nil)
            case .none: break
            }
            return
        }
        if AereLaunchOptions.current.isXCTestHost {
            edgeDrag.start = (event.locationInWindow, window.frame.origin)
        } else {
            window.performDrag(with: event)
        }
    }

    func edgeMouseDragged(_ event: NSEvent) {
        guard let start = edgeDrag.start, let window else { return }
        let dx = event.locationInWindow.x - start.location.x
        let dy = event.locationInWindow.y - start.location.y
        window.setFrameOrigin(NSPoint(x: start.origin.x + dx, y: start.origin.y + dy))
    }

    func edgeMouseUp() {
        edgeDrag.start = nil
    }
}

extension BrowserRootView {
    /// The width while a handle drag is in progress: this window only, limited to what the window allows. It is
    /// saved (and every other window follows) when the drag ends.
    var liveSidebarWidth: CGFloat {
        get { sidebarWidth }
        set { sidebarWidth = SidebarWidth.clamp(newValue, windowWidth: bounds.width) }
    }

    func sidebarResizeEnded(changed: Bool) {
        // A drag that folded the sidebar away kept its handle up until now.
        resizeHandle.isHidden = sidebar.isHidden
        guard changed else { return }
        AereSettings.shared.setSidebarWidth(sidebarWidth)
    }
}
