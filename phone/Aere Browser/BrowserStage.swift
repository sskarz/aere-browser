//
//  BrowserStage.swift
//  Aere Browser (iPhone)
//
//  (New look, 2026-12-25) Where everything is. The Space's color is behind all of it, the page is a card on it, the Mac's sidebar lies
//  under the page, and one bar at the bottom is the address, the Spaces, the search or the menu. All of it follows the finger
//  (docs/features/iphone-look.md).
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// Where something is in this moment, written down from whatever thread draws it.
nonisolated final class MovingNumber: Sendable {
    private let number = Mutex(0.0)
    var value: Double {
        get { number.withLock { $0 } }
        set { number.withLock { $0 = newValue } }
    }
}

/// How far things are, while a finger or a spring moves them. What is on screen is said by `BrowserModel`.
@Observable
final class BrowserStage {
    /// 0: the page fills the screen. 1: it is a small card, with the tabs below it.
    var lift = 0.0
    /// The Spaces lie side by side: which one is in the middle, and how much of the next one is there.
    var across = 0.0
    /// Where they are in this moment, also on the way to `across`. A finger takes them from there.
    @ObservationIgnored let acrossNow = MovingNumber()
    @ObservationIgnored private var acrossStart: Double?
    /// A finger moves it: nothing under it is pressed when it goes.
    var isHeld = false
    /// Counts up when the tabs come: their rows rise one after the other.
    private(set) var rises = 0
    /// How high each Space's tabs are. The page's card has the rest.
    private(set) var heights: [UUID: CGFloat] = [:]
    /// The search with its rows, and the menu.
    var searchHeight: CGFloat = 130
    var menuHeight: CGFloat = 314
    var editHeight: CGFloat = 168
    var askHeight: CGFloat = 150
    var markHeight: CGFloat = 112
    /// The site's name, which is all that stays while the person reads.
    var nameWidth: CGFloat = 120
    /// The Spaces that are drawn. More than the neighbors only while it goes past them.
    private(set) var drawn = 0...1

    /// The line between two pages, while a finger has it.
    var cut: Double?
    /// The half of the screen that takes the tab the finger carries: the left one?
    var half: Bool?
    /// How far what lies over a pinned tab is pulled down.
    var foldPull: CGFloat = 0

    /// The row the finger carries, and where it would go.
    var carried: UUID?
    var place: PhoneSidebar.DropPlace?

    /// Where the rows are, and each Space's heading of Today under the Space's id: for the finger that points at one, or carries one.
    @ObservationIgnored private(set) var rows: [UUID: CGRect] = [:]

    func rise() { rises += 1 }
    func noteRow(_ id: UUID, _ frame: CGRect) { rows[id] = frame }

    func measured(_ height: CGFloat, of space: UUID) {
        guard abs((heights[space] ?? -1) - height) > 0.5 else { return }
        heights[space] = height
    }

    /// `by`: how much of a Space the finger has moved.
    func slide(_ by: Double, count: Int) {
        // (No further than the next one: there would be nothing drawn. And what was let go in the middle goes on from where it is.)
        let by = min(1, max(-1, by)), start = acrossStart ?? acrossNow.value + by, last = Double(count - 1)
        if acrossStart == nil {
            acrossStart = start
            // (The one it was going to may be further away than its neighbor.)
            drawn = min(drawn.lowerBound, Int(start) - 1)...max(drawn.upperBound, Int(start) + 2)
        }
        isHeld = true
        var place = start - by
        // There is nothing past the first and the last one.
        if place < 0 { place *= 0.3 } else if place > last { place = last + (place - last) * 0.3 }
        followFinger { across = place }
    }

    func letGo() { (isHeld, acrossStart) = (false, nil) }

    /// To a Space, from wherever it is.
    func go(to index: Int, isCalm: Bool) {
        let now = Int(acrossNow.value.rounded())
        drawn = min(now, index) - 1...max(now, index) + 1
        withAnimation(Feel.far.moving(isCalm)) { across = Double(index) } completion: { [weak self] in
            guard let self, across == Double(index) else { return }
            drawn = index - 1...index + 1
        }
    }
}

/// Every place on the screen, in its own points: from its corner, with nothing kept free.
struct StageLayout: Equatable {
    var size: CGSize
    /// What iOS keeps free, without the keyboard.
    var safe: EdgeInsets
    /// From the bottom of the screen, 0 while it is away.
    var keyboard: CGFloat
    /// The tabs beside the page, 0 without them.
    var side: CGFloat
    /// The bend of a phone that is half open, where the page goes across it.
    var bend: CGRect?
    var hasTray: Bool
    /// A closed iPhone Duo on its side has its camera there: the tabs start beside it.
    var camera: CGFloat = 0
    /// A word stands over the bar: a search leaves room for it.
    var hasNote = false
    /// The one of two pages that the person is in: the bar is over that.
    var focus: CGRect?
    /// No page is open: its card has a field, and room for that.
    var isBlank = false
    /// A page is read aloud: the address and the Spaces have the row for it above them.
    var isListening = false

    /// `gap`: from every card to the edge of the screen.
    static let bar: CGFloat = 52, tabsBar: CGFloat = 56, tray: CGFloat = 60, gap: CGFloat = 16, listen: CGFloat = 46
    var address: CGFloat { Self.bar + (isListening ? Self.listen : 0) }
    private var spaces: CGFloat { Self.tabsBar + (isListening ? Self.listen : 0) }

    /// Too low for the page above its tabs: they stand side by side.
    var isLow: Bool { size.height < 500 }
    /// How far the bar is from the bottom.
    var low: CGFloat { Floating.belowBar(safe.bottom) }

    /// The page when it fills the screen. Beside the tabs it is a card of its own.
    var page: CGRect { CGRect(x: side, y: 0, width: size.width - side, height: size.height) }

    /// Two pages, each a card on the Space's color. `cut`: how much of the width the left one has. In a half open phone the bend is between them.
    func halves(_ cut: Double) -> (left: CGRect, right: CGRect) {
        let edge: CGFloat = 7, high = size.height - 2 * edge, middle = side + (size.width - side) * cut
        let ends = side == 0 ? bend.map { ($0.minX, $0.maxX) } : nil, end = ends?.0 ?? middle - 6, start = ends?.1 ?? middle + 6
        return (CGRect(x: side + edge, y: edge, width: max(1, end - side - edge), height: high), CGRect(x: start, y: edge, width: max(1, size.width - edge - start), height: high))
    }

