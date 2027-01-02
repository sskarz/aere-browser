//
//  SettingsScreen.swift
//  Aere Agents
//
//  (2026-12-29) What this iPhone does, and the Macs it was let in by: each has a page (`MacScreen`), and there each of its agents
//  (`AgentSettingsScreen`). All of a Mac's settings are that Mac's own, nothing of them is kept here (docs/features/iphone-app.md).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// What opens in `SettingsScreen`, and a project's notes (`MemorySheet`).
enum SettingsPage: Hashable {
    case mac(UUID)
    /// Global AI Agents Coordinator/Threads defaults (`a16` Option A).
    case aiAgentsDefaults(mac: UUID)
    /// `RemoteAgent.kind`.
    case agent(mac: UUID, String)
    /// One of its options with many choices.
    case option(mac: UUID, agent: String, String)
    /// What its agents have for all of their chats (`PluginsScreen`).
    case plugins(mac: UUID)
    case notes(mac: UUID)
    /// `by`: who wrote it. Nil: a new one.
    case note(mac: UUID, PhoneNoteDraft, by: String?, mode: NoteScreen.Mode = .reading)
}

struct SettingsScreen: View {
    private let app = AppModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pages = Self.first
    @State private var selectedMac: UUID?
    @State private var deleted = DeletedNote()
    @Environment(\.horizontalSizeClass) private var horizontalSize
    /// Where it starts, for pictures (`AppModel.show`).
    static var first: [SettingsPage] = []

    private var links: [PhoneLink] { app.shown.links }
    /// Those whose alerts can be turned on, or are on.
    private var alerting: [PhoneLink] { links.filter { $0.hasAlerts || $0.canAlert != nil } }

    var body: some View {
        Group {
            if horizontalSize == .regular {
                splitBody
            } else {
                compactBody
            }
        }
        .onAppear {
            if selectedMac == nil { selectedMac = links.first?.id }
        }
    }

    private var compactBody: some View {
        NavigationStack(path: $pages) {
            rootPaper(showsNavigationLinks: true)
                .motion(value: links.map(\.id))
                .motion(value: alerting.map(\.id))
                .motion(value: links.contains(where: { $0.hasScreen || $0.hasTerminal }))
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .navigationDestination(for: SettingsPage.self) { destination($0) }
        }
    }

    /// Duo Opened Landscape / wide regular-width 2-pane split layout (`d.html` frame 5).
    private var splitBody: some View {
        NavigationSplitView {
            rootPaper(showsNavigationLinks: false)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        } detail: {
            NavigationStack(path: $pages) {
                if let active = links.first(where: { $0.id == selectedMac }) ?? links.first {
                    MacScreen(link: active) {
                        selectedMac = nil
                        pages = []
                    }
                    .navigationDestination(for: SettingsPage.self) { destination($0) }
                } else {
                    SettingsPaper(title: "Settings") {
                        Text("Connect a Mac to manage its agents.")
                            .soft()
                            .frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
            }
        }
    }

    @ViewBuilder private func destination(_ page: SettingsPage) -> some View {
        // (Taken off, on this page or by that Mac: there is nothing more to show of it.)
        switch page {
        case .mac(let mac): there(mac) { MacScreen(link: $0) { pages = [] } }
        case .aiAgentsDefaults(let mac): there(mac) { AgentDefaultsScreen(link: $0) }
        case .agent(let mac, let kind): there(mac) { AgentSettingsScreen(link: $0, kind: kind) }
        case .option(let mac, let kind, let option): there(mac) { AgentOptionScreen(link: $0, kind: kind, option: option) }
        case .plugins(let mac): there(mac) { PluginsScreen(link: $0) }
        case .notes(let mac): there(mac) { NotesScreen(link: $0, deleted: deleted, pages: $pages) }
        case .note(let mac, let draft, let by, let mode): there(mac) { NoteScreen(link: $0, deleted: deleted, draft: draft, by: by, mode: mode) }
        }
    }

    private func rootPaper(showsNavigationLinks: Bool) -> some View {
        SettingsPaper(title: "Settings") {
            SettingsGroup(title: "This iPhone") {
                OwnerSwitch().padding(.vertical, 10)
                if links.contains(where: { $0.hasScreen || $0.hasTerminal }) { OwnerSwitch(isForMacs: true).padding(.vertical, 10) }
                if links.count == 1 { ForEach(alerting) { AlertSwitch(link: $0).padding(.vertical, 10) } }
            }
            if links.count > 1, !alerting.isEmpty {
                SettingsGroup(title: "Notifications") { ForEach(alerting) { AlertSwitch(link: $0, isNamed: true).padding(.vertical, 10) } }
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Appearance").font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.leading, 6).accessibilityAddTraits(.isHeader)
                AppearancePicker()
            }
            SettingsGroup(title: "Your Macs") {
                ForEach(links) { link in
                    if showsNavigationLinks {
                        NavigationLink(value: SettingsPage.mac(link.id)) {
                            SettingsLine(name: link.name, note: link.stateText, isWorking: link.isComing, needsLook: link.troubleText != nil || link.hasUpdateToShow || link.isWaiting) { MacMark(link: link, side: 28, hasLamp: false) }
                        }
                        .buttonStyle(.pressRow)
                    } else {
                        Button {
                            selectedMac = link.id
                            pages = []
                        } label: {
                            SettingsLine(name: link.name, note: link.stateText, isWorking: link.isComing, needsLook: link.troubleText != nil || link.hasUpdateToShow || link.isWaiting, leads: false) { MacMark(link: link, side: 28, hasLamp: false) }
                        }
                        .buttonStyle(.pressRow)
                    }
                }
                Button { connect() } label: { SettingsLine(name: app.demo == nil ? "Connect Another Mac" : "Connect Your Mac", leads: false) { PenMark(.plus, side: 20) } }.buttonStyle(.pressRow)
            }
            VStack(alignment: .leading, spacing: 6) {
                if app.demo == nil { Text("Lost this iPhone? Take it off in Aere on each Mac: Settings, Your Machines.").font(.subheadline).soft() }
                Text("Aere Agents \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))").font(.caption).soft()
            }
            .padding(.horizontal, 6)
        }
    }

    @ViewBuilder private func there(_ mac: UUID, @ViewBuilder _ page: (PhoneLink) -> some View) -> some View {
        if let link = app.shown[mac] { page(link) } else { GoneView(text: "That Mac isn\u{2019}t on this iPhone any more.") }
    }

    /// The pretend one isn't one of them: from there, the way to a real one.
    private func connect() {
        guard app.demo != nil else { return app.sheet = .setUp }
        dismiss()
        AgentsFirstRun.shared.connect(app)
    }
}

extension PhoneLink {
    /// "Connected", or what it is up to.
    var stateText: String {
        if isUpdating, trouble == nil { return "Updating" }
        if isUpdateLate, !isOn, !isOffline { return "Not back yet" }
        return isOn ? "Connected" : troubleText?.title ?? "Connecting"
    }
    /// It is on its way without anybody doing anything.
    var isComing: Bool { trouble == nil && (isUpdating || !isOn) }
    var isWaiting: Bool { if case .waiting = state { true } else { false } }
}

// MARK: - What the pages are made of

struct SettingsPaper<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) { content }
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(18)
        }
        .scrollDismissesKeyboard(.interactively)
        .onPaper()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Rows on one piece of paper, with a line between them.
