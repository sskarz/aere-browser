//
//  SettingsPieces.swift
//  Aere Browser (iPhone)
//
//  (Settings, 2026-12-25) What every page of Settings is made of: the sheet with its heading and its picture, cards, and the rows in them
//  (docs/features/iphone-look.md, "Settings").
//

import AereBrowserKit
import Foundation
import SwiftUI

/// A page of Settings that is not its first one.
enum SettingsPlace: Hashable {
    case history, websiteData, clearing, searchWords, flightPaths, keys
    /// Nil: a new one.
    case searchWord(UUID?), flightPath(UUID?)
    /// In the Library. (With the id it is going to have, where there is none yet.)
    case note(UUID)

    var title: String {
        switch self {
        case .history: "History"
        case .websiteData: "Website Data"
        case .clearing: "Clear Data"
        case .searchWords: "Site Searches"
        case .flightPaths: "Flight Paths"
        case .keys: "Keyboard Shortcuts"
        case .searchWord(let id): id == nil ? "New Site Search" : "Site Search"
        case .flightPath(let id): id == nil ? "New Flight Path" : "Flight Path"
        case .note: "Notes"
        }
    }

    @ViewBuilder var page: some View {
        switch self {
        case .history: HistoryList()
        case .websiteData: SiteDataList()
        case .clearing: ClearDataPage()
        case .searchWords: SearchWordsPage()
        case .flightPaths: FlightPathsPage()
        case .keys: KeysPage()
        case .searchWord(let id): SearchWordPage(id: id)
        case .flightPath(let id): FlightPathPage(id: id)
        case .note(let id): NotePage(id: id).id(id)
        }
    }

    /// What is written has the picture's room too, unless the picture stands beside it.
    fileprivate var needsRoom: Bool { if case .note = self { true } else { false } }
}

// MARK: - The sheet

/// The heading and the picture stay, the pages change below them. On an open iPhone Duo those are beside each other, and `beside` stands below the picture.
struct SettingsSheet<Beside: View, Root: View>: View {
    let title: String
    let scene: SettingsScene
    @ViewBuilder var beside: Beside
    /// `isWide`: what is in `beside` is in sight already.
    @ViewBuilder var root: (_ isWide: Bool) -> Root
    /// A page that was asked for from outside. It is nil again once it is there.
    private let wanted: Binding<SettingsPlace?>

    @State private var show: SettingsShow
    @State private var path: [SettingsPlace] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(title: String, scene: SettingsScene, wanted: Binding<SettingsPlace?> = .constant(nil), @ViewBuilder beside: () -> Beside, @ViewBuilder root: @escaping (_ isWide: Bool) -> Root) {
        self.title = title
        self.scene = scene
        self.beside = beside()
        self.root = root
        self.wanted = wanted
        _show = State(initialValue: SettingsShow(scene))
    }