    /// Clear of the camera on a phone on its side.
    private var clearLeft: CGFloat { max(safe.leading, isLow && side == 0 ? camera : 0) }
    private var clearRight: CGFloat { safe.trailing }
    /// Beside the page the tabs end where the bend begins, and the page starts behind it.
    private var fold: CGFloat { side > 0 ? bend?.width ?? 0 : 0 }

    // MARK: The tabs

    /// The list of a Space, and what belongs to it.
    var tabs: (x: CGFloat, width: CGFloat) {
        if side > 0 { return (clearLeft, max(0, side - clearLeft - fold)) }
        if isLow { return (clearLeft, (size.width - clearLeft - clearRight) * 0.5) }
        return (0, size.width)
    }
    private var trayRoom: CGFloat { hasTray ? Self.tray + 8 : 0 }
    private var foot: CGFloat { low + spaces + 16 }

    /// The page lifted, over tabs that are `tabs` high: it has what they leave.
    func card(over tabs: CGFloat) -> CGRect {
        if isLow { return CGRect(x: self.tabs.x + self.tabs.width + 6, y: 16, width: size.width - self.tabs.width - clearLeft - clearRight - 6 - Self.gap, height: size.height - 16 - low - 8) }
        // (A closed iPhone Duo has few rows as it is: there the page gives way.)
        let top = max(Self.gap, safe.top), least: CGFloat = size.height < 800 && !isBlank ? 116 : 150
        let room = size.height - top - foot - trayRoom - 16
        return CGRect(x: Self.gap, y: top, width: size.width - 2 * Self.gap, height: max(least, room - tabs))
    }

    func list(under card: CGRect) -> CGRect {
        let end = size.height - foot - trayRoom - 4
        let top = side > 0 ? sideTop : isLow ? 8 : card.maxY + 6
        return CGRect(x: tabs.x, y: top, width: tabs.width, height: max(40, (side > 0 ? size.height - low - 48 - 12 - trayRoom : end) - top))
    }
    /// What a list keeps clear around its rows. More where the page is: its edge isn't to touch them.
    var listEdges: EdgeInsets { EdgeInsets(top: side > 0 || isLow ? 8 : 14, leading: Self.gap, bottom: 14, trailing: side > 0 ? 22 : Self.gap) }
    /// Beside the page the list starts at the top, unless the clock is there.
    private var sideTop: CGFloat { safe.top > 30 ? sideClock : 12 }
    var sideClock: CGFloat = 12

    var trayPlace: CGRect {
        CGRect(x: tabs.x + Self.gap, y: (side > 0 ? size.height - low - 48 - 12 : size.height - foot) - Self.tray, width: tabs.width - Self.gap - listEdges.trailing, height: Self.tray)
    }

    /// The Spaces under a list that stands beside the page.
    var sideBar: CGRect { CGRect(x: tabs.x + 6, y: size.height - low - 48, width: max(0, tabs.width - 12), height: 48) }

    // MARK: The bar

    /// Where it may be: over the page, and never in the bend.
    private var pane: (x: CGFloat, width: CGFloat) {
        if let focus { return (focus.minX, focus.width) }
        let x = side + (side > 0 ? 0 : safe.leading), end = size.width - clearRight
        if side == 0, let bend, bend.maxX < end { return (bend.maxX, end - bend.maxX) }
        return (x, end - x)
    }

    enum Bar: Equatable { case address, name, fold, hide, ask, mark, tabs, search, menu, space }

    func bar(_ kind: Bar, search: CGFloat, menu: CGFloat, name: CGFloat, edit: CGFloat, ask: CGFloat, mark: CGFloat) -> CGRect {
        let pane = pane
        func middle(_ width: CGFloat, _ height: CGFloat, _ bottom: CGFloat) -> CGRect {
            let width = min(width, pane.width - 16)
            return CGRect(x: pane.x + (pane.width - width) / 2, y: size.height - bottom - height, width: width, height: height)
        }
        switch kind {
        case .address, .fold: return middle(min(pane.width - 2 * Self.gap, 460), address, low)
        case .hide: return middle(268, Self.bar, low)
        case .ask: return middle(min(pane.width - 2 * Self.gap, 440), min(ask, mostAsk), max(low, keyboard + 8))
        case .mark: return middle(min(pane.width - 2 * Self.gap, 390), min(mark, mostAsk), max(low, keyboard + 8))
        case .name: return middle(min(max(name + 32, 96), pane.width - 60), 34, max(8, low - 6))
        case .tabs:
            let x = tabs.x + Self.gap, width = tabs.width - 2 * Self.gap
            return CGRect(x: x, y: size.height - low - spaces, width: width, height: spaces)
        case .search:
            let bottom = max(low, keyboard + 8)
            return middle(min(pane.width - 2 * Self.gap, 620), min(search, size.height - bottom - searchTop), bottom)
        case .space:
            let bottom = max(low, keyboard + 8)
            return middle(min(pane.width - 2 * Self.gap, 460), min(edit, size.height - bottom - searchTop), bottom)
        case .menu:
            let width = min(pane.width - 2 * Self.gap, 300)
            let height = min(menu, mostMenu)
            return CGRect(x: pane.x + pane.width - width - Self.gap, y: size.height - low - height, width: width, height: height)
        }
    }

    /// How far up a search goes, and the menu.
    var searchTop: CGFloat { max(12, safe.top + 6) + (hasNote ? 68 : 0) }
    /// The page stays in sight over it, where there is room for both.
    var mostAsk: CGFloat {
        let room = size.height - max(low, keyboard + 8) - searchTop
        return min(room, max(room * 0.6, 260))
    }
    var mostMenu: CGFloat { size.height - low - max(12, safe.top + 6) }
}

// MARK: - All of it

