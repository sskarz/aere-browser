//
//  Shell.swift
//  Aere Agents
//
//  The sidebar, the page and the threads beside it, and the buttons that lie over them (docs/features/iphone-look.md, "Aere Agents"). On an
//  iPhone the page is pushed aside by the sidebar. On an open iPhone Duo on its side two of the three are beside each other. With iOS's strip at the
//  side the buttons are in there, below the clock.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// From the edge of what iOS leaves the app.
private struct ShellPlan: Equatable {
    var side: CGFloat
    var page: (x: CGFloat, width: CGFloat)
    var panel: (x: CGFloat, width: CGFloat)

    init(width all: CGFloat, bend: CGRect?, isWide: Bool, hasSide: Bool, hasPanel: Bool, isLarge: Bool) {
        // Half open like a book: one on each half, and nothing in the bend.
        let bend = isWide ? bend : nil, wish = isWide ? min(isLarge ? 340 : 312, all * 0.42) : min(isLarge ? 360 : 326, all - 64)
        let across = hasSide ? bend?.minX ?? wish : wish
        let start = hasSide ? bend?.maxX ?? across : 0, middle = bend?.minX ?? (all / 2).rounded(), after = bend?.maxX ?? middle
        side = across
        page = (start, (hasPanel ? middle : all) - start)
        panel = (after, all - after)
    }

    static func == (a: ShellPlan, b: ShellPlan) -> Bool { a.side == b.side && a.page == b.page && a.panel == b.panel }
}

