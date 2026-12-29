//
//  SpaceLists.swift
//  Aere Browser (iPhone)
//
//  The Mac's sidebar, below the page or beside it on an open iPhone Duo: what is pinned and Today, one list for each Space. The essential
//  tabs are in the tray (`Tray`), the Spaces in the bar (`SpacesRow`), what the other devices have open in `DeviceLists`.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The Spaces lie side by side: a finger pulls the next one in (`BrowserStage.across`).
struct SpaceLists: View {
    let width: CGFloat
    let clip: CGFloat
    let edges: EdgeInsets
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        let current = model.sidebar.current
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.sidebar.spaces.enumerated()), id: \.element.id) { index, space in
                if stage.drawn.contains(index) {
                    SpaceList(space: space, edges: edges)
                        .frame(width: width, height: clip, alignment: .top)
                        .modifier(SpaceInk(look: space.look))
                        // (As the phone is, not as the Space beside it.)
                        .environment(\.colorScheme, phone)
                        .offset(x: (Double(index) - stage.across) * width)
                        .accessibilityHidden(space.id != current)
                        .transition(.identity)
                }
            }
        }
        .environment(\.listHeight, clip)
        .frame(width: width, height: clip, alignment: .topLeading)
        .clipped()
        // (Also where a short list has nothing.)
        .contentShape(.rect)
        .modifier(AcrossNow(across: stage.across, now: stage.acrossNow))
    }
}

/// Says in every frame how far it has come. (SwiftUI also draws off the main actor: then only the number is set, and `body` isn't asked.)
nonisolated private struct AcrossNow: ViewModifier, Animatable {
    var across: Double
    let now: MovingNumber
    var animatableData: Double {
        get { across }
        set { across = newValue; now.value = newValue }
    }
    @MainActor func body(content: Content) -> some View {
        now.value = across
        return content
    }
}

/// One Space: what stays, then Today. What is on screen lies on a card that glides from row to row.
private struct SpaceList: View {
    let space: PhoneSpace
    let edges: EdgeInsets
    /// Where it is on the screen: rows are found by that.
    @State private var corner = CGPoint.zero
    @State private var spot = ListSpot()
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let sidebar = model.sidebar, pinned = sidebar.pinned(in: space.id), today = sidebar.today(in: space.id, folder: nil).filter { model.folds[$0.id] == nil }
        let shown = model.marked(in: space), devices = model.browser.devices(in: space.id)
        // (Also as it comes in beside another one.)
        if model.isLocked(space.id) { PrivateMark().padding(.top, 60).transition(.opacity) } else { list(sidebar, pinned, today, shown, devices) }
    }

    private func list(_ sidebar: PhoneSidebar, _ pinned: [PhoneItem], _ today: [PhoneItem], _ shown: UUID?, _ devices: [PhoneDevice]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ListSize.between) {
                SyncNote()
                if !pinned.isEmpty {
                    ListHeading(text: "Pinned") { EmptyView() }.rises(0)
                    PinnedList(items: pinned, space: space.id, start: 1)
                }
                if !today.isEmpty || !devices.isEmpty { TodayHeading(space: space.id, hasTabs: !today.isEmpty).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.noteRow(space.id, $0) }.padding(.top, pinned.isEmpty ? 0 : 6).rises(pinned.count + 1).transition(.opacity) }
                if !today.isEmpty { TodayList(items: today, space: space.id, start: pinned.count + 2) }
                if !devices.isEmpty {
                    VStack(alignment: .leading, spacing: ListSize.between) { DeviceLists(devices: devices, space: space.id, start: pinned.count + today.count + 2) }.padding(.top, today.isEmpty ? 0 : 8).transition(.opacity)
                }
            }
            .padding(edges)
            .backgroundPreferenceValue(ShownRow.self) { Slab(row: $0) }
            .backgroundPreferenceValue(RestingRow.self) { row in
                GeometryReader { list in
                    Color.clear.onChange(of: ListSpot(row: row.map { list[$0] }, all: list.size.height), initial: true) { _, new in spot = new }
                }
            }
            .overlay { if space.id == sidebar.current { DropMark().transition(.opacity) } }
            .environment(\.rowShown, shown)
            .environment(\.rowBeside, space.id == sidebar.current ? model.row(of: space).flatMap { model.pair?.other(than: $0) } : nil)
            .animation(Feel.panel.moving(isCalm), value: Rows(items: sidebar.items.filter { $0.space == space.id }))
            .animation(Feel.panel.moving(isCalm), value: shown)
            .animation(Feel.panel.moving(isCalm), value: notes)
            .animation(Feel.panel.moving(isCalm), value: devices)
            .animation(Feel.panel.moving(isCalm), value: model.browser.openDevices)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stage.measured($0, of: space.id) }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .modifier(Rests(spot: spot, below: edges.bottom))
        .modifier(SoftEnds(axis: .vertical, most: 26))
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { corner = $0 }
        .onDrop(of: [.aereTab], delegate: RowDrop(space: space.id, corner: corner, hasHeading: !today.isEmpty || !devices.isEmpty, model: model, stage: stage))
        .sensoryFeedback(.selection, trigger: stage.place) { _, new in new != nil }
    }

    /// What brings the note at the top, or takes it away.
    private var notes: String {
        let sync = model.browser.sync
        return "\(sync.isOn)\(sync.trouble?.words.title ?? "")\(sync.stopped?.words ?? "")\(model.hasNoMac)\(model.sidebar.spaces.count)"
    }

    /// What moves a row when it changes.
    private struct Rows: Equatable {
        let ids: [UUID], open: [Bool]
        init(items: [PhoneItem]) { (ids, open) = (items.map(\.id), items.map(\.isExpanded)) }
    }
}

