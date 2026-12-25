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

/// How far things are, while a finger or a spring moves them. What is on screen is said by `BrowserModel`.
@Observable
final class BrowserStage {
    /// 0: the page fills the screen. 1: it is a small card, with the tabs below it.
    var lift = 0.0
    /// The Spaces lie side by side: which one is in the middle, and how much of the next one is there.
    var across = 0.0
    /// A finger moves it: nothing under it is pressed when it goes.
    var isHeld = false
    /// Counts up when the tabs come: their rows rise one after the other.
    private(set) var rises = 0
    /// How high each Space's tabs are. The page's card has the rest.
    private(set) var heights: [UUID: CGFloat] = [:]
    /// The search with its rows, and the menu.
    var searchHeight: CGFloat = 130
    var menuHeight: CGFloat = 314
    /// The site's name, which is all that stays while the person reads.
    var nameWidth: CGFloat = 120
    /// The Spaces that are drawn. More than the neighbors only while it goes past them.
    private(set) var drawn = 0...1

    /// Where the rows are, for the finger that points at one.
    @ObservationIgnored private(set) var rows: [UUID: CGRect] = [:]

    func rise() { rises += 1 }
    func noteRow(_ id: UUID, _ frame: CGRect) { rows[id] = frame }

    func measured(_ height: CGFloat, of space: UUID) {
        guard abs((heights[space] ?? -1) - height) > 0.5 else { return }
        heights[space] = height
    }