struct Shell: View {
    /// How far the sidebar is out while a finger holds it, 0 to 1.
    @State private var held: CGFloat?
    /// With a real keyboard iOS shows only a small bar, which stays.
    @State private var hasSmallBar = false
    @State private var turning: Task<Void, Never>?
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.clockCorner) private var corner
    @Environment(\.clockStrip) private var strip
    @Environment(\.homeRoom) private var homeRoom

    var body: some View {
        let isWide = app.isWide, hasSide = app.hasSide, panel = app.panel, isArtifact = app.isShowingArtifact()
        // Read here, not in the room of the page below, which is worked out again in the moment that the keyboard goes.
        let lead = app.lead, acts = app.acts, _ = app.turns
        let out = isArtifact ? 0 : isWide ? 0 : held ?? (app.isSideOut ? 1 : 0), shift = isCalm ? 0 : out
        GeometryReader { space in
            let showsPanel = panel?.isEmpty == false && !isArtifact
            let plan = ShellPlan(width: space.size.width, bend: space.upright, isWide: isWide, hasSide: isArtifact ? false : hasSide, hasPanel: showsPanel, isLarge: textSize.isAccessibilitySize)
            let hidesPageStack = isArtifact && panel != nil
            ZStack(alignment: .topLeading) {
                Sidebar(isOut: hasSide || app.isSideOut, isSeen: hasSide || app.isSideOut || held != nil)
                    .frame(width: plan.side)
                    .background(Color.card.ignoresSafeArea())
                    .overlay(alignment: .trailing) { if isWide { edge } }
                    .offset(x: isArtifact ? -plan.side - 90 : isWide ? (hasSide ? 0 : -plan.side - 90) : (shift - 1) * plan.side * (isCalm ? 0 : 0.3))
                    // With less motion it only fades in, over the page.
                    .opacity(isArtifact ? 0 : isCalm && !isWide ? out : 1)
                    .zIndex(isCalm && !isWide ? 2 : 0)
                    .allowsHitTesting(!isArtifact && (hasSide || app.isSideOut))
                    .accessibilityHidden(isArtifact || (!hasSide && !app.isSideOut))

                TabPages(tab: app.tab)
                    .environment(\.rowButtons, buttons(ofPanel: false, on: plan.page.width, lead, acts))
                    .environment(\.barLift, hasTabs ? TabMarks.room(hasNames) : 0)
                    .environment(\.barWidest, width == .regular ? 560 : Floating.widest)
                    // To the edge of the screen, below iOS's strip too: pushed aside, away from that edge, iOS would take the strip's width off it a second time,
                    // and all of it be laid out anew on the way.
                    .frame(width: plan.page.width + (isWide ? 0 : space.safeAreaInsets.trailing))
                    .background((app.isDarkPage ? TerminalPage.paper : Color.paper).ignoresSafeArea())
                    .overlay(alignment: .leading) { if !isWide { edge.opacity(min(1, shift * 8)) } }
                    .overlay {
                        Color.black.opacity(0.3 * out).ignoresSafeArea().allowsHitTesting(app.isSideOut).onTapGesture { app.toggleSide() }.accessibilityHidden(true)
                    }
                    .offset(x: isWide ? plan.page.x : shift * plan.side)
                    .zIndex(1)
                    .opacity(hidesPageStack ? 0 : 1)
                    .allowsHitTesting(!hidesPageStack)
                    .accessibilityHidden(out > 0 || hidesPageStack)

                if let panel, let first = panel.first {
                    PanelPages(threads: first)
                        .environment(\.rowButtons, buttons(ofPanel: true, on: plan.panel.width, lead, acts))
                        .frame(width: isArtifact ? plan.page.width : plan.panel.width)
                        .background((app.isTerminalInPanel ? TerminalPage.paper : Color.paper).ignoresSafeArea(edges: app.isTerminalInPanel ? [.vertical, .trailing] : .all))
                        .animation(.fade, value: app.isTerminalInPanel)
                        .overlay(alignment: .leading) { if !isArtifact { edge } }
                        .offset(x: isArtifact ? plan.page.x : plan.panel.x)
                        .transition(isCalm ? .opacity : .offset(x: plan.panel.width + 110))
                        .zIndex(3)
                }
            }
            // All of it: beside each other none of them is as wide, and the buttons would be measured from the page's edge.
            .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
            .background {
                if app.isDarkPage {
                    TerminalPage.paper.ignoresSafeArea()
                } else if app.isTerminalInPanel, strip == .trailing {
                    ZStack(alignment: .trailing) {
                        Color.paper
                        TerminalPage.paper.frame(width: max(0, space.size.width - plan.panel.x) + space.safeAreaInsets.trailing)
                    }
                    .ignoresSafeArea()
                }
            }
            .animation(.fade, value: app.isTerminalInPanel)
            .overlay { if !app.hasOwnMarks { ShellMarks(plan: plan, out: out, hasTabs: hasTabs, hasNames: hasNames, lead: lead, acts: acts).transition(.opacity) } }
            // Until a bar on it is as low as it is without: a finger may pull it down slowly. With a real keyboard only iOS's small bar is there,
            // which stays. (Never at rest: some iPhones keep more room at the bottom than that.)
            .environment(\.topRow, strip != nil ? .free : corner.map { TopRow(corner: $0, isInPane: true) })
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
                guard let frame = $0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let screen = $0.object as? UIScreen else { return }
                hasSmallBar = screen.coordinateSpace.bounds.maxY - frame.minY < 140
            }
            .environment(\.isOverKeyboard, space.safeAreaInsets.bottom > homeRoom + 1
                && (space.safeAreaInsets.bottom + 8 > Floating.belowBar(homeRoom) + (hasTabs ? TabMarks.room(hasNames) : 0) + Floating.line || hasSmallBar))
            .environment(\.clockRoom, space.safeAreaInsets.top)
            .environment(\.keyboardHeight, max(0, space.safeAreaInsets.bottom - homeRoom))
            .gesture(FingerPan(begins: begins, moved: { _, by in moved(by.width / plan.side) }, ended: { _, _, speed in ended(speed.width) }))
            .animation(Feel.page.moving(isCalm), value: app.isSideOut)
            .animation(Feel.page.moving(isCalm) ?? .fade, value: hasSide)
            .animation(Feel.page.moving(isCalm) ?? .fade, value: panel == nil)
            .animation(Feel.page.moving(isCalm) ?? .fade, value: app.fillsPage)
            .animation(Feel.page.moving(isCalm) ?? .fade, value: isArtifact)
            // Folded or opened.
            .animation(Feel.page.moving(isCalm), value: isWide)
            .onChange(of: width == .regular && space.size.width >= Panes.leastWidth && !app.shown.links.isEmpty, initial: true) { _, isWide in
                // The threads go to the other side, or over the page: made anew there. (Their search doesn't go along.)
                let moves = app.isWide != isWide && app.path.contains(where: \.isBeside)
                if moves {
                    Keyboard.putAway()
                    app.searchesPage = false
                }
                // Behind the page nobody sees what is written.
                if !isWide, app.naming?.place == .side { Keyboard.putAway() }
                @MainActor func change() {
                    // At once: iOS's own way of bringing a page in stops half way when the screen changes its size in it.
                    var now = Transaction()
                    now.disablesAnimations = moves
                    withTransaction(now) { app.isWide = isWide }
                    app.isSideOut = false
                }
                turning?.cancel()
                // While iOS turns the screen it would also move what is made anew into its place, from nothing: a moment later it doesn't.
                if moves, width == .regular { turning = Task { if !Task.isCancelled { change() } } } else { change() }
            }
        }
        .withoutClock(app.hasOwnMarks)
        // Seen in the bend of a half open phone.
        .background(Color.paper.ignoresSafeArea())
        .onChange(of: app.shown.needs, initial: true) { app.deck.look(at: app.shown.needs) }
    }

    private var edge: some View { Color.ink.frame(width: Ink.line).ignoresSafeArea().accessibilityHidden(true) }

    /// In a row below the page. With iOS's strip they are always in there, in the same place closed and open, and on a wide phone without it the sidebar has the same.
    private var hasTabs: Bool { strip == nil && !app.hasSide && !app.fillsPage }
    /// An iPhone held upright has the width for them, and the height.
    private var hasNames: Bool { width == .compact && height == .regular }

    /// What `ShellMarks` puts over each of them, and the clock.
    private func buttons(ofPanel: Bool, on width: CGFloat, _ lead: ShellAct?, _ acts: [ShellAct]) -> RowButtons {
        let count = (app.isWide && !app.hasSide ? 1 : 0) + (strip == nil && lead != nil ? 1 : 0)
        let clearance = PhoneTopBarLayout.horizontalClearance(
            paneWidth: width,
            hasStrip: strip != nil,
            cornerWidth: corner?.size.width ?? 0,
            isCornerLeading: corner?.isLeading == true,
            hasSidebar: app.hasSide,
            leadingPillCount: count,
            trailingActionCount: acts.count,
            isPanel: ofPanel,
            hasPanel: app.panel?.isEmpty == false
        )
        return RowButtons(leading: clearance.leading, trailing: clearance.trailing, isFull: clearance.isFull)
    }

    // MARK: The finger that pulls it out

    private func begins(_ way: FingerPan.Way, _ direction: CGFloat) -> Bool {
        guard !app.isWide, way == .sideways, app.setup == nil else { return false }
        // From any other page the finger goes back.
        return app.isSideOut ? direction < 0 : direction > 0 && app.path.isEmpty
    }

    private func moved(_ by: CGFloat) { followFinger { held = min(1, max(0, (app.isSideOut ? 1 : 0) + by)) } }

    private func ended(_ speed: CGFloat) {
        let isOut = speed > 300 || (speed > -300 && (held ?? 0) > 0.5)
        withAnimation(Feel.page.moving(isCalm) ?? .fade) {
            // (This first: it puts the keyboard away, and iOS lays the page out in that.)
            app.isSideOut = isOut
            held = nil
        }
        if isOut { app.stopWriting() }
    }
}