/// Where the row on screen lies once it has risen, and how high the whole list is.
private struct ListSpot: Equatable {
    /// Nil: it isn't in this list.
    var row: CGRect?
    var all: CGFloat = 0
}

/// How far down a list is. When the tabs come it is at its top, or as far down as the row on screen takes. (The headings stay whole.) iOS
/// leaves a list where it was when it gets more room, also with nothing left to scroll: its heading would stay cut off.
private struct Rests: ViewModifier {
    let spot: ListSpot
    let below: CGFloat
    /// (Only read here: between two Spaces it changes in every frame.)
    @Environment(\.listHeight) private var height
    @State private var position = ScrollPosition(edge: .top)
    @State private var now = Now()
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// (Nothing is drawn by it.)
    private final class Now {
        var offset: CGFloat = 0
        /// It just came: the row on screen is to be in sight.
        var isNew = true
        /// The person has moved it since. Then it only goes back from where there is nothing.
        var isMoved = false
        /// By a finger, or still on its way from one.
        var isHeld = false
    }
    private enum Why { case came, height, rows }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, new in now.offset = new }
            .onScrollPhaseChange { old, phase in
                now.isHeld = [.tracking, .interacting, .decelerating].contains(phase)
                // (Arrows that came fast: iOS leaves out a way that began during another one.)
                if now.isHeld { (now.isNew, now.isMoved) = (false, true) } else if phase == .idle { if old == .animating, model.picked != nil { follow() } else { settle(.rows) } }
            }
            .onChange(of: spot, initial: true) { if model.picked == nil { settle(.rows) } else { follow() } }
            .onChange(of: height) { settle(.height) }
            .onChange(of: stage.rises) { comes() }
            // (Put away and pulled back it stays, as long as the row is in sight.)
            .onChange(of: model.isBesideTabs) { _, isBeside in if isBeside, !isInSight { comes() } }
            .onDisappear { (now.isNew, now.isMoved, now.isHeld) = (true, false, false) }
    }

    private var isInSight: Bool { spot.row.map { $0.minY >= now.offset && $0.maxY <= now.offset + height } ?? true }

    /// To the row the arrows of a keyboard went to.
    private func follow() {
        guard let row = spot.row, height > 0, !now.isHeld else { return }
        let last = max(0, spot.all - height), y = min(last, max(0, row.minY - 34 < now.offset ? row.minY - 34 : max(now.offset, row.maxY + below - height)))
        guard abs(y - now.offset) > 0.5 else { return }
        (now.offset, now.isNew) = (y, false)
        withAnimation(Feel.panel.moving(isCalm)) { position.scrollTo(y: y) }
    }

    private func comes() {
        (now.isNew, now.isMoved) = (true, false)
        settle(.came)
    }

    private func settle(_ why: Why) {
        guard spot.all > 0, height > 0, !now.isHeld else { return }
        let old = max(0, now.offset), most = max(0, spot.all - height), wanted = spot.row.map { max(0, $0.maxY + below - height) }, isNew = now.isNew
        var y = min(old, most)
        if isNew, let wanted { y = min(most, wanted) } else if why == .height, !now.isMoved, let wanted { y = min(y, wanted) }
        now.isNew = false
        guard abs(y - old) > 0.5 else { return }
        now.offset = y
        withAnimation(isNew ? nil : why == .rows ? Feel.panel.moving(isCalm) : now.isMoved ? Feel.quiet.moving(isCalm) : nil) {
            if y == 0 { position.scrollTo(edge: .top) } else { position.scrollTo(y: y) }
        }
    }
}

