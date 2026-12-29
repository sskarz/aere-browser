//
//  PageScreen.swift
//  Aere Browser (iPhone)
//
//  A web page on the whole screen: behind the clock, behind the bar, from edge to edge. While the person reads down, only
//  the site's name is left of the bar (`PhoneReading`).
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit
import WebKit

/// Only the page: where it is and how large, and the bar over it, are the stage's (`BrowserStageView`).
struct PageScreen: View {
    let layout: StageLayout
    /// The camera's, on a closed iPhone Duo.
    let corner: ClockCorner?
    let page: TabPage?
    @Environment(BrowserModel.self) private var model
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        let room = PageRoom(layout, corner: corner)
        ZStack {
            if let page { OpenPage(page: page, room: room).id(page.id).transition(.opacity) } else { StartPage(top: room.safe.top, hasField: model.isOnTabs).transition(.opacity) }
        }
        // Another tab fades over the one before.
        .animation(.easeOut(duration: 0.15), value: page?.id)
        // What the app itself writes there is as light or dark as the phone, whatever the Space is.
        .environment(\.colorScheme, phone)
    }
}

/// The page that lies over a pinned tab. It is as large as the whole one and only stands lower, so nothing in it moves when it becomes a tab.
struct FoldScreen: View {
    let layout: StageLayout
    let corner: ClockCorner?
    let page: TabPage
    /// How far down it stands. 0: it is as the tab will be.
    let top: CGFloat
    @Environment(\.phoneScheme) private var phone

    var body: some View {
        var room = PageRoom(layout, corner: top > 0 ? nil : corner)
        if top > 0 {
            room.safe.top = 0
            room.low += top
        }
        return OpenPage(page: page, room: room, isOver: true).environment(\.colorScheme, phone)
    }
}

/// What of the page is under something else: the clock, a camera, the bar. It runs on behind them, and stops scrolling clear of them.
private struct PageRoom {
    var safe: EdgeInsets
    let row: TopRow?
    /// Where the bar is, from the bottom, and how high.
    var low: CGFloat
    let bar: CGFloat

    init(_ layout: StageLayout, corner: ClockCorner?) {
        safe = EdgeInsets(top: layout.safe.top, leading: layout.side > 0 ? 0 : layout.safe.leading, bottom: 0, trailing: layout.safe.trailing)
        row = corner.map { TopRow(corner: $0, isInPane: true) }
        (low, bar) = (layout.low, layout.address)
    }

    /// `isCornerFree`: the page starts at the top of the screen, and what its header had at the camera is beside it. If it can't be, the page starts below it: that stays the same whether the clock is there or not.
    func insets(isReading: Bool, isCornerFree: Bool, isMirrored: Bool) -> UIEdgeInsets {
        UIEdgeInsets(top: row.map { isCornerFree ? 0 : $0.height } ?? safe.top, left: isMirrored ? safe.trailing : safe.leading, bottom: low + (isReading ? 36 : bar + 12), right: isMirrored ? safe.leading : safe.trailing)
    }
}

