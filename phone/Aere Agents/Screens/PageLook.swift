//
//  PageLook.swift
//  Aere Agents
//
//  What every page has: its name at the top in a small card, room for the buttons that lie over it (`ShellMarks`), and the marks of what it is
//  about (docs/features/iphone-look.md, "Aere Agents").
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

// MARK: - The top

/// How much of the row at the top the buttons take that lie over the page. None beside iOS's strip, which has them.
struct RowButtons: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    /// Between them there is no room for a name: it has a row of its own, below.
    var isFull = false
    var isEmpty: Bool { leading == 0 && trailing == 0 }
}

extension EnvironmentValues {
    @Entry var rowButtons = RowButtons()
}

/// A row at the very top: optically center-aligned beside the status cluster on an open vertical Duo (without collapsing reserved height to 0),
/// locked to the measured side-strip camera baseline on Duo landscape/cover (with a15 posture fallbacks), and cleanly below the Dynamic Island / bezel edge on standard iPhones.
struct AtTop: ViewModifier {
    static let height: CGFloat = PhoneTopBarLayout.barHeight
    /// It lies over the page, which starts at the top itself.
    var isOver = false
    /// Never beside the clock.
    var isBelow = false
    @Environment(\.topRow) private var row
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockRoom) private var clockRoom
    @Environment(\.duoCamera) private var duoCamera
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        let placement = PhoneTopBarLayout.placement(
            safeTop: clockRoom,
            rowMaxY: row?.maxY,
            rowMinY: row?.minY,
            rowCenterY: row?.centerY,
            hasStrip: strip != nil,
            stripCenterY: duoCamera?.measuredCenterY,
            isBelow: isBelow,
            isCompactHeight: verticalSizeClass == .compact
        )
        content
            // As iOS's own title bars: it stays one line, and the page below has the room.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(height: Self.height)
            .frame(height: isOver ? 0 : placement.reservedHeight, alignment: .top)
            .padding(.top, placement.topPadding)
            .offset(y: -placement.up)
    }
}

extension View {
    /// Soft paper-tone fade behind top-bar controls anchored explicitly from raw screen `y = 0` through the visible controls
    /// (and any extra subtitle row below them), so scrolled content dissolves smoothly underneath instead of clashing behind pills.
    func topBarScrim(
        paper: Color = .paper,
        isOver: Bool = false,
        isBelow: Bool = false,
        extraContentBelow: CGFloat = 0,
        ignoreHorizontal: Bool = true,
        isVisible: Bool = true
    ) -> some View {
        modifier(TopBarScrim(
            paper: paper,
            isOver: isOver,
            isBelow: isBelow,
            extraContentBelow: extraContentBelow,
            ignoreHorizontal: ignoreHorizontal,
            isVisible: isVisible
        ))
    }
}

