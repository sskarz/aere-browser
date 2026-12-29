//
//  StageBar.swift
//  Aere Browser (iPhone)
//
//  (New look, 2026-12-25) The one bar at the bottom. It is the address of the page, then the Spaces, the search or the menu, and grows from
//  one into the other. Beside it: the tray with the essential tabs.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit
import WebKit

struct TheBar: View {
    let layout: StageLayout
    let kind: StageLayout.Bar
    let frame: CGRect
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        // iOS's box for Find in Page stands where the bar is.
        let isAway = model.isFinding && kind != .search, pill = pill
        ZStack(alignment: .bottom) {
            if kind == .address || kind == .name { WithListening(isOn: layout.isListening && kind == .address) { AddressFace(isName: kind == .name).frame(height: kind == .name ? frame.height : StageLayout.bar) }.frame(width: frame.width).environment(\.colorScheme, pill.scheme).animation(.easeInOut(duration: 0.25), value: pill.scheme).modifier(Grounded()).transition(face) }
            if kind == .fold { WithListening(isOn: layout.isListening) { FoldFace().frame(height: StageLayout.bar) }.frame(width: frame.width).environment(\.colorScheme, pill.scheme).animation(.easeInOut(duration: 0.25), value: pill.scheme).modifier(Grounded()).transition(face) }
            if kind == .hide { HideFace().frame(width: frame.width, height: StageLayout.bar).modifier(Grounded()).transition(face) }
            if kind == .ask, let asking = model.page?.asking { AskFace(asking: asking, most: layout.mostAsk).frame(width: frame.width).modifier(Grounded()).transition(face) }
            if kind == .mark, let marking = model.page?.marking { MarkFace(marking: marking, most: layout.mostAsk).id(marking.id).frame(width: frame.width).modifier(Grounded()).transition(face) }
            if kind == .tabs { WithListening(isOn: layout.isListening) { SpacesRow(width: frame.width).frame(height: StageLayout.tabsBar) }.frame(width: frame.width).modifier(Grounded()).transition(face) }
            if kind == .menu { MenuFace(most: layout.mostMenu).frame(width: frame.width).modifier(Grounded()).transition(face) }
            if kind == .space { SpaceFace(most: frame.height).frame(width: frame.width).modifier(Grounded()).transition(face) }
            // It is there at once, on paper of its own: the address would shine through it while it goes.
            if kind == .search { SearchFace(most: frame.maxY - layout.searchTop).frame(width: frame.width).background(Color.card).modifier(Grounded()).transition(isCalm ? .opacity : .asymmetric(insertion: .identity, removal: face)) }
        }
        // What comes in it moves with it from the start.
        .geometryGroup()
        .frame(width: frame.width, height: frame.height, alignment: .bottom)
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .allowsHitTesting(!model.isTurning)
        .background { BarPaper(pill: pill, isPill: [.address, .name, .fold].contains(kind), corner: min(18, frame.height / 2)).geometryGroup() }
        .geometryGroup()
        .offset(x: frame.minX, y: frame.minY + (isAway ? 90 : 0))
        .opacity(isAway ? 0 : 1)
        .allowsHitTesting(!isAway)
        .accessibilityHidden(isAway)
        .animation(Feel.quiet.moving(isCalm), value: isAway)
        // What stands in it has to fit. The address is in the search too, as large as the person likes.
        .dynamicTypeSize(...([.search, .menu, .ask, .mark].contains(kind) ? .accessibility5 : .accessibility1))
    }

    private var pill: Pill {
        let isDark = phone == .dark, page = model.page, isOurs = page == nil || page?.problem != nil || page?.reader != nil
        return Pill(look: model.sidebar.space.look, isOnDark: isOurs ? isDark : page?.ground.isDark ?? isDark, phone: isDark)
    }
    @Environment(\.phoneScheme) private var phone

    /// One goes up as the next one comes from below.
    private var face: AnyTransition {
        isCalm ? .opacity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.02)).combined(with: .offset(y: 14)), removal: .opacity.animation(.easeOut(duration: 0.2)).combined(with: .offset(y: -14)))
    }
}

