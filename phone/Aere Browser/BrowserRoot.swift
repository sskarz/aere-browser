//
//  BrowserRoot.swift
//  Aere Browser (iPhone)
//
//  Everything the browser shows, and what the app does when it comes and goes.
//

import AereBrowserKit
import AppIntents
import CoreSpotlight
import Foundation
import QuickLook
import SwiftUI
import UIKit

struct BrowserRoot: View {
    @State private var model = BrowserModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let isFirstRun = model.firstRun?.run != nil
        BrowserView()
            .accessibilityHidden(isFirstRun)
            .overlay { if let firstRun = model.firstRun { BrowserFirstRunView(firstRun: firstRun) } }
            .background { BrowserKeys() }
            .environment(model)
            .withoutStrip()
            .findsHomeRoom()
            .findsClockCorner()
            // A Mac changed something, or the person did.
            .onChange(of: model.sidebar.items.map(\.id)) { model.tidyPages() }
            .onChange(of: model.sidebar.spaces) { model.tidyPages() }
            .background { AppLookHolder(look: model.browser.look).accessibilityHidden(true) }
            .onChange(of: model.browser.shelf.marks) { model.writeMarks() }
            .onChange(of: model.browser.look) { model.followLook() }
            .onChange(of: model.browser.websitesMatch) { model.followLook() }
            .onChange(of: model.isFree, initial: true) { model.askToAdd(); model.showWaitingFile(); model.offerDeletedSpace() }
            .onChange(of: model.browser.sync.deletedSpaces) { model.offerDeletedSpace() }
            .onChange(of: model.note == nil) { model.offerDeletedSpace() }
            .onChange(of: model.offered, initial: true) { model.handoff.offer(model.offered) }
            .onContinueUserActivity(CSSearchableItemActionType) { model.opensFound($0) }
            .onOpenURL { $0.isFileURL ? model.opens($0) : model.arrives($0) }
            .onChange(of: model.firstRun?.holdsLinks) { model.showArrived() }
            .onChange(of: model.browser.shelf.notes, initial: true) { model.tellSystemSearch() }
            .onChange(of: model.sidebar) { model.tellSystemSearch() }
            // Siri knows the Spaces by name.
            .onChange(of: model.sidebar.keptSpaces.map { [$0.id.uuidString, $0.name] }, initial: true) { if !model.isDemo { AereShortcuts.updateAppShortcutParameters() } }
            .onContinueUserActivity(PageHandoff.type) { model.continues($0) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { model.continues($0) }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .active: model.wake()
                case .background: model.leave()
                default: break
                }
            }
    }
}

/// System, Light or Dark, for all of the window: also what iOS shows in it, and the pages.
private struct AppLookHolder: UIViewRepresentable {
    let look: AppLook

    func makeUIView(context: Context) -> AppLookView { AppLookView() }
    func updateUIView(_ view: AppLookView, context: Context) { view.look = look }
}

private final class AppLookView: UIView {
    var look = AppLook.system { didSet { if look != oldValue { apply(isSoft: true) } } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        apply(isSoft: false)
    }

    private func apply(isSoft: Bool) {
        guard let window else { return }
        let style: UIUserInterfaceStyle = switch look {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        guard window.overrideUserInterfaceStyle != style else { return }
        // One goes over into the other, as when iOS changes it. (The pages and SwiftUI take a few frames.)
        let old = isSoft ? window.snapshotView(afterScreenUpdates: false) : nil
        window.overrideUserInterfaceStyle = style
        guard let old else { return }
        old.isUserInteractionEnabled = false
        old.accessibilityElementsHidden = true
        window.addSubview(old)
        UIView.animate(withDuration: 0.3, delay: 0.1, options: [.curveEaseInOut, .allowUserInteraction]) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }
    }
}

private struct BrowserView: View {
    @Environment(BrowserModel.self) private var model

