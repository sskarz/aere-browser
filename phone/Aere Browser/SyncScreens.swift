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
struct SyncCard: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show
    @State private var isTurningOff = false
    @State private var isLeaving = false

    var body: some View {
        let sync = model.browser.sync
        SettingsCard("Sync") {
            if sync.isOn {
                status(of: sync)
                if sync.needsNewerAere { note("Some things in iCloud need a newer Aere. Update this app to see them.") }
                SettingsSwitch(.tabs, "Open Tabs", stamp: .sync, isOn: Binding { sync.sharesTabs } set: { sync.setSharesTabs($0) }) { .sync(isOn: true, tabs: $0, isBusy: sync.isBusy) }
                SettingsButton(.power, "Turn Off on This iPhone", stamp: .sync) { isTurningOff = true }.disabled(isLeaving)
            } else {
                if let stopped = sync.stopped { note(stopped.words) }
                SettingsButton(.laptop, "Bring Your Spaces From Your Mac", stamp: .sync) { model.sheet = .join }
            }
        }
        .onChange(of: sync.scene) { show.follow(sync.scene) }
        .onChange(of: sync.isOn) { show.play(sync.scene) }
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
    }

    private func status(of sync: PhoneSync) -> some View {
        let words = isLeaving ? "Turning off" : sync.trouble?.words.title ?? (sync.isBusy ? "Syncing" : "Up to date"), isMoving = isLeaving || sync.isBusy
        return HStack(spacing: 12) {
            ZStack {
                if isMoving { LoopMark(side: 20).transition(.opacity) } else if sync.trouble != nil { NeedDot().transition(.opacity) } else { PenMark(.check, side: 24, weight: 2.8).foregroundStyle(Color.moss).transition(.scale(scale: 0.4).combined(with: .opacity)) }
            }
            .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(words).bold().contentTransition(.opacity)
                if let detail = sync.trouble?.words.detail, !isLeaving { Text(detail).font(.subheadline).soft() }
            }
            .foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.fade, value: words)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
        .accessibilityElement(children: .combine)
    }

    private func note(_ words: String) -> some View { Text(words).foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading).padding(14) }
}

extension PhoneSync {
    /// Something is on its way, and nothing is wrong.
    var isBusy: Bool { isOn && trouble == nil && !(isUpToDate && waiting == 0) }
    var scene: SettingsScene { .sync(isOn: isOn, tabs: sharesTabs, isBusy: isBusy) }
}