/// Over a page the bar has the Space's color, so it is seen on every site, and says where the person is.
private struct Pill: Equatable {
    let look: PhoneLook
    /// The page is dark.
    let isOnDark: Bool
    /// What is written on it is light.
    let isDark: Bool

    init(look: PhoneLook, isOnDark: Bool, phone: Bool) {
        (self.look, self.isOnDark) = (look, isOnDark)
        // (A Space without a color would be white on a white page: it is what the page isn't.)
        isDark = look.isPlain ? !isOnDark : look.isDark(phone)
    }
    var scheme: ColorScheme { isDark ? .dark : .light }
}

/// Behind the bar: a card, and over a page the pill.
private struct BarPaper: View {
    let pill: Pill
    let isPill: Bool
    let corner: CGFloat
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous), around = Ink.line + 2
        ZStack {
            InkSurface(corner: corner)
            ZStack {
                // Around its ink a thin line of the opposite: one of the two is seen on whatever the page has there, a photo too.
                RoundedRectangle(cornerRadius: corner + around, style: .continuous).fill(Color.card).padding(-around)
                CheckerPaper(color: pill.isDark == pill.isOnDark ? .ink : .card).clipShape(shape).offset(x: 5, y: 5)
                if pill.look.isPlain { shape.fill(Color.card) } else { SpacePaper(look: pill.look).environment(\.colorScheme, phone).clipShape(shape) }
                InkOutline(corner: corner)
            }
            .environment(\.colorScheme, pill.scheme)
            .animation(.easeInOut(duration: 0.25), value: pill)
            .animation(.easeInOut(duration: 0.2)) { $0.opacity(isPill ? 1 : 0) }
        }
        .accessibilityHidden(true)
    }
}

/// It stands on the bar's lower edge, and counts as nothing: whatever else comes or goes, that place stays the same.
private struct Grounded: ViewModifier {
    func body(content: Content) -> some View { content.frame(height: 0, alignment: .bottom) }
}

// MARK: - The address

/// Above what is there, a page that is read aloud. The rest stays where it is.
private struct WithListening<Content: View>: View {
    let isOn: Bool
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            if isOn { ListenRow().frame(height: StageLayout.listen).transition(.opacity) }
            content
        }
    }
}

private struct AddressFace: View {
    let isName: Bool
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @ScaledMetric(relativeTo: .callout) private var size = 16.0
    @ScaledMetric(relativeTo: .callout) private var small = 14.0

    var body: some View {
        let page = model.page, isLoading = page?.isLoading == true && page?.problem == nil, hasButtons = !isName
        HStack(spacing: 0) {
            Button { model.pressTabs() } label: {
                // Beside the page they are a sidebar: this puts it away, and brings it back.
                ZStack { if model.isWide { PenMark(.sidebar, side: 24).transition(.opacity) } else { TabsMark(url: page?.url, isLoading: isLoading || page?.translation.state == .translating, side: 27).transition(.opacity) } }.frame(width: 52, height: 52).motion(value: model.isWide)
            }
                .buttonStyle(.press).disabled(model.isWide && page == nil).accessibilityLabel(model.tabsName).modifier(Folded(isFolded: !hasButtons))
            Button { if let page, isName { page.stopReading() } else { model.search() } } label: {
                PageAddress(url: page?.url).font(.system(size: isName ? small : size, weight: .heavy, design: .rounded)).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, hasButtons ? 0 : 14)
            }
            .buttonStyle(.pressRow)
            .accessibilityHint(isName ? "Shows the bar" : "Search or enter an address")
            Button { model.pressMenu() } label: { PenMark(.more, weight: 2.8).frame(width: 52, height: 52) }
                .buttonStyle(.press).disabled(page == nil).accessibilityLabel("More for this page").modifier(Folded(isFolded: !hasButtons))
        }
        // Up with it are the tabs. (Beside the page there is nothing to pull.)
        .overlay(alignment: .top) { if page != nil, !model.isWide { Grip(way: .init(width: 0, height: -1)).padding(.top, 5).opacity(hasButtons ? 1 : 0).allowsHitTesting(false) } }
        .overlay(alignment: .bottom) { ComingLine(page: page) }
        // Read down, the bar is as wide as this.
        .background { PageAddress(url: page?.url).font(.system(size: small, weight: .heavy, design: .rounded)).fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stage.nameWidth = $0 }.accessibilityHidden(true) }
        .id(page?.id)
        .transition(.opacity)
    }
}