/// Nothing is open: what the pen does until somewhere is gone to. As a card over the tabs it has a field that says so, and leads there.
struct StartPage: View {
    let top: CGFloat
    let hasField: Bool
    @Environment(BrowserModel.self) private var model
    @Environment(\.searchEdge) private var edge
    /// The keyboard is up: only then it is known what there is room for.
    @State private var hasSettled = false
    @ScaledMetric(relativeTo: .largeTitle) private var line = 42.0
    @State private var drawn = 0.0
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        GeometryReader { space in
            // (Under the card that shows a move.)
            let low = top + 26 + (model.coach.move == nil ? 0 : 58), start = hasField ? max(0, min(low, space.size.height - 68)) : low, room = min(space.size.height, edge ?? .infinity) - start - 16 - (hasField ? 68 : 0)
            // What there is no room for stays away: a search with its keyboard leaves little of a small screen. The room for it comes and
            // goes bit by bit, as the card grows under a finger: nothing jumps, and nothing comes after the card.
            let hasWords = room >= line + 72, said = (line + 12) * min(1, max(0, (room - line - 48) / 24)), high = min(130, room - said), hasDrawing = high >= 40, tall = max(0, min(high, high * 4 - 120))
            VStack(spacing: 0) {
                // (Quickly gone: what little room is left would press it flat meanwhile.)
                drawing.frame(height: tall).animation(hasDrawing ? .fade : .easeOut(duration: 0.04)) { $0.opacity(hasDrawing ? 1 : 0) }
                // (Cut to the room they have by then: let go, the card is still growing while they come.)
                Color.clear.frame(height: said).overlay(alignment: .top) { words.frame(height: line).padding(.top, 12).animation(.fade) { $0.opacity(hasWords ? 1 : 0) }.accessibilityHidden(!hasWords) }.clipped()
                if hasField { field.padding(.top, min(16, tall * 0.4)).transition(.opacity) }
            }
            .padding(.horizontal, 24)
            .padding(.top, start)
            .frame(maxWidth: .infinity, alignment: .top)
            .opacity(hasSettled ? 1 : 0)
            .animation(.fade, value: hasSettled)
        }
        .animation(.fade, value: hasField)
        .animation(Feel.panel.moving(isCalm), value: model.coach.move == nil)
        .background { DottedPaper() }
        .task {
            if edge != nil { try? await Task.sleep(for: .milliseconds(400)) }
            hasSettled = true
            withAnimation(isCalm ? nil : .easeInOut(duration: 1.1)) { drawn = 1 }
        }
    }

    private var drawing: some View {
        PenDrawing(data: "M14 96C46 20 92 24 84 74C76 124 30 118 52 66C74 14 142 12 150 66C158 120 104 122 118 70C132 18 206 14 214 66C222 118 170 122 184 74C198 26 262 26 306 60", box: CGSize(width: 320, height: 150))
            .trim(from: 0, to: drawn).stroke(Color.ink, style: .init(lineWidth: 4.5, lineCap: .round, lineJoin: .round)).frame(maxWidth: 280).accessibilityHidden(true)
    }

    private var words: some View {
        Text(model.sidebar.isPrivate ? "Nothing here is kept." : "Where to first?").font(.display).fontDesign(.serif).lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
    }

    /// (The card it is on is the button.)
    private var field: some View {
        HStack(spacing: 11) {
            PenMark(.search).foregroundStyle(Color.ink)
            Text("Search or address").font(.title3.weight(.semibold)).soft().lineLimit(1).minimumScaleFactor(0.3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 420)
        .frame(height: 52)
        .onInk(corner: 15, shadow: 0)
        .accessibilityHidden(true)
    }
}

private struct OpenPage: View {
    let page: TabPage
    let room: PageRoom
    /// It lies over a pinned tab.
    var isOver = false
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.layoutDirection) private var direction

    /// Nil: there is no clock over the page, or beside it.
    private func corner(isMirrored: Bool) -> PageCorner? {
        guard let row = room.row else { return room.safe.top > 0 ? PageCorner(width: 0, height: room.safe.top, isLeft: false, isRow: true) : nil }
        return row.taken > 0 ? PageCorner(width: row.taken, height: row.height, isLeft: row.isLeading != isMirrored) : nil
    }

    /// Of two pages the person is in this one now. (On the site itself the page notices that.)
    private var touch: some Gesture { TapGesture().onEnded { model.touched(page) } }

    var body: some View {
        let isMirrored = direction == .rightToLeft
        // What the questions take more than the bar: the end of the page isn't to stay behind them.
        let card = page.asking != nil ? max(0, stage.askHeight - room.bar) : page.marking != nil ? max(0, stage.markHeight - room.bar) : 0
        let insets = { room.insets(isReading: $0, isCornerFree: page.isCornerFree, isMirrored: isMirrored) }
        WebHolder(page: page, isIts: isOver == (model.folds[page.id] != nil), hasTabsBeside: model.isWide, insets: insets(page.isReading), least: insets(true), most: insets(false),
                  card: card, corner: corner(isMirrored: isMirrored))
            .background(page.ground.color)
            .opacity(page.problem == nil ? 1 : 0)
            .accessibilityHidden(page.problem != nil || page.reader != nil)
            .overlay {
                if page.problem == nil, let reader = page.reader {
                    ReaderScreen(page: page, content: reader, clear: EdgeInsets(top: max(room.safe.top, room.row?.height ?? 0), leading: room.safe.leading, bottom: room.low + room.bar + card, trailing: room.safe.trailing)).simultaneousGesture(touch).transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.24), value: page.reader == nil)
            .overlay { if let problem = page.problem { ProblemView(problem: problem, pull: page.pulling, top: room.safe.top, again: { page.reload() }, back: model.canGoBack(page) ? {
                model.touched(page)
                model.back()
            } : nil).simultaneousGesture(touch).transition(.opacity) } }
            .animation(.fade, value: page.problem == nil)
            .overlay(alignment: .top) {
                if page.problem == nil, room.safe.top > 0, room.row == nil { TopFade(color: page.clockGround(inCorner: false).color, height: room.safe.top) }
            }
            .overlay { PullTop(page: page, isIts: isOver == (model.folds[page.id] != nil), clock: room.row == nil ? room.safe.top : 0, look: model.sidebar.space.look).allowsHitTesting(false).accessibilityHidden(true) }
            .modifier(PageTranslation.Download(translation: page.translation))
            .modifier(Questions(page: page))
            .task(id: page.marking?.id) {
                // (Once the card is as high as it gets.)
                guard page.marking != nil, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
                page.keepMarkInSight(over: room.low + stage.markHeight)
            }
    }
}