// MARK: - The pages

/// Those of one tab, over each other.
private struct TabPages: View {
    let tab: Tab
    var body: some View {
        ZStack { TabStack(tab: tab).id(tab).transition(.opacity) }.animation(.easeOut(duration: 0.17), value: tab)
    }
}

private struct TabStack: View {
    let tab: Tab
    private let app = AppModel.shared

    var body: some View {
        NavigationStack(path: Binding { app.stack(of: tab) } set: { app.setStack($0, of: tab) }) {
            Group {
                // Without a Mac the first run is over it.
                if app.shown.links.isEmpty { Color.clear.onPaper().toolbar(.hidden, for: .navigationBar) } else {
                    switch tab {
                    case .chats: ChatsHome()
                    case .projects: ProjectsScreen()
                    case .needs: NeedsScreen()
                    }
                }
            }
            .modifier(Page.Destinations(canGoBack: !app.pages(of: tab).isEmpty))
        }
    }
}

/// A project's threads, and what was opened from them, beside its chat.
private struct PanelPages: View {
    let threads: Page
    private let app = AppModel.shared

    var body: some View {
        NavigationStack(path: Binding { Array((app.panel ?? []).dropFirst()) } set: { app.setPanel($0) }) {
            PageView(page: threads).modifier(Page.Destinations(canGoBack: (app.panel?.count ?? 0) > 1))
        }
        .id(threads)
    }
}