    var body: some View {
        GeometryReader { screen in
            // (The keyboard takes from the height: the picture is what gives way.)
            let isWide = screen.size.width >= 640, hasRoom = isWide || screen.size.height >= 480 && path.last?.needsRoom != true, layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 0) {
                    heading
                    if !textSize.isAccessibilitySize { picture(high: isWide ? min(190, screen.size.height * 0.36) : screen.size.height > 700 ? 146 : 116, hasRoom: hasRoom) }
                    if isWide {
                        ScrollView { beside.padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 24) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).fadesAtTop()
                    }
                }
                .frame(width: isWide ? min(372, screen.size.width * 0.46) : nil)
                NavigationStack(path: $path) {
                    root(isWide).settingsPlace(isFirst: true).navigationDestination(for: SettingsPlace.self) { $0.page.settingsPlace() }
                }
                // (Beside the picture they start in the middle of the sheet.)
                .environment(\.headingEdge, isWide ? 0 : screen.safeAreaInsets.leading)
                .fadesAtTop()
            }
            // (Around both: on the picture alone, the page below it was in its new place at once as the keyboard went.)
            .animation(isCalm ? .fade : Feel.page.animation, value: hasRoom)
        }
        .onChange(of: wanted.wrappedValue, initial: true) { _, place in
            guard let place else { return }
            Keyboard.putAway()
            path = [place]
            wanted.wrappedValue = nil
        }
        .background(Color.paper.ignoresSafeArea())
        .background { SheetWidth().accessibilityHidden(true) }
        .environment(show)
        .presentationSizing(SettingsSizing())
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.paper)
    }

    private var heading: some View {
        let words = path.last?.title ?? title
        return HStack(spacing: 14) {
            if !path.isEmpty {
                RoundButton(icon: .back, name: "Back") {
                    // (A field that leaves with the focus takes it back.)
                    Keyboard.putAway()
                    _ = path.popLast()
                }.keyboardShortcut("[", modifiers: .command).transition(isCalm ? .opacity : .offset(x: -16).combined(with: .opacity))
            }
            ZStack(alignment: .leading) {
                PenHeading(text: words, size: 28).minimumScaleFactor(0.6).id(words).transition(isCalm ? .opacity : .asymmetric(insertion: .offset(y: 10).combined(with: .opacity), removal: .opacity))
            }
            Spacer(minLength: 0)
            RoundButton(icon: .close, name: "Close") { dismiss() }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .animation(isCalm ? .fade : Feel.page.animation, value: path)
    }

    /// Without room for it the page comes up over it while it fades. It is still there then: what is taken away as the keyboard comes is gone at once.
    private func picture(high: CGFloat, hasRoom: Bool) -> some View {
        SettingsPicture(isSeen: hasRoom).frame(height: high).padding(.horizontal, 18)
            .scaleEffect(hasRoom || isCalm ? 1 : 0.9, anchor: .top)
            // (As one: or the checked paper behind it shows through.)
            .compositingGroup()
            .opacity(hasRoom ? 1 : 0)
            .allowsHitTesting(hasRoom)
            .frame(height: hasRoom ? high + 8 : 0, alignment: .top)
    }
}

/// On an open iPhone Duo: wide enough for two columns, and just clear of the time and battery at its edge. (Its height is the screen's: iOS keeps the sheet at the lower edge.)
private struct SettingsSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize { ProposedViewSize(width: 790, height: 620) }
}

/// iOS gives a sheet at the lower edge the width it asks for only when told to, and SwiftUI has no word for it.
private struct SheetWidth: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SheetWidthController { SheetWidthController() }
    func updateUIViewController(_ controller: SheetWidthController, context: Context) {}
}

private final class SheetWidthController: UIViewController {
    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        follow()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        follow()
    }

    private func follow() {
        var top: UIViewController = self
        while let next = top.parent { top = next }
        guard top.presentingViewController != nil else { return }
        top.sheetPresentationController?.widthFollowsPreferredContentSizeWhenEdgeAttached = true
    }
}

private struct RoundButton: View {
    let icon: PenIcon
    let name: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { PenMark(icon, side: 18, weight: 2.6).foregroundStyle(Color.ink).frame(width: 40, height: 40).background(Color.card, in: .circle).overlay { Circle().stroke(Color.ink, lineWidth: Ink.line) }.padding(2) }
            .buttonStyle(.press)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityLabel(name)
    }
}

private extension View {
    /// What scrolls goes out of sight below the picture, not at an edge.
    func fadesAtTop() -> some View {
        overlay(alignment: .top) { LinearGradient(colors: [.paper, .paper.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 10).allowsHitTesting(false).accessibilityHidden(true) }
    }

    func settingsPlace(isFirst: Bool = false) -> some View {
        // (Also behind the keyboard, whose corners are round.)
        modifier(StartsAtHeading()).background { Color.paper.ignoresSafeArea() }.toolbar(.hidden, for: .navigationBar).background { SwipeBack(isOn: !isFirst).accessibilityHidden(true) }
    }
}

private extension EnvironmentValues {
    /// What the heading keeps clear at its start, on an iPhone on its side.
    @Entry var headingEdge: CGFloat = 0
}

/// As the left of two apps on an iPhone Duo iOS keeps another 84 points clear, for a strip with nothing in it, but only inside a `NavigationStack`: a page
/// would start further in than the heading above it.
private struct StartsAtHeading: ViewModifier {
    @Environment(\.headingEdge) private var edge
    func body(content: Content) -> some View { content.safeAreaPadding(.leading, edge).ignoresSafeArea(.container, edges: .leading) }
}

/// The rows are as wide as the field above them. Where iOS keeps room at a side for the clock or the camera, a `List` counts its margin from the edge of the
/// screen: without that room added, the rows reach as far as it.
private struct SettingsListSides: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { space in
            let safe = space.safeAreaInsets
            content.contentMargins(.horizontal, EdgeInsets(top: 0, leading: 18 + safe.leading, bottom: 0, trailing: 18 + safe.trailing), for: .scrollContent)
        }
    }
}