/// Behind the clock: the page's color, strongest at the edge.
private struct TopFade: View {
    let color: Color
    let height: CGFloat
    var body: some View {
        LinearGradient(colors: [color.opacity(0.55), color.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: height + 6).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// WebKit's view. The model keeps it, this only shows it.
private struct WebHolder: UIViewRepresentable {
    let page: TabPage
    /// What lies over a pinned tab gets another holder when it becomes a tab. The old one, on its way out, mustn't take the page back.
    let isIts: Bool
    /// The tabs come beside it and go.
    let hasTabsBeside: Bool
    let insets: UIEdgeInsets
    let least: UIEdgeInsets
    let most: UIEdgeInsets
    let card: CGFloat
    let corner: PageCorner?

    func makeUIView(context: Context) -> WebRoom { WebRoom() }

    func updateUIView(_ room: WebRoom, context: Context) {
        let web = page.web
        guard isIts else { return }
        if web.superview !== room {
            room.subviews.forEach { $0.removeFromSuperview() }
            room.isNew = true
            room.addSubview(web)
        }
        let isCalm = context.environment.accessibilityReduceMotion
        room.arrange = { [page, hasTabsBeside, insets, least, most, card, corner] room in
            guard page.web.superview === room else { return }
            // Only for the tabs' coming and going. (Folded, iOS has its own way from one to the other. And under what says that a page can't be
            // shown, it gets a new width for every frame: a picture of one of them would be blown up.)
            let keeps = hasTabsBeside && page.problem == nil, turn = keeps ? room.keepPicture(of: page.web, isCalm: isCalm) : nil
            if !keeps { room.forgetPicture() }
            page.web.frame = room.bounds
            page.keepClear(room.withoutFreeEnd(insets), least: room.withoutFreeEnd(least), most: room.withoutFreeEnd(most), card: card)
            page.makeRoom(for: corner)
            if let turn { page.whenLaidOut { [weak room] in room?.showPage(turn, isCalm: isCalm) } }
        }
        room.setNeedsLayout()
    }
}

/// Only once it has its size: WebKit ends the app when more is kept clear than there is.
private final class WebRoom: UIView {
    var arrange: (WebRoom) -> Void = { _ in }
    private var turning: NSKeyValueObservation?
    /// The page as it was, over the page that WebKit still lays out for another width. `cover` has all of the room: scaled down, the picture ends above its bottom.
    private var cover: UIView?
    private var picture: UIView?
    /// The color of its lower corner, down to the bottom. (Its whole last line would draw stripes there, wherever that goes through text.)
    private var foot: UIView?
    private var pictured = CGSize.zero
    private var turn = 0
    private var began = Date.distantPast
    private var isGrowing = false
    /// The page wasn't on screen here yet.
    var isNew = true

    /// The tabs come beside the page, or go: WebKit takes its time for the new width. Until then what was there is as wide as the page will be
    /// (`AsWideAs` makes both as wide as the card is at the moment), and then goes over into it. Nil: nothing to wait for.
    func keepPicture(of web: WKWebView, isCalm: Bool) -> Int? {
        let old = web.frame.size, new = bounds.size, wasNew = isNew
        if new.width > 0 { isNew = false }
        guard old != new else { return nil }
        // (Folded or turned, iOS has its own way from one to the other.)
        guard !wasNew, window != nil, new.width > 0, old.width > 0, abs(old.height - new.height) < 1, let picture = picture ?? web.snapshotView(afterScreenUpdates: false) else {
            forgetPicture()
            return nil
        }
        turn += 1
        began = Date()
        isGrowing = new.width > old.width
        UIView.performWithoutAnimation {
            if self.picture == nil {
                let cover = UIView()
                cover.backgroundColor = web.underPageBackgroundColor
                cover.isUserInteractionEnabled = false
                cover.accessibilityElementsHidden = true
                let foot = web.resizableSnapshotView(from: CGRect(x: 0, y: old.height - 2, width: 2, height: 2), afterScreenUpdates: false, withCapInsets: .zero)
                if let foot { cover.addSubview(foot) }
                cover.addSubview(picture)
                (self.cover, self.picture, self.foot, pictured) = (cover, picture, foot, old)
            }
            // (Back again halfway: it is that page once more, in its own size.)
            // (With less motion it stays as it is, unless that left a part of the card empty.)
            let scale = isCalm && new.width < pictured.width ? 1 : new.width / pictured.width
            cover?.layer.removeAllAnimations()
            cover?.alpha = 1
            cover?.frame = bounds
            picture.frame = CGRect(x: 0, y: 0, width: pictured.width * scale, height: pictured.height * scale)
            foot?.frame = CGRect(x: 0, y: picture.frame.maxY - 1, width: picture.frame.width, height: max(0, bounds.height - picture.frame.maxY + 1))
            if let cover { addSubview(cover) }
        }
        return turn
    }

    /// WebKit has drawn it, or takes too long.
    func showPage(_ asked: Int, isCalm: Bool) {
        guard asked == turn, let cover, cover.layer.animationKeys()?.isEmpty != false else { return }
        // While the card grows, the new page isn't as high as the card before the end.
        let wait = isCalm ? 0 : max(0, (isGrowing ? 0.16 : 0.04) + began.timeIntervalSinceNow)
        UIView.animate(withDuration: 0.14, delay: wait, options: [.curveEaseInOut, .allowUserInteraction]) { cover.alpha = 0 } completion: { [weak self] _ in
            if let self, asked == turn { forgetPicture() }
        }
    }

    func forgetPicture() {
        turn += 1
        cover?.removeFromSuperview()
        (cover, picture, foot) = (nil, nil, nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        arrange(self)
    }

    /// Turned from one side to the other, nothing changes its size, but the camera is at the other end.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        turning = window?.windowScene?.observe(\.effectiveGeometry) { [weak self] _, _ in MainActor.assumeIsolated { self?.setNeedsLayout() } }
    }

    /// On its side an iPhone keeps both ends free, though only one has the camera. The page takes the other one.
    func withoutFreeEnd(_ insets: UIEdgeInsets) -> UIEdgeInsets {
        var insets = insets
        switch window?.windowScene?.effectiveGeometry.interfaceOrientation {
        // (Named after the side the Home button was on: the camera is at the left.)
        case .landscapeRight: insets.right = 0
        case .landscapeLeft: insets.left = 0
        default: break
        }
        return insets
    }
}

private struct ProblemView: View {
    let problem: PhonePageRules.Problem
    let pull: PagePull
    let top: CGFloat
    let again: () -> Void
    let back: (() -> Void)?
    @State private var id = UUID()
    @State private var isHeld = false
    @State private var place = Place(rubber: 0, height: 0)

    private struct Place: Equatable {
        /// How far it is pulled below its beginning.
        let rubber: CGFloat
        let height: CGFloat
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(problem.title).font(.headline2).fontDesign(.serif).accessibilityAddTraits(.isHeader)
                Text(problem.detail).soft()
                HStack(spacing: 10) {
                    if problem.canRetry { Button("Try Again", action: again).buttonStyle(.inkSmallPrimary) }
                    if let back {
                        if problem.canRetry { Button("Go Back", action: back).buttonStyle(.word).padding(.horizontal, 6) }
                        else { Button("Go Back", action: back).buttonStyle(.inkSmallPrimary) }
                    }
                }
            }
            .padding(24)
            .padding(.top, 40 + top)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: pull.shift)
        }
        // Pulled down it tries again, as a page does.
        .onScrollPhaseChange { _, phase in
            guard problem.canRetry, isHeld != (phase == .interacting) else { return }
            isHeld.toggle()
            pull.problemHeld(isHeld, rubber: place.rubber, height: place.height)
        }
        .onScrollGeometryChange(for: Place.self) { Place(rubber: -$0.contentOffset.y - $0.contentInsets.top, height: $0.containerSize.height) } action: { _, new in
            place = new
            pull.problemMoved(new.rubber, height: new.height, isHeld: isHeld, in: id)
        }
        .onAppear { pull.problemMoved(place.rubber, height: place.height, isHeld: false, in: id) }
        .onDisappear { pull.problemGone(id, isHeld: isHeld) }
        .background(Color.paper)
    }
}