private struct TopBarScrim: ViewModifier {
    let paper: Color
    let isOver: Bool
    let isBelow: Bool
    let extraContentBelow: CGFloat
    let ignoreHorizontal: Bool
    let isVisible: Bool
    @Environment(\.topRow) private var row
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockRoom) private var clockRoom
    @Environment(\.duoCamera) private var duoCamera
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        let placement = PhoneTopBarLayout.placement(
            safeTop: clockRoom,
            rowMaxY: row?.maxY,
            rowMinY: row?.minY,
            rowCenterY: row?.centerY,
            hasStrip: strip != nil,
            stripCenterY: duoCamera?.measuredCenterY,
            isBelow: isBelow,
            isCompactHeight: verticalSizeClass == .compact
        )
        let scrim = placement.scrimGeometry(
            safeTop: clockRoom,
            isOver: isOver,
            extraContentBelow: extraContentBelow
        )
        content.background(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: paper.opacity(0.96), location: 0),
                    .init(color: paper.opacity(0.9), location: scrim.fadeStartStop),
                    .init(color: paper.opacity(0), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: scrim.height)
            .offset(y: scrim.topOffset)
            .ignoresSafeArea(edges: ignoreHorizontal ? .horizontal : [])
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Where the person is, in the middle of that row.
struct TopLine: View {
    let title: String
    var mark = PageMark.none
    /// Background color used for the soft top fade scrim (matches dark terminal paper when provided).
    var paper: Color = .paper
    /// Of a list: the page's own title is still on screen, and says the same. Nil: the page has none.
    var isAtRest: Bool?
    /// Its name is typed over.
    var rename: ((String) -> Void)?
    /// What a press on it offers.
    var menu: AnyView?
    /// What pressing and holding it offers.
    var acts: () -> [HoldAct] = { [] }
    /// (Agents on other machines) Beside the name: the Macs this chat's agent works on.
    var works: (link: PhoneLink, chat: UUID)?
    /// It has a row of its own (`RowButtons.isFull`), also until the page is as wide as it gets: between the buttons it was cut for a moment.
    @State private var isBelow: Bool?
    /// The same name in another place: it doesn't fade into itself.
    @State private var isMoving = false
    @State private var rising: Task<Void, Never>?
    @Environment(\.rowButtons) private var buttons
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let isBelow = isBelow ?? buttons.isFull, isAway = isAtRest == true, isOver = isAtRest != nil && (buttons.isEmpty || isBelow)
        HStack(spacing: 8) { Named(title: title, menu: menu, isRenamed: rename != nil) {
            HStack(spacing: 9) {
                mark
                Group {
                    if let rename { NameField(name: title, done: rename) } else { Text(verbatim: title).lineLimit(1).contentTransition(isMoving ? .identity : .opacity) }
                }
                .font(.system(.callout, design: .rounded, weight: .heavy))
                if menu != nil { PenMark(.down, side: 12, weight: 3) }
            }
            .padding(.leading, mark == .none ? 15 : 7)
            .padding(.trailing, 15)
            .frame(height: 40)
            .onInk(corner: 16, shadow: 3)
        }
        .holds(acts)
        if let works, rename == nil { WorksOnChip(link: works.link, chat: works.chat) }
        }
        .opacity(isAway ? 0 : 1)
        .offset(y: isAway && !isCalm ? -12 : 0)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: isAway)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: rename != nil)
        .accessibilityHidden(isAway)
        .frame(maxWidth: 420)
        // In the middle of what the buttons leave: beside the clock of an iPhone Duo that isn't the page's.
        .frame(maxWidth: .infinity)
        .padding(.leading, isBelow ? 14 : max(14, buttons.leading))
        .padding(.trailing, isBelow ? 14 : max(14, buttons.trailing))
        .modifier(AtTop(isOver: isOver, isBelow: isBelow))
        .onChange(of: buttons.isFull, initial: true) { old, new in move(from: old, to: new) }
        // What scrolls away under it fades.
        .topBarScrim(
            paper: paper,
            isOver: isOver,
            isBelow: isBelow,
            isVisible: !isAway
        )
    }

    private func move(from old: Bool, to new: Bool) {
        rising?.cancel()
        guard old != new else { return isBelow = new }
        rising = Task { @MainActor in
            if !new { try? await Task.sleep(for: .milliseconds(240)) }
            guard !Task.isCancelled else { return }
            isMoving = true
            withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isBelow = new } completion: { isMoving = false }
        }
    }
}

extension TopLine {
    /// The Macs that chat's agent works on stand beside the name.
    func works(_ link: PhoneLink, _ chat: UUID?) -> TopLine {
        var line = self
        line.works = chat.map { (link, $0) }
        return line
    }
}

/// (Agents on other machines) Which of the person's other Macs a chat's agent works on; a press takes that back. Nothing where there is none.
private struct WorksOnChip: View {
    let link: PhoneLink
    let chat: UUID
    @State private var problem: String?

