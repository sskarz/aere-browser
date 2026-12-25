//
//  FirstRunPage.swift
//  Aere for iPhone, both apps
//
//  (First run, 2026-12-24) One page of a first run: the drawing, a line of words, and at most two buttons where a thumb is
//  (docs/features/iphone-first-run.md). The same view stays from the first page to the last, so everything on it moves on instead of
//  coming anew.
//

import Foundation
import SwiftUI
import UIKit

struct FirstRunText: Equatable {
    var title: String
    var detail = ""
    var checks: [String] = []
    /// What the film shows, one after the other. The one it shows right now is lit.
    var steps: [String] = []
    /// What it waits for, where a button would be.
    var wait: String?
    /// Nil: there is nothing to do but wait.
    var button: String?
    var other: String?
    /// What the drawing shows, in words.
    var picture: String
    /// The app's own name, large.
    var isName = false
}

/// What such a page shows.
struct FirstRunContent: Equatable {
    var scene: FirstRunScene
    var text: FirstRunText
    /// Another one is another page: its words are written anew. The same one only changes them.
    var page: String
}

/// `below`: under the words, such as the six digits. `instead`: in place of the drawing, the camera.
struct FirstRunPage<Below: View, Instead: View>: View {
    /// Nil: the run is over, and the last page stays as it is while it goes.
    let content: FirstRunContent?
    var isBusy = false
    /// The second button works, also while the first one is busy.
    var canLeave = true
    var hidesDrawing = false
    /// `below` has to be read before the button is pressed: it stands with that one, and only the words above it scroll.
    var belowStays = false
    let press: () -> Void
    let pressOther: () -> Void
    @ViewBuilder var below: Below
    @ViewBuilder var instead: Instead

