//
//  BrowserRoot.swift
//  Aere Agents
//
//  (iPhone browser) The browser, and the agents in its place when the person goes there. Both stay as they were left.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct BrowserRoot<Agents: View>: View {
    @ViewBuilder let agents: Agents
    @State private var model = BrowserModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if model.isShowingAgents { agents.transition(.opacity) } else { BrowserView().transition(.opacity) }
        }
        .environment(model)
        .withoutSideBar()
        .findsHomeRoom()
        .findsClockCorner()
        .motion(value: model.isShowingAgents)
        // A Mac changed something, or the person did. Also while the agents are on screen.
        .onChange(of: model.sidebar.items.map(\.id)) { model.tidyPages() }
        .onChange(of: model.sidebar.spaces) { model.tidyPages() }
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

    var body: some View {
        @Bindable var model = model
        BrowserPanes()
        // Seen where no page is open, and in the bend of a half open phone.
        .background { SpacePaper(look: model.sidebar.space.look).ignoresSafeArea() }
        .onChange(of: width, initial: true) { model.resize(isWide: width == .regular) }
        .confirmationDialog("Delete \u{201C}\(model.deleting?.shownTitle ?? "")\u{201D}?", isPresented: Binding { model.deleting != nil } set: { if !$0 { model.deleting = nil } },
                            titleVisibility: .visible, presenting: model.deleting) { item in
            Button(item.kind == .folder ? "Delete Folder" : "Delete", role: .destructive) { model.delete(item.id) }
        } message: { item in
            Text([item.kind == .folder ? "What is in it moves out." : nil, model.browser.sync.isOn ? "It goes from your Macs too." : nil].compactMap { $0 }.joined(separator: " "))
        }
        .modifier(Renaming())
        .sheet(item: $model.file) { FileSheet(file: $0.url).fontDesign(.rounded).tint(.signal) }
        .sheet(item: $model.sheet, onDismiss: { model.afterSheet?(); model.afterSheet = nil }) { sheet in
            Group {
                switch sheet {
                case .hand: HandScreen()
                case .settings: BrowserSettings()
                case .history: HistoryScreen()
                case .join: JoinScreen()
                }
            }
            .fontDesign(.rounded)
            .tint(.signal)
        }
    }
}

private struct Renaming: ViewModifier {
    @State private var name = ""
    @Environment(BrowserModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert("Rename", isPresented: Binding { model.renaming != nil } set: { if !$0 { model.renaming = nil } }, presenting: model.renaming) { item in
                TextField("Name", text: $name)
                Button("Save") { model.browser.change { $0.rename(item.id, to: name) } }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: model.renaming?.id) { if let item = model.renaming { name = item.shownTitle } }
    }
}

/// The page, with the tabs and the search coming up over it. Where there is room, the tabs stand beside it.
private struct BrowserPanes: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let isCovered = model.screen == .search || model.isOnTabs
        Panes(showsSide: model.isBesideTabs) { TabsScreen() } main: {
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

extension View {
    /// Screens fade over quickly, and not at all for people who asked for less motion.
    func motion(value: some Equatable) -> some View { modifier(Motion(value: value)) }
}

private struct Motion<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var isReduced
    func body(content: Content) -> some View { content.animation(isReduced ? nil : .snappy(duration: 0.2), value: value) }
}