extension Page {
    fileprivate struct Destinations: ViewModifier {
        let canGoBack: Bool
        func body(content: Content) -> some View {
            // On every page: opened from an alert, the first one is never on screen.
            // (Where a Mac's picture goes to the edge, a finger from there is that Mac's.)
            let swipe = SwipeBack(isOn: canGoBack && !AppModel.shared.hasOwnMarks).accessibilityHidden(true)
            // What was written for one project never ends up in another.
            content.modifier(KeepsStripFree()).background { swipe }.navigationDestination(for: Page.self) { page in PageView(page: page).id(page).modifier(KeepsStripFree()).background { swipe } }
        }
    }
}

/// In the half without the clock iOS keeps a page clear of the strip only while it is at the edge of the screen. Pushed aside, all of it would be laid out
/// anew: what is missing is added here.
private struct KeepsStripFree: ViewModifier {
    @Environment(\.stripRoom) private var room
    func body(content: Content) -> some View {
        GeometryReader { space in content.safeAreaPadding(.leading, max(0, room - space.safeAreaInsets.leading)) }
    }
}

private struct PageView: View {
    /// As iOS knows it (`AppModel.now`).
    let page: Page
    private let app = AppModel.shared

    var body: some View {
        let page = app.now(page)
        if let link = app.shown[page.mac] {
            switch page {
            case .project(_, let project): ProjectScreen(link: link, project: project)
            case .threads(_, let project): ThreadsScreen(link: link, project: project)
            case .newThread(_, let project): NewThreadScreen(link: link, project: project)
            case .chat(_, let project, let chat): ThreadScreen(link: link, project: project, chat: chat)
            case .usage(let mac): UsageScreen(mac: mac)
            case .artifacts: ArtifactsScreen()
            case .newProject: NewProjectScreen()
            case .projectSettings(_, let project): ProjectSettingsScreen(link: link, project: project)
            case .terminal: TerminalPage(link: link, page: page)
            case .screen: ScreenPage(link: link)
            case .projectKit(_, let project): ProjectKitScreen(link: link, project: project)
            case .artifact(_, let project, let chat, let artifact): ArtifactScreen(link: link, project: project, chat: chat, artifact: artifact, picked: app.pickedVersions[page])
            }
        } else { GoneView(text: "That Mac isn\u{2019}t on this iPhone any more.") }
    }
}

// MARK: - The buttons over them

struct ShellAct: Identifiable, Equatable {
    enum Kind { case side, back, settings, search, new, threads, newThread, newProject, find, pulls, share, versions, terminal, newTerminal, keyboard, tools }
    let id: Kind
    let icon: PenIcon
    let name: String
    var hasDot = false
    var links: [URL] = []
    var tools: [PhoneToolsMenuItem] = []
    var toolOrigin: Page?
}

extension AppModel {
    /// The way out of the page. Nil: the first page of a wide phone, whose sidebar has its own button.
    var lead: ShellAct? {
        if !path.isEmpty { return ShellAct(id: .back, icon: .back, name: "Back") }
        return isWide ? nil : ShellAct(id: .side, icon: .lines, name: "Sidebar", hasDot: tab != .needs && needsSomething)
    }