// MARK: - Carrying a row to another place

extension UTType {
    /// A row on its way. Only this app gets to see it.
    nonisolated static let aereTab = UTType(exportedAs: "com.sanskarthapa.aere-browser.tab")
}

private extension View {
    /// Held and moved it comes along, held alone it has its menu.
    func carried(_ item: PhoneItem) -> some View { modifier(Carried(item: item)) }
}

private struct Carried: ViewModifier {
    let item: PhoneItem
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stage.noteRow(item.id, $0) }
            .contentShape(.dragPreview, .rect(cornerRadius: 13, style: .continuous))
            .onDrag {
                stage.carried = item.id
                let row = NSItemProvider()
                row.registerDataRepresentation(forTypeIdentifier: UTType.aereTab.identifier, visibility: .ownProcess) { done in
                    done(Data(), nil)
                    return nil
                }
                return row
            }
            .accessibilityActions {
                if model.sidebar.canNudge(item.id, by: -1) { Button("Move Up") { model.browser.change { $0.nudge(item.id, by: -1) } } }
                if model.sidebar.canNudge(item.id, by: 1) { Button("Move Down") { model.browser.change { $0.nudge(item.id, by: 1) } } }
            }
    }
}

private struct RowDrop: DropDelegate {
    let space: UUID
    let corner: CGPoint
    let hasHeading: Bool
    let model: BrowserModel
    let stage: BrowserStage

