//
//  BrowserRoot.swift
//  Aere Browser (iPhone)
//
//  Everything the browser shows, and what the app does when it comes and goes.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct BrowserRoot: View {
    @State private var model = BrowserModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let isFirstRun = model.firstRun?.run != nil
        BrowserView()
            .accessibilityHidden(isFirstRun)
            .overlay { if let firstRun = model.firstRun { BrowserFirstRunView(firstRun: firstRun) } }
            .environment(model)
            .withoutSideBar()
            .findsHomeRoom()
            .findsClockCorner()
            // A Mac changed something, or the person did.
            .onChange(of: model.sidebar.items.map(\.id)) { model.tidyPages() }
            .onChange(of: model.sidebar.spaces) { model.tidyPages() }
            .onChange(of: model.isFree, initial: true) { model.showWaitingFile() }
            .onChange(of: phase, initial: true) { _, phase in
                switch phase {
                case .active: model.wake()
                case .background: model.leave()
                default: break
                }
            }
    }
}

private struct BrowserView: View {
    @Environment(BrowserModel.self) private var model

    @Environment(\.horizontalSizeClass) private var width

    private var deletes: String {
        guard let item = model.deleting else { return "" }
        let after = item.feed != nil ? ["What came from the feed goes with it. The feed stays on the web."]
            : [item.kind == .folder ? "What is in it moves out." : nil, model.browser.sync.isOn ? "It goes from your Macs too." : nil].compactMap { $0 }
        return (["Delete \u{201C}\(item.shownTitle)\u{201D}?"] + after).joined(separator: " ")
    }

    var body: some View {
        @Bindable var model = model
        BrowserPanes()
        // Seen where no page is open, and in the bend of a half open phone.
        .background { SpacePaper(look: model.sidebar.space.look).ignoresSafeArea() }
        .onChange(of: width, initial: true) { model.resize(isWide: width == .regular) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in model.turned() }
        .background {
            Color.clear.alert(deletes, isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } }, presenting: model.deleting) { item in
                Button(item.kind == .folder ? "Delete Folder" : "Delete") { model.delete(item.id) }
                Button("Cancel", role: .cancel) {}
            }
            .inkButtons()
        }
        .modifier(Renaming())
        .sheet(item: $model.file) { FileSheet(file: $0.url).fontDesign(.rounded).tint(.signal) }
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: BrowserSettings()
                case .history: HistoryScreen()
                case .join: JoinScreen()
                case .feed: FeedScreen()
                }
            }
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

/// The page, with the tabs and the search coming up over it. Where there is room, the tabs stand beside it.
private struct BrowserPanes: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let isCovered = model.screen == .search || model.isOnTabs
        Panes(showsSide: model.isBesideTabs, sideClearsKeyboard: model.isFinding) { TabsScreen() } main: {
            ZStack {
                PageScreen().accessibilityHidden(isCovered)
                if model.screen == .search || (isCovered && model.page != nil) { PageShade { model.leaveSearch() }.transition(.opacity) }
                if model.isOnTabs { TabsPanel().transition(.move(edge: .bottom)) }
                if model.screen == .search { SearchScreen().transition(.move(edge: .bottom)) }
            }
            .motion(value: model.screen)
            .accessibilityAction(.escape) { if isCovered { model.leaveSearch() } }
        }
        .motion(value: model.isBesideTabs)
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
        if tones.count > 1 { LinearGradient(colors: tones, startPoint: .topLeading, endPoint: .bottomTrailing) } else { tones.first ?? .paper }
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

struct SpaceDot: View {
    let look: PhoneLook
    var side: CGFloat = 22
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Circle().fill(look.dot(dark: scheme == .dark).color).strokeBorder(Color.ink, lineWidth: 1.7).frame(width: side, height: side).accessibilityHidden(true)
    }
}

/// A site's first letter, drawn as a stamp.
struct SiteMark: View {
    let url: URL?
    var title = ""
    /// Where it stands without its name.
    var mark: String?
    /// On paper of its own color it needs another one.
    var paper = Color.card
    @ScaledMetric private var side = 28.0

    var body: some View {
        Text(mark ?? PhonePageRules.letter(for: url, title: title)).font(.system(size: side * 0.5, weight: .heavy, design: .rounded)).foregroundStyle(Color.ink).lineLimit(1).fixedSize()
            .frame(width: side, height: side).background(paper, in: .rect(cornerRadius: side * 0.32, style: .continuous))
            .accessibilityHidden(true)
    }
}