struct BrowserStageView: View {
    @State private var stage = BrowserStage()
    @Environment(BrowserModel.self) private var model
    @Environment(\.duoCamera) private var camera
    @Environment(\.isDuo) private var isDuo
    @Environment(\.verticalSizeClass) private var height
    @State private var hidesClock = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.clockCorner) private var corner
    @Environment(\.homeRoom) private var homeRoom
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        GeometryReader { space in
            let layout = layout(space)
            StageParts(layout: layout, side: layout.side, room: model.isWide ? widest(space) : 0, corner: corner, camera: camera, hidesClock: hidesClock)
                // (As large as the screen, in numbers: otherwise the Space's color ends above the bottom while the card moves.)
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                // From here on every place is counted from the corner of the screen.
                .ignoresSafeArea()
        }
        .environment(stage)
        // Everything is on the Space's color, and as light or dark as that.
        .modifier(SpaceInk(look: model.sidebar.space.look))
        .environment(\.phoneScheme, scheme)
        // (On its side an iPhone has none.)
        .statusBarHidden(hidesClock || height == .compact)
        .onChange(of: isDuo, initial: true) { model.isDuo = isDuo }
        .task(id: isDuo && !wantsClock) {
            let hides = isDuo && !wantsClock
            // It comes when the page is out of its way, and goes before the page is there.
            if !hides, hidesClock { try? await Task.sleep(for: .milliseconds(isCalm ? 0 : 220)) }
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.2)) { hidesClock = hides } }
        }
        .onChange(of: model.isLifted, initial: true) { old, isLifted in
            // (Back from a new tab that led nowhere, the list is as it was left.)
            let isBack = model.takeReturn()
            if isLifted, stage.lift < 0.02, !isBack { stage.rise() }
            settle(isLifted)
        }
        .onChange(of: model.sidebar.current, initial: true) { follow() }
        .onChange(of: model.sidebar.spaces.map(\.id)) { follow() }
        .onChange(of: model.sidebar.current) { model.coach.did("swipe") }
        .onChange(of: model.sidebar.space.selected) { model.coach.did("open") }
        .onChange(of: model.isBesideTabs) { _, isBeside in
            stage.letGo()
            guard model.isWide else { return }
            if !isBeside { model.coach.did("away") } else if model.coach.isNow("beside") { model.coach.did("beside") }
        }
        // (iOS ends what a finger carries without a word.)
        .onChange(of: phase) { if phase == .background { (stage.carried, stage.place, stage.half) = (nil, nil, nil) } }
        .onChange(of: model.isWide) { _, isWide in model.coach.leaveOut(isWide ? ["pull", "drop"] : ["away", "beside"]) }
        .onChange(of: model.screen) { _, screen in
            // (A link from another app can take away what the finger is on.)
            stage.letGo()
            (stage.carried, stage.place, stage.half) = (nil, nil, nil)
            switch screen {
            case .page:
                model.coach.did("open")
                // (Only once the page was up: one that was just opened wasn't pulled down.)
                if model.coach.isNow("drop") { model.coach.did("drop") }
            case .tabs: model.coach.did("pull")
            case .search: model.coach.did("type")
            case .menu, .space: break
            }
        }
        .sensoryFeedback(.selection, trigger: model.sidebar.current)
        .sensoryFeedback(.impact(weight: .light), trigger: model.isLifted)
        .accessibilityAction(.escape) { if model.isOnTabs { model.leaveTabs() } else if ![.page, .tabs].contains(model.screen) { model.leaveSearch() } else if let page = model.page, page.isHiding || page.asking != nil || page.marking != nil { page.putDown() } else if model.isFolded { model.closeFold() } }
    }

    /// On an iPhone Duo a page has all of the screen. Closed, the clock comes back with the tabs: there is nothing else at the top then.
    private var wantsClock: Bool { model.firstRun?.run == nil && !model.isWide && (model.isLifted || model.page == nil) }

    private func settle(_ isLifted: Bool) { withAnimation(Feel.far.moving(isCalm)) { stage.lift = isLifted ? 1 : 0 } }
    private func follow() { stage.go(to: model.spaceIndex, isCalm: isCalm) }

    private func sideWidth(_ space: GeometryProxy) -> CGFloat {
        model.isBesideTabs ? widest(space) : 0
    }

    /// The tabs beside the page, also while they are away.
    private func widest(_ space: GeometryProxy) -> CGFloat {
        let clear = space.safeAreaInsets.leading
        // Half open like a book: one on each half, and nothing in the bend.
        return space.upright.map { $0.maxX + clear } ?? min(textSize.isAccessibilitySize ? 340 : 304, space.size.width * 0.42) + clear
    }

    private func layout(_ space: GeometryProxy) -> StageLayout {
        let all = space.safeAreaInsets, keyboard = all.bottom > homeRoom + 1 ? all.bottom : 0
        let safe = EdgeInsets(top: all.top, leading: all.leading, bottom: homeRoom, trailing: all.trailing)
        var layout = StageLayout(size: CGSize(width: space.size.width + all.leading + all.trailing, height: space.size.height + all.top + all.bottom), safe: safe, keyboard: keyboard,
                                 side: sideWidth(space), bend: space.upright.map { $0.offsetBy(dx: all.leading, dy: 0) },
                                 hasTray: !model.sidebar.favorites(of: model.sidebar.space.profile).isEmpty)
        // An open iPhone Duo that stands upright has its clock in a corner: at the page's side the list starts at the top.
        layout.hasNote = model.note != nil
        layout.isBlank = model.page == nil
        layout.isListening = model.listener.tab != nil
        layout.camera = camera?.isLeading == true ? camera?.size.width ?? 0 : 0
        layout.sideClock = corner.map { $0.isLeading ? $0.size.height : 12 } ?? all.top
        return layout
    }
}

extension EnvironmentValues {
    /// What the phone is, light or dark, where a Space may be the other one.
    @Entry var phoneScheme = ColorScheme.light
    /// Where the search begins that a new tab has over it, from the top of the screen.
    @Entry var searchEdge: CGFloat?
}

extension BrowserModel {
    var spaceIndex: Int { sidebar.spaces.firstIndex { $0.id == sidebar.current } ?? 0 }
}

/// One page on the screen, or one of two.
private struct PagePlace: Identifiable {
    /// The card it is on (`PhoneCards`).
    let id: Int
    let page: TabPage?
    /// How large the page is, and how much of the screen its card has at the moment.
    let whole: CGRect
    let frame: CGRect
    var corner: ClockCorner?
    var isHalf = false
    var isLeft = true
    var isFocus = true
}