    @State private var last: FirstRunContent?
    /// The mark is drawn: its name and the button come.
    @State private var isOpen = false
    @State private var filmStart = Date.now
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.duoCamera) private var camera
    @Environment(\.clockStrip) private var strip
    /// In a sheet. That has iOS's strip, and starts right below its edge.
    @Environment(\.isPresented) private var isPresented
    /// Also while it goes.
    @State private var wasSheet = false
    /// The page whose title has it: the next page's title is another one.
    @AccessibilityFocusState private var titleInFocus: String?
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 36.0

    private var shown: FirstRunContent { content ?? last ?? FirstRunContent(scene: FirstRunScene(), text: FirstRunText(title: "", picture: ""), page: "") }
    /// A closed iPhone Duo without iOS's strip.
    private var isBesideCamera: Bool { strip == nil && camera?.isLeading == false }
    private var text: FirstRunText { shown.text }
    private var page: String { shown.page }

    var body: some View {
        GeometryReader { space in
            let isWide = space.size.width >= 600 && space.size.width > space.size.height * 1.15
            Group {
                if isWide { wide(space.size) } else if size.isAccessibilitySize { long(space.size) } else { tall(space.size) }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        // A closed iPhone Duo is low, and beside its camera is room for the drawing. (With iOS's strip the page starts at the top anyway.)
        .padding(.top, isBesideCamera && !isPresented && !wasSheet ? -44 : 0)
        .onAppear { wasSheet = isPresented }
        .background { DottedPaper().ignoresSafeArea() }
        .animation(isCalm ? .easeInOut(duration: 0.2) : .easeOut(duration: 0.45), value: page)
        .animation(.easeInOut(duration: 0.25), value: text)
        // Each page is read from its title on.
        .onChange(of: page) { titleInFocus = page }
        .onChange(of: content, initial: true) { if let content { last = content } }
        // It begins once the Mac is as large as it gets.
        .onChange(of: shown.scene.film, initial: true) { filmStart = .now.addingTimeInterval(0.7) }
        .task {
            if !isCalm, text.isName { try? await Task.sleep(for: .seconds(AereMark.opening)) }
            withAnimation(.easeOut(duration: 0.45)) { isOpen = true }
        }
        .allowsHitTesting(content != nil)
    }

    // MARK: Layouts

    private func tall(_ space: CGSize) -> some View {
        VStack(spacing: 0) {
            drawing.padding(.top, 8).padding(.horizontal, 15)
            // The same height on each page: the drawing doesn't jump.
            // (On a closed iPhone Duo that is what three steps, or two rows of sites, need: the drawing gets the rest. It has no room for a name on two lines. What stands instead of the drawing leaves more for what is below the words.)
            asHighAsNeeded(alignment: .top, nameWidth: space.height < 700 ? min(space.width, 560) - 52 : nil).frame(height: (isBesideCamera ? 254 : min(space.height * 0.32, 236)) + (hidesDrawing ? 28 : 0), alignment: .top)
            buttons(keepsRoom: true).padding(.bottom, 8)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: 560)
    }

    /// Very large letters: the page scrolls, and the buttons stay.
    private func long(_ space: CGSize) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                drawing.frame(height: hidesDrawing ? space.height * 0.4 : min(220, space.height * 0.28))
                words()
            }
            .padding(.horizontal, 11)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: true)
        .scrollIndicatorsFlash(trigger: page)
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons(keepsRoom: false).padding(.horizontal, 11).padding(.vertical, 8).background(Color.paper.ignoresSafeArea()) }
        .frame(maxWidth: 700)
    }

    /// Each side of an open iPhone Duo has its own half, and nothing stands in the bend.
    private func wide(_ space: CGSize) -> some View {
        HStack(spacing: 0) {
            drawing.padding(min(34, space.height * 0.06)).frame(width: space.width / 2)
            VStack(spacing: space.height < 500 ? 12 : 24) {
                asHighAsNeeded(alignment: .leading)
                buttons(keepsRoom: false)
            }
            .frame(maxWidth: 380, alignment: .leading)
            .padding(.leading, space.height < 500 ? 12 : 30)
            .padding(.trailing, 20)
            .frame(width: space.width / 2, height: space.height, alignment: .leading)
        }
    }

    private func asHighAsNeeded(alignment: Alignment, nameWidth: CGFloat? = nil) -> some View {
        ViewThatFits(in: .vertical) {
            words(nameWidth)
            ScrollView { words(nameWidth) }.scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true).scrollIndicatorsFlash(trigger: page)
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    // MARK: Parts

    private var drawing: some View {
        ZStack {
            FirstRunDrawing(scene: shown.scene, words: text.picture, page: page, filmStart: filmStart).opacity(hidesDrawing ? 0 : 1).accessibilityHidden(hidesDrawing)
            if hidesDrawing { instead.transition(isCalm ? .opacity : .opacity.combined(with: .scale(scale: 0.92))) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `nameWidth`: the app's name is no wider, on one line.
    private func words(_ nameWidth: CGFloat? = nil) -> some View {
        // On top of each other while one goes and the next is written.
        ZStack(alignment: .top) {
            if isOpen { VStack(alignment: text.isName ? .center : .leading, spacing: 11) {
                title(nameWidth)
                Group {
                    if !text.detail.isEmpty { Text(text.detail).soft().fontWeight(.medium).contentTransition(.opacity) }
                    if !text.checks.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(text.checks, id: \.self) { check in
                                HStack(alignment: .firstTextBaseline, spacing: 11) {
                                    // A dot: a tick would say that it is done already.
                                    Text("\u{2022}").fontWeight(.black).foregroundStyle(Color.signal).accessibilityHidden(true)
                                    Text(check).fontWeight(.semibold)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    if !text.steps.isEmpty, let film = shown.scene.film { FilmSteps(reel: film, start: filmStart, steps: text.steps).padding(.top, 4) }
                    if !belowStays { below.padding(.top, 6) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(text.isName ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: text.isName ? .center : .leading)
            .id(page)
            .transition(.asymmetric(insertion: isCalm ? .opacity : AnyTransition(Written()), removal: .opacity.animation(.easeOut(duration: 0.12)))) }
        }
        .padding(.horizontal, 15)
    }

    private func title(_ nameWidth: CGFloat?) -> some View {
        // (Its letters are about half as wide as they are high, and the cursor stands behind them.)
        let height = text.isName ? min(66, titleSize * 1.8, nameWidth.map { max(1, $0) / (Double(text.title.count) * 0.53) } ?? .infinity) : min(titleSize, 58)
        let cursor = Self.cursor(height)
        // While the phone waits the cursor blinks, also with less motion: nothing moves, and the page isn't stuck.
        return TimelineView(.animation(minimumInterval: 0.25, paused: !shown.scene.isWaiting)) { time in
            let isLit = !shown.scene.isWaiting || Int(time.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            Text("\(text.title)\u{2060}\(Text(cursor).foregroundStyle(isLit ? Color.signal : .clear).baselineOffset(-height * 0.12))")
                .font(.system(size: height, weight: .bold, design: .serif).italic())
                .lineSpacing(-height * 0.08)
                .minimumScaleFactor(0.6)
                .lineLimit(size.isAccessibilitySize ? 6 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .accessibilityLabel(text.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleInFocus, equals: page)
        }
    }

    /// The red one of Aere's mark, after the last word: it never stands alone on a line.
    private static func cursor(_ height: CGFloat) -> Image {
        let size = CGSize(width: height * 0.24, height: height * 0.84)
        let picture = UIGraphicsImageRenderer(size: size).image { _ in UIBezierPath(rect: CGRect(x: height * 0.13, y: 0, width: height * 0.095, height: size.height)).fill() }
        return Image(uiImage: picture.withRenderingMode(.alwaysTemplate))
    }

    /// `keepsRoom`: a button stands at the same place on each page.
    private func buttons(keepsRoom: Bool) -> some View {
        VStack(spacing: 2) {
            if belowStays { below.fixedSize(horizontal: false, vertical: true).padding(.vertical, 10).transition(.opacity) }
            if let wait = text.wait { WorkingLine(text: wait).font(.system(.body, design: .rounded, weight: .bold)).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 54).transition(.opacity) }
            if let button = text.button { Button(action: press) { Text(button).contentTransition(.opacity).frame(minHeight: 26) }.buttonStyle(.inkPrimary).disabled(isBusy).transition(.opacity) }
            if let other = text.other { Button(action: pressOther) { Text(other).foregroundStyle(Color.inkSoft).multilineTextAlignment(.center).contentTransition(.opacity).frame(maxWidth: .infinity, minHeight: 50) }.buttonStyle(.word).disabled(!canLeave).transition(.opacity) }
        }
        // Larger ones would leave no room for the words, or be cut themselves.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .opacity(isOpen ? 1 : 0)
        .frame(minHeight: keepsRoom ? 108 : 0, alignment: text.button == nil && text.wait == nil ? .bottom : .top)
        .padding(.horizontal, 15)
    }
}

extension FirstRunPage where Instead == EmptyView {
    init(_ content: FirstRunContent?, isBusy: Bool = false, canLeave: Bool = true, press: @escaping () -> Void, pressOther: @escaping () -> Void) where Below == EmptyView {
        self.init(content: content, isBusy: isBusy, canLeave: canLeave, press: press, pressOther: pressOther) { EmptyView() } instead: { EmptyView() }
    }
}

/// Its number is filled while the film shows it, and has the pen's color once it was shown.
private struct FilmSteps: View {
    let reel: FilmReel
    let start: Date
    let steps: [String]

    var body: some View {
        TimelineView(.periodic(from: start, by: 0.1)) { now in
            let at = reel.step(at: reel.time(since: start, at: now.date))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 12) {
                        Text("\(index + 1)").font(.system(.subheadline, design: .rounded, weight: .heavy)).foregroundStyle(index == at ? Color.card : .ink).frame(minWidth: 28, minHeight: 28)
                            .background { Circle().fill(index == at ? Color.ink : index < at ? .pictureBlue : .clear).stroke(index > at ? Color.line : .clear, lineWidth: 2) }
                            .scaleEffect(index == at ? 1.08 : 1)
                        Text(step).font(.system(.body, design: .rounded, weight: .bold)).foregroundStyle(index == at ? Color.ink : .inkSoft)
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
            }
            .animation(.easeOut(duration: 0.25), value: at)
        }
    }
}

/// From the left, as a hand writes.
private struct Written: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .mask(alignment: .leading) {
                GeometryReader { space in Rectangle().frame(width: phase == .willAppear ? 0 : space.size.width + 40, height: space.size.height + 40).offset(x: -20, y: -20) }
            }
            .opacity(phase == .didDisappear ? 0 : 1)
    }
}

/// Aere's paper with its dots, as on the Mac's first pages.
struct DottedPaper: View {
    var body: some View {
        Canvas { canvas, size in
            var dots = Path()
            for x in stride(from: 10, to: size.width, by: 20) {
                for y in stride(from: 10, to: size.height, by: 20) { dots.addEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)) }
            }
            canvas.fill(dots, with: .color(.paperDot))
        }
        .background(Color.paper)
        .accessibilityHidden(true)
    }
}