// MARK: - Pages

/// A page of cards. `scene`: what the picture shows as it opens.
struct SettingsPage<Content: View>: View {
    var scene: SettingsScene?
    @ViewBuilder var content: Content
    @Environment(SettingsShow.self) private var show

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }.padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 24).putsKeyboardAway()
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { if let scene { show.play(scene) } }
    }
}

/// A page that is one long list, with a field to search it where there is a `prompt`. Its rows can be swiped away (`onDelete`). `end` stays below them while nobody writes.
/// `scene`: nil where the page plays its own, once it knows what is in it.
struct SettingsList<Rows: View, End: View>: View {
    let prompt: String?
    @Binding var text: String
    var scene: SettingsScene?
    @ViewBuilder var rows: Rows
    @ViewBuilder var end: End
    @Environment(SettingsShow.self) private var show
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let prompt { field(prompt) }
            List { rows.listRowBackground(Color.card).listRowSeparatorTint(Color.line) }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .modifier(SettingsListSides())
                .contentMargins(.top, 12, for: .scrollContent)
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .bottom, spacing: 0) { if !isTyping, End.self != EmptyView.self { BottomBar { end } } }
        }
        .onAppear { if let scene { show.play(scene) } }
    }

    private func field(_ prompt: String) -> some View {
        HStack(spacing: 10) {
            PenMark(.search, side: 18).soft()
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Color.inkSoft)).focused($isTyping).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty { Button { text = "" } label: { PenMark(.close, side: 15).soft().frame(width: 30, height: 44) }.buttonStyle(.press).accessibilityLabel("Clear Text").transition(.opacity) }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .settingsPaper(corner: 15)
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .animation(.fade, value: text.isEmpty)
    }
}

extension SettingsList where End == EmptyView {
    init(prompt: String? = nil, text: Binding<String> = .constant(""), scene: SettingsScene? = nil, @ViewBuilder rows: () -> Rows) { self.init(prompt: prompt, text: text, scene: scene, rows: rows) {} }
}

private extension View {
    func settingsPaper(corner: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return background(Color.card, in: shape).clipShape(shape).overlay { shape.strokeBorder(Color.line, lineWidth: 1.6).allowsHitTesting(false) }
    }
}

/// Rows that belong together, with a line between them.
struct SettingsCard<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let title { PenHeading(text: title).padding(.leading, 6) }
            Group(subviews: content) { rows in
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        VStack(spacing: 0) {
                            if row.id != rows.first?.id { Color.line.opacity(0.75).frame(height: 1.6).padding(.leading, 54) }
                            row
                        }
                        .transition(Settling())
                    }
                }
                .animation(isCalm ? .fade : Feel.quiet.animation, value: rows.map(\.id))
            }
            .settingsPaper(corner: 18)
        }
    }
}

// MARK: - Rows

/// The colors are the ones these things have in the Mac's Settings.
enum SettingsStamp {
    case browser, web, sync
    fileprivate var color: Color {
        switch self {
        case .browser: .ink
        case .web: .web
        case .sync: .moss
        }
    }
}

