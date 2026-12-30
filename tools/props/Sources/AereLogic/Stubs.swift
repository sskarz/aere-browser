import CoreGraphics
import Foundation
import SwiftUI

// Minimal stand-ins for app types the symlinked files mention but the properties don't exercise.

/// From "Aere Browser/Features/Privacy/HTTPSUpgrade/HTTPSUpgradePolicy.swift": remembers schemeless https URLs for
/// the http fallback.
nonisolated enum SchemelessAddresses { static func note(_ url: URL) {} }

/// "Aere Browser/Design/SpaceColorTransition.swift" (the rest of that file is a MainActor timer, not needed).
struct SpaceLook: Equatable {
    var theme: SpaceTheme
    var color: SpaceColor?
}

/// The case list of `BrowserShortcut` from "Aere Browser/BrowserShell/BrowserWindow.swift" (that file is an NSWindow
/// subclass, so it isn't linked here). `BrowserShortcut.all` in ShortcutBindings.swift names every case, so a case
/// added there or removed from the app breaks this build until the list below is updated: copy the cases, nothing
/// else. (A case added to the app enum but not to `.all` would not be noticed here.)
enum BrowserShortcut: Hashable {
    case newTab, openLocation, closeTab, reopenClosedTab, toggleSidebar, reload, stop, back, forward
    case nextTab, previousTab, selectTab(Int)
    case newIncognitoWindow
    case newLittleArc
    case find, findNext, findPrevious, toggleInspector, zoomIn, zoomOut, zoomReset, reader
    case addSplitPane, removeSplitPane
    case showHistory
    case print, savePageAs
    case copyURL, newWindow, closeWindow
    case newNote
    case tidyTabs
    case captureRegion
    case showLibrary
    case summarisePage
    case recentTabs, recentTabsBackward
    case duplicateTab
    case pinTab
    case toggleAgentPane
    case flipProjectSide
    case toggleProjectPanel, searchThreads, goToSidebar
    case openFile, hardReload
    case selectSpace(Int)
}

/// "Aere Browser/Features/Onboarding/AereSettings.swift": only what ShortcutMenuModel and AereTheme read. The
/// properties build their own ShortcutBindings on a scratch UserDefaults suite instead.
@MainActor
final class AereSettings {
    static let shared = AereSettings()
    let shortcuts = ShortcutBindings(defaults: UserDefaults(suiteName: "aere.props.stub") ?? .standard)
    /// Read by `AereTheme.reduceMotion`.
    var alwaysReduceMotion = false
}

/// "Aere Browser/Aere_BrowserApp.swift": the launch flags `AereTheme.reduceMotion` reads.
struct AereLaunchOptions: Sendable {
    static let current = AereLaunchOptions()
    var reduceMotion = false
}

// Drawing helpers SpaceBackdrop calls ("Aere Browser/Design/ScribbleTextures.swift", "ScribblePen.swift"). The
// properties test SpaceColor's data, never its drawing, so these draw nothing.
enum ScribbleTexture {
    static func dots(_ color: CGColor, scale: CGFloat) -> CGImage? { nil }
    static func fillPaper(_ ctx: CGContext, rect: CGRect, dark: Bool, scale: CGFloat, phase: CGPoint = .zero) {}
}

nonisolated enum ScribblePen {
    static func loop(in rect: CGRect, seed: Int, extraTurn: Double = 0.16, tilt: Double = -4, drift: Double = 0.07,
                     wobble: Double = 0.035) -> Path { Path(ellipseIn: rect) }
}