    func validateDrop(info: DropInfo) -> Bool { stage.carried != nil && info.hasItemsConforming(to: [.aereTab]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let place = place(info)
        if stage.place != place { withAnimation(.easeOut(duration: 0.14)) { stage.place = place } }
        // (Never forbidden: back where it was is a good place too.)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { withAnimation(.fade) { stage.place = nil } }

    func performDrop(info: DropInfo) -> Bool {
        let place = place(info), id = stage.carried
        withAnimation(.fade) { stage.place = nil }
        stage.carried = nil
        guard let id, let place else { return false }
        model.drop(id, place.drop)
        return true
    }

    private func place(_ info: DropInfo) -> PhoneSidebar.DropPlace? {
        guard let id = stage.carried else { return nil }
        // (Each has half of what is between it and the next one: the line is in the middle of that, whichever of them is nearer.)
        let half = ListSize.between / 2, frames = stage.rows.mapValues { Double($0.minY - half)...Double($0.maxY + half) }
        return model.sidebar.dropPlace(of: id, at: Double(corner.y + info.location.y), in: space, frames: frames, heading: hasHeading ? frames[space] : nil)
    }
}

/// Where the row would go: a line between two others, or around the folder that takes it.
private struct DropMark: View {
    @Environment(BrowserStage.self) private var stage

    var body: some View {
        GeometryReader { space in
            if let place = stage.place {
                let list = space.frame(in: .global), inset = CGFloat(min(place.depth, 4)) * 20
                if let folder = place.folder, let row = stage.rows[folder] {
                    InkOutline(corner: 13).frame(width: row.width, height: row.height).offset(x: row.minX - list.minX, y: row.minY - list.minY).transition(.opacity)
                } else {
                    Capsule().fill(Color.ink).frame(width: max(20, space.size.width - 40 - inset), height: 3).offset(x: 20 + inset, y: place.line - list.minY - 1.5).transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - The card under what is on screen

/// The row on screen, as `ShownRow`, but where it lies and not where it is while it rises.
private struct RestingRow: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct Resting: ViewModifier {
    let id: UUID
    @Environment(\.rowShown) private var shown
    func body(content: Content) -> some View { content.anchorPreference(key: RestingRow.self, value: .bounds) { id == shown ? $0 : nil } }
}

private struct ShownRow: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Always the same one, so that it glides.
private struct Slab: View {
    let row: Anchor<CGRect>?
    @State private var last = CGRect.zero

    var body: some View {
        GeometryReader { space in
            let place = row.map { space[$0] }, shown = place ?? last
            InkSurface(corner: 13, shadow: 3.5)
                .frame(width: shown.width, height: shown.height)
                .offset(x: shown.minX, y: shown.minY)
                .opacity(place == nil ? 0 : 1)
                .onChange(of: place, initial: true) { if let place { last = place } }
        }
    }
}

private extension EnvironmentValues {
    /// How high the lists are, or are going to be.
    @Entry var listHeight: CGFloat = 0
    /// The tab on screen in the Space the row is in.
    @Entry var rowShown: UUID?
    /// The one beside it (`PhonePair`).
    @Entry var rowBeside: UUID?
}

extension View {
    /// Up from below, one after the other, when the tabs come.
    func rises(_ index: Int) -> some View { modifier(Rises(index: index)) }
}

private struct Rises: ViewModifier {
    let index: Int
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private struct Place { var y: CGFloat = 0, opacity = 1.0 }

    func body(content: Content) -> some View {
        // (Further down nobody sees which one came first.)
        let index = min(index, 12), wait = 0.016 * Double(index), far: CGFloat = isCalm ? 0 : 34 + CGFloat(index) * 9
        content.keyframeAnimator(initialValue: Place(), trigger: stage.rises) { row, place in
            row.offset(y: place.y).opacity(place.opacity)
        } keyframes: { _ in
            KeyframeTrack(\.y) {
                MoveKeyframe(far)
                LinearKeyframe(far, duration: max(0.001, wait))
                SpringKeyframe(0, duration: 0.55, spring: Feel.panel.spring)
            }
            KeyframeTrack(\.opacity) {
                MoveKeyframe(0)
                LinearKeyframe(0, duration: max(0.001, wait))
                LinearKeyframe(1, duration: 0.2)
            }
        }
    }
}

// MARK: - What is in it

/// Every row of a list, whatever it is for.
enum ListSize {
    static let row: CGFloat = 50, between: CGFloat = 6
    /// Before the icon, and behind it.
    static let lead: CGFloat = 12, icon: CGFloat = 13
}

/// What scrolls goes out softly where there is more of it. At its beginning and its end nothing is covered.
struct SoftEnds: ViewModifier {
    let axis: Axis
    let most: CGFloat
    @State private var ends = Ends()
    @Environment(\.layoutDirection) private var direction

    private struct Ends: Equatable { var first: CGFloat = 0, last: CGFloat = 0 }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Ends.self) { [axis, most] scroll in
                let isUpright = axis == .vertical, shown = scroll.visibleRect, all = scroll.contentSize
                let before = isUpright ? shown.minY : shown.minX, after = isUpright ? all.height - shown.maxY : all.width - shown.maxX
                return Ends(first: min(most, max(0, before)), last: min(most, max(0, after)))
            } action: { _, new in ends = new }
            .mask {
                // (iOS counts from where the reading starts, a gradient from the left.)
                let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0)), isMirrored = axis == .horizontal && direction == .rightToLeft
                layout {
                    fade([.clear, .black], isMirrored ? ends.last : ends.first)
                    Rectangle()
                    fade([.black, .clear], isMirrored ? ends.first : ends.last)
                }
                .environment(\.layoutDirection, .leftToRight)
            }
    }

    private func fade(_ colors: [Color], _ long: CGFloat) -> some View {
        LinearGradient(colors: colors, startPoint: axis == .vertical ? .top : .leading, endPoint: axis == .vertical ? .bottom : .trailing)
            .frame(width: axis == .vertical ? nil : long, height: axis == .vertical ? long : nil)
    }
}

private struct ListHeading<Trailing: View>: View {
    let text: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 0) {
            PenHeading(text: text)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.leading, 8)
        .frame(minHeight: 44)
    }
}

/// While the tabs are sorted it says so, in the same place.
private struct TodayHeading: View {
    let space: UUID
    /// None of this phone, when only another device has something open.
    let hasTabs: Bool
    @Environment(BrowserModel.self) private var model
    var body: some View {
        let isSorting = model.sorting == space
        ListHeading(text: isSorting ? "Sorting" : "Today") {
            if isSorting {
                InkTrail().frame(width: 46, height: 14).accessibilityHidden(true).transition(.opacity)
                Button("Stop") { model.stopSorting() }.buttonStyle(.word).font(.footnote).accessibilityLabel("Stop Sorting")
            } else if hasTabs {
                Button { model.clearToday() } label: { PenMark(.broom, side: 19).opacity(0.75).frame(width: 42, height: 42) }.buttonStyle(.press).accessibilityLabel("Clear Today")
            }
        }
        .animation(.fade, value: isSorting)
        .animation(.fade, value: hasTabs)
    }
}

/// Only when there is something to do about it.
private struct SyncNote: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let sync = model.browser.sync
        if let trouble = sync.trouble, sync.isOn, trouble != .offline {
            line(trouble.words.title, "Sync Settings", .settings).transition(.opacity)
        } else if !sync.isOn, sync.stopped != nil || !model.hasNoMac && !model.sidebar.isPrivate && model.sidebar.spaces.count(where: { !model.sidebar.isPrivate(space: $0.id) }) == 1 {
            line(sync.stopped?.words ?? "Your Spaces and pinned tabs from your Mac.", "Bring Over", .join).transition(.opacity)
        }
    }

    private func line(_ text: String, _ button: String, _ sheet: BrowserModel.Sheet) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button(button) { model.sheet = sheet }.buttonStyle(.inkSmall)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