    /// What there is to do on the page.
    var acts: [ShellAct] {
        let new = ShellAct(id: .new, icon: .write, name: "New Chat"), beside = panel == nil ? [] : [ShellAct(id: .threads, icon: .threads, name: "Close Threads")]
        /// Where that Mac can start one.
        func thread(on mac: UUID) -> [ShellAct] { shown[mac]?.startsThreads == true ? [ShellAct(id: .newThread, icon: .plus, name: "New Thread")] : [] }
        /// Unified `•••` tools menu (a17 v2 Option A); omits itself when no actions apply. Usage stays separate at the bottom-right ring.
        /// Project Settings visibility tracks the still-visible project (freshness/write authorization remains inside `ProjectSettingsScreen`).
        func tools(on mac: UUID, project: UUID?, source: Page, hasFolder: Bool = true) -> [ShellAct] {
            guard let link = shown[mac] else { return [] }
            let items = PhoneToolsMenuItems.topBarItems(
                hasTerminal: link.hasTerminal && hasFolder,
                hasScreen: link.hasScreen,
                isOnline: link.isOn,
                hasProjectSettings: project.map { link.project($0) != nil } ?? false
            )
            return items.isEmpty ? [] : [ShellAct(id: .tools, icon: .more, name: "Tools", tools: items, toolOrigin: source)]
        }
        guard let page = path.last else {
            return switch tab {
            case .chats: [ShellAct(id: .settings, icon: .gear, name: "Settings")]
            case .projects: [ShellAct(id: .search, icon: .search, name: "Search")] + (shown.links.contains(where: \.makesProjects) ? [ShellAct(id: .newProject, icon: .plus, name: "New Project")] : [])
            case .needs: [new]
            }
        }
        switch page {
        case .project(let mac, let id):
            guard let threads = shown[mac]?.project(id)?.threads else { return [] }
            // The first one.
            if threads.isEmpty, shown[mac]?.artifacts(of: id).isEmpty != false { return thread(on: mac) + tools(on: mac, project: id, source: page) }
            return [ShellAct(id: .threads, icon: .threads, name: "Threads", hasDot: threads.contains { $0.group == "needsYou" || $0.isUnseen == true })] + tools(on: mac, project: id, source: page)
        case .usage, .newThread, .newProject, .projectSettings, .projectKit: return beside
        case .screen: return screens[page].map { $0.isInUse && !$0.fingers.hasMacKeys } == true ? [ShellAct(id: .keyboard, icon: .keyboard, name: "Keyboard")] : []
        case .artifacts: return [ShellAct(id: .find, icon: .search, name: "Search")]
        case .artifact: return beside + (versions[page] == nil ? [] : [ShellAct(id: .versions, icon: .clock, name: "Versions")]) + (shares[page]?.isEmpty == false ? [ShellAct(id: .share, icon: .share, name: "Share")] : [])
        case .threads(let mac, _): return beside + [ShellAct(id: .find, icon: .search, name: "Search")] + thread(on: mac)
        case .terminal:
            // Beside its chat the button that opened it closes it.
            let more = terminals[page].map { $0.obstacle == nil } == true ? [ShellAct(id: .newTerminal, icon: .plus, name: "New Terminal")] : []
            return (panel?.first == page ? [ShellAct(id: .terminal, icon: .terminal, name: "Close Terminal")] : beside) + more
        case .chat(let mac, RemoteWire.noProject, let chat):
            // A plain chat without a folder has no place for a chat terminal, though Screen remains available when online.
            return [new] + tools(on: mac, project: nil, source: page, hasFolder: shown[mac]?.chats[chat]?.state.folder != nil)
        case .chat(let mac, _, let chat):
            let pulls = (shown[mac]?.thread(chat)?.requests ?? []).map(\.url)
            return beside + (pulls.isEmpty ? [] : [ShellAct(id: .pulls, icon: .twig, name: "Pull Requests", links: pulls)])
        }
    }

    func press(_ act: ShellAct.Kind) {
        switch act {
        case .side: toggleSide()
        case .back: goBack()
        case .settings: showSettings()
        case .search: search()
        case .new: newChat()
        case .threads: if panel == nil { openThreads() } else { closePanel() }
        case .newThread: newThread()
        case .newProject: newProject()
        case .find: searchesPage.toggle()
        case .pulls, .versions, .tools: break
        case .terminal: toggleTerminal()
        case .newTerminal: path.last.flatMap { terminals[$0] }?.openNew()
        case .keyboard: path.last.flatMap { screens[$0] }?.fingers.isWriting.toggle()
        case .share: path.last.flatMap { shares[$0]?.first }?.run()
        }
    }

    private func toolOrigin(of page: Page) -> PhoneToolsMenuOrigin? {
        switch page {
        case .project(let mac, let project):
            PhoneToolsMenuOrigin(mac: mac, project: project, chat: nil, isProjectRoot: true)
        case .chat(let mac, let project, let chat):
            PhoneToolsMenuOrigin(mac: mac, project: project, chat: chat, isProjectRoot: false)
        default:
            nil
        }
    }