struct SettingsGroup<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title { Text(title).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.leading, 6).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 0) {
                            if row.id != rows.first?.id { Rectangle().fill(Color.line).frame(height: 1.5) }
                            row.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .onInk()
        }
    }
}

/// One of them: what it is, and what it is set to.
struct SettingsLine<Mark: View>: View {
    let name: String
    var note: String?
    var isWorking = false
    /// Something there waits for the person.
    var needsLook = false
    /// To a page of its own.
    var leads = true
    @ViewBuilder var mark: Mark
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            if Mark.self != EmptyView.self { mark.frame(minWidth: 28) }
            // With very large letters one below the other: side by side both were cut.
            let isLarge = textSize.isAccessibilitySize, pair = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1)) : AnyLayout(HStackLayout(spacing: 8))
            pair {
                Text(verbatim: name).bold().lineLimit(isLarge ? 3 : 1).layoutPriority(1)
                if !isLarge { Spacer(minLength: 4) }
                if let note { Text(verbatim: note).font(.subheadline).soft().lineLimit(isLarge ? 3 : 1).contentTransition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isWorking { LoopMark(side: 14).accessibilityHidden(true) } else if needsLook { NeedDot() }
            if leads { PenMark(.next, side: 13, weight: 2.8).soft() }
        }
        .multilineTextAlignment(.leading)
        .padding(.vertical, 8)
        .frame(minHeight: 50)
        .contentShape(.rect)
        .animation(.fade, value: note)
        .accessibilityElement(children: .combine)
    }
}

/// One of several, with a tick at the one that counts.
struct SettingsChoice<Mark: View>: View {
    let name: String
    var line: String?
    let isPicked: Bool
    @ViewBuilder var mark: Mark
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).bold()
                    if let line, !line.isEmpty { Text(verbatim: line).font(.footnote).soft() }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                DrawnTick(isOn: isPicked, side: 20)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

extension View {
    /// "That didn't work", over a page in a sheet, where the app's own (`AppModel.editProblem`) can't come up.
    func tells(_ problem: Binding<String?>) -> some View {
        // (Behind it, so that only the question's button is in ink.)
        background {
            Color.clear.alert("That didn\u{2019}t work", isPresented: Binding { problem.wrappedValue != nil } set: { if !$0 { problem.wrappedValue = nil } }) { Button("OK") {} } message: { Text(verbatim: problem.wrappedValue ?? "") }.inkQuestion()
        }
    }
}

private struct AppearancePicker: View {
    @AppStorage(PhoneAppearance.storageKey) private var raw = PhoneAppearance.system.rawValue
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Namespace private var blot

    private var picked: PhoneAppearance { PhoneAppearance(rawValue: raw) ?? .system }

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(PhoneAppearance.allCases) { option in
                    if option != PhoneAppearance.allCases.first { Rectangle().fill(Color.line).frame(height: 1.5) }
                    SettingsChoice(name: option.title, isPicked: picked == option) { EmptyView() } action: {
                        raw = option.rawValue
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .onInk()
        } else {
            HStack(spacing: 0) {
                ForEach(PhoneAppearance.allCases) { option in
                    let isPicked = picked == option
                    Button {
                        withAnimation(Feel.panel.moving(isCalm) ?? .fade) { raw = option.rawValue }
                    } label: {
                        Text(option.title)
                            .font(.system(.subheadline, design: .rounded, weight: isPicked ? .heavy : .semibold))
                            .foregroundStyle(isPicked ? Color.card : .ink)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background {
                                if isPicked {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.ink)
                                        .matchedGeometryEffect(id: "appearance", in: blot)
                                }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                }
            }
            .padding(4)
            .onInk(corner: 16, shadow: 3)
            .accessibilityElement(children: .contain)
        }
    }
}