private struct StageParts: View {
    let layout: StageLayout
    let side: CGFloat
    /// What the tabs take beside the page, also while they are away. 0: they have no place there.
    let room: CGFloat
    let corner: ClockCorner?
    let camera: ClockCorner?
    let hidesClock: Bool
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let isBeside = side > 0, lift = isBeside ? 0 : stage.lift
        // (Beside the page nothing depends on them: a swipe from Space to Space leaves the page alone.)
        let over = room > 0 ? 0 : tabsHeight
        let card = blend(layout.page, layout.card(over: over), lift), place = beside, list = place.list(under: place.card(over: over)), tray = place.trayPlace, now = halves(in: card)
        // The tabs come up with the page's edge.
        let shown = isBeside ? 1 : min(1, max(0, lift * 1.6 - 0.2)), behind = room > 0 ? 0 : (1 - lift) * 60
        // Put away, they go a little to the side while the page comes over them.
        let aside = room > 0 && !isBeside && !isCalm ? -room * 0.25 : 0
        // The search covers the tabs it came from. Between it and the keyboard a slice of them would be left.
        let cut = kind == .search && room == 0 ? min(list.height, max(0, bar.maxY - 18 - list.minY)) : nil
        ZStack(alignment: .topLeading) {
            SpaceGround()
            // Between the parts of the tabs, and around them.
            Color.clear.contentShape(.rect).frame(width: list.width).offset(x: list.minX).allowsHitTesting(hasTabs).gesture(swipe)
            SpaceLists(width: list.width, clip: list.height, edges: place.listEdges)
                .frame(width: list.width, height: list.height)
                .mask(alignment: .top) {
                    // (On a phone on its side it is seen beside the search, and ends softly there.)
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: cut == nil ? 0 : 24)
                    }
                    .frame(height: cut ?? list.height)
                    // (Under the search all the way: a little ahead of its lower edge, also when that goes up only once the keyboard comes.)
                    .animation(.easeOut(duration: 0.16), value: cut)
                }
                .offset(x: list.minX + aside, y: list.minY + behind)
                .opacity(shown)
                .allowsHitTesting(shown > 0.5 && !isCovered)
                .accessibilityHidden(!hasTabs || isCovered)
                .gesture(swipe)
            if layout.hasTray {
                Tray(width: tray.width)
                    .frame(width: tray.width, height: StageLayout.tray)
                    .offset(x: tray.minX + aside, y: tray.minY + behind * 1.5)
                    .opacity(cut == nil ? shown : 0)
                    .allowsHitTesting(shown > 0.5 && !isCovered)
                    .accessibilityHidden(!hasTabs || isCovered)
                    .gesture(swipe)
                    .transition(.opacity)
            }
            if room > 0 {
                // iOS's box for Find in Page is there then.
                let bar = place.sideBar, isThere = isBeside && !model.isFinding
                SpacesRow(width: bar.width)
                    .frame(width: bar.width, height: bar.height)
                    .offset(x: bar.minX + aside, y: bar.minY)
                    .opacity(isThere ? 1 : 0)
                    .allowsHitTesting(isThere)
                    .accessibilityHidden(!isThere)
                    .gesture(swipe)
                    .transition(.opacity)
            }
            // A new tab beside them: the page is its own, and the tabs aren't in use.
            Veil(isOn: model.isNewTab && isBeside) {}.allowsHitTesting(false).accessibilityHidden(true)
            ZStack(alignment: .topLeading) {
                ForEach(places(card)) { place in
                    PageCard(layout: layout, place: place, lift: lift, isBeside: isBeside, hasTabsBeside: room > 0, drag: pull, edge: edge, foldDrag: foldPull)
                        .transition(isCalm ? .opacity : .move(edge: place.isLeft ? .leading : .trailing).combined(with: .opacity))
                }
                // (Over the pages only: with the page lifted, a tab can also go to another place in the list below it.)
                if model.canPair { HalfDrop(middle: (now.left.maxX + now.right.minX) / 2 - card.minX, model: model, stage: stage).frame(width: card.width, height: card.height).offset(x: card.minX, y: card.minY) }
                HalfMark(frame: stage.half.map { onLeft in onLeft ? now.left : now.right })
                if let pair = model.pair, layout.side > 0 || layout.bend == nil { Cut(x: (halves.left.maxX + halves.right.minX) / 2, height: layout.size.height, cut: pair.cut, drag: resize).opacity(1 - min(1, lift * 3)).allowsHitTesting(lift < 0.02).accessibilityHidden(model.isLifted).transition(.opacity) }
                NewTabPage(isOn: model.isNewTab && model.base != nil, top: layout.safe.top, frame: card, lift: lift, isBeside: isBeside)
            }
            .environment(\.searchEdge, model.isNewTab ? bar.minY : nil)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
            .accessibilityHidden(isCovered)
            // (The Space's new color is seen as it is, and a new tab is a page of its own.)
            let isClear = model.screen == .space || model.isNewTab
            Veil(isOn: isCovered && !isClear) { model.leaveSearch() }
            Veil(isOn: isClear, dark: 0) { model.leaveSearch() }
            // (Over the tray too, where that is above the bar. A search from the tabs covers it.)
            Notes(bottom: layout.size.height - bar.minY + 12 + (kind == .tabs && layout.hasTray && !layout.isLow ? StageLayout.tray + 14 : 0), bar: bar, size: layout.size)
            TheBar(layout: layout, kind: kind, frame: bar)
                .gesture(kind == .fold ? foldPull(nil) : pull)
            Lesson(layout: layout, bar: bar, card: card)
        }
        .animation(Feel.page.moving(isCalm), value: side)
        .animation(isCalm ? .fade : Feel.page.animation, value: model.pair)
        .animation(Feel.far.moving(isCalm), value: model.pair == nil ? nil : model.base)
        .animation(Feel.far.moving(isCalm), value: kind)
        .animation(Feel.quiet.moving(isCalm), value: stage.heights)
        .animation(Feel.quiet.moving(isCalm), value: layout.hasTray)
        .animation(Feel.quiet.moving(isCalm), value: layout.isListening)
        .animation(Feel.quiet.moving(isCalm), value: stage.searchHeight)
        .animation(Feel.quiet.moving(isCalm), value: stage.askHeight)
        .animation(Feel.quiet.moving(isCalm), value: stage.markHeight)
        .background { ClockInk(style: clock, isHidden: hidesClock).accessibilityHidden(true) }
    }

    /// Put away beside the page, the tabs stay laid out as they were there.
    private var beside: StageLayout {
        var place = layout
        if room > 0 { place.side = room }
        return place
    }

    private var hasTabs: Bool { side > 0 || model.isOnTabs }
    private var isCovered: Bool { model.screen == .search || model.screen == .menu || model.screen == .space }

    private var kind: StageLayout.Bar {
        switch model.screen {
        case .search: .search
        case .menu: .menu
        case .space: .space
        case .tabs where !model.isWide: .tabs
        case .page where model.page?.isHiding == true, .tabs where model.page?.isHiding == true: .hide
        case .page where model.page?.asking != nil, .tabs where model.page?.asking != nil: .ask
        case .page where model.page?.marking != nil, .tabs where model.page?.marking != nil: .mark
        case .page where model.isFolded, .tabs where model.isFolded: .fold
        case .page, .tabs: model.page?.isReading == true && model.page?.problem == nil ? .name : .address
        }
    }
    /// The two pages of now, or where they would be.
    private var halves: (left: CGRect, right: CGRect) { layout.halves(stage.cut ?? model.pair?.cut ?? 0.5) }

    /// The same while the page is on its way up: each has its part of the card.
    private func halves(in card: CGRect) -> (left: CGRect, right: CGRect) {
        let page = layout.page, wide = card.width / max(1, page.width), high = card.height / max(1, page.height), now = halves
        func small(_ half: CGRect) -> CGRect { CGRect(x: card.minX + (half.minX - page.minX) * wide, y: card.minY + (half.minY - page.minY) * high, width: half.width * wide, height: half.height * high) }
        return (small(now.left), small(now.right))
    }

    private func places(_ card: CGRect) -> [PagePlace] {
        let base = model.base, camera = side > 0 && camera?.isLeading == true ? nil : camera
        guard let pair = model.pair else { return [PagePlace(id: model.cards.card(of: base), page: base.flatMap { model.pages[$0] }, whole: layout.page, frame: card, corner: camera)] }
        // (While a finger has the line the pages stay as wide as they were: only their cards move. WebKit would be behind all the way.)
        let whole = layout.halves(pair.cut), now = halves(in: card)
        func place(_ id: UUID, _ whole: CGRect, _ frame: CGRect, isLeft: Bool) -> PagePlace {
            PagePlace(id: model.cards.card(of: id), page: model.pages[id], whole: whole, frame: frame, corner: camera?.isLeading == isLeft ? camera : nil, isHalf: true, isLeft: isLeft, isFocus: id == base)
        }
        return [place(pair.left, whole.left, now.left, isLeft: true), place(pair.right, whole.right, now.right, isLeft: false)]
    }

    private var bar: CGRect {
        var layout = layout
        if let pair = model.pair, let base = model.base, [.address, .name, .fold, .hide, .ask, .mark, .menu].contains(kind) { layout.focus = pair.left == base ? halves.left : halves.right }
        return layout.bar(kind, search: stage.searchHeight, menu: stage.menuHeight, name: stage.nameWidth, edit: stage.editHeight, ask: stage.askHeight, mark: stage.markHeight)
    }

    /// Between two Spaces: between the heights of their tabs.
    private var tabsHeight: CGFloat {
        let spaces = model.sidebar.spaces, last = Double(spaces.count - 1), at = min(last, max(0, stage.across)), one = Int(at), part = at - Double(one)
        func height(_ index: Int) -> CGFloat { stage.heights[spaces[min(index, spaces.count - 1)].id] ?? 260 }
        return height(one) + (height(one + 1) - height(one)) * part
    }

    private func blend(_ a: CGRect, _ b: CGRect, _ part: Double) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * part }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: max(1, mix(a.width, b.width)), height: max(1, mix(a.height, b.height)))
    }

    /// iOS draws the clock for a light or dark phone. The page, or the Space's color, can be the other way round.
    private var clock: UIStatusBarStyle? {
        guard model.sheet == nil, model.firstRun?.run == nil else { return nil }
        let space = model.sidebar.space.look.isDark(phone == .dark)
        // (Under a link from a pinned tab it is that tab's page.)
        let page = model.base.flatMap { model.pages[$0] }, isEmpty = page == nil || model.isNewTab || page?.problem != nil || page?.reader != nil, isOnSpace = (side > 0 ? corner?.isLeading == true : stage.lift > 0.5) || page?.pulling.isUnderClock == true
        // What stands there instead of a page is on the phone's own paper.
        if isEmpty, !isOnSpace { return nil }
        let isDark = isOnSpace ? space : page?.clockGround(inCorner: corner != nil).isDark ?? space
        return isDark == (phone == .dark) ? nil : isDark ? .lightContent : .darkContent
    }
    @Environment(\.phoneScheme) private var phone

    // MARK: Fingers

    private static let way: CGFloat = 330

    /// The bar goes up and the card comes along, or the card is pulled down again. Sideways: the next Space.
    private var pull: FingerPan {
        FingerPan { way, speed in
            guard !model.isWide, !isCovered, model.page?.isFinding != true, model.page?.isHiding != true, model.page?.asking == nil, model.page?.marking == nil else { return false }
            if way == .sideways { return model.screen == .tabs && model.sidebar.spaces.count > 1 }
            // (Up from the page, down from the tabs: the other way there is nothing.)
            guard model.page != nil, model.isLifted ? speed > 0 : speed < 0 else { return false }
            if !model.isLifted { stage.rise() }
            return true
        } moved: { way, by in
            if way == .sideways { return slide(by.width) }
            stage.isHeld = true
            followFinger { stage.lift = min(1.04, max(-0.04, (model.isLifted ? 1 : 0) - by.height / Self.way)) }
        } ended: { way, by, velocity in
            stage.isHeld = false
            if way == .sideways { return drop(by.width, velocity.width) }
            let aim = FingerPan.aim(by.height, velocity.height), goesUp = model.isLifted ? aim < 90 : aim < -90
            if goesUp == model.isLifted { withAnimation(Feel.far.moving(isCalm)) { stage.lift = goesUp ? 1 : 0 } } else {
                model.didPull()
                model.screen = goesUp ? .tabs : .page
            }
        }
    }

    /// What lies over a pinned tab is pulled down by its upper edge, or by the bar.
    private func foldPull(_ page: TabPage?) -> FingerPan {
        FingerPan { way, by in
            guard way == .upright, by > 0, !isCovered else { return false }
            if let page { model.touched(page) }
            return model.isFolded
        } moved: { _, by in
            followFinger { stage.foldPull = max(0, by.height) }
        } ended: { _, by, velocity in
            if FingerPan.aim(by.height, velocity.height) > 130 { model.closeFold() }
            // (What goes keeps its place on the way out.)
            withAnimation(Feel.panel.moving(isCalm)) { stage.foldPull = 0 }
        }
    }

    /// The line between two pages.
    private var resize: FingerPan {
        FingerPan { way, _ in way == .sideways && model.pair != nil && !isCovered } moved: { _, by in
            guard let pair = model.pair else { return }
            followFinger { stage.cut = min(0.95, max(0.05, pair.cut + by.width / max(1, layout.size.width - layout.side))) }
        } ended: { _, by, _ in
            guard let place = stage.cut else { return }
            withAnimation(isCalm ? .fade : Feel.page.animation) {
                // (A call took the finger away: it stays as it was.)
                if by != .zero { model.letGoOfCut(at: place) }
                stage.cut = nil
            }
        }
    }

    private var swipe: FingerPan {
        FingerPan { way, _ in way == .sideways && hasTabs && !isCovered && model.sidebar.spaces.count > 1 } moved: { _, by in slide(by.width) } ended: { _, by, velocity in drop(by.width, velocity.width) }
    }

    /// Where the tabs end and the page begins: pulled one way they go, the other way they come. It goes along as often as the finger turns.
    private var edge: FingerPan {
        FingerPan { way, by in
            way == .sideways && model.isWide && model.page != nil && !isCovered && model.isBesideTabs == (by < 0)
        } moved: { _, by in
            if abs(by.width) > 24, model.showsSidebar != (by.width > 0) {
                model.didPull()
                model.pressTabs()
            }
        } ended: { _, _, _ in }
    }

    private func slide(_ by: CGFloat) { stage.slide(by / max(1, layout.tabs.width), count: model.sidebar.spaces.count) }

    private func drop(_ by: CGFloat, _ velocity: CGFloat) {
        let aim = FingerPan.aim(by, velocity), index = model.spaceIndex, isCancelled = by == 0 && velocity == 0
        // (One that was caught on its way and hardly moved goes to where it is nearest.)
        let near = isCancelled ? index : Int((stage.across - velocity * 0.18 / max(1, layout.tabs.width)).rounded())
        let next = aim < -80 ? index + 1 : aim > 80 ? index - 1 : min(index + 1, max(index - 1, near))
        stage.letGo()
        guard next != index, model.sidebar.spaces.indices.contains(next) else { return stage.go(to: index, isCalm: isCalm) }
        model.go(to: model.sidebar.spaces[next].id)
    }
}