    /// To a Space, from wherever it is.
    func go(to index: Int, isCalm: Bool) {
        let now = Int(across.rounded())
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
    /// iOS's strip with the clock, on an iPhone Duo.
    var strip: HorizontalEdge?
    /// How far down the clock goes there.
    var clock: CGFloat
    /// The tabs beside the page, 0 without them.
    var side: CGFloat
    /// The bend of a phone that is half open, where the page goes across it.
    var bend: CGRect?
    var hasTray: Bool
    /// A word stands over the bar: a search leaves room for it.
    var hasNote = false

    static let bar: CGFloat = 52, tabsBar: CGFloat = 56, tray: CGFloat = 58, gap: CGFloat = 14

    var stripWidth: CGFloat { strip == .leading ? safe.leading : strip == .trailing ? safe.trailing : 0 }
    var stripX: CGFloat { strip == .leading ? 0 : size.width - stripWidth }
    /// Where the app's own things may be, sidebar and page together.
    var left: CGFloat { strip == .leading ? stripWidth : 0 }
    var width: CGFloat { size.width - stripWidth }
    /// Too low for the page above its tabs: they stand side by side.
    var isLow: Bool { size.height < 500 }
    /// How far the bar is from the bottom.
    var low: CGFloat { strip == nil ? Floating.belowBar(safe.bottom) : 14 }

    /// The page when it fills the screen. Beside the tabs it is a card of its own.
    var page: CGRect {
        let inset: CGFloat = side > 0 && strip != nil ? 7 : 0
        return CGRect(x: left + side, y: inset, width: width - side, height: size.height - 2 * inset)
    }

    /// Clear of the camera on a phone on its side.
    private var clearLeft: CGFloat { strip == nil ? safe.leading : 0 }
    private var clearRight: CGFloat { strip == nil ? safe.trailing : 0 }
    /// Beside the page the tabs end where the bend begins, and the page starts behind it.
    private var fold: CGFloat { side > 0 ? bend?.width ?? 0 : 0 }

    // MARK: The tabs

    /// The list of a Space, and what belongs to it.
    var tabs: (x: CGFloat, width: CGFloat) {
        if side > 0 { return (left + clearLeft, max(0, side - clearLeft - fold)) }
        if isLow { return (left + clearLeft, (width - clearLeft - clearRight) * 0.5) }
        return (left, width)
    }
    private var trayRoom: CGFloat { hasTray ? Self.tray + 8 : 0 }
    private var foot: CGFloat { low + Self.tabsBar + 16 }

    /// The page lifted, over tabs that are `tabs` high: it has what they leave.
    func card(over tabs: CGFloat) -> CGRect {
        if isLow { return CGRect(x: self.tabs.x + self.tabs.width + 6, y: 16, width: width - self.tabs.width - clearLeft - clearRight - 20, height: size.height - 16 - low - 8) }
        let top = strip == nil ? max(Self.gap, safe.top) : Self.gap, least: CGFloat = strip == nil ? 150 : 104
        let room = size.height - top - foot - trayRoom - 18
        return CGRect(x: left + Self.gap, y: top, width: width - 2 * Self.gap, height: max(least, room - tabs))
    }

    func list(under card: CGRect) -> CGRect {
        let end = size.height - foot - trayRoom - 4
        let top = side > 0 ? sideTop : isLow ? 8 : card.maxY + 8
        return CGRect(x: tabs.x, y: top, width: tabs.width, height: max(40, (side > 0 ? size.height - low - 48 - 12 - trayRoom : end) - top))
    }
    /// Beside the page the list starts at the top, unless the clock is there.
    private var sideTop: CGFloat { strip == nil && safe.top > 30 ? sideClock : 12 }
    var sideClock: CGFloat = 12

    var trayPlace: CGRect {
        CGRect(x: tabs.x + 12, y: (side > 0 ? size.height - low - 48 - 12 : size.height - foot) - Self.tray, width: tabs.width - 24, height: Self.tray)
    }

    /// The Spaces under a list that stands beside the page.
    var sideBar: CGRect { CGRect(x: tabs.x + 6, y: size.height - low - 48, width: max(0, tabs.width - 12), height: 48) }

    // MARK: The bar

    /// Where it may be: over the page, and never in the bend.
    private var pane: (x: CGFloat, width: CGFloat) {
        let x = left + side + (side > 0 ? 0 : clearLeft), end = size.width - (strip == .trailing ? stripWidth : clearRight)
        if side == 0, let bend, bend.maxX < end { return (bend.maxX, end - bend.maxX) }
        return (x, end - x)
    }

    enum Bar: Equatable { case address, name, tabs, search, menu }

    func bar(_ kind: Bar, search: CGFloat, menu: CGFloat, name: CGFloat) -> CGRect {
        let pane = pane
        func middle(_ width: CGFloat, _ height: CGFloat, _ bottom: CGFloat) -> CGRect {
            let width = min(width, pane.width - 16)
            return CGRect(x: pane.x + (pane.width - width) / 2, y: size.height - bottom - height, width: width, height: height)
        }
        switch kind {
        // With iOS's strip the buttons are in there, and the address is all that is left.
        case .address: return strip == nil ? middle(min(pane.width - 28, 460), Self.bar, low) : middle(240, 44, low)
        case .name: return middle(min(max(name + 32, 96), pane.width - 60), 34, max(8, low - 6))
        case .tabs:
            let x = tabs.x + Self.gap, width = tabs.width - 2 * Self.gap
            return CGRect(x: x, y: size.height - low - Self.tabsBar, width: width, height: Self.tabsBar)
        case .search:
            let bottom = max(low, keyboard + 8)
            return middle(min(pane.width - 16, 620), min(search, size.height - bottom - searchTop), bottom)
        case .menu:
            let width = min(pane.width - 28, 300)
            let height = min(menu, mostMenu)
            return CGRect(x: pane.x + pane.width - width - 14, y: size.height - low - height, width: width, height: height)
        }
    }

    /// How far up a search goes, and the menu.
    var searchTop: CGFloat { max(12, safe.top + 6) + (hasNote ? 68 : 0) }
    var mostMenu: CGFloat { size.height - low - max(12, safe.top + 6) }

    /// The site's icon and the other buttons in iOS's strip, below the clock.
    var stripButtons: CGRect {
        let top = max(clock, 20) + 6
        return CGRect(x: stripX, y: top, width: stripWidth, height: size.height - top - 20)
    }
}

// MARK: - All of it

struct BrowserStageView: View {
    @State private var stage = BrowserStage()
    @Environment(BrowserModel.self) private var model
    @Environment(\.clockStrip) private var strip
    @Environment(\.clockCorner) private var corner
    @Environment(\.homeRoom) private var homeRoom
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        GeometryReader { space in
            let layout = layout(space)
            StageParts(layout: layout, side: sideWidth(space), corner: corner)
                // (As large as the screen, in numbers: otherwise the Space's color ends above the bottom while the card moves.)
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                // From here on every place is counted from the corner of the screen.
                .ignoresSafeArea()
        }
        .environment(stage)
        // Everything is on the Space's color, and as light or dark as that.
        .modifier(SpaceInk(look: model.sidebar.space.look))
        .environment(\.phoneScheme, scheme)
        .onChange(of: model.isLifted, initial: true) { old, isLifted in
            if isLifted, stage.lift < 0.02 { stage.rise() }
            settle(isLifted)
        }
        .onChange(of: model.sidebar.current, initial: true) { follow() }
        .onChange(of: model.sidebar.spaces.map(\.id)) { follow() }
        .onChange(of: strip, initial: true) { model.hasStrip = strip != nil }
        .onChange(of: model.sidebar.current) { model.coach.did("swipe") }
        .onChange(of: model.sidebar.space.selected) { model.coach.did("open") }
        .onChange(of: model.screen) { _, screen in
            // (A link from another app can take away what the finger is on.)
            stage.isHeld = false
            switch screen {
            case .page: model.coach.did("open")
            case .tabs: model.coach.did("pull")
            case .search: model.coach.did("type")
            case .menu: break
            }
        }
        .sensoryFeedback(.selection, trigger: model.sidebar.current)
        .sensoryFeedback(.impact(weight: .light), trigger: model.isLifted)
        .accessibilityAction(.escape) { if model.isOnTabs { model.leaveTabs() } else if model.screen != .page { model.leaveSearch() } }
    }