/// "example.com asks", "Open Mail?"
private struct Questions: ViewModifier {
    let page: TabPage
    @State private var text = ""
    @State private var password = ""
    /// The one in the box: `page.question`, as soon as its suggested answer is in `text`. A field that is there earlier stays empty.
    @State private var shown: TabPage.Question?

    func body(content: Content) -> some View {
        content.background {
            Color.clear.alert(shown?.title ?? "", isPresented: Binding { shown != nil } set: { if !$0 { page.dismissed(shown?.id) } }, presenting: shown) { question in
                if question.canSilence { Button("Stop Asking") { page.silence(question.id) } }
                switch question.kind {
                case .alert: Button("OK", role: .cancel) { page.answer("", to: question.id) }
                case .confirm:
                    Button("OK") { page.answer("", to: question.id) }
                    Button("Cancel", role: .cancel) { page.answer(nil, to: question.id) }
                case .prompt:
                    TextField("", text: $text)
                    Button("OK") { page.answer(text, to: question.id) }
                    Button("Cancel", role: .cancel) { page.answer(nil, to: question.id) }
                case .leave:
                    Button("Open") { page.answer("", to: question.id) }
                    Button("Stay Here", role: .cancel) { page.answer(nil, to: question.id) }
                case .login:
                    TextField("Name", text: $text).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                    Button("Log In") { page.logIn(text, password, to: question.id) }
                    Button("Cancel", role: .cancel) { page.answer(nil, to: question.id) }
                }
            } message: { Text($0.text) }
            .inkButtons()
        }
        .onChange(of: page.question?.id, initial: true) {
            password = ""
            shown = nil
            guard let question = page.question else { return }
            if case .prompt(let given) = question.kind { text = given } else if case .login(let name) = question.kind { text = name }
            Task { if page.question?.id == question.id { shown = question } }
        }
    }
}

extension View {
    /// For what has a box on it: red letters are hard to read on its glass, so no button in a box has the destructive role (iOS keeps that one red).
    /// What a box says below its title is iOS's own grey, whatever color it is given: what matters goes into the title.
    /// Always an alert, in the middle: a confirmation dialog points at what it hangs on, which here is the whole screen.
    func inkButtons() -> some View { tint(.ink) }
}

struct NoteView: View {
    let note: BrowserModel.Note
    @Environment(BrowserModel.self) private var model
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // Very large letters need the whole width.
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 11))
        layout {
            VStack(alignment: .leading, spacing: 1) {
                Text(note.text).font(.subheadline.bold()).lineLimit(size.isAccessibilitySize ? 4 : 2)
                if let detail = note.detail { Text(detail).font(.footnote).soft() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let button = note.button {
                Button(button) { model.dismissNote(); note.action() }.font(.subheadline.bold()).foregroundStyle(Color.ink).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
        .frame(minHeight: 50)
        .onInk(corner: 16)
    }
}