// MARK: - Behind everything

/// One Space's color goes over into the next one's, with the finger.
struct SpaceGround: View {
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        ZStack {
            Color.paper
            ForEach(Array(model.sidebar.spaces.enumerated()), id: \.element.id) { index, space in
                // Each lies over the one before it.
                SpacePaper(look: space.look).environment(\.colorScheme, phone).opacity(index == 0 ? 1 : min(1, max(0, stage.across - Double(index) + 1)))
            }
            PaperDots()
        }
        .accessibilityHidden(true)
    }
}

/// The line between two pages.
private struct Cut: View {
    let x: CGFloat
    let height: CGFloat
    let cut: Double
    let drag: FingerPan
    @Environment(BrowserModel.self) private var model

    var body: some View {
        Capsule().fill(Color.ink.opacity(0.55)).frame(width: 5, height: 46)
            .frame(width: 26, height: height)
            .contentShape(.rect)
            .gesture(drag)
            .offset(x: x - 13)
            .accessibilityElement()
            .accessibilityLabel("Size of the Pages")
            .accessibilityValue(Text(cut, format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { model.letGoOfCut(at: min(0.6, max(0.4, cut + ($0 == .increment ? 0.1 : -0.1)))) }
    }
}

/// Where the tab the finger carries would be.
private struct HalfMark: View {
    let frame: CGRect?
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let frame {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.card.opacity(0.72))
                    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.ink, style: .init(lineWidth: 2.6, lineCap: .round, dash: [9, 8])) }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: frame)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A tab from the list, on a page: they stand side by side then. (Over the pages, and iOS's own: with SwiftUI's, WebKit gets what is over a page.)