    /// Dispatches a contextual `•••` menu item only if the originating page is still active
    /// and the required live capability still holds. Screen is pushed onto the active stack
    /// so Back (and wide Duo panels) return directly to the originating conversation.
    func press(tool item: PhoneToolsMenuItem, from source: Page) {
        guard let origin = toolOrigin(of: source),
              let currentPage = path.last,
              let current = toolOrigin(of: currentPage),
              let link = shown[origin.mac] else { return }
        let hasFolder = origin.isProjectRoot || origin.project != RemoteWire.noProject || origin.chat.flatMap { link.chats[$0]?.state.folder } != nil
        let projectExists = origin.isProjectRoot && link.project(origin.project) != nil
        guard let decision = PhoneToolsMenuItems.resolveAction(
            item,
            origin: origin,
            current: current,
            hasTerminal: link.hasTerminal,
            hasFolder: hasFolder,
            hasScreen: link.hasScreen,
            isOnline: link.isOn,
            projectExists: projectExists
        ) else { return }
        switch decision {
        case .openTerminal(let mac, let project, let chat):
            let targetChat = origin.isProjectRoot ? link.project(project)?.coordinator?.id : chat
            stopWriting()
            setup = nil
            isSideOut = false
            path.append(.terminal(mac: mac, project: project, chat: targetChat))
        case .openScreen(let mac):
            sheet = nil
            stopWriting()
            setup = nil
            isSideOut = false
            path.append(.screen(mac: mac))
        case .openProjectSettings(let mac, let project):
            showSettings(of: project, on: mac)
        }
    }

    /// In the sidebar, which has all of it.
    func search() {
        if isWide ? !hasSide : !isSideOut { toggleSide() }
        isSearching = true
    }
}

private struct ShellMarks: View {
    let plan: ShellPlan
    let out: CGFloat
    let hasTabs: Bool
    let hasNames: Bool
    let lead: ShellAct?
    let acts: [ShellAct]
    private let app = AppModel.shared
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockCorner) private var corner
    @Environment(\.stripBar) private var bar
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        GeometryReader { space in
            let safe = space.safeAreaInsets, shift = app.isWide || isCalm ? 0 : out * plan.side
            let isArtifact = app.isShowingArtifact()
            ZStack(alignment: .topLeading) {
                if isArtifact {
                    // The Duo's 84 pt strip carries the full-screen artifact's controls.
                    if let strip, let bar, let page = app.path.last, let link = app.shown[page.mac] {
                        ArtifactStrip(link: link, page: page, edge: strip, bar: bar, size: space.size, safe: safe)
                    }
                } else {
                    if app.isWide {
                        // It goes along with the sidebar's edge.
                        Pill(acts: [ShellAct(id: .side, icon: .sidebar, name: app.hasSide ? "Hide Sidebar" : "Show Sidebar")])
                            .modifier(InRow())
                            .offset(x: app.hasSide ? plan.side - 46 - 14 : 14)
                    }
                    if let strip { if let bar { inStrip(strip, bar, space).offset(x: shift).environment(\.colorScheme, app.isDarkPage || (app.isTerminalInPanel && strip == .trailing) ? .dark : scheme) } } else {
                        HStack(spacing: 0) {
                            Pill(acts: lead.map { [$0] } ?? [])
                            // A press beside a card closes it, here too: iOS's own bar would keep it.
                            Color.clear.frame(height: 52).contentShape(.rect).onTapGesture { app.setup = nil }.allowsHitTesting(app.setup != nil).accessibilityHidden(true)
                            Pill(acts: acts, isTrailing: true).environment(\.colorScheme, isOverTerminal ? .dark : scheme)
                        }
                        .modifier(InRow())
                        .padding(.leading, plan.page.x + 14 + (app.isWide && !app.hasSide ? 46 + 9 : 0) + clock(isLeading: true))
                        .padding(.trailing, 14 + clock(isLeading: false))
                        .offset(x: shift)
                    }
                    TabMarks(isUpright: false, across: hasNames ? min(Floating.widest, plan.page.width - 28) : nil)
                        .frame(width: plan.page.width)
                        .offset(x: plan.page.x + shift, y: space.size.height + safe.bottom - Floating.belowBar(safe.bottom) - TabMarks.height(hasNames) + (hasTabs || isCalm ? 0 : 90))
                        .opacity(hasTabs ? 1 : 0)
                        .allowsHitTesting(hasTabs)
                        .accessibilityHidden(!hasTabs)
                }
            }
            // The sidebar lies over them, or takes their place.
            .opacity(isArtifact ? 1 : Double(1 - min(1, out * 1.5)))
            .allowsHitTesting(isArtifact || out == 0)
            .accessibilityHidden(!isArtifact && out > 0)
        }
        // What is written is above them.
        .ignoresSafeArea(.keyboard)
        // On a page that is dark in both looks.
        .environment(\.colorScheme, app.isDarkPage ? .dark : scheme)
    }

    /// The buttons at the end lie over a terminal beside its chat.
    private var isOverTerminal: Bool { if case .terminal? = app.path.last { true } else { false } }

    /// Of the row at the top.
    private func clock(isLeading: Bool) -> CGFloat {
        guard let corner, corner.isLeading == isLeading, !(isLeading && app.hasSide) else { return 0 }
        return corner.size.width
    }

    /// Where iOS has room for them: below the clock, and a call.
    private func inStrip(_ edge: HorizontalEdge, _ bar: StripBar, _ space: GeometryProxy) -> some View {
        let safe = space.safeAreaInsets
        return VStack(spacing: 11) {
            Pill(acts: lead.map { [$0] } ?? [], isUpright: true, isGoneWhenEmpty: true)
            Pill(acts: acts, isUpright: true)
            Spacer(minLength: 0)
            TabMarks(isUpright: true)
        }
        .dynamicTypeSize(.large)
        .frame(width: StripBar.width)
        .padding(.top, bar.top + 8)
        .padding(.bottom, bar.bottom)
        .padding(edge == .leading ? .leading : .trailing, bar.side)
        .frame(width: space.size.width + safe.leading + safe.trailing, height: space.size.height + safe.top + safe.bottom, alignment: edge == .leading ? .leading : .trailing)
        .offset(x: -safe.leading, y: -safe.top)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: lead)
        .animation(Feel.panel.moving(isCalm), value: bar)
    }
}