    @Environment(\.horizontalSizeClass) private var width
    @State private var room: CGFloat?
    /// Before anything is laid out: the tabs are where they belong from the first frame on.
    private static var firstWidth: CGFloat { UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.effectiveGeometry.coordinateSpace.bounds.width }.first ?? 0 }
    private struct Room: Equatable {
        let width: CGFloat
        let isOpen: Bool
    }

    private var deletes: String {
        guard let item = model.deleting else { return "" }
        let after = item.feed != nil ? ["What came from the feed goes with it. The feed stays on the web."]
            : [item.kind == .folder ? "What is in it moves out." : nil, model.browser.sync.isOn ? "It goes from your Macs too." : nil].compactMap { $0 }
        return (["Delete \u{201C}\(item.shownTitle)\u{201D}?"] + after).joined(separator: " ")
    }

    private var deletesSpace: String {
        guard let space = model.deletingSpace else { return "" }
        let hasPins = model.sidebar.pinned(in: space.id).contains { $0.feed == nil }, name = "\u{201C}\(space.name)\u{201D}"
        // Nothing on the phone shows a profile that has no Space. Only a Mac can make one in it.
        let last = model.sidebar.onlyProfile(of: space.id).map { "The Favorites and sign-ins of \u{201C}\($0.name)\u{201D} are only in this Space. A Mac can bring them back." }
        return ["Delete \(name)\(hasPins ? " and its pinned tabs" : "")?", model.browser.sync.isOn ? hasPins ? "They go from your Macs too." : "It goes from your Macs too." : nil, last].compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        @Bindable var model = model
        BrowserStageView()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0; model.turned() }
        .onChange(of: Room(width: room ?? Self.firstWidth, isOpen: width == .regular), initial: true) { _, room in model.resize(isOpen: room.isOpen, width: room.width) }
        .background {
            Color.clear.alert(deletes, isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } }, presenting: model.deleting) { item in
                Button(item.kind == .folder ? "Delete Folder" : "Delete") { model.delete(item.id) }
                Button("Cancel", role: .cancel) {}
            }
            .inkButtons()
        }
        .background {
            Color.clear.alert(deletesSpace, isPresented: Binding { model.deletingSpace != nil } set: { if !$0 { model.deletingSpace = nil } }, presenting: model.deletingSpace) { space in
                Button("Delete Space") { model.deleteSpace(space.id) }
                Button("Cancel", role: .cancel) {}
            }
            .inkButtons()
        }
        .background {
            Color.clear.alert(model.adding.map { model.question(about: $0) } ?? "", isPresented: Binding { model.adding != nil } set: { if !$0 { model.adding = nil } }, presenting: model.adding) { share in
                Button("Add") { model.add(share) }
                Button("Cancel", role: .cancel) {}
            }
            .inkButtons()
        }
        .modifier(Renaming())
        .quickLookPreview(Binding { model.file.flatMap { model.downloads.files.url(of: $0) } } set: { if $0 == nil { model.closeFile() } })
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: BrowserSettings()
                case .library: LibraryScreen()
                case .downloads: NewestDownloads()
                case .join: JoinScreen()
                case .feed: FeedScreen()
                }
            }
            // (Spaces that are on their way in aren't to be left by a key.)
            .background { if sheet != .join { SheetKeys() } }
            .fontDesign(.rounded)
            .tint(.signal)
        }
    }
}

private struct Renaming: ViewModifier {
    @State private var name = ""
    /// As with a page's question: the box comes once its field has the right name.
    @State private var shown: PhoneItem?
    @Environment(BrowserModel.self) private var model

    func body(content: Content) -> some View {
        content.background {
            Color.clear.alert(model.isNaming ? "New Folder" : "Rename", isPresented: Binding { shown != nil } set: { if !$0 { model.renaming = nil } }, presenting: shown) { item in
                TextField("Name", text: $name)
                Button("Save") { model.browser.change { $0.rename(item.id, to: name) } }
                Button("Cancel", role: .cancel) {}
            }
            .inkButtons()
        }
        .onChange(of: model.renaming?.id, initial: true) {
            shown = nil
            guard let item = model.renaming else { return }
            // (Nothing typed: it stays "Folder".)
            name = model.isNaming ? "" : item.shownTitle
            Task { if model.renaming?.id == item.id { shown = item } }
        }
    }
}

// MARK: - A Space's color

extension PhoneLook.Tone {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

/// Behind everything, in the Space's color.
struct SpacePaper: View {
    let look: PhoneLook
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tones = look.page(dark: look.isDark(scheme == .dark)).map(\.color)
        ZStack {
            if tones.count > 1 { LinearGradient(colors: tones, startPoint: .topLeading, endPoint: .bottomTrailing) } else { tones.first ?? .paper }
            SpaceGrainOverlay(amount: look.grain)
        }
    }
}

/// A Space can be dark while the phone is light, and the other way round. What is drawn on its color follows it.
struct SpaceInk: ViewModifier {
    let look: PhoneLook
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.environment(\.colorScheme, look.isDark(scheme == .dark) ? .dark : .light) }
}

extension View {
    /// Said less loudly, on a Space's color. (`soft` is for paper.)
    func softOnSpace() -> some View { foregroundStyle(Color.ink.opacity(0.8)) }
}