/// The ink runs as far as the page has come.
private struct ComingLine: View {
    let page: TabPage?
    var body: some View {
        let isLoading = page?.isLoading == true && page?.problem == nil
        GeometryReader { space in
            // (Only while it loads: it is drawn anew with every frame.)
            if isLoading { InkLine(color: .ink, line: 2.2, isSoft: false).frame(width: max(0, (space.size.width - 28) * max(0.12, page?.progress ?? 0)), height: 7).padding(.leading, 14).transition(.opacity) }
        }
        .frame(height: 9)
        .animation(.easeOut(duration: 0.25), value: isLoading)
        .animation(.easeOut(duration: 0.3), value: page?.progress)
        .allowsHitTesting(false)
    }
}

/// What lies over a pinned tab goes again, or stays as a tab of its own.
private struct FoldFace: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @ScaledMetric(relativeTo: .callout) private var size = 16.0

    var body: some View {
        HStack(spacing: 0) {
            Button { model.closeFold() } label: { PenMark(.close).frame(width: 52, height: 52) }.buttonStyle(.press).accessibilityLabel("Close")
            PageAddress(url: model.page?.url).font(.system(size: size, weight: .heavy, design: .rounded)).frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { model.foldToTab(isCalm: isCalm) } label: { PenMark(.out).frame(width: 52, height: 52) }.buttonStyle(.press).accessibilityLabel("Open as a Tab")
        }
        .overlay(alignment: .bottom) { ComingLine(page: model.page) }
    }
}

/// While parts of the page are hidden.
private struct HideFace: View {
    @Environment(BrowserModel.self) private var model
    @ScaledMetric(relativeTo: .callout) private var size = 16.0

