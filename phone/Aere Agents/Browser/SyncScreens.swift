//
//  SyncScreens.swift
//  Aere Agents
//
//  (iPhone browser) The Mac's Spaces on the phone: found in the person's iCloud, joined by a press.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct JoinScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var look: PhoneSync.Look?
    @State private var isJoining = false
    @State private var round = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch look {
                    case nil:
                        title("Looking in your iCloud")
                        ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 30)
                    case .found(let spaces, _, let mac): found(spaces, mac)
                    case .nothing:
                        title("Nothing in your iCloud yet")
                        Text("Turn on Sync in Aere on your Mac first: Settings, then Sync. Then come back here.")
                        Text("Both have to use the same Apple Account.").soft()
                    case .trouble(let trouble):
                        title(trouble.words.title)
                        Text(trouble.words.detail)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
            .onPaper()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not Now") { dismiss() }.disabled(isJoining) } }
        }
        .interactiveDismissDisabled(isJoining)
        .task(id: round) {
            look = nil
            let answer = await model.browser.sync.look()
            if !Task.isCancelled { look = answer }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.display).accessibilityAddTraits(.isHeader) }

    @ViewBuilder private func found(_ spaces: [PhoneSync.FoundSpace], _ mac: String?) -> some View {
        title("Your Spaces are already here")
        Text(mac.map { "Found in your iCloud, from \($0)." } ?? "Found in your iCloud.")
        VStack(spacing: 9) {
            ForEach(spaces) { space in
                HStack(spacing: 12) {
                    SpaceDot(look: space.look)
                    Text(space.name).bold().frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(space.tabs) pinned").font(.subheadline).soft()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 54)
                .paperCard(corner: 15)
                .accessibilityElement(children: .combine)
            }
        }
        check("No Aere account", "It travels in your own iCloud.")
        check("What you pin or change here changes on your Macs", "And the other way round.")
        check("Sign-ins stay where they are", "You sign in to sites again on this iPhone.")
    }

    private func check(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: "checkmark").font(.body.bold()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) { Text(title).bold(); Text(detail).font(.subheadline).soft() }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var buttons: some View {
        switch look {
        case nil: EmptyView()
        case .found: BottomBar { Button(isJoining ? "One Moment" : "Start Browsing") { Task { await join() } }.buttonStyle(.inkPrimary).disabled(isJoining) }
        case .nothing, .trouble: BottomBar { Button("Look Again") { round += 1 }.buttonStyle(.inkPrimary) }
        }
    }

    private func join() async {
        isJoining = true
        defer { isJoining = false }
        // Something changed meanwhile, or another account: show what is there now.
        guard await model.browser.sync.turnOn() else { round += 1; return }
        model.tidyPages()
        model.screen = .tabs
        dismiss()
    }
}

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
            } else {
                if let stopped = sync.stopped { Text(stopped.words) }
                Button("Bring Your Spaces From Your Mac") { model.sheet = .join }
            }
        } header: { Text("Sync") } footer: { Text("Spaces, pinned tabs and Favorites, through your own iCloud. What is open in Today, History and sign-ins stay on this iPhone.") }
        .confirmationDialog("Turn sync off on this iPhone?", isPresented: $isTurningOff, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) {
                isLeaving = true
                Task {
                    await sync.turnOff()
                    isLeaving = false
                }
            }
        } message: { Text("Everything here stays, and so does everything on your Macs.") }
    }
}