private struct PinnedList: View {
    let items: [PhoneItem]
    let space: UUID
    let start: Int
    var depth = 0
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if item.kind == .folder {
                FolderRow(item: item).padding(.leading, inset).rises(start + index).transition(Settling())
                // (Type-erased, since a folder holds folders.)
                if item.isExpanded { AnyView(PinnedList(items: model.sidebar.pinned(in: space, folder: item.id), space: space, start: start + index, depth: depth + 1)) }
            } else {
                TabRow(item: item).padding(.leading, inset).rises(start + index).modifier(Resting(id: item.id)).transition(Settling())
            }
        }
    }

    private var inset: CGFloat { CGFloat(min(depth, 4)) * 20 }
}

private struct TodayList: View {
    let items: [PhoneItem]
    let space: UUID
    let start: Int
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if item.kind == .folder {
                FolderRow(item: item).rises(start + index).transition(Settling())
                if item.isExpanded { ForEach(model.sidebar.today(in: space, folder: item.id)) { TabRow(item: $0).padding(.leading, 20).rises(start + index).modifier(Resting(id: $0.id)).transition(Settling()) } }
            } else {
                TabRow(item: item).rises(start + index).modifier(Resting(id: item.id)).transition(Settling())
            }
        }
    }
}

private struct FolderRow: View {
    let item: PhoneItem
    /// As wide as a tab's mark, at every text size.
    @ScaledMetric private var side = 28.0
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let count = count
        Button { if !stage.isHeld { model.browser.change { $0.expand(item.id, !item.isExpanded) } } } label: {
            HStack(spacing: ListSize.icon) {
                Group { if item.feed != nil { Image(systemName: "dot.radiowaves.up.forward").font(.body.weight(.bold)) } else { PenMark(.folder, side: 23) } }.frame(width: side)
                Text(item.shownTitle).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if model.browser.feeds.reading.contains(item.id) { LoopMark(side: 18).transition(.opacity) } else if item.feed?.trouble != nil {
                    Image(systemName: "exclamationmark").font(.footnote.bold()).foregroundStyle(Color.signal).frame(minWidth: 22, minHeight: 22).background(Color.card, in: .capsule).transition(.opacity)
                } else if count > 0 { Text("\(count)").font(.footnote.bold()).monospacedDigit().contentTransition(.numericText()).modifier(Count(isNew: item.feed != nil)).transition(.opacity) }
                PenMark(.next, side: 15).rotationEffect(.degrees(item.isExpanded ? 90 : 0)).softOnSpace().animation(Feel.panel.moving(isCalm), value: item.isExpanded)
            }
            .motion(value: "\(model.browser.feeds.reading.contains(item.id))\(item.feed?.trouble ?? "")\(count)")
            .padding(.leading, ListSize.lead)
            .padding(.trailing, 12)
            .frame(minHeight: ListSize.row)
        }
        .buttonStyle(.pressRow)
        .accessibilityLabel(item.shownTitle)
        .carried(item)
        .accessibilityValue([item.isExpanded ? "Open" : "Closed", count == 0 ? nil : item.feed == nil ? "\(count) tabs" : "\(count) new", item.feed?.trouble].compactMap { $0 }.joined(separator: ", "))
        .contextMenu {
            if let feed = item.feed {
                Section(feed.trouble ?? feed.readAt.map { "Read \($0.formatted(.relative(presentation: .named)))" } ?? "Not read yet") {
                    Button("Read Again", systemImage: "arrow.clockwise") { Task { await model.browser.feeds.read(item.id) } }
                    Button("Mark All as Read", systemImage: "checkmark") { model.browser.feeds.markAllRead(item.id) }.disabled(model.sidebar.newCount(in: item.id) == 0)
                }
            }
            if model.sidebar.canHoldFolder(item) { Button("New Folder Inside", systemImage: "folder.badge.plus") { model.newFolder(inside: item.id) } }
            Button("Rename", systemImage: "pencil") { model.rename(item) }
            if item.feed == nil, !model.sidebar.isPrivate(item) { ShareMenu { $0.share(folder: item.id) } }
            if item.section == .today {
                Button("Ungroup", systemImage: "folder.badge.minus") { model.browser.change { $0.delete(item.id) } }
                Button("Close Folder and Tabs", systemImage: "xmark") { model.closeFolder(item.id) }
            } else {
                Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleting = item }
            }
        }
        .menuOrder(.priority)
    }

    /// Of a feed: what is new. Of a closed folder in Today: what is in it, since those tabs are open.
    private var count: Int {
        if item.feed != nil { return model.sidebar.newCount(in: item.id) }
        return item.section == .today && !item.isExpanded ? item.space.map { model.sidebar.today(in: $0, folder: item.id).count } ?? 0 : 0
    }
}