/// An icon, a name, and what stands at the end. `note`: only for what isn't as the row says.
struct SettingsRow<End: View>: View {
    let icon: PenIcon?
    let name: String
    var stamp = SettingsStamp.browser
    var note: String?
    @ViewBuilder var end: End
    @Environment(SettingsShow.self) private var show
    @ScaledMetric(relativeTo: .body) private var side = 30.0

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                PenMark(icon, side: 18, weight: 2.4).foregroundStyle(Color.card).frame(width: side, height: side).background(stamp.color, in: .rect(cornerRadius: side * 0.3, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).bold().foregroundStyle(Color.ink)
                if let note { Text(note).font(.subheadline).soft().transition(.opacity) }
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, icon == nil ? 4 : 0).animation(.fade, value: note)
            end
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 54)
        .background(Color.line.opacity(show.touched == name ? 0.36 : 0))
        .animation(.fade, value: show.touched == name)
        .contentShape(.rect)
    }
}

/// `scene`: what the picture shows once it is on or off.
struct SettingsSwitch: View {
    let icon: PenIcon?
    let name: String
    var stamp: SettingsStamp
    var note: String?
    @Binding var isOn: Bool
    let scene: (Bool) -> SettingsScene
    @Environment(SettingsShow.self) private var show

    init(_ icon: PenIcon?, _ name: String, stamp: SettingsStamp = .browser, note: String? = nil, isOn: Binding<Bool>, scene: @escaping (Bool) -> SettingsScene) {
        self.icon = icon
        self.name = name
        self.stamp = stamp
        self.note = note
        _isOn = isOn
        self.scene = scene
    }

    var body: some View {
        Button {
            isOn.toggle()
            show.play(scene(isOn), touched: name)
        } label: { SettingsRow(icon: icon, name: name, stamp: stamp, note: note) { InkSwitch(isOn: isOn) } }
            .buttonStyle(SettingsPress())
            .accessibilityRepresentation {
                Toggle(isOn: Binding { isOn } set: { isOn = $0; show.play(scene($0), touched: name) }) {
                    Text(name)
                    if let note { Text(note) }
                }
            }
            .sensoryFeedback(.selection, trigger: isOn)
    }
}

/// To another page. `value`: how many there are, or what is chosen.
struct SettingsLink: View {
    let icon: PenIcon?
    let name: String
    var stamp: SettingsStamp
    var value: String?
    let place: SettingsPlace

    init(_ icon: PenIcon?, _ name: String, stamp: SettingsStamp = .browser, value: String? = nil, to place: SettingsPlace) {
        self.icon = icon
        self.name = name
        self.stamp = stamp
        self.value = value
        self.place = place
    }

    var body: some View {
        NavigationLink(value: place) {
            SettingsRow(icon: icon, name: name, stamp: stamp) {
                if let value { Text(value).font(.subheadline).bold().soft().contentTransition(.numericText()).transition(.opacity) }
                PenMark(.next, side: 14).foregroundStyle(Color.ink.opacity(0.5))
            }
            .animation(.fade, value: value)
        }
        .buttonStyle(SettingsPress())
    }
}

/// One of a few, in iOS's own menu. `scene`: what the picture shows for the chosen one.
struct SettingsMenu: View {
    struct Choice: Identifiable {
        let id: String
        let name: String
    }

    let icon: PenIcon?
    let name: String
    var stamp: SettingsStamp
    let choices: [Choice]
    @Binding var chosen: String
    let scene: (String) -> SettingsScene
    @Environment(SettingsShow.self) private var show

    init(_ icon: PenIcon?, _ name: String, stamp: SettingsStamp = .browser, choices: [Choice], chosen: Binding<String>, scene: @escaping (String) -> SettingsScene) {
        self.icon = icon
        self.name = name
        self.stamp = stamp
        self.choices = choices
        _chosen = chosen
        self.scene = scene
    }