    private func settle(_ isLifted: Bool) { withAnimation(Feel.far.moving(isCalm)) { stage.lift = isLifted ? 1 : 0 } }
    private func follow() { stage.go(to: model.spaceIndex, isCalm: isCalm) }

    private func sideWidth(_ space: GeometryProxy) -> CGFloat {
        guard model.isBesideTabs else { return 0 }
        let clear = strip == nil ? space.safeAreaInsets.leading : 0
        // Half open like a book: one on each half, and nothing in the bend.
        return space.upright.map { $0.maxX + clear } ?? min(textSize.isAccessibilitySize ? 340 : 304, space.size.width * 0.42) + clear
    }

    private func layout(_ space: GeometryProxy) -> StageLayout {
        let all = space.safeAreaInsets, keyboard = all.bottom > homeRoom + 1 ? all.bottom : 0
        let safe = EdgeInsets(top: all.top, leading: all.leading, bottom: homeRoom, trailing: all.trailing)
        var layout = StageLayout(size: CGSize(width: space.size.width + all.leading + all.trailing, height: space.size.height + all.top + all.bottom), safe: safe, keyboard: keyboard,
                                 strip: strip, clock: corner?.size.height ?? 0, side: sideWidth(space), bend: space.upright.map { $0.offsetBy(dx: all.leading, dy: 0) },
                                 hasTray: !model.sidebar.favorites(of: model.sidebar.space.profile).isEmpty)
        // An open iPhone Duo that stands upright has its clock in a corner: at the page's side the list starts at the top.
        layout.hasNote = model.note != nil
        layout.sideClock = corner.map { $0.isLeading ? $0.size.height : 12 } ?? all.top
        return layout
    }
}

extension EnvironmentValues {
    /// What the phone is, light or dark, where a Space may be the other one.
    @Entry var phoneScheme = ColorScheme.light
}

extension BrowserModel {
    var spaceIndex: Int { sidebar.spaces.firstIndex { $0.id == sidebar.current } ?? 0 }
}