/// What is new is red, and red needs paper behind it: a Space can have any color.
private struct Count: ViewModifier {
    let isNew: Bool
    func body(content: Content) -> some View {
        if isNew { content.foregroundStyle(Color.signal).padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22).background(Color.card, in: .capsule) } else { content.softOnSpace() }
    }
}

private struct TabRow: View {
    let item: PhoneItem
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.rowShown) private var shown
    @Environment(\.rowBeside) private var beside

    var body: some View {
        let isShown = shown == item.id, isBeside = beside == item.id, name = model.name(of: item)
        HStack(spacing: 0) {
            Button { if !stage.isHeld { model.show(item.id) } } label: {
                HStack(spacing: ListSize.icon) {
                    SiteMark(url: model.address(of: item), title: name, paper: isShown || isBeside ? .line : .card, isTab: !model.sidebar.isPrivate(item))
                    Text(name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if item.entry?.isNew == true { Circle().fill(Color.signal).frame(width: 7, height: 7).padding(3).background(Color.card, in: .circle).padding(.trailing, 11).transition(.scale.combined(with: .opacity)) }
                }
                .padding(.leading, ListSize.lead)
                .frame(minHeight: ListSize.row)
            }
            .buttonStyle(.pressRow)
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .accessibilityValue(item.entry?.isNew == true ? "New" : "")
            if item.isAway { small(.reload, "Back to its pinned page") { model.goHome(item.id) } }
            // A pinned tab has one only while its page is open: closing it puts it back to its own address.
            if item.section == .today || model.pages[item.id] != nil {
                small(.close, "Close \(name)") { model.close(item.id) }
            }
        }
        .motion(value: [item.entry?.isNew == true, item.isAway, model.pages[item.id] != nil])
        .anchorPreference(key: ShownRow.self, value: .bounds) { isShown ? $0 : nil }
        // The page beside the one the person is in.
        .background { if isBeside { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.card.opacity(0.55)).overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.line, lineWidth: Ink.line) }.transition(.opacity) } }
        .accessibilityHint(isBeside ? "On screen beside it" : "")
        .carried(item)
        .contextMenu { TabActions(item: item) }
        // (Above the row, too: a finger that only wants to carry it up slides over what is nearest, and that isn't to be "Close Tab".)
        .menuOrder(.priority)
    }

    private func small(_ icon: PenIcon, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button { if !stage.isHeld { action() } } label: { PenMark(icon, side: 16).opacity(0.65).frame(width: 42, height: ListSize.row) }.buttonStyle(.press).accessibilityLabel(name).transition(.scale(scale: 0.4).combined(with: .opacity))
    }
}

