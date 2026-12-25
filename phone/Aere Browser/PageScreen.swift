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

struct PageScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.bend) private var bend
    @Environment(\.topRow) private var row
    @Environment(\.clockStrip) private var strip

    var body: some View {
        GeometryReader { space in
            let room = PageRoom(safe: space.safeAreaInsets, row: strip == nil ? row : nil, strip: strip)
            ZStack(alignment: .bottom) {
                if let page = model.page { OpenPage(page: page, room: room).id(page.id) } else if model.isWide { NothingOpen() } else { Color.clear }
                VStack(spacing: 10) {
                    if let page = model.page { TipLine(.tabs, waits: model.tipWaits(on: page)) }
                    // Over a search or the tabs, those have it.
                    if model.screen != .search, !model.isOnTabs, let note = model.note { NoteView(note: note).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    // (A bar of its own for each page: after another tab, VoiceOver was told that the address is as wide as the whole bar.)
                    if let page = model.page { PageBar(page: page).id(page.id) }
                }
                .offset(y: space.safeAreaInsets.bottom - room.belowBar)
                // The page may run across the bend of a half open phone, but nothing to press stands in it.
                .padding(.leading, bend?.maxX ?? 0)
                .motion(value: model.note)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The page moves its own fields above the keyboard; the bar stays where it is.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// What of the page is under something else: the clock, a camera, the bar. It runs on behind them, and stops scrolling clear of them.
private struct PageRoom {
    let safe: EdgeInsets
    let row: TopRow?
    let strip: HorizontalEdge?
    /// None where the strip is at the other side of the tabs.
    var stripWidth: CGFloat { strip == .leading ? safe.leading : strip == .trailing ? safe.trailing : 0 }
    var belowBar: CGFloat { Floating.belowBar(safe.bottom) }

    /// `isCornerFree`: the page starts at the top of the screen, and what its header had under the clock is beside it.
    func insets(isReading: Bool, isCornerFree: Bool, isMirrored: Bool) -> UIEdgeInsets {
        UIEdgeInsets(top: row != nil && isCornerFree ? 0 : safe.top, left: isMirrored ? safe.trailing : safe.leading, bottom: belowBar + (isReading ? PageName.height + 4 : Floating.height + 8),
                     right: isMirrored ? safe.leading : safe.trailing)
    }
}

/// Beside the tabs, where a page would be. At the top: in the middle it would stand in the bend of a half open phone.
private struct NothingOpen: View {
    @Environment(BrowserModel.self) private var model
    var body: some View {
        Button("New Tab") { model.newTab() }.buttonStyle(.inkSmall)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct OpenPage: View {
    let page: TabPage
    let room: PageRoom
    @Environment(BrowserModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    /// What is behind it.
    private var shade: TabPage.Ground? { room.row != nil && page.isCornerFree ? page.cornerGround : page.isAtTop ? page.topGround : nil }

    /// It is drawn on the page. A high sheet over it is as light or dark as the phone; the one for a file leaves the page behind the clock.
    private var clock: UIStatusBarStyle? {
        let isDark = (shade ?? page.ground).isDark
        guard page.problem == nil, model.sheet == nil, room.strip == nil || room.stripWidth > 0, isDark != (scheme == .dark) else { return nil }
        return isDark ? .lightContent : .darkContent
    }

    /// Nil: there is no clock over the page, or beside it.
    private func corner(isMirrored: Bool) -> PageCorner? {
        guard let row = room.row else { return room.safe.top > 0 ? PageCorner(width: 0, height: room.safe.top, isLeft: false, isRow: true) : nil }
        return row.taken > 0 ? PageCorner(width: row.taken, height: row.height, isLeft: row.isLeading != isMirrored) : nil
    }

    var body: some View {
        let isMirrored = direction == .rightToLeft
        let insets = { room.insets(isReading: $0, isCornerFree: page.isCornerFree, isMirrored: isMirrored) }
        WebHolder(page: page, insets: insets(page.isReading), least: insets(true), most: insets(false),
                  corner: corner(isMirrored: isMirrored), hasStrip: room.strip != nil)
            .background(page.ground.color)
            .opacity(page.problem == nil ? 1 : 0)
            .accessibilityHidden(page.problem != nil)
            .ignoresSafeArea()
            .overlay { if let problem = page.problem { ProblemView(problem: problem, again: { page.reload() }, back: model.canGoBack ? { model.back() } : nil) } }
            .overlay(alignment: .top) {
                if page.problem == nil, room.strip == nil, room.row == nil || !page.isCornerFree { ClockFade(color: (shade ?? page.ground).color, strength: 0.55) }
            }
            .overlay {
                if page.problem == nil, let row = room.row, row.taken > 0, page.isCornerFree { CornerFade(row: row, depth: page.cornerDepth, color: (shade ?? page.ground).color, strength: shade == nil ? 0.55 : 0.85) }
            }
            .overlay {
                if page.problem == nil, let strip = room.strip { StripPaper(color: page.ground.color, edge: strip, width: room.stripWidth) }
            }
            .background { ClockInk(style: clock).accessibilityHidden(true) }
            .modifier(Questions(page: page))
    }
}

/// Behind the clock where it has a strip of its own beside the page: the page's ground goes on there, as in Safari. (Not its header's color, which would
/// be black from top to bottom beside a white page, and change as soon as it scrolls.)
private struct StripPaper: View {
    let color: Color
    let edge: HorizontalEdge
    let width: CGFloat
    var body: some View {
        Rectangle().fill(color).frame(width: width).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .leading : .trailing).ignoresSafeArea()
            .motion(value: color).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// WebKit's view. The model keeps it, this only shows it.
private struct WebHolder: UIViewRepresentable {
    let page: TabPage
    let insets: UIEdgeInsets
    let least: UIEdgeInsets
    let most: UIEdgeInsets
    let corner: PageCorner?
    let hasStrip: Bool

    func makeUIView(context: Context) -> WebRoom { WebRoom() }

    func updateUIView(_ room: WebRoom, context: Context) {
        let web = page.web
        if web.superview !== room {
            room.subviews.forEach { $0.removeFromSuperview() }
            room.addSubview(web)
        }
        room.arrange = { [page, insets, least, most, corner, hasStrip] room in
            guard page.web.superview === room else { return }
            page.web.frame = room.bounds
            // (Beside the strip nothing is free: the clock is there.)
            let clear = { hasStrip ? $0 : room.withoutFreeEnd($0) }
            page.keepClear(clear(insets), least: clear(least), most: clear(most))
            page.makeRoom(for: corner)
        }
        room.setNeedsLayout()
    }
}

/// Only once it has its size: WebKit ends the app when more is kept clear than there is.
private final class WebRoom: UIView {
    var arrange: (WebRoom) -> Void = { _ in }
    private var turning: NSKeyValueObservation?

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
    let again: () -> Void
    let back: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(problem.title).font(.headline2).fontDesign(.serif).accessibilityAddTraits(.isHeader)
                Text(problem.detail).soft()
                HStack(spacing: 10) {
                    if problem.canRetry { Button("Try Again", action: again).buttonStyle(.inkSmall) }
                    if let back { Button("Go Back", action: back).buttonStyle(.inkSmall) }
                }
            }
            .padding(24)
            .padding(.top, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.paper.ignoresSafeArea())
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
                case .alert: Button("OK") { page.answer("", to: question.id) }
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

struct FileSheet: View {
    let file: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(PhonePageRules.title(file.lastPathComponent)).font(.headline2).fontDesign(.serif)
            Text("Keep it in Files, or send it on. Aere doesn\u{2019}t keep it.").soft()
            ShareLink(item: file) { Text("Save or Share") }.buttonStyle(.inkPrimary)
            Button("Done") { dismiss() }.buttonStyle(.ink)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .presentationDetents([.medium])
        .onPaper()
        .onDisappear { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }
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
        .frame(minHeight: Floating.height)
        .floating()
        .frame(maxWidth: Floating.widest)
        .padding(.horizontal, 14)
    }
}

// MARK: - The bar

/// The tabs, the address and everything else. Reading down leaves the site's name.
private struct PageBar: View {
    let page: TabPage
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ZStack(alignment: .bottom) {
            // What it is searched for stands where the bar is.
            if page.isFinding { Color.clear.frame(height: 0) } else if page.isReading, page.problem == nil {
                Button { page.stopReading() } label: { PageName(page: page) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the bar")
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    Button { model.pressTabs() } label: { TabsMark(url: page.url) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(model.tabsName)
                        .looped(by: .tabs, waits: model.tipWaits(on: page))
                    Button { model.search() } label: {
                        PageAddress(page: page).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: Floating.height).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Search or enter an address")
                    Menu { PageActions(page: page) } label: { BarMark(symbol: "ellipsis") }.accessibilityLabel("More for this page")
                }
                .overlay(alignment: .bottom) { if page.isLoading { LoadingLine(progress: page.progress) } }
                .floating()
                .frame(maxWidth: Floating.widest)
                .padding(.horizontal, 14)
                .transition(.opacity)
            }
        }
        .motion(value: page.isReading)
        .motion(value: page.isFinding)
        // The address has to fit between two buttons. Its whole text is in the search, as large as the person likes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

private extension BrowserModel {
    /// The page, a question or a word at the bottom comes first. Beside the tabs there is nothing to say.
    func tipWaits(on page: TabPage) -> Bool { page.isReading || page.isFinding || page.isLoading || page.question != nil || note != nil || isBesideTabs || !canAsk }
}

/// Where the person is. Always the page that is there, and always on screen (docs/features/iphone-browser.md, "Rules").
private struct PageAddress: View {
    let page: TabPage

    var body: some View {
        let host = PhonePageRules.shownHost(page.url), isPlain = PhonePageRules.isPlain(page.url)
        HStack(spacing: 6) {
            // The end of an address says whose it is.
            Text(host.isEmpty ? "Search or enter an address" : host).lineLimit(1).truncationMode(.head)
            if isPlain { Text("Not private").foregroundStyle(Color.signal).lineLimit(1).fixedSize() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(host.isEmpty ? "No address" : isPlain ? "\(host), not private" : host)
    }
}

private struct PageName: View {
    static let height: CGFloat = 24
    let page: TabPage

    var body: some View {
        PageAddress(page: page).font(.caption.bold()).padding(.horizontal, 12).frame(minHeight: Self.height).floating()
            .padding(.horizontal, 14)
            // As easy to press as any button. The room for that is below it: above it is the page.
            .padding(.bottom, 20)
            .contentShape(.rect)
            .padding(.bottom, -20)
    }
}

private struct LoadingLine: View {
    let progress: Double
    var body: some View {
        // Clear of the bar's round ends.
        GeometryReader { space in Capsule().fill(Color.signal).frame(width: space.size.width * max(0.06, progress)) }
            .frame(height: 2)
            .padding(.horizontal, 22)
            .motion(value: progress)
            .accessibilityHidden(true)
    }
}

/// The site's mark on the Space's color: what is open, and the way to the rest.
struct TabsMark: View {
    let url: URL?
    @Environment(BrowserModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let look = model.sidebar.space.look, isDark = look.isDark(scheme == .dark)
        SitePicture(url: url, letter: PhonePageRules.letter(for: url), size: 13, picture: 18, mayAsk: false)
            .padding(2)
            .background { if isDark, model.icon(for: url) != nil { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.card).environment(\.colorScheme, .light) } }
            .frame(width: 26, height: 26)
            .background { SpacePaper(look: look).clipShape(.rect(cornerRadius: 8, style: .continuous)) }
            .environment(\.colorScheme, isDark ? .dark : .light)
            .frame(width: 48, height: Floating.height)
            .contentShape(.rect)
    }
}

struct PageActions: View {
    let page: TabPage
    @Environment(BrowserModel.self) private var model

    var body: some View {
        ControlGroup {
            arrow("Back", "chevron.left", isOn: model.canGoBack) { model.back() }
            arrow("Forward", "chevron.right", isOn: page.canGoForward) { page.web.goForward() }
            Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
            if let url = page.url { ShareLink(item: url) }
        }
        .controlGroupStyle(.compactMenu)
        if let url = page.url { Button("Copy Address", systemImage: "link") { UIPasteboard.general.url = url; model.say("Address copied") } }
        if page.url != nil, page.problem == nil { Button("Find in Page", systemImage: "doc.text.magnifyingglass") { page.find() } }
        if let item = model.sidebar[page.id] {
            if item.section == .today { Button("Pin", systemImage: "pin") { model.browser.change { $0.pin(item.id) } }.disabled(item.url == nil) }
            Menu("This Tab", systemImage: "square.on.square") { TabActions(item: item) }
        }
    }

    /// (A row of buttons in a menu keeps its color when one of them can't be pressed.)
    private func arrow(_ name: String, _ symbol: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(name)
            } icon: {
                if !isOn, let grey = UIImage(systemName: symbol)?.withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal) { Image(uiImage: grey) } else { Image(systemName: symbol) }
            }
        }
        .disabled(!isOn)
    }
}
