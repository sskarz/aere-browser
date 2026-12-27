//
//  PrivateLock.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) Whoever comes back to private tabs shows who they are first, as on the Mac: they are locked when the app is left. The rest of the
//  browser isn't. Until then a window lies over them, and their list is drawn without a row.
//

import AereBrowserKit
import Foundation
import LocalAuthentication
import SwiftUI
import UIKit

extension BrowserModel {
    static let lockKey = "browser.locksPrivate"
    static var canLock: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// While they are locked it takes the owner to turn it off.
    func setLocksPrivate(_ on: Bool) {
        guard on || !isPrivateLocked else { return askWhoItIs { [weak self] in self?.setLocksPrivate(false) } }
        UserDefaults.standard.set(on, forKey: Self.lockKey)
        locksPrivate = on
    }

    func isLocked(_ space: UUID) -> Bool { isPrivateLocked && sidebar.isPrivate(space: space) }

    /// Something private is on screen or open: a tab's page, a file from one (over whatever Space), or the box for a tab's name.
    var showsPrivate: Bool { sidebar.isPrivate || file.map(downloads.files.isPrivate) == true || renaming.map { sidebar.isPrivate($0) } == true }

    /// The app is left. A phone without a passcode has nothing to ask for.
    func lockPrivate() {
        if sidebar.hasPrivate || showsPrivate, locksPrivate, Self.canLock { isPrivateLocked = true }
    }

    /// The cover goes, or the person is asked as soon as the app is in front (`wake`): before that iOS doesn't.
    func cameBackToPrivate() {
        guard isPrivateLocked, showsPrivate else { return uncoverPrivate() }
        // (iOS may have taken the app's scene away meanwhile, and the cover with it.)
        if cover?.windowScene?.activationState ?? .unattached == .unattached {
            uncoverPrivate()
            coverPrivate()
        }
        asksOnReturn = true
    }

    /// The person went to their private tabs, or away from them.
    func showLock() {
        guard UIApplication.shared.applicationState != .background else { return }
        if isPrivateLocked, showsPrivate {
            guard cover == nil else { return }
            coverPrivate()
            askWhoItIs()
        } else if cover != nil { uncoverPrivate() }
    }

    func askWhoItIs(then: @escaping () -> Void = {}) {
        guard isPrivateLocked, !isAsking else { return }
        isAsking = true
        Task {
            let isOwner = (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your private tabs")) == true
            isAsking = false
            guard isOwner else { return }
            unlocked()
            then()
        }
    }

    private func unlocked() {
        isPrivateLocked = false
        // (The app may have been left again meanwhile: then it stays covered for iOS's picture.)
        if UIApplication.shared.applicationState != .background { uncoverPrivate() }
        showWaitingFile()
        offerDeletedSpace()
    }

    /// Without showing who it is: the other Spaces are there for everyone who holds the phone.
    func leavePrivate() {
        closePrivateThings { [self] in
            if sidebar.isPrivate { go(to: sidebar.keptSpace.id) }
            showLock()
            showTabs()
        }
    }

    /// A file from a private tab, or a box about one, goes first: the cover stays until it is really gone.
    func closePrivateThings(then: @escaping () -> Void) {
        guard showsPrivate, isPrivateLocked else { return then() }
        let isBare = file == nil && renaming == nil
        dismissNote()
        renaming = nil
        sheet = nil
        guard !isBare else { return then() }
        closeFile()
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            then()
        }
    }
}

/// Over private tabs, while the app is away or they are locked.
struct PrivateCover: View {
    let look: PhoneLook
    @Environment(BrowserModel.self) private var model
    var body: some View {
        VStack(spacing: 30) {
            PrivateMark()
            if model.isPrivateLocked {
                VStack(spacing: 12) {
                    Button("Unlock") { model.askWhoItIs() }.buttonStyle(.inkPrimary)
                    Button("Other Spaces") { model.leavePrivate() }.buttonStyle(.word)
                }
                .frame(maxWidth: 260)
                .transition(.opacity)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(SpaceInk(look: look))
        .background { SpacePaper(look: look).ignoresSafeArea() }
        .fontDesign(.rounded)
        .animation(.fade, value: model.isPrivateLocked)
        .accessibilityAddTraits(.isModal)
    }
}

struct PrivateMark: View {
    var body: some View { Image(systemName: "theatermasks.fill").font(.system(size: 54, weight: .bold)).foregroundStyle(Color.ink).frame(maxWidth: .infinity).accessibilityLabel("Private Tabs, Locked") }
}