private struct HalfDrop: UIViewRepresentable {
    let middle: CGFloat
    let model: BrowserModel
    let stage: BrowserStage

    func makeUIView(context: Context) -> Glass { Glass(model: model, stage: stage) }
    func updateUIView(_ glass: Glass, context: Context) { glass.middle = middle }

    final class Glass: UIView, UIDropInteractionDelegate {
        var middle: CGFloat = 0
        private let model: BrowserModel
        private let stage: BrowserStage

        init(model: BrowserModel, stage: BrowserStage) {
            (self.model, self.stage) = (model, stage)
            super.init(frame: .zero)
            addInteraction(UIDropInteraction(delegate: self))
        }
        required init?(coder: NSCoder) { nil }

        private var carried: UUID? { stage.carried.flatMap { model.sidebar[$0]?.kind == .tab ? $0 : nil } }

        /// Fingers go through to the page, also after a row was let go nowhere: nothing says that it was.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { carried == nil || event?.type == .touches ? nil : super.hitTest(point, with: event) }

        /// (The page that is there can't stand beside itself.)
        private func half(_ session: any UIDropSession) -> Bool? {
            guard model.canPair, model.page != nil, let carried, model.pair != nil || carried != model.base else { return nil }
            return session.location(in: self).x < middle
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { carried != nil && session.hasItemsConforming(toTypeIdentifiers: [UTType.aereTab.identifier]) }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
            let half = half(session)
            if stage.half != half { stage.half = half }
            return UIDropProposal(operation: half == nil ? .cancel : .move)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) { stage.half = nil }
        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) { (stage.half, stage.carried) = (nil, nil) }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
            let half = half(session), id = carried
            (stage.half, stage.carried) = (nil, nil)
            if let id, let half { model.showBeside(id, onLeft: half) }
        }
    }
}

private struct Veil: View {
    let isOn: Bool
    var dark = 0.3
    let close: () -> Void
    var body: some View {
        ZStack {
            if isOn { Button(action: close) { Color.black.opacity(dark).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Close").transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.22), value: isOn)
    }
}

/// A word at the bottom, over the bar.
private struct Notes: View {
    let bottom: CGFloat
    let bar: CGRect
    let size: CGSize
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let width = max(bar.width, min(size.width - 2 * StageLayout.gap, 330)), x = width > bar.width ? min(max(StageLayout.gap, bar.midX - width / 2), size.width - width - StageLayout.gap) : bar.minX
        ZStack(alignment: .bottom) {
            if let note = model.note { NoteView(note: note).id(note.id).transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 26))) }
        }
        .frame(width: width, height: max(0, size.height - bottom), alignment: .bottom)
        .offset(x: x)
        .animation(isCalm ? .fade : Feel.panel.animation, value: model.note)
    }
}