    var body: some View {
        let hasAny = model.page?.justHidden.isEmpty == false
        HStack(spacing: 0) {
            Button { model.page?.unhide() } label: { PenMark(.undo).opacity(hasAny ? 1 : 0.3).frame(width: 52, height: 52) }.buttonStyle(.press).disabled(!hasAny).accessibilityLabel("Undo").motion(value: hasAny)
            Text("Hide a Part").font(.system(size: size, weight: .heavy, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            Button { model.page?.stopHiding() } label: { PenMark(.check).frame(width: 52, height: 52) }.buttonStyle(.press).accessibilityLabel("Done")
        }
    }
}

private struct Folded: ViewModifier {
    let isFolded: Bool
    func body(content: Content) -> some View { content.frame(width: isFolded ? 0 : 52).opacity(isFolded ? 0 : 1).allowsHitTesting(!isFolded).accessibilityHidden(isFolded) }
}

/// Where the person is. Always the page that is there, and always on screen (docs/features/iphone-browser.md, "Rules").
private struct PageAddress: View {
    let url: URL?

    var body: some View {
        let host = PhonePageRules.shownHost(url), isPlain = PhonePageRules.isPlain(url)
        HStack(spacing: 6) {
            // The end of an address says whose it is.
            Text(host.isEmpty ? "Search" : host).lineLimit(1).truncationMode(.head).contentTransition(.opacity)
            // (Red needs paper behind it: a Space can have any color.)
            if isPlain { Text("Not private").foregroundStyle(Color.signal).lineLimit(1).fixedSize().padding(.horizontal, 7).padding(.vertical, 2).background(Color.card, in: .capsule).transition(.opacity) }
        }
        .animation(.fade, value: host)
        .animation(.fade, value: isPlain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(host.isEmpty ? "Search or enter an address" : isPlain ? "\(host), not private" : host)
    }
}

/// The site on screen, and the way to all the others. While its page comes, or is translated, the pen goes round.
struct TabsMark: View {
    let url: URL?
    let isLoading: Bool
    let side: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack {
            if isLoading { LoopMark(side: side * 0.86, color: .ink).transition(.opacity) } else if url == nil { PenMark(.grid, side: side * 0.8).transition(.opacity) } else {
                SitePicture(url: url, letter: PhonePageRules.letter(for: url), size: side * 0.55, picture: side, mayAsk: false)
                    .frame(width: side, height: side)
                    .modifier(IconPaper(url: url, paper: model.icon(for: url) == nil ? .line : .card, corner: side * 0.27))
                    .transition(isCalm ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(isCalm ? .fade : Feel.panel.animation, value: isLoading)
    }
}

// MARK: - The Spaces

/// Every Space is a tile in its own color. Only the one the person is in spells its name.
struct SpacesRow: View {
    let width: CGFloat
    @Environment(BrowserModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                Button("Library", systemImage: "books.vertical") { model.sheet = .library(model.library) }
                if model.sidebar.keptProfiles.count > 1 {
                    // (A profile is whose sign-ins it has.)
                    Menu("New Space", systemImage: "plus.square.on.square") { ForEach(model.sidebar.keptProfiles) { profile in Button("In \(profile.name)") { model.newSpace(profile: profile.id) } } }
                } else { Button("New Space", systemImage: "plus.square.on.square") { model.newSpace() } }
                Button("New Profile", systemImage: "person.crop.circle.badge.plus") { model.newProfile() }
                if !model.sidebar.isPrivate { Button("New Feed Folder", systemImage: "dot.radiowaves.up.forward") { model.sheet = .feed } }
                if model.canSort { Button("Sort Tabs", systemImage: "wand.and.stars") { model.sortTabs() } }
            } label: { PenMark(.gear).foregroundStyle(Color.ink).frame(width: 46, height: 48).contentShape(.rect) }
                .accessibilityLabel("Settings and more")
            Switcher(width: max(40, width - 100))
            NewTabButton()
        }
        .padding(.horizontal, 4)
        .foregroundStyle(Color.ink)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Held, it has private tabs, and the tabs that were closed or put away.
private struct NewTabButton: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let closed = model.sidebar.closed
        Menu {
            Button("New Private Tab", systemImage: "theatermasks") { model.newPrivateTab() }
            if !closed.isEmpty {
                Section("Closed") {
                    rows(closed.prefix(8))
                    if closed.count > 8 { Menu("More") { rows(closed.dropFirst(8)) } }
                }
            }
        } label: { PenMark(.plus, weight: 2.6).foregroundStyle(Color.ink).frame(width: 46, height: 48).contentShape(.rect) } primaryAction: { model.newTab() }
        .menuStyle(.button)
        .buttonStyle(.press)
        .accessibilityLabel("New Tab")
    }

    private func rows(_ tabs: ArraySlice<PhoneClosed>) -> some View {
        ForEach(tabs) { tab in Button { model.reopen(tab.id) } label: { Label { Text(tab.title).lineLimit(1) } icon: { model.menuIcon(for: tab.url) } } }
    }
}

private struct Switcher: View {
    let width: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// How much of the name there is room for. All of them are in sight if that is possible at all: then the name gets shorter, or only its icon is left.
    private var most: CGFloat {
        let count = CGFloat(model.sidebar.spaces.count), icons = count * 42 + (count - 1) * 7 + 8, room = width - icons - 14
        return room >= 44 ? min(room, width - 60) : icons <= width ? 0 : width - 60
    }

    var body: some View {
        let most = most
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(Array(model.sidebar.spaces.enumerated()), id: \.element.id) { index, space in
                        SpaceTile(space: space, amount: max(0, 1 - abs(Double(index) - stage.across)), most: most) { if !stage.isHeld { model.go(to: space.id) } }
                    }
                }
                .padding(.horizontal, 4)
                .frame(minWidth: width, minHeight: 48)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .modifier(SoftEnds(axis: .horizontal, most: 26))
            .onChange(of: model.sidebar.current, initial: true) { withAnimation(Feel.far.moving(isCalm)) { reader.scrollTo(model.sidebar.current, anchor: .center) } }
        }
        .frame(width: width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spaces")
    }
}

/// `amount`: how much of it is the one the person is in.
private struct SpaceTile: View {
    let space: PhoneSpace
    let amount: Double
    let most: CGFloat
    let go: () -> Void
    @State private var name: CGFloat = 40
    @Environment(BrowserModel.self) private var model
    @ScaledMetric(relativeTo: .callout) private var size = 16.0
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous), written = min(name, most)
        Button(action: go) {
            HStack(spacing: 0) {
                SpaceMark(space: space).frame(width: 42, height: 40)
                Text(space.name).font(.system(size: size, weight: .heavy, design: .rounded)).lineLimit(1).frame(maxWidth: written, alignment: .leading)
                    .frame(width: written > 0 ? amount * (written + 14) : 0, alignment: .leading).clipped().opacity(amount * 2 - 1)
            }
            .foregroundStyle(Color.ink)
            .modifier(SpaceInk(look: space.look))
            .background { SpacePaper(look: space.look).clipShape(shape) }
            .environment(\.colorScheme, phone)
            .overlay { shape.strokeBorder(Color.ink.opacity(0.14), lineWidth: 1.5).opacity(1 - amount) }
            .overlay { InkOutline(corner: 13).opacity(amount) }
        }
        .buttonStyle(.press)
        .background { Text(space.name).font(.system(size: size, weight: .heavy, design: .rounded)).lineLimit(1).fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { name = $0 } }
        .contextMenu {
            if model.sidebar.isPrivate(space: space.id) { Button("Close Private Tabs", systemImage: "xmark") { model.closePrivateTabs() } } else {
                Button("Edit Space", systemImage: "pencil") { model.editSpace(space.id) }
                ShareMenu { $0.share(space: space.id) }
                Button("New Space", systemImage: "plus.square.on.square") { model.newSpace() }
                if model.sidebar.keptSpaces.count > 1 { Button("Delete Space", systemImage: "trash", role: .destructive) { model.deletingSpace = space } }
            }
        }
        .id(space.id)
        .accessibilityLabel(space.name)
        .accessibilityAddTraits(amount > 0.5 ? .isSelected : [])
    }
}

