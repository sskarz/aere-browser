//
//  AereBrowserApp.swift
//  Aere Browser (iPhone)
//
//  (2026-12-23) The browser for iPhone: the Mac's Spaces, pinned tabs and Favorites, with the web pages in them (docs/features/iphone-browser.md).
//  The agents have an app of their own, Aere Agents. Neither knows of the other.
//

import AVFAudio
import Foundation
import SwiftUI

@main
struct AereBrowserApp: App {
    /// A video may go on in iOS's small window while the app is away. (Nothing begins here: it cuts off no music.)
    init() { try? AVAudioSession.sharedInstance().setCategory(.playback) }

    var body: some Scene {
        WindowGroup { BrowserRoot().fontDesign(.rounded).tint(.signal) }.commands { SettingsKey() }
    }
}