/// What to try next, and a finger that shows how.
private struct Lesson: View {
    let layout: StageLayout
    let bar: CGRect
    let card: CGRect
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    var body: some View {
        let room = layout.size.width - layout.side - 2 * StageLayout.gap, x = layout.side + StageLayout.gap, width = min(440, room), top = layout.safe.top + 4
        ZStack(alignment: .topLeading) {
            if let move = model.coach.move, !model.coach.isDone, model.sheet == nil, model.screen != .search, model.screen != .menu, model.screen != .space, let way = way(move.id) { DrawnFinger(from: way.from, to: way.to).id(move.id).transition(.opacity) }
            CoachCard(coach: model.coach).frame(width: width).offset(x: x + (room - width) / 2, y: top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: model.coach.isDone)
    }

    private func way(_ move: String) -> (from: CGPoint, to: CGPoint?)? {
        let list = layout.tabs, middle = list.x + list.width / 2, sidebar = model.sidebar
        switch move {
        case "swipe":
            let y = min(layout.trayPlace.minY - 60, layout.size.height * 0.62)
            return (CGPoint(x: middle + 90, y: y), CGPoint(x: middle - 90, y: y))
        case "open":
            guard layout.side > 0 || model.isOnTabs else { return nil }
            let shown = sidebar.space.selected, today = sidebar.today(in: sidebar.current, folder: nil) + sidebar.pinned(in: sidebar.current)
            if let row = today.first(where: { $0.kind == .tab && $0.id != shown && stage.rows[$0.id] != nil }).flatMap({ stage.rows[$0.id] }) { return (CGPoint(x: row.minX + 110, y: row.midY), nil) }
            guard layout.hasTray else { return nil }
            // (The tray's first icon: `Tray` gives each the same width.)
            let each = Tray.each(width: layout.trayPlace.width, count: sidebar.favorites(of: sidebar.space.profile).count)
            return (CGPoint(x: layout.trayPlace.minX + each / 2, y: layout.trayPlace.midY), nil)
        case "pull":
            return (CGPoint(x: bar.midX, y: bar.midY), CGPoint(x: bar.midX, y: bar.midY - 214))
        case "away", "beside":
            guard model.isWide, model.page != nil, model.isBesideTabs == (move == "away") else { return nil }
            let far: CGFloat = move == "away" ? -110 : 110
            return (CGPoint(x: card.minX + PageCard.grip(isBeside: model.isBesideTabs) + (model.isBesideTabs ? 0 : layout.safe.leading), y: card.midY), CGPoint(x: card.minX + far, y: card.midY))
        case "drop":
            return model.isOnTabs ? (CGPoint(x: card.midX, y: card.maxY - 20), CGPoint(x: card.midX, y: min(card.maxY + 190, layout.size.height - 30))) : nil
        case "type":
            if model.isWide || !model.isOnTabs { return (CGPoint(x: bar.midX, y: bar.midY), nil) }
            return (CGPoint(x: bar.maxX - 27, y: bar.midY), nil)
        default: return nil
        }
    }
}

// MARK: - The page

/// The page as a card. It is drawn as large as ever and only made smaller: WebKit doesn't lay it out anew while it moves.
private struct PageCard: View {
    let layout: StageLayout
    let place: PagePlace
    let lift: Double
    let isBeside: Bool
    /// The tabs come beside it and go.
    let hasTabsBeside: Bool
    let drag: FingerPan
    let edge: FingerPan
    let foldDrag: (TabPage) -> FingerPan
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    /// From the card's edge. With no tabs beside it that is the edge of the screen.
    static func grip(isBeside: Bool) -> CGFloat { isBeside ? 0 : 9 }

