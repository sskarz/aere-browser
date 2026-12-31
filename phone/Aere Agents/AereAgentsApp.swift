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
    private let app = AppModel.shared
    @AppStorage(PhoneAppearance.storageKey) private var appearanceRaw = PhoneAppearance.system.rawValue
    @Environment(\.scenePhase) private var phase

    private var appearance: PhoneAppearance { PhoneAppearance(rawValue: appearanceRaw) ?? .system }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(FindsStripRoom())
                .findsHomeRoom()
                .findsClockCorner()
                // An alert goes when its question was answered, here or anywhere else.
                .onChange(of: app.macs.links.map { $0.isFresh ? $0.needs.map(\.thread.question) : nil }) { Task { await Alerts.shared.tidy() } }
                .fontDesign(.rounded)
                .tint(.signal)
                .hasTextSteps()
                .preferredColorScheme(appearance.colorScheme)
        }
        .commands { SettingsKey() }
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
    private let app = AppModel.shared
    @AppStorage(PhoneAppearance.storageKey) private var appearanceRaw = PhoneAppearance.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.stripRoom) private var stripRoom

    private var appearance: PhoneAppearance { PhoneAppearance(rawValue: appearanceRaw) ?? .system }

    var body: some View {
        @Bindable var app = app
        let firstRun = AgentsFirstRun.shared
        Shell()
            .endsNaming()
            .accessibilityHidden(firstRun.run != nil || app.asking != nil || app.held != nil)
            .overlay { if let asking = app.asking { AskStage(asking: asking).id(asking).safeAreaPadding(.leading, stripRoom) } }
            .overlay { if let held = app.held { HoldCard(held: held).id(held.id).safeAreaPadding(.leading, stripRoom) } }
            .overlay { Lessons().safeAreaPadding(.leading, stripRoom) }
            .overlay {
                ZStack {
                    if let run = firstRun.run { AgentsFirstRunView(run: run).transition(isCalm ? .opacity : .opacity.combined(with: .scale(scale: 1.04))) }
                }
                .animation(.easeOut(duration: 0.4), value: firstRun.run == nil)
            }
            .onChange(of: app.macs.links.map(\.id), initial: true) { firstRun.look(app) }
            .onChange(of: app.demo == nil) { firstRun.look(app) }
            .background { Color.clear.alert("It didn\u{2019}t work", isPresented: Binding { app.editProblem != nil && app.picksFrom == nil } set: { if !$0 { app.editProblem = nil } }) { Button("OK") {} } message: { Text(app.editProblem ?? "") }.inkQuestion() }
            .background { FilePickers() }
            .background { if firstRun.run == nil { Shortcuts() } }
            .sheet(item: $app.sheet) { sheet in
                Group {
                    switch sheet {
                    case .setUp: SetUpScreen()
                    case .settings: SettingsScreen()
                    case .memory(let mac, let project): if let link = app.shown[mac] { MemorySheet(link: link, project: project) }
                    case .folder(let mac, let project): if let link = app.shown[mac] { FolderSheet(link: link, project: project) }
                    }
                }
                .fontDesign(.rounded)
                .tint(.signal)
                .preferredColorScheme(appearance.colorScheme)
            }
    }
}

extension PhoneAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension EnvironmentValues {
    /// Beside another app, the half without the clock has iOS's strip too, but there the app's screens are not kept clear of it. So much is missing.
    @Entry var stripRoom: CGFloat = 0
}

private struct FindsStripRoom: ViewModifier {
    /// As wide as iOS has it.
    private static let width: CGFloat = 84
    @Environment(\.clockStrip) private var strip

    func body(content: Content) -> some View {
        GeometryReader { space in
            content.environment(\.stripRoom, strip == .leading && space.safeAreaInsets.leading < 1 ? Self.width : 0)
        }
    }
}

/// The first moves, tried in the app itself.
private struct Lessons: View {
    private let app = AppModel.shared
    @Environment(\.clockStrip) private var strip

    var body: some View {
        // Below the buttons at the top.
        let down: CGFloat = strip == nil && app.asking == nil ? 58 : 4
        GeometryReader { space in
            let all = space.frame(in: .global)
            ZStack(alignment: .top) {
                if app.showsCoach, let move = app.coach.move, !app.coach.isDone, let at = place(move.id), all.insetBy(dx: -90, dy: -40).contains(at) {
                    DrawnFinger(from: CGPoint(x: at.x - all.minX, y: at.y - all.minY), to: nil).id(move.id).transition(.opacity)
                }
                CoachCard(coach: app.coach).padding(.horizontal, 14).padding(.top, down).opacity(app.showsCoach ? 1 : 0).allowsHitTesting(app.showsCoach).accessibilityHidden(!app.showsCoach)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeOut(duration: 0.2), value: app.coach.isDone)
            // Each where it is done.
            .onChange(of: app.coach.move?.id) { if app.coach.move?.id == "write", app.tab != .chats { app.newChat() } }
        }
    }

    private func place(_ move: String) -> CGPoint? {
        guard app.sheet == nil else { return nil }
        let frames = app.places.frames, middle = { (frame: CGRect) in CGPoint(x: frame.midX, y: frame.midY) }
        func first(_ kind: String) -> CGRect? { app.deck.cards.lazy.compactMap { frames["\(kind) \($0.need.id)"] }.first }
        switch move {
        case "answer": return app.asking == nil && app.tab == .needs && app.path.isEmpty ? first("answers").map { CGPoint(x: $0.minX + $0.width / 4, y: $0.midY) } : nil
        case "review": return app.asking == nil && app.tab == .needs && app.path.isEmpty ? first("look").map(middle) : nil
        case "allow": return app.asking == nil ? first("look").map(middle) : frames["allow"].map(middle)
        case "write": return app.asking == nil && app.tab == .chats && app.path.isEmpty && !app.isWriting ? frames["composer"].map(middle) : nil
        default: return nil
        }
    }
}