    var body: some View {
        let value = choices.first { $0.id == chosen }?.name ?? ""
        Menu {
            Picker(name, selection: Binding { chosen } set: { chosen = $0; show.play(scene($0), touched: name) }) {
                ForEach(choices) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            SettingsRow(icon: icon, name: name, stamp: stamp) {
                Text(value).font(.subheadline).bold().soft().contentTransition(.opacity)
                PenMark(.down, side: 14).foregroundStyle(Color.ink.opacity(0.5))
            }
            .animation(.fade, value: value)
        }
        .menuStyle(.button)
        .buttonStyle(SettingsPress())
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

struct SettingsButton: View {
    let icon: PenIcon?
    let name: String
    var stamp: SettingsStamp
    let action: () -> Void

    init(_ icon: PenIcon?, _ name: String, stamp: SettingsStamp = .browser, action: @escaping () -> Void) {
        self.icon = icon
        self.name = name
        self.stamp = stamp
        self.action = action
    }

    var body: some View { Button(action: action) { SettingsRow(icon: icon, name: name, stamp: stamp) {} }.buttonStyle(SettingsPress()) }
}

/// One of several things to take along, with a box to tick.
struct SettingsTick: View {
    let icon: PenIcon?
    let name: String
    var stamp: SettingsStamp
    @Binding var isOn: Bool

    init(_ icon: PenIcon?, _ name: String, stamp: SettingsStamp = .browser, isOn: Binding<Bool>) {
        self.icon = icon
        self.name = name
        self.stamp = stamp
        _isOn = isOn
    }

    var body: some View {
        Button { isOn.toggle() } label: { SettingsRow(icon: icon, name: name, stamp: stamp) { InkTick(isOn: isOn) } }
            .buttonStyle(SettingsPress())
            .accessibilityRepresentation { Toggle(name, isOn: $isOn) }
            .sensoryFeedback(.selection, trigger: isOn)
    }
}

/// The red pen draws the tick.
private struct InkTick: View {
    let isOn: Bool
    var body: some View {
        PenDrawing(data: PenIcon.check.rawValue, box: CGSize(width: 24, height: 24)).trim(from: 0, to: isOn ? 1 : 0).stroke(Color.signal, style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            // (A line without length still has its round end.)
            .opacity(isOn ? 1 : 0)
            .frame(width: 19, height: 19)
            .frame(width: 26, height: 26)
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ink, lineWidth: Ink.line) }
            .animation(.easeOut(duration: 0.3), value: isOn)
            .accessibilityHidden(true)
    }
}

/// A few short words side by side, one of them chosen. `name`: what is read out.
struct SettingsChoice<Value: Hashable>: View {
    let label: String
    let values: [(value: Value, word: String, name: String)]
    @Binding var chosen: Value
    @Namespace private var row
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.value) { one in
                let isChosen = one.value == chosen
                Button { chosen = one.value } label: {
                    Text(one.word).font(.subheadline).fontWeight(.heavy).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 5)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background { if isChosen { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.ink, lineWidth: Ink.line).matchedGeometryEffect(id: isCalm ? one.word : "chosen", in: row) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel(one.name)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .settingsPaper(corner: 15)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .animation(isCalm ? .fade : Feel.panel.animation, value: chosen)
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A row darkens under a finger. It fills its card from side to side, so it doesn't get smaller.
struct SettingsPress: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(Color.line.opacity(configuration.isPressed ? 0.5 : 0)).opacity(isEnabled ? 1 : 0.45).animation(.fade, value: configuration.isPressed)
    }
}

/// Ink runs into it from the side the knob comes from.
struct InkSwitch: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack(alignment: .leading) {
            Color.paper
            Circle().fill(Color.ink).frame(width: 30, height: 30).scaleEffect(isOn ? 3.6 : 0.01).opacity(isOn ? 1 : 0)
        }
        .frame(width: 50, height: 30)
        .clipShape(.capsule)
        .overlay { Capsule().strokeBorder(Color.ink, lineWidth: Ink.line) }
        .overlay(alignment: .leading) {
            Circle().fill(Color.card).overlay { Circle().strokeBorder(Color.ink, lineWidth: Ink.line) }.frame(width: 20, height: 20).offset(x: isOn ? 25 : 5)
        }
        .animation(isCalm ? .fade : Feel.panel.animation, value: isOn)
        .accessibilityHidden(true)
    }
}
