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
                .withoutSideBar()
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

    var body: some View {
        @Bindable var app = app
        // Beside the page only where there is something to pick.
        let firstRun = AgentsFirstRun.shared
        let hasList = width == .regular && !app.shown.links.isEmpty
        let swipeBack = SwipeBack(isOn: app.path.count > (hasList ? 1 : 0)).accessibilityHidden(true)
        Panes(showsSide: hasList) {
            HomeScreen().environment(\.isInList, true).overlay(alignment: .trailing) { Rectangle().fill(Color.line).frame(width: 1).ignoresSafeArea() }
        } main: {
            NavigationStack(path: $app.path) {
                Group {
                    if hasList { GoneView(text: "Pick a project to read and write to its agents.").environment(\.hidesBack, true) } else { HomeScreen() }
                }
                .withoutSideBar()
                // Beside its list the first page picked has nothing behind it.
                .background { swipeBack }
                .navigationDestination(for: Page.self) { page in
                    Group {
                        if let link = app.shown[page.mac] { PageView(link: link, page: page) } else { GoneView(text: "That Mac isn\u{2019}t on this iPhone any more.") }
                    }
                    // What was written for one project never ends up in another.
                    .id(page)
                    // Back would lead to the empty page: what was picked is beside it.
                    .environment(\.hidesBack, hasList && app.path.first == page)
                    .withoutSideBar()
                    // Here too: opened from an alert, the first page is never on screen.
                    .background { swipeBack }
                }
            }
        }
        // Seen in the bend of a half open phone.
        .background(Color.paper.ignoresSafeArea())
        .accessibilityHidden(firstRun.run != nil)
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
                case .write(let to): WriteScreen(to: to)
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
        case .ask(_, let project, let chat): AskScreen(link: link, project: project, chat: chat)
        }
    }
}
