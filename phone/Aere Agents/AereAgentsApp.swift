//
//  AereAgentsApp.swift
//  Aere Agents
//
//  (iPhone, 2026-12-23) Reading, writing to and answering the agents that work in Aere on the person's Macs
//  (docs/features/iphone-app.md). Everything it knows of a Mac is in phone/Kit; here are only the screens.
//  The browser is an app of its own, Aere Browser. Neither knows of the other.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

@main
struct AereAgentsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .findsHomeRoom()
                .findsClockCorner()
                // An alert goes when its question was answered, here or anywhere else.
                .onChange(of: app.macs.links.map { $0.isFresh ? $0.needs.map(\.thread.question) : nil }) { Task { await Alerts.shared.tidy() } }
                .fontDesign(.rounded)
                .tint(.signal)
        }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active: app.wake()
            case .background: app.leave()
            default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.clockStrip) private var strip
    @Namespace private var pages

    var body: some View {
        @Bindable var app = app
        // Beside the page only where there is something to pick.
        let firstRun = AgentsFirstRun.shared
        let hasList = width == .regular && !app.shown.links.isEmpty
        let swipeBack = SwipeBack(isOn: app.path.count > (hasList ? 1 : 0)).accessibilityHidden(true)
        Panes(showsSide: hasList, sideClearsKeyboard: app.isWriting) {
            HomeScreen().environment(\.isInList, true).overlay(alignment: .trailing) { Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea() }
        } main: {
            NavigationStack(path: $app.path) {
                Group {
                    if hasList { Color.clear.background { PaperDots().ignoresSafeArea() }.onPaper().toolbar(.hidden, for: .navigationBar) } else { HomeScreen() }
                }
                // Beside its list the first page picked has nothing behind it.
                .background { swipeBack }
                .navigationDestination(for: Page.self) { page in
                    Group {
                        if let link = app.shown[page.mac] { PageView(link: link, page: page) } else { GoneView(text: "That Mac isn\u{2019}t on this iPhone any more.") }
                    }
                    .modifier(Zooms(page: page, pages: pages, isOn: !hasList))
                    // What was written for one project never ends up in another.
                    .id(page)
                    // Back would lead to the empty page: what was picked is beside it.
                    // With iOS's strip Back is in there.
                    .environment(\.hidesBack, strip != nil || hasList && app.path.first == page)
                    // Here too: opened from an alert, the first page is never on screen.
                    .background { swipeBack }
                }
            }
        }
        .environment(\.pages, pages)
        // Seen in the bend of a half open phone.
        .background(Color.paper.ignoresSafeArea())
        .overlay { Strip(canGoBack: app.path.count > (hasList ? 1 : 0), hasList: hasList) }
        .accessibilityHidden(firstRun.run != nil || app.asking != nil)
        .overlay { if let asking = app.asking { AskStage(asking: asking).id(asking) } }
        .overlay { Lessons() }
        .overlay {
            ZStack {
                if let run = firstRun.run { AgentsFirstRunView(run: run).transition(isCalm ? .opacity : .opacity.combined(with: .scale(scale: 1.04))) }
            }
            .animation(.easeOut(duration: 0.4), value: firstRun.run == nil)
        }
        .onChange(of: app.macs.links.map(\.id), initial: true) { firstRun.look(app) }
        .onChange(of: app.demo == nil) { firstRun.look(app) }
        .sheet(item: $app.sheet) { sheet in
            Group {
                switch sheet {
                case .setUp: SetUpScreen()
                case .macs: MacsScreen()
                }
            }
            .fontDesign(.rounded)
            .tint(.signal)
        }
    }
}

private struct PageView: View {
    let link: PhoneLink
    let page: Page

    var body: some View {
        switch page {
        case .project(_, let project): ProjectScreen(link: link, project: project)
        case .chat(_, let project, let chat): ThreadScreen(link: link, project: project, chat: chat)
        }
    }
}