/// As `AtTop`, for what lies over all of them.
private struct InRow: ViewModifier {
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockCorner) private var corner
    func body(content: Content) -> some View {
        content.modifier(AtTop())
    }
}

/// One drop of ink with a few buttons. It grows and shrinks with them.
private struct Pill: View {
    let acts: [ShellAct]
    var isUpright = false
    var isTrailing = false
    /// Without any, what is below it moves up.
    var isGoneWhenEmpty = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let long = CGFloat(max(1, acts.count)) * 44 + 2, layout = isUpright ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout { ForEach(acts) { PillButton(act: $0).transition(isCalm ? AnyTransition.opacity : AnyTransition(.blurReplace)) } }
            .frame(width: isUpright ? 46 : long, height: isUpright ? long : 46)
            .clipShape(.rect(cornerRadius: 23, style: .continuous))
            .onInk(corner: 23, shadow: 3)
            .geometryGroup()
            .scaleEffect(acts.isEmpty && !isCalm ? 0.5 : 1)
            .opacity(acts.isEmpty ? 0 : 1)
            .frame(height: acts.isEmpty && isGoneWhenEmpty ? 0 : nil)
            .padding(.bottom, acts.isEmpty && isGoneWhenEmpty ? -11 : 0)
            .animation(Feel.panel.moving(isCalm) ?? .fade, value: acts)
            .dynamicTypeSize(.large)
    }
}

private struct PillButton: View {
    let act: ShellAct
    private let app = AppModel.shared