    var body: some View {
        let page = place.page, corner = place.corner, frame = place.frame, whole = place.whole, line = max(min(1, lift * 3), isBeside || place.isHalf ? 1 : 0)
        let round: CGFloat = place.isHalf ? 16 : 16 * min(1, max(0, lift * 3)), left: CGFloat = place.isHalf ? 16 : isBeside ? 15 : round
        let shape = UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left, bottomTrailingRadius: round, topTrailingRadius: round, style: .continuous)
        // On its side the card is higher than the page would be in it: then it shows less of its width. With no page there is nothing to keep as it is.
        let isEmpty = page == nil, scale = isEmpty ? 1 : max(frame.width / max(1, whole.width), frame.height / max(1, whole.height))
        let away = CGSize(width: layout.safe.leading * (isBeside || isEmpty ? 0 : 1), height: page?.isCornerFree == true && corner != nil ? 0 : (corner?.size.height ?? layout.safe.top) * 0.75)
        let isShown = page != nil && page?.problem == nil, isWeb = hasTabsBeside && isShown
        ZStack(alignment: .topLeading) {
            CheckerPaper().clipShape(shape).offset(x: 5, y: 5).opacity(min(1, max(0, lift * 2 - 0.6)))
            let room = place.isHalf ? half : layout
            PageScreen(layout: room, corner: corner, page: page)
                .accessibilityHidden(page.map { model.fold(over: $0.id) != nil } ?? false)
                .overlay { if let page { FoldLayer(layout: room, corner: corner, under: page, size: whole.size, drag: foldDrag) } }
                .frame(width: isEmpty ? frame.width : whole.width, height: isEmpty ? frame.height + away.height * lift : whole.height)
                // Beside the tabs or without them, the page has its new width at once, and is drawn as wide as the card is by then: with a new width
                // for every frame WebKit would still be at it when the card has long stopped. The same when an iPhone Duo is folded and the tabs go.
                .transaction(value: whole.width) { if isWeb || isShown && model.isDuo { $0.animation = nil } }
                .modifier(AsWideAs(isOn: isWeb, card: whole.width, whole: whole.width))
                .scaleEffect(scale, anchor: .topLeading)
                // Lifted, what was behind the clock is out of the card. (Beside a Duo's camera is the page's header.)
                .offset(x: -away.width * lift * scale, y: -away.height * lift * scale)
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                // (With the last tab closed the start page is as narrow as it will be before the card is: its paper goes on beside it.)
                .background(page.map { $0.problem == nil ? $0.ground.color : .card } ?? .paper)
                .clipShape(shape)
                .allowsHitTesting(lift < 0.5)
                // Small, it is one button (below), not a page to go through.
                .accessibilityHidden(model.isOnTabs)
            shape.stroke(place.isFocus ? Color.ink : .line, lineWidth: Ink.line).animation(.fade, value: place.isFocus).padding(-Ink.line / 2).opacity(line).allowsHitTesting(false)
            // Lifted, all of it leads back to the page.
            if model.isOnTabs {
                Button { if !stage.isHeld { model.page == nil ? model.newTab() : model.leaveTabs(to: place.isHalf ? page : nil) } } label: { Color.clear.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .gesture(drag)
                    .accessibilityLabel((place.isHalf ? page : model.page).map { "Back to \(PhonePageRules.shownHost($0.url))" } ?? "Search or enter an address")
            }
            // At its lower edge, where it is pulled down again.
            if model.page != nil, !hasTabsBeside {
                Grip(way: .init(width: 0, height: 1)).modifier(Handle()).frame(width: 52, height: 16)
                    .onTapGesture { if !stage.isHeld { model.leaveTabs() } }
                    .gesture(drag)
                    .position(x: frame.width / 2, y: frame.height)
                    .opacity(max(0, lift * 2 - 1))
                    .allowsHitTesting(lift > 0.5)
            }
            // Between the tabs and the page. Without the tabs it goes with the address while the person reads.
            if page != nil, hasTabsBeside, place.isLeft {
                let isThere = isBeside || place.isHalf || page?.isReading != true || page?.problem != nil, isInUse = isThere && !model.isNewTab
                Grip(way: .init(width: isBeside ? -1 : 1, height: 0)).modifier(Handle()).frame(width: 16, height: 52)
                    .onTapGesture { model.pressTabs() }
                    .gesture(edge)
                    .position(x: Self.grip(isBeside: isBeside) + (isBeside || place.isHalf ? 0 : layout.safe.leading) - (isThere ? 0 : 24), y: frame.height / 2)
                    .opacity(isInUse ? 1 : 0)
                    .allowsHitTesting(isInUse)
                    .animation(.easeOut(duration: 0.2), value: isInUse)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    /// Of what iOS keeps clear, each of two pages has the part at its own side.
    private var half: StageLayout {
        var half = layout
        if place.isLeft { half.safe.trailing = 0 } else { half.safe.leading = 0 }
        return half
    }
}

/// A new tab is blank until it leads somewhere. It lies over the page before, which goes on under it and is there again when nothing was written.
private struct NewTabPage: View {
    let isOn: Bool
    let top: CGFloat
    let frame: CGRect
    let lift: Double
    let isBeside: Bool
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        let round = 16 * min(1, max(0, lift * 3)), left: CGFloat = isBeside ? 15 : round
        let shape = UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left, bottomTrailingRadius: round, topTrailingRadius: round, style: .continuous)
        ZStack {
            if isOn {
                StartPage(top: top, hasField: false).environment(\.colorScheme, phone)
                    .clipShape(shape)
                    .overlay { shape.stroke(Color.ink, lineWidth: Ink.line).padding(-Ink.line / 2).opacity(isBeside ? 1 : min(1, lift * 3)) }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: isOn)
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }
}

/// A link from a pinned tab, over that tab's page.
private struct FoldLayer: View {
    let layout: StageLayout
    let corner: ClockCorner?
    let under: TabPage
    let size: CGSize
    let drag: (TabPage) -> FingerPan
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let fold = model.fold(over: under.id), isWhole = fold?.isGrowing == true
        let top: CGFloat = isWhole ? 0 : max(layout.safe.top + 6, 26), pull = isWhole || fold?.page.id != model.page?.id ? 0 : stage.foldPull, round: CGFloat = isWhole ? 0 : 20
        let shape = UnevenRoundedRectangle(topLeadingRadius: round, topTrailingRadius: round, style: .continuous)
        ZStack(alignment: .topLeading) {
            if let page = fold?.page {
                Button { if !model.isTurning { model.closeFold(page.id) } } label: { Color.black.opacity(0.34 * (1 - min(1, pull / 600))).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Close").transition(.opacity)
                FoldScreen(layout: layout, corner: corner, page: page, top: top)
                    .background(page.ground.color)
                    .clipShape(shape)
                    .overlay { shape.stroke(Color.ink, lineWidth: Ink.line).padding(-Ink.line / 2).opacity(isWhole ? 0 : 1).allowsHitTesting(false) }
                    .overlay(alignment: .top) {
                        Grip(way: .init(width: 0, height: 1)).modifier(Handle()).frame(width: 52, height: 16).offset(y: -8).gesture(drag(page)).opacity(isWhole ? 0 : 1).allowsHitTesting(!isWhole)
                    }
                    .frame(width: size.width, height: size.height)
                    .offset(y: top + pull)
                    .id(page.id)
                    .transition(isCalm ? .opacity : .move(edge: .bottom))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(isCalm ? .fade : Feel.far.animation, value: fold?.page.id)
        .animation(isCalm ? .fade : Feel.page.animation, value: isWhole)
    }
}

/// Where a grip stands on the page's edge.
private struct Handle: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.card, in: .capsule).overlay { Capsule().stroke(Color.ink, lineWidth: Ink.line) }
            // (More than is drawn: a thumb is larger.)
            .contentShape(.rect.inset(by: -8))
    }
}

/// Here the page can be pulled. Until that was done once, it says so by moving a little that way when it comes.
struct Grip: View {
    let way: CGSize
    /// It is new here: that alone wouldn't start it.
    @State private var isHere = false
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        // (Read here: the frames are made off the main actor.)
        let far = model.knowsPull || isCalm ? CGSize.zero : way
        PenDrawing(data: "M1.5 3.2C7 1.6 12 4.6 17 3 21 1.8 25 2.4 28.5 3.4", box: CGSize(width: 30, height: 6))
            .stroke(Color.ink.opacity(0.45), style: .init(lineWidth: 3, lineCap: .round))
            .frame(width: 30, height: 6)
            .rotationEffect(.degrees(way.width == 0 ? 0 : 90))
            .frame(width: way.width == 0 ? 30 : 6, height: way.width == 0 ? 6 : 30)
            .keyframeAnimator(initialValue: 0.0, trigger: Nudge(isHere: isHere, isLifted: model.isLifted, page: model.page?.id, way: way)) { grip, by in
                grip.offset(x: by * far.width, y: by * far.height)
            } keyframes: { _ in
                LinearKeyframe(0, duration: 0.9)
                CubicKeyframe(4, duration: 0.22)
                SpringKeyframe(0, duration: 0.4, spring: Feel.panel.spring)
                CubicKeyframe(4, duration: 0.22)
                SpringKeyframe(0, duration: 0.5, spring: Feel.panel.spring)
            }
            .onAppear { isHere = true }
            .accessibilityHidden(true)
    }

    private struct Nudge: Equatable {
        let isHere, isLifted: Bool
        let page: UUID?
        let way: CGSize
    }
}

/// `card` moves, `whole` is where it ends.
nonisolated private struct AsWideAs: GeometryEffect {
    let isOn: Bool
    var card: CGFloat
    let whole: CGFloat
    var animatableData: CGFloat {
        get { card }
        set { card = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let scale = isOn && whole > 0 ? card / whole : 1
        return ProjectionTransform(CGAffineTransform(scaleX: scale, y: scale))
    }
}

extension BrowserModel {
    /// `half`: the one of two pages that was pressed.
    func leaveTabs(to half: TabPage? = nil) {
        guard page != nil else { return }
        screen = .page
        if let half { touched(half) }
    }
}