/// Below the clock of a closed iPhone Duo, where its thumb is: Back, and a new message.
private struct Strip: View {
    let canGoBack: Bool
    let hasList: Bool
    /// The first page isn't on screen.
    private var isAway: Bool { canGoBack && !hasList }
    @Environment(AppModel.self) private var app
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockCorner) private var corner
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        if let strip {
            GeometryReader { space in
                let safe = space.safeAreaInsets, width = strip == .leading ? safe.leading : safe.trailing, height = space.size.height + safe.top + safe.bottom
                VStack(spacing: 0) {
                    button("Back", .back) { app.path.removeLast() }.opacity(canGoBack ? 1 : 0).offset(x: canGoBack || isCalm ? 0 : -14).disabled(!canGoBack).accessibilityHidden(!canGoBack)
                    Spacer(minLength: 0)
                    Button(action: write) {
                        PenMark(.plus, side: 24, weight: 2.6).foregroundStyle(Color.card).frame(width: 50, height: 50).background(Color.ink, in: .rect(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.press)
                    // The first page has its own.
                    .opacity(isAway ? 1 : 0).disabled(!isAway || !app.hasProjects).accessibilityHidden(!isAway)
                    .accessibilityLabel("New Message")
                }
                .dynamicTypeSize(.large)
                .padding(.top, max(corner?.size.height ?? 0, safe.top) + 8)
                .padding(.bottom, 22)
                .frame(width: width, height: height)
                .background { Color.card.overlay(alignment: strip == .leading ? .trailing : .leading) { Color.ink.frame(width: Ink.line) } }
                .offset(x: strip == .leading ? -width : space.size.width, y: -safe.top)
                .animation(Feel.panel.moving(isCalm) ?? .fade, value: canGoBack)
            }
            // What is written is beside it.
            .ignoresSafeArea(.keyboard)
        }
    }

    /// It is written on the first page, so the others go first: iOS gives a field no keyboard while a page moves.
    private func write() {
        app.path = []
        Task {
            try? await Task.sleep(for: .milliseconds(480))
            if app.path.isEmpty { withAnimation(Feel.far.moving(isCalm) ?? .fade) { app.write() } }
        }
    }

    private func button(_ name: String, _ icon: PenIcon, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { PenMark(icon, side: 24).foregroundStyle(Color.ink).frame(width: 54, height: 52) }.buttonStyle(.press).accessibilityLabel(name)
    }
}

/// The first moves, tried in the app itself.
private struct Lessons: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { space in
            let all = space.frame(in: .global)
            ZStack(alignment: .top) {
                if app.showsCoach, let move = app.coach.move, !app.coach.isDone, let at = place(move.id), all.insetBy(dx: -90, dy: -40).contains(at) {
                    DrawnFinger(from: CGPoint(x: at.x - all.minX, y: at.y - all.minY), to: nil).id(move.id).transition(.opacity)
                }
                CoachCard(coach: app.coach).padding(.horizontal, 14).padding(.top, 4).opacity(app.showsCoach ? 1 : 0).allowsHitTesting(app.showsCoach).accessibilityHidden(!app.showsCoach)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeOut(duration: 0.2), value: app.coach.isDone)
        }
    }

    private func place(_ move: String) -> CGPoint? {
        guard app.sheet == nil else { return nil }
        let frames = app.places.frames, middle = { (frame: CGRect) in CGPoint(x: frame.midX, y: frame.midY) }
        func first(_ kind: String) -> CGRect? { app.deck.cards.lazy.compactMap { frames["\(kind) \($0.need.id)"] }.first }
        switch move {
        case "answer": return app.asking == nil && app.path.isEmpty ? first("answers").map { CGPoint(x: $0.minX + $0.width / 4, y: $0.midY) } : nil
        case "review": return app.asking == nil && app.path.isEmpty ? first("look").map(middle) : nil
        case "allow": return app.asking == nil ? first("look").map(middle) : frames["allow"].map(middle)
        case "write": return app.asking == nil && app.path.isEmpty && !app.isWriting ? frames["composer"].map(middle) : nil
        default: return nil
        }
    }
}
