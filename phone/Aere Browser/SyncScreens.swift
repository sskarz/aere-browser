//
//  SyncScreens.swift
//  Aere Browser (iPhone)
//
//  The Mac's Spaces on the phone, in Settings. Bringing them in is the first run's page (`JoinScreen`).
//

import AereBrowserKit
import Foundation
import SwiftUI

/// In Settings: how it is going.
struct SyncSection: View {
    @Environment(BrowserModel.self) private var model
    @State private var isTurningOff = false
    @State private var isLeaving = false

    var body: some View {
        let sync = model.browser.sync
        Section {
            if sync.isOn {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isLeaving ? "Turning off" : sync.trouble?.words.title ?? (sync.isUpToDate && sync.waiting == 0 ? "Up to date" : "Syncing")).bold()
                    if let detail = sync.trouble?.words.detail { Text(detail).font(.subheadline).soft() }
                }
                .accessibilityElement(children: .combine)
                if sync.needsNewerAere { Text("Some things in iCloud need a newer Aere. Update this app to see them.") }
                Button("Turn Off on This iPhone", role: .destructive) { isTurningOff = true }.disabled(isLeaving)
                    .background {
                        Color.clear.alert("Turn sync off on this iPhone?", isPresented: $isTurningOff) {
                            Button("Turn Off") {
                                isLeaving = true
                                Task {
                                    await sync.turnOff()
                                    isLeaving = false
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("Everything here stays, and so does everything on your Macs.") }
                        .inkButtons()
                    }
            } else {
                if let stopped = sync.stopped { Text(stopped.words) }
                Button("Bring Your Spaces From Your Mac") { model.sheet = .join }
            }
        } header: { Text("Sync") } footer: { Text("Spaces, pinned tabs and Favorites, through your own iCloud. What is open in Today, History and sign-ins stay on this iPhone.") }
    }
}