    var body: some View {
        let machines = link.chats[chat]?.state.machines ?? []
        Group {
            if !machines.isEmpty {
                Menu {
                    ForEach(machines) { machine in
                        Section(machine.name) {
                            Button("Stop Working There") { Task { problem = await link.press { .stopWork(id: $0, chat: chat, machine: machine.id) } } }.disabled(!link.isOn)
                        }
                    }
                } label: {
                    PenMark(.mac, side: 21).frame(width: 40, height: 40).onInk(corner: 16, shadow: 3)
                }
                .buttonStyle(.press)
                .foregroundStyle(Color.ink)
                .accessibilityLabel("Works on \(machines.map(\.name).formatted(.list(type: .and)))")
                .transition(.opacity)
            }
        }
        .animation(.fade, value: machines)
        .alert("It may still work there", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
    }
}

/// The small card with the name is a header, or a button with a menu.
private struct Named<Card: View>: View {
    let title: String
    let menu: AnyView?
    let isRenamed: Bool
    @ViewBuilder let card: Card

    var body: some View {
        if let menu {
            Menu { menu } label: { card }.buttonStyle(.press).foregroundStyle(Color.ink).accessibilityLabel(title)
        } else {
            card.accessibilityElement(children: isRenamed ? .contain : .ignore).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
        }
    }
}

/// What a page or a row is about.
enum PageMark: Equatable, View {
    case none
    case pen(PenIcon)
    case project(String?)
    case agent(String)
    /// `RemoteThread.group`.
    case thread(String)

    var body: some View {
        switch self {
        case .none: EmptyView()
        case .pen(let icon): PenMark(icon, side: 20).frame(width: 26)
        case .project(let icon): ProjectMark(stored: icon, side: 27)
        case .agent(let kind): AgentMark(kind: kind).frame(width: 26)
        case .thread(let group): ThreadMark(group: group, isStill: true).frame(width: 26)
        }
    }
}

/// A coding agent's own logo. One this app doesn't know has a pen.
struct AgentMark: View {
    let kind: String
    @ScaledMetric private var side: CGFloat

    init(kind: String, side: CGFloat = 20) {
        self.kind = kind
        _side = ScaledMetric(wrappedValue: side, relativeTo: .body)
    }

    var body: some View {
        Group {
            if let mark = AgentBrandMark.forAgent(kind) {
                PenDrawing(data: mark.pathData, box: CGSize(width: 24, height: 24)).fill(style(of: mark.paint), style: FillStyle(eoFill: true))
            } else { PenDrawing(data: PenIcon.write.rawValue, box: CGSize(width: 24, height: 24)).stroke(Color.ink, style: .init(lineWidth: side / 11, lineCap: .round, lineJoin: .round)) }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func style(of paint: AgentBrandMark.Paint) -> AnyShapeStyle {
        func color(_ hex: UInt32) -> Color { Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255) }
        return switch paint {
        case .color(let hex): AnyShapeStyle(color(hex))
        case .ink: AnyShapeStyle(Color.ink)
        case .gradient(let stops, let from, let to):
            AnyShapeStyle(LinearGradient(stops: stops.map { .init(color: color($0.1), location: $0.0) }, startPoint: UnitPoint(x: from.x / 24, y: from.y / 24), endPoint: UnitPoint(x: to.x / 24, y: to.y / 24)))
        }
    }
}

/// How a thread stands (`RemoteThread.group`).
struct ThreadMark: View {
    let group: String
    var side: CGFloat = 18
    /// Over its own chat, where the line at the end moves.
    var isStill = false