    var body: some View {
        Group {
            if act.id == .pulls {
                Menu { ForEach(act.links, id: \.self) { url in Link("#\(url.lastPathComponent)", destination: url) } } label: { mark }
            } else if act.id == .versions {
                Menu { app.path.last.flatMap { app.versions[$0] } } label: { mark }
            } else if act.id == .share, let ways = app.path.last.flatMap({ app.shares[$0] }), ways.count > 1 {
                Menu { ForEach(ways) { way in Button(way.name) { way.run() } } } label: { mark }
            } else if act.id == .tools {
                Menu {
                    let macItems = act.tools.filter { $0.group == .machine }
                    let projectItems = act.tools.filter { $0.group == .project }
                    if !macItems.isEmpty {
                        Section {
                            ForEach(macItems) { item in
                                Button {
                                    if let origin = act.toolOrigin { app.press(tool: item, from: origin) }
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                                .accessibilityIdentifier(item.accessibilityIdentifier)
                            }
                        }
                    }
                    if !projectItems.isEmpty {
                        Section {
                            ForEach(projectItems) { item in
                                Button {
                                    if let origin = act.toolOrigin { app.press(tool: item, from: origin) }
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                                .accessibilityIdentifier(item.accessibilityIdentifier)
                            }
                        }
                    }
                } label: { mark }
                .accessibilityIdentifier("aere.tools.menu")
                .accessibilityHint("Shows available tools")
            } else { Button { app.press(act.id) } label: { mark } }
        }
        .buttonStyle(.press)
        .accessibilityLabel(act.name)
        .accessibilityValue(act.hasDot ? "Something needs you" : "")
    }

    private var mark: some View {
        PenMark(act.icon, side: 22).foregroundStyle(Color.ink).frame(width: 44, height: 44)
            .overlay(alignment: .topTrailing) { if act.hasDot { TabDot().padding(8).transition(.scale.combined(with: .opacity)) } }
            .contentShape(.rect)
    }
}

/// With a rim, on an icon.
private struct TabDot: View {
    var body: some View { Circle().fill(Color.signal).stroke(Color.card, lineWidth: 2).frame(width: 9, height: 9).accessibilityHidden(true) }
}

/// The three first pages. A blot of ink is behind the one on screen, and runs to the next. On an iPhone held upright they are as wide as the box
/// above them, with their names.
private struct TabMarks: View {
    let isUpright: Bool
    /// With names: how wide all of it is.
    var across: CGFloat?
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    static func height(_ hasNames: Bool) -> CGFloat { hasNames ? 64 : 44 }
    /// How much a page's bar gives way.
    static func room(_ hasNames: Bool) -> CGFloat { height(hasNames) + 8 }

    var body: some View {
        let hasNames = across != nil, gap: CGFloat = isUpright ? 0 : hasNames ? 7 : 20
        let size = isUpright ? CGSize(width: 46, height: 50) : CGSize(width: across.map { ($0 - 2 * gap) / 3 } ?? 58, height: Self.height(hasNames))
        let blot = isUpright ? CGSize(width: 38, height: 42) : hasNames ? CGSize(width: 80, height: 40) : size
        let at = CGFloat(Tab.allCases.firstIndex(of: app.tab) ?? 0), step = (isUpright ? size.height : size.width) + gap
        let layout = isUpright ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
        layout {
            ForEach(Tab.allCases, id: \.self) { tab in
                Button { app.pick(tab) } label: {
                    VStack(spacing: 0) {
                        PenMark(tab.icon, side: hasNames ? 30 : 22).foregroundStyle(tab == app.tab ? Color.card : .inkSoft).frame(width: hasNames ? 58 : size.width, height: hasNames ? blot.height : size.height)
                            .overlay(alignment: .topTrailing) { if tab == .needs, app.needsSomething { TabDot().padding(isUpright ? 10 : hasNames ? 6 : 8).transition(.scale.combined(with: .opacity)) } }
                        if hasNames { Text(tab.name).font(.system(size: 12.5, weight: .heavy, design: .rounded)).foregroundStyle(tab == app.tab ? Color.ink : .inkSoft).lineLimit(1).frame(height: 20) }
                    }
                    .frame(width: size.width, height: size.height, alignment: .top)
                        .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel(tab.name)
                .accessibilityValue(tab == .needs && app.needsSomething ? "Something needs you" : "")
                .accessibilityAddTraits(tab == app.tab ? .isSelected : [])
            }
        }
        .background(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.ink)
                .frame(width: blot.width, height: blot.height)
                .offset(x: (size.width - blot.width) / 2 + (isUpright ? 0 : at * step), y: isUpright ? 4 + at * step : 0)
        }
        .background { if isUpright { InkSurface(corner: 23, shadow: 3) } }
        .dynamicTypeSize(.large)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: app.tab)
        .animation(.fade, value: app.needsSomething)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }
}

extension Tab {
    var name: String {
        switch self {
        case .chats: "Chats"
        case .projects: "Projects"
        case .needs: "Needs You"
        }
    }

    var icon: PenIcon {
        switch self {
        case .chats: .chats
        case .projects: .stack
        case .needs: .bell
        }
    }
}