/// What can be done with a tab, wherever it is pressed.
struct TabActions: View {
    let item: PhoneItem
    var copies = true
    /// It was pressed in something that goes with it.
    var done: () -> Void = {}
    @Environment(BrowserModel.self) private var model

    var body: some View {
        if item.isAway { Button("Back to Its Pinned Page", systemImage: "arrow.uturn.backward") { done(); model.goHome(item.id) } }
        let isPrivate = model.sidebar.isPrivate(item)
        if model.canPair, model.base != nil, !model.bases.contains(item.id) { Button("Open Beside", systemImage: "rectangle.split.2x1") { done(); model.showBeside(item.id, onLeft: false) } }
        if item.address != nil {
            Button("Duplicate Tab", systemImage: "plus.square.on.square") { done(); model.duplicate(item.id) }
            // (The menu of the page on screen has it already.)
            if copies { Button("Copy Address", systemImage: "link") { model.copyAddress(item.address) } }
        }
        if item.section != .pinned, !isPrivate { Button("Pin", systemImage: "pin") { done(); model.browser.change { $0.pin(item.id) } }.disabled(item.url == nil) }
        if item.section != .favorite, !isPrivate { Button("Add to Favorites", systemImage: "star") { done(); model.browser.change { $0.favorite(item.id) } }.disabled(item.url == nil) }
        if item.section != .today { Button(item.section == .pinned ? "Unpin" : "Remove from Favorites", systemImage: "pin.slash") { done(); model.unpin(item.id) } }
        if item.section != .favorite {
            Menu("Move to Folder", systemImage: "folder") {
                if item.parent != nil { Button("No Folder") { done(); model.browser.change { $0.move(item.id, to: nil) } } }
                ForEach(model.sidebar.folders(for: item)) { folder in Button(folder.shownTitle) { done(); model.browser.change { $0.move(item.id, to: folder.id) } } }
                Button("New Folder", systemImage: "folder.badge.plus") { done(); model.moveToNewFolder(item.id) }
            }
        }
        let others = model.sidebar.otherSpaces(for: item)
        if !others.isEmpty { Menu("Move to Space", systemImage: "square.on.square") { ForEach(others) { space in Button(space.name) { done(); model.move(item.id, toSpace: space.id) } } } }
        Button("Rename", systemImage: "pencil") { done(); model.rename(item) }
        if item.section == .today { Button("Close Tab", systemImage: "xmark") { done(); model.close(item.id) } } else if item.entry != nil {
            // Only on this phone, and still on the site.
            Button("Take Out of the Folder", systemImage: "minus.circle") { done(); model.delete(item.id) }
        } else {
            Button("Delete", systemImage: "trash", role: .destructive) { done(); model.deleting = item }
        }
    }
}
