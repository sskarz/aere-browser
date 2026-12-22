//
//  MacScreenshots.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) Notices that the Mac's own screenshot (⇧⌘3, ⇧⌘4, ⇧⌘5) was used while a window of
//  Aere was in front: macOS starts a small app for it (`com.apple.screencaptureui`) and quits it when the picture is out of
//  the way. That needs no permission and says nothing about the picture, not even whether one was taken: a cancelled one looks
//  the same, and a second one while that app still runs isn't seen at all. (Tried on macOS 27.3, 2026-12-22.)
//

import AppKit

@MainActor
final class MacScreenshots {
    static let shared = MacScreenshots()
    private static let app = "com.apple.screencaptureui"

    private var watch: NSKeyValueObservation?
    private var isRunning = false
    /// The window that was in front when it started.
    private weak var window: BrowserWindowController?

    func start() {
        guard watch == nil, !AereLaunchOptions.current.isXCTestHost else { return }
        isRunning = Self.isUp
        // (The list of running apps can be watched; the launch and quit notifications never come for this one.)
        watch = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    MacScreenshots.shared.changed(isRunning: MacScreenshots.isUp, front: MacScreenshots.front)
                }
            }
        }
    }

    /// (`runningApplications(withBundleIdentifier:)` says for moments at a time that a running app isn't there: the card came
    /// while the picture was still being taken.)
    private static var isUp: Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == app } }

    private static var front: BrowserWindowController? {
        NSApp.isActive ? AereAppController.shared.browserControllers.first { $0.window?.isKeyWindow == true } : nil
    }

    /// The tip waits until it is over: before that its card would be in the picture.
    func changed(isRunning: Bool, front: @autoclosure () -> BrowserWindowController?) {
        guard isRunning != self.isRunning else { return }
        self.isRunning = isRunning
        if isRunning {
            window = front()
        } else {
            window?.tipMacScreenshot()
            window = nil
        }
    }
}
