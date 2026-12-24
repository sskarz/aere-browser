//
//  AereBrowserApp.swift
//  Aere Browser (iPhone)
//
//  (2026-12-23) The browser for iPhone: the Mac's Spaces, pinned tabs and Favorites, with the web pages in them (docs/features/iphone-browser.md).
//  The agents have an app of their own, Aere Agents. Neither knows of the other.
//

import Foundation
import SwiftUI

@main
struct AereBrowserApp: App {
    var body: some Scene {
        WindowGroup { BrowserRoot().fontDesign(.rounded).tint(.signal) }
    }
}