    var body: some View {
        ZStack {
            switch group {
            case "needsYou": Capsule().fill(Color.signal).frame(width: 3.4, height: side * 0.52).offset(y: -side * 0.14); Circle().fill(Color.signal).frame(width: 4, height: 4).offset(y: side * 0.34)
            case "working": if isStill { Squiggle(wave: side * 0.72).stroke(Color.ink, style: .init(lineWidth: 2.2, lineCap: .round)).frame(width: side, height: side * 0.55).clipped() } else { LoopMark(side: side - 3) }
            case "review": PenMark(.check, side: side, weight: 3).foregroundStyle(Color.good)
            case "resolved": PenMark(.check, side: side, weight: 2.4).foregroundStyle(Color.inkSoft)
            default: Circle().fill(Color.inkSoft.opacity(0.6)).frame(width: 6, height: 6)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// How something is doing, at the end of its row.
struct RowState: View {
    /// `RemoteThread.group`.
    let group: String
    var isUnseen = false

    var body: some View {
        ZStack(alignment: .trailing) {
            if group == "working" { InkTrail().frame(width: 40, height: 13).accessibilityHidden(true).transition(.opacity) }
            else if group == "needsYou" || isUnseen { NeedDot().transition(.scale.combined(with: .opacity)) }
        }
        .animation(.fade, value: group)
        .animation(.fade, value: isUnseen)
    }
}

// MARK: - Pages that are a list

/// Its title is large, and goes into the small card at the top when it is scrolled away.
struct ListPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @State private var isScrolled = false
    private let app = AppModel.shared
    @Environment(\.barLift) private var lift

    var body: some View {
        // (It would move while another page comes over it.)
        let isUnderCoach = app.coach.move != nil && (app.showsCoach || !app.path.isEmpty)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                    .padding(.leading, 6)
                    .padding(.bottom, 14)
                content
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.top, isUnderCoach ? 72 : 8)
            .padding(.bottom, 26 + lift)
            .animation(.fade, value: title)
            .animation(Feel.far.animation, value: isUnderCoach)
            .putsKeyboardAway()
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 46 } action: { _, now in isScrolled = now }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { app.shown.wake(); try? await Task.sleep(for: .seconds(1)) }
        .safeAreaInset(edge: .top, spacing: 0) { TopLine(title: title, isAtRest: !isScrolled) }
        .overlay(alignment: .bottom) {
            // Behind the tabs. Not over a name that is typed there: iOS scrolls it no further than right above the keyboard.
            if lift > 0 { LinearGradient(colors: [.paper.opacity(0), .paper.opacity(0.94)], startPoint: .top, endPoint: .center).frame(height: lift + 44).ignoresSafeArea(.container, edges: .bottom).allowsHitTesting(false).opacity(app.naming?.place == .threads ? 0 : 1).animation(.fade, value: app.naming) }
        }
        .background { PaperDots().ignoresSafeArea() }
        .onPaper()
        .navigationTitle(title)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Over a page's list, while it is searched (`AppModel.searchesPage`).
struct PageSearch: View {
    let name: String
    @Binding var words: String
    @FocusState private var isSearching: Bool
    private let app = AppModel.shared

    var body: some View {
        HStack(spacing: 8) {
            PenMark(.search, side: 18).soft()
            TextField(name, text: $words, prompt: Text(name).foregroundStyle(Color.inkSoft)).focused($isSearching).accessibilityLabel(name).submitLabel(.search).autocorrectionDisabled()
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 46)
        .onInk(corner: 16, shadow: 3)
        .contentShape(.rect)
        .onTapGesture {
            KeyboardFinger.wrote = .now
            isSearching = true
        }
        .padding(.bottom, 12)
        .padding(.trailing, 4)
        // (Not when the person comes back to what they found.)
        .onAppear { if words.isEmpty { isSearching = true } }
        .onChange(of: app.searchesPage) { isSearching = app.searchesPage }
    }
}

/// The name of a group of rows; a press folds it.
struct FoldHeading: View {
    let title: String
    @Binding var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        Button { withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() } } label: {
            HStack(spacing: 7) {
                Text(title).font(.system(.subheadline, design: .rounded, weight: .heavy))
                PenMark(.down, side: 12, weight: 3).rotationEffect(.degrees(isOpen ? 0 : -90))
            }
            .soft()
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isOpen ? "Open" : "Folded")
    }
}

/// What a Mac looks like, small, and whether it can be reached.
struct MacMark: View {
    let link: PhoneLink
    var side: CGFloat = 20
    var hasLamp = true

    var body: some View {
        MachinePicture(kind: MachineKind(rawValue: link.mac.picture.rawValue) ?? .mac, line: 2.6)
            .scaleEffect(side / MachinePicture.size.width).frame(width: side, height: side)
            .overlay(alignment: .bottomTrailing) {
                if hasLamp { Circle().fill(link.isOn ? Color.good : .inkSoft).stroke(Color.paper, lineWidth: 1.5).frame(width: 8, height: 8).offset(x: 2, y: 0) }
            }
            .animation(.fade, value: link.isOn)
            .accessibilityHidden(true)
    }
}