/// Its icon. One that has none shows its first letter: nobody has to know it by its color.
private struct SpaceMark: View {
    let space: PhoneSpace
    /// While it is being written.
    var name: String?
    var body: some View {
        switch space.look.icon {
        case .symbol(let name): Image(systemName: name).font(.system(size: 17, weight: .bold))
        case .emoji(let text): Text(text).font(.system(size: 19))
        case nil: Text(String((name ?? space.name).prefix(1)).uppercased()).font(.system(size: 19, weight: .bold, design: .serif).italic())
        }
    }
}

/// A Space's name, color and icon. The whole phone shows at once what is chosen.
private struct SpaceFace: View {
    /// As high as it may be: on a phone on its side, with the keyboard, it scrolls.
    let most: CGFloat
    @FocusState private var isWriting: Bool
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                if let space = model.editing.flatMap(model.sidebar.space) {
                    name(space)
                    HStack(spacing: 0) { ForEach(PhoneSpaceColor.allCases) { swatch($0, space) } }
                    HStack(spacing: 0) { ForEach(PhoneSpace.icons, id: \.self) { icon($0, space) } }
                }
            }
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stage.editHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(height: max(0, most))
        .onAppear { isWriting = model.isNewSpace }
    }

    private func name(_ space: PhoneSpace) -> some View {
        @Bindable var model = model
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return HStack(spacing: 11) {
            SpaceMark(space: space, name: model.editingName.isEmpty ? nil : model.editingName).foregroundStyle(Color.ink).frame(width: 42, height: 40)
                .modifier(SpaceInk(look: space.look))
                .background { SpacePaper(look: space.look).clipShape(shape) }
                .overlay { InkOutline(corner: 13) }
                .accessibilityHidden(true)
            // (Upright, or Return would send the keyboard away before the address of a new Space has it.)
            TextField("Name", text: $model.editingName, prompt: Text("Name").foregroundStyle(Color.inkSoft), axis: .vertical)
                .lineLimit(1)
                .font(.title3.weight(.semibold)).autocorrectionDisabled().textInputAutocapitalization(.words).submitLabel(.done)
                .focused($isWriting)
                .onSubmit { model.finishSpace() }
                .onChange(of: model.editingName) { old, new in
                    guard new.contains(where: \.isNewline) else { return }
                    let isReturn = new.filter { !$0.isNewline } == old
                    model.editingName = isReturn ? old : new.split(whereSeparator: \.isNewline).joined(separator: " ")
                    if isReturn { model.finishSpace() }
                }
                .frame(minHeight: 52)
            Button { model.finishSpace() } label: { PenMark(.check, weight: 2.8).frame(width: 46, height: 48) }.buttonStyle(.press).accessibilityLabel("Done")
        }
        .padding(.leading, 6)
    }

    private func swatch(_ paint: PhoneSpaceColor, _ space: PhoneSpace) -> some View {
        let isOn = space.paint == paint
        return Button { model.browser.change { $0.paintSpace(space.id, paint) } } label: {
            SpacePaper(look: paint.look).clipShape(.circle)
                .overlay { Circle().strokeBorder(Color.ink.opacity(0.14), lineWidth: 1.5) }
                .overlay { InkOutline(corner: 14).opacity(isOn ? 1 : 0) }
                .frame(width: 28, height: 28)
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(.rect)
        }
        .buttonStyle(InkPress(scale: 0.86))
        .animation(.fade, value: isOn)
        .accessibilityLabel(paint.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The one it has, pressed again, goes: then its first letter stands there.
    private func icon(_ name: String, _ space: PhoneSpace) -> some View {
        let isOn = space.look.icon == .symbol(name)
        return Button { model.browser.change { $0.setIcon(isOn ? nil : name, ofSpace: space.id) } } label: {
            Image(systemName: name).font(.system(size: 17, weight: .bold)).foregroundStyle(Color.ink)
                .frame(width: 34, height: 34)
                .overlay { InkOutline(corner: 11).opacity(isOn ? 1 : 0) }
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(.rect)
        }
        .buttonStyle(InkPress(scale: 0.86))
        .animation(.fade, value: isOn)
        .accessibilityLabel(PhoneSpace.iconName(name))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - The essential tabs

/// One row above the thumb: up to six are all in sight. Of more, five and a half are, and the row slides.
struct Tray: View {
    let width: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// How wide the place of each is.
    static func each(width: CGFloat, count: Int) -> CGFloat { width / (count <= 6 ? CGFloat(max(1, count)) : 5.5) }

    var body: some View {
        let space = model.sidebar.space, items = model.sidebar.favorites(of: space.profile), each = Self.each(width: width, count: items.count), shown = model.marked(in: space)
        let marks = PhonePageRules.marks(for: items.map { (url: $0.url, title: $0.shownTitle) })
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(zip(items, marks)), id: \.0.id) { item, mark in
                        let isShown = item.id == shown
                        Button { if !stage.isHeld { model.show(item.id) } } label: {
                            SitePicture(url: item.url, letter: mark, size: 18, picture: 34, mayAsk: true)
                                .frame(width: 34, height: 34)
                                .modifier(IconPaper(url: item.url, paper: model.icon(for: item.url) == nil ? .line : .card, corner: 9.5))
                                .frame(width: each, height: StageLayout.tray)
                                .overlay(alignment: .bottom) { Capsule().fill(Color.signal).frame(width: 14, height: 3).scaleEffect(x: isShown ? 1 : 0).padding(.bottom, 5).animation(Feel.panel.moving(isCalm), value: isShown) }
                        }
                        .buttonStyle(InkPress(scale: 0.86))
                        .contextMenu { TabActions(item: item) }
                        .accessibilityLabel(item.shownTitle)
                        .accessibilityAddTraits(isShown ? .isSelected : [])
                        .transition(isCalm ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .modifier(SoftEnds(axis: .horizontal, most: 34))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            // The one on screen isn't to be out of sight.
            .onChange(of: shown, initial: true) {
                guard let shown, items.contains(where: { $0.id == shown }) else { return }
                withAnimation(Feel.far.moving(isCalm)) { reader.scrollTo(shown, anchor: .center) }
            }
        }
        .onInk(corner: 18, shadow: 0)
        .animation(Feel.panel.moving(isCalm), value: items.map(\.id))
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favorites")
    }
}

// MARK: - The menu

private struct MenuFace: View {
    /// As high as it may be: with the largest letters it scrolls.
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.dynamicTypeSize) private var letters

    var body: some View {
        ScrollView { rows }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).frame(height: max(0, min(stage.menuHeight, most)))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if let page = model.page {
                HStack(spacing: 0) {
                    row("Back", .back) { model.back() }.disabled(!model.canGoBack)
                    if page.canGoForward { Button { act { page.closeReader(); page.web.goForward() } } label: { PenMark(.forward).frame(width: 52, height: 50) }.buttonStyle(.press).accessibilityLabel("Forward") }
                }
                row("Reload", .reload) { page.reload() }
                if page.url != nil, page.problem == nil { row("Find in Page", .find) { model.screen = .page; page.find() } }
                if page.canBeReadLater {
                    let isListed = page.later != nil
                    Button { act { page.readLater() } } label: { line(isListed ? "In Your Reading List" : "Read Later", .later).overlay(alignment: .trailing) { if isListed { PenMark(.check, side: 19).padding(.trailing, 12) } } }
                        .buttonStyle(.pressRow)
                        .accessibilityAddTraits(isListed ? .isSelected : [])
                }
                if page.problem == nil, page.hasArticle || page.reader != nil {
                    Button { act { if page.reader == nil { page.openReader() } else { page.closeReader() } } } label: { line("Reader", .reader).overlay(alignment: .trailing) { if page.reader != nil { PenMark(.check, side: 19).padding(.trailing, 12) } } }
                        .buttonStyle(.pressRow)
                        .accessibilityAddTraits(page.reader != nil ? .isSelected : [])
                }
                if page.url != nil, page.problem == nil, !page.isFile { row(model.listener.tab == page.id ? "Stop Listening" : "Listen to Page", .speaker) { model.listen() } }
                if page.canBeAsked { row("Ask About Page", .ask) { page.startAsking() } }
                if page.problem == nil, page.translation.state != .original { row(page.translation.state == .translating ? "Stop Translating" : "Show Original", .translate) { page.translation.stop() } } else if page.problem == nil, let language = page.translation.offer {
                    row("Translate to \(language)", .translate) { page.translation.start() }
                }
                if page.url != nil, page.problem == nil, !page.isFile { textSize(page) }
                if PhonePageRules.isSite(page.url), page.problem == nil, !page.isFile { look(page) }
                if page.video == .heard || page.video == .silent { row("Small Video Window", .small) { page.shrinkVideo() } }
                if let item = model.sidebar[page.id], item.section == .today, item.url != nil, !model.sidebar.isPrivate(item) { row("Pin", .pin) { model.browser.change { $0.pin(item.id) } } }
                if let url = page.url { row("Share", .share) { model.share(url) } }
                if model.canBeDesktop {
                    Button { act { model.wantsDesktop.toggle() } } label: {
                        line("Desktop Websites", .mac).overlay(alignment: .trailing) { if model.wantsDesktop { PenMark(.check, side: 19).padding(.trailing, 12) } }
                    }
                    .buttonStyle(.pressRow)
                    .accessibilityAddTraits(model.wantsDesktop ? .isSelected : [])
                }
                if model.pair != nil { row("One Page", .one) { if let base = model.base { model.showOne(base) } } }
                Menu {
                    if let url = page.url { Button("Copy Address", systemImage: "link") { act { model.copyAddress(url) } } }
                    if page.url != nil, page.problem == nil {
                        Button("Save as PDF", systemImage: "doc") { act { page.savePDF() } }
                        Button("Print", systemImage: "printer") { act { page.printPage() } }
                    }
                    if let item = model.sidebar[page.id] { TabActions(item: item, copies: false) { model.leaveSearch() } }
                    if let language = page.translation.often { Toggle("Always Translate \(TranslationLanguage.name(language))", isOn: Binding { model.languages.always.contains(language) } set: { on in act { page.translation.setOften(language, on) } }) }
                    if PhonePageRules.isSite(page.url) {
                        Section(PhonePageRules.shownHost(page.url)) {
                            if page.canHideParts { Button("Hide a Part", systemImage: "eraser") { act { page.startHiding() } } }
                            if page.canHideParts, page.hasHiddenParts { Button("Show Hidden Parts", systemImage: "eye") { act { page.showHiddenParts() } } }
                            if model.browser.blocking.isOn { Toggle("Block Ads Here", isOn: Binding { model.blocksAds(on: page) } set: { blocks in act { model.setBlocksAds(blocks, on: page) } }) }
                            Toggle("Reject Cookie Banners Here", isOn: Binding { model.rejectsBanners(on: page) } set: { rejects in act { model.setRejectsBanners(rejects, on: page) } })
                        }
                    }
                } label: { line("More", .more).foregroundStyle(Color.ink) }
            }
        }
        .padding(7)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stage.menuHeight = $0 }
    }

    /// The menu stays: the text behind it shows what was chosen. The number in the middle brings back the site's own.
    private func textSize(_ page: TabPage) -> some View {
        // With the largest letters the two buttons have a line of their own.
        let isLarge = letters.isAccessibilitySize
        return (isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))) {
            Button { page.stepText(0) } label: {
                HStack(spacing: 13) {
                    PenMark(.letters)
                    Text("Text").fontWeight(.bold)
                    Text("\(page.textSize)%").fontWeight(.semibold).monospacedDigit().contentTransition(.numericText()).soft()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityLabel("Text Size")
            .accessibilityValue("\(page.textSize) percent")
            .accessibilityAdjustableAction { page.stepText($0 == .increment ? 1 : -1) }
            HStack(spacing: 0) {
                Button { page.stepText(-1) } label: { Text("A").font(.system(size: isLarge ? 26 : 15, weight: .bold, design: .serif)).frame(width: isLarge ? 70 : 46, height: 50).contentShape(.rect) }
                    .buttonStyle(.press).disabled(!page.canShrinkText).accessibilityLabel("Smaller Text")
                Button { page.stepText(1) } label: { Text("A").font(.system(size: isLarge ? 42 : 24, weight: .bold, design: .serif)).frame(width: isLarge ? 70 : 46, height: 50).contentShape(.rect) }
                    .buttonStyle(.press).disabled(!page.canGrowText).accessibilityLabel("Larger Text")
            }
            .padding(.leading, isLarge ? 56 : 0)
        }
        .animation(.fade, value: page.textSize)
    }

    /// This site as the app is, or always light or dark. The menu stays here too.
    private func look(_ page: TabPage) -> some View {
        let isLarge = letters.isAccessibilitySize, chosen = model.look(of: page.url, on: page).choice
        return (isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))) {
            HStack(spacing: 13) {
                PenMark(.look)
                Text("Look").fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                ForEach(AppLook.allCases, id: \.self) { one in
                    Button { model.setLook(one, on: page) } label: {
                        LookMark(look: one, side: isLarge ? 40 : 26).padding(4)
                            .overlay { RoundedRectangle(cornerRadius: isLarge ? 16 : 11, style: .continuous).stroke(Color.signal, lineWidth: 2.4).opacity(one == chosen ? 1 : 0) }
                            .frame(width: isLarge ? 64 : 44, height: isLarge ? 60 : 50)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(one.name)
                    .accessibilityAddTraits(one == chosen ? .isSelected : [])
                }
            }
            .padding(.leading, isLarge ? 44 : 0)
            .padding(.trailing, isLarge ? 0 : 4)
        }
        .animation(.fade, value: chosen)
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Look of This Website")
    }

    private func act(_ action: () -> Void) {
        model.leaveSearch()
        action()
    }

    private func row(_ name: String, _ icon: PenIcon, _ action: @escaping () -> Void) -> some View { Button { act(action) } label: { line(name, icon) }.buttonStyle(.pressRow) }

    private func line(_ name: String, _ icon: PenIcon) -> some View {
        HStack(spacing: 13) {
            PenMark(icon)
            Text(name).fontWeight(.bold).lineLimit(letters.isAccessibilitySize ? 3 : 2).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(.rect)
    }
}