private struct StageParts: View {
    let layout: StageLayout
    let side: CGFloat
    let corner: ClockCorner?
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let isBeside = side > 0, lift = isBeside ? 0 : stage.lift, over = tabsHeight
        let card = blend(layout.page, layout.card(over: over), lift), list = layout.list(under: layout.card(over: over))
        // The tabs come up with the page's edge.
        let shown = isBeside ? 1 : min(1, max(0, lift * 1.6 - 0.2)), behind = isBeside ? 0 : (1 - lift) * 60
        ZStack(alignment: .topLeading) {
            SpaceGround()
            SpaceLists(width: list.width, clip: list.height)
                .frame(width: list.width, height: list.height)
                .offset(x: list.minX, y: list.minY + behind)
                .opacity(shown)
                .allowsHitTesting(shown > 0.5 && !isCovered)
                .accessibilityHidden(!hasTabs || isCovered)
                .gesture(swipe)
            if layout.hasTray {
                Tray(width: layout.trayPlace.width)
                    .frame(width: layout.trayPlace.width, height: StageLayout.tray)
                    .offset(x: layout.trayPlace.minX, y: layout.trayPlace.minY + (isBeside ? 0 : (1 - lift) * 90))
                    .opacity(shown)
                    .allowsHitTesting(shown > 0.5 && !isCovered)
                    .accessibilityHidden(!hasTabs || isCovered)
                    .transition(.opacity)
            }
            if isBeside {
                SpacesRow(width: layout.sideBar.width, hasPlus: layout.strip == nil)
                    .frame(width: layout.sideBar.width, height: layout.sideBar.height)
                    .offset(x: layout.sideBar.minX, y: layout.sideBar.minY)
                    // iOS's box for Find in Page is there then.
                    .opacity(model.isFinding ? 0 : 1)
                    .allowsHitTesting(!model.isFinding)
                    .transition(.opacity)
            }
            PageCard(layout: layout, corner: corner, frame: card, lift: lift, isBeside: isBeside, drag: pull)
                .accessibilityHidden(isCovered)
            if layout.strip != nil {
                StripButtons()
                    .frame(width: layout.stripButtons.width, height: layout.stripButtons.height)
                    .offset(x: layout.stripButtons.minX, y: layout.stripButtons.minY)
                    .transition(.opacity)
            }
            Veil(isOn: isCovered) { model.leaveSearch() }
            Notes(bottom: layout.size.height - bar.minY + 12 + (model.isLifted && side == 0 && layout.hasTray && !layout.isLow ? StageLayout.tray + 14 : 0), bar: bar, size: layout.size)
            TheBar(layout: layout, kind: kind, frame: bar)
                .gesture(pull)
            Lesson(layout: layout, bar: bar)
        }
        .animation(Feel.panel.moving(isCalm), value: side)
        .animation(Feel.page.moving(isCalm), value: layout.strip)
        .animation(Feel.far.moving(isCalm), value: kind)
        .animation(Feel.quiet.moving(isCalm), value: stage.heights)
        .animation(Feel.quiet.moving(isCalm), value: layout.hasTray)
        .animation(Feel.quiet.moving(isCalm), value: stage.searchHeight)
        .background { ClockInk(style: clock).accessibilityHidden(true) }
    }

    private var hasTabs: Bool { side > 0 || model.isOnTabs }
    private var isCovered: Bool { model.screen == .search || model.screen == .menu }

    private var kind: StageLayout.Bar {
        switch model.screen {
        case .search: .search
        case .menu: .menu
        case .tabs where !model.isWide: .tabs
        case .page, .tabs: model.page?.isReading == true && model.page?.problem == nil ? .name : .address
        }
    }
    private var bar: CGRect { layout.bar(kind, search: stage.searchHeight, menu: stage.menuHeight, name: stage.nameWidth) }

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
        let isEmpty = model.page == nil || model.page?.problem != nil, isOnSpace = layout.strip != nil || (side > 0 ? corner?.isLeading == true : stage.lift > 0.5)
        // What stands there instead of a page is on the phone's own paper.
        if isEmpty, !isOnSpace { return nil }
        let isDark = isOnSpace ? space : model.page?.clockGround(inCorner: corner != nil).isDark ?? space
        return isDark == (phone == .dark) ? nil : isDark ? .lightContent : .darkContent
    }
    @Environment(\.phoneScheme) private var phone

    // MARK: Fingers

    private static let way: CGFloat = 330

    /// The bar goes up and the card comes along, or the card is pulled down again. Sideways: the next Space.
    private var pull: FingerPan {
        FingerPan { way, speed in
            guard !model.isWide, !isCovered, model.page?.isFinding != true else { return false }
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
            let goesUp = model.isLifted ? !(by.height > 90 || velocity.height > 500) : by.height < -90 || velocity.height < -500
            if goesUp == model.isLifted { withAnimation(Feel.far.moving(isCalm)) { stage.lift = goesUp ? 1 : 0 } } else { model.screen = goesUp ? .tabs : .page }
        }
    }

    private var swipe: FingerPan {
        FingerPan { way, _ in way == .sideways && hasTabs && !isCovered && model.sidebar.spaces.count > 1 } moved: { _, by in slide(by.width) } ended: { _, by, velocity in drop(by.width, velocity.width) }
    }

    private func slide(_ by: CGFloat) {
        stage.isHeld = true
        let last = Double(model.sidebar.spaces.count - 1)
        var place = Double(model.spaceIndex) - by / max(1, layout.tabs.width)
        // There is nothing past the first and the last one.
        if place < 0 { place *= 0.3 } else if place > last { place = last + (place - last) * 0.3 }
        followFinger { stage.across = place }
    }

    private func drop(_ by: CGFloat, _ velocity: CGFloat) {
        stage.isHeld = false
        let index = model.spaceIndex, next = index + (by < -70 || velocity < -450 ? 1 : by > 70 || velocity > 450 ? -1 : 0)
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

private struct Veil: View {
    let isOn: Bool
    let close: () -> Void
    var body: some View {
        ZStack {
            if isOn { Button(action: close) { Color.black.opacity(0.3).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Close").transition(.opacity) }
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
        let width = max(bar.width, min(size.width - 28, 330)), x = min(max(14, bar.midX - width / 2), size.width - width - 14)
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
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    var body: some View {
        let x = layout.left + layout.side + 14, width = min(440, layout.width - layout.side - 28), top = layout.strip == nil ? layout.safe.top + 4 : 14
        ZStack(alignment: .topLeading) {
            if let move = model.coach.move, !model.coach.isDone, model.sheet == nil, model.screen != .search, model.screen != .menu, let way = way(move.id) { DrawnFinger(from: way.from, to: way.to).id(move.id).transition(.opacity) }
            CoachCard(coach: model.coach).frame(width: width).offset(x: x + (layout.width - layout.side - 28 - width) / 2, y: top)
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
            let each = max(39, (layout.trayPlace.width - 10) / CGFloat(max(1, sidebar.favorites(of: sidebar.space.profile).count)))
            return (CGPoint(x: layout.trayPlace.minX + 5 + each / 2, y: layout.trayPlace.midY), nil)
        case "pull":
            if layout.strip != nil { return (CGPoint(x: layout.stripButtons.midX, y: layout.stripButtons.minY + 26), nil) }
            return (CGPoint(x: bar.midX, y: bar.midY), CGPoint(x: bar.midX, y: bar.midY - 214))
        case "type":
            if model.isWide { return (CGPoint(x: bar.midX, y: bar.midY), nil) }
            if layout.strip != nil { return (CGPoint(x: layout.stripButtons.midX, y: layout.stripButtons.maxY - 26), nil) }
            return model.isOnTabs ? (CGPoint(x: bar.maxX - 27, y: bar.midY), nil) : nil
        default: return nil
        }
    }
}

// MARK: - The page

/// The page as a card. It is drawn as large as ever and only made smaller: WebKit doesn't lay it out anew while it moves.
private struct PageCard: View {
    let layout: StageLayout
    let corner: ClockCorner?
    let frame: CGRect
    let lift: Double
    let isBeside: Bool
    let drag: FingerPan
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    var body: some View {
        let whole = layout.page, line = max(min(1, lift * 3), isBeside ? 1 : 0, layout.strip == nil ? 0 : 1)
        let round: CGFloat = 16 * min(1, max(0, lift * 3)), screen: CGFloat = layout.strip == nil ? 0 : 15
        let shape = UnevenRoundedRectangle(topLeadingRadius: isBeside ? 15 : max(round, layout.strip == .leading ? screen : 0), bottomLeadingRadius: isBeside ? 15 : max(round, layout.strip == .leading ? screen : 0),
                                           bottomTrailingRadius: max(round, layout.strip == .trailing ? screen : 0), topTrailingRadius: max(round, layout.strip == .trailing ? screen : 0), style: .continuous)
        // On its side the card is higher than the page would be in it: then it shows less of its width. With no page there is nothing to keep as it is.
        let isEmpty = model.page == nil, scale = isEmpty ? 1 : max(frame.width / max(1, whole.width), frame.height / max(1, whole.height))
        let away = layout.strip == nil ? CGSize(width: layout.safe.leading * (isBeside || isEmpty ? 0 : 1), height: layout.safe.top * 0.75) : .zero
        ZStack(alignment: .topLeading) {
            CheckerPaper().clipShape(shape).offset(x: 5, y: 5).opacity(min(1, max(0, lift * 2 - 0.6)))
            PageScreen(layout: layout, corner: isBeside && corner?.isLeading == true ? nil : corner)
                .frame(width: isEmpty ? frame.width : whole.width, height: isEmpty ? frame.height + away.height * lift : whole.height)
                .scaleEffect(scale, anchor: .topLeading)
                // Lifted, what was behind the clock, or beside the camera, is out of the card.
                .offset(x: -away.width * lift * scale, y: -away.height * lift * scale)
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                .background(Color.card)
                .clipShape(shape)
                .allowsHitTesting(lift < 0.5)
                // Small, it is one button (below), not a page to go through.
                .accessibilityHidden(model.isOnTabs)
            shape.stroke(Color.ink, lineWidth: Ink.line).padding(-Ink.line / 2).opacity(line).allowsHitTesting(false)
            // Lifted, all of it leads back to the page.
            if model.isOnTabs {
                Button { if !stage.isHeld { model.page == nil ? model.newTab() : model.leaveTabs() } } label: { Color.clear.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .gesture(drag)
                    .accessibilityLabel(model.page.map { "Back to \(PhonePageRules.shownHost($0.url))" } ?? "Search or enter an address")
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }
}

extension BrowserModel {
    func leaveTabs() { if page != nil { screen = .page } }
}
