//
//  BrowserFirstRun.swift
//  Aere Browser
//
//  (First run, 2026-12-24) Aere Browser's first run: its name, the person's Spaces from iCloud, or a color and some sites, then the app with
//  three moves to try in it
//  (docs/features/iphone-first-run.md). Which page comes when is decided in `PhoneSpacesRun`.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI

/// The first time, over everything.
@Observable
final class BrowserFirstRun {
    static let key = "firstRun.place"
    /// Nil: it is over, or never was.
    private(set) var run: PhoneSpacesRun?
    @ObservationIgnored private weak var model: BrowserModel?

    /// `wasAsked`: Spaces were offered here already.
    init(for model: BrowserModel, wasAsked: Bool) {
        self.model = model
        let browser = model.browser
        switch PhoneSpacesRun.start(place: UserDefaults.standard.string(forKey: Self.key), isOn: browser.sync.isOn, isEmpty: browser.sidebar.items.isEmpty, wasAsked: wasAsked, isBroken: browser.store.isBroken) {
        case .at(let place): run = PhoneSpacesRun(.whole, place: place, world: Self.world(model) { UserDefaults.standard.set($0, forKey: Self.key) })
        case .never: UserDefaults.standard.set(PhoneSpacesRun.Page.done.rawValue, forKey: Self.key)
        case .notNow: break
        }
    }

    static func world(_ model: BrowserModel, keep: @escaping (String) -> Void = { _ in }) -> PhoneSpacesRun.World {
        PhoneSpacesRun.World(look: { await model.browser.sync.look() }, own: {
            let own = model.browser.sync.own
            return own.isEmpty ? nil : own.words
        }, bringIn: { await model.browser.sync.turnOn(keepsOwn: $0) }, begin: { start in model.browser.change { $0.begin(with: start) } }, keep: keep)
    }

    /// The first Space's color grows out of its slip until it fills the screen, and the app is under it.
    struct Flood: Equatable {
        var from: CGRect
        var look: PhoneLook
    }
    private(set) var flood: Flood?
    /// Where the slip, or the small phone, is right now.
    @ObservationIgnored var origin = CGRect.zero

    /// A link that came while Spaces were coming in.
    @ObservationIgnored private var waiting: URL?

    /// A link from another app comes first. The Spaces are offered later (`lookForMacOnce`). False: it opens once this is over, a moment from now.
    func stepAside(for url: URL) -> Bool {
        guard let run else { return true }
        guard !run.isBusy, flood == nil else {
            waiting = url
            return false
        }
        run.close()
        self.run = nil
        return true
    }

    func finish() {
        guard let run, let model, flood == nil else { return }
        if run.isDeclined { model.declineSpaces() }
        if run.broughtIn { model.tidyPages() }
        flood = Flood(from: origin, look: model.sidebar.space.look)
        Task {
            try? await Task.sleep(for: .milliseconds(480))
            model.showTabs()
            self.run = nil
            if let url = waiting {
                waiting = nil
                model.arrives(url)
            } else { model.teach(hasSpaces: run.broughtIn) }
            try? await Task.sleep(for: .milliseconds(120))
            flood = nil
        }
    }
}

/// Over the browser while the first run is on.
struct BrowserFirstRunView: View {
    let firstRun: BrowserFirstRun

    var body: some View {
        ZStack {
            if let run = firstRun.run {
                SpacesPage(run: run, done: firstRun.finish).onPreferenceChange(GrowsFrom.self) { frame in MainActor.assumeIsolated { if frame != .zero { firstRun.origin = frame } } }.transition(.identity)
            }
            if let flood = firstRun.flood { FloodView(flood: flood).transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.28)))) }
        }
        .animation(.easeOut(duration: 0.28), value: firstRun.flood)
    }
}

private struct FloodView: View {
    let flood: BrowserFirstRun.Flood
    @State private var isGrown = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        GeometryReader { space in
            let all = space.frame(in: .global), whole = CGRect(origin: .zero, size: all.size), start = flood.from == .zero || isCalm ? whole : flood.from.offsetBy(dx: -all.minX, dy: -all.minY), rect = isGrown ? whole : start
            SpacePaper(look: flood.look).overlay { PaperDots() }
                .clipShape(.rect(cornerRadius: isGrown ? 0 : 17, style: .continuous))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(isGrown || !isCalm ? 1 : 0)
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(isCalm ? .easeOut(duration: 0.25) : Feel.page.animation) { isGrown = true } }
        .accessibilityHidden(true)
    }
}

/// Later, from Settings, or when a Mac's Spaces turn up.
struct JoinScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var run: PhoneSpacesRun?

    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            if let run {
                SpacesPage(run: run) {
                    if run.broughtIn {
                        model.tidyPages()
                        model.showTabs()
                    }
                    dismiss()
                }
                .interactiveDismissDisabled(run.isBusy && !run.takesLong)
            }
        }
        .onAppear { if run == nil { run = PhoneSpacesRun(.spaces, world: BrowserFirstRun.world(model)) } }
        .onDisappear {
            guard let run else { return }
            // Also when it was swiped away.
            if run.isDeclined { model.declineSpaces() }
            run.close()
        }
    }
}

private struct SpacesPage: View {
    let run: PhoneSpacesRun
    let done: () -> Void
    /// It stays while the color grows out of its small phone.
    @State private var wasOwn = false
    @Environment(BrowserModel.self) private var model
    @Environment(\.scenePhase) private var phase

    private var isOwn: Bool { run.page == .own || (run.page == .done && wasOwn) }

    var body: some View {
        FirstRunPage(content: run.page == .done ? nil : content, isBusy: run.isBusy, canLeave: !run.isBusy || run.takesLong, hidesDrawing: isOwn, belowStays: !isOwn, press: run.press, pressOther: run.pressOther) { below } instead: { SmallPhone(start: run.start) }
            .onChange(of: phase, initial: true) { _, phase in if phase == .active { run.active() } }
            .onChange(of: run.page, initial: true) { _, page in if page != .done { wasOwn = page == .own } }
            .onChange(of: run.page) { _, page in
                if page == .done { done() }
                // Kept now: the app may be gone before the last page is.
                guard page == .own else { return }
                if run.isDeclined { model.declineSpaces() }
                if run.spaces == .nothing { model.hasNoMac = true }
            }
    }

    /// What only this phone has goes to the Macs as well, or makes room.
    @ViewBuilder private var below: some View {
        if isOwn { Picks(run: run) } else if let words = run.ownWords {
            @Bindable var run = run
            Toggle(isOn: $run.keepsOwn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep what\u{2019}s here").fontWeight(.semibold)
                    Text(words).font(.subheadline).soft().contentTransition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: run.keepsOwn)
            .disabled(run.isBusy)
        }
    }

    private var content: FirstRunContent {
        let words = run.words
        let text = FirstRunText(title: words.title, detail: words.detail, steps: words.steps, wait: words.wait, button: words.button, other: words.other, picture: words.picture, isName: run.page == .hello)
        return FirstRunContent(scene: FirstRunScene(run), text: text, page: page)
    }

    private var page: String {
        switch (run.page, run.spaces) {
        case (.hello, _): "hello"
        case (.own, _): "own"
        case (_, .looking): "looking"
        case (_, .found): "found"
        case (_, .nothing): "nothing"
        case (_, .trouble): "trouble"
        }
    }
}

// MARK: - Make it yours

/// A color, and the sites the person opens every day. What it does is on the small phone above.
private struct Picks: View {
    @Bindable var run: PhoneSpacesRun
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 13) {
                ForEach(PhoneStart.Paint.allCases) { paint in
                    let isOn = run.start.paint == paint
                    Button { withAnimation(isCalm ? .fade : Feel.panel.animation) { run.start.paint = paint } } label: {
                        SpacePaper(look: paint.look).clipShape(.rect(cornerRadius: 13, style: .continuous)).frame(width: 42, height: 42)
                            .overlay { InkOutline(corner: 13).opacity(isOn ? 1 : 0) }.scaleEffect(isOn ? 1.08 : 1).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.press).accessibilityLabel(paint.name).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Color")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 9)], spacing: 9) {
                ForEach(PhoneStart.offered) { site in
                    let isOn = run.start.sites.contains(site)
                    Button { withAnimation(isCalm ? .fade : Feel.panel.animation) { run.start.pick(site) } } label: {
                        OfferedIcon(site: site, side: 32).frame(maxWidth: .infinity, minHeight: 52)
                            .background { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.card).stroke(isOn ? Color.ink : .line, lineWidth: isOn ? 2.4 : 1.6) }
                            .overlay(alignment: .topTrailing) {
                                PenMark(.check, side: 13, weight: 4).foregroundStyle(Color.card).frame(width: 21, height: 21).background(Color.ink, in: .circle).offset(x: 5, y: -5).scaleEffect(isOn ? 1 : 0.3).opacity(isOn ? 1 : 0)
                            }
                    }
                    .buttonStyle(.press).accessibilityLabel(site.name).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .sensoryFeedback(.selection, trigger: run.start)
        .padding(.top, 2)
    }
}

private struct OfferedIcon: View {
    let site: PhoneStart.Site
    let side: CGFloat
    @Environment(BrowserModel.self) private var model
    var body: some View {
        SitePicture(url: site.url, letter: String(site.name.prefix(1)), size: side * 0.6, picture: side, mayAsk: true).frame(width: side, height: side)
            .modifier(IconPaper(url: site.url, paper: model.icon(for: site.url) == nil ? .line : .card, corner: side * 0.27))
    }
}

/// What it will look like. It becomes the real one.
private struct SmallPhone: View {
    let start: PhoneStart
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { space in
            let height = min(space.size.height - 28, space.size.width * 1.9), scale = height / 340
            ZStack {
                SpacePaper(look: start.paint.look).overlay { PaperDots() }
                VStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.card).overlay { InkOutline(corner: 11) }
                        .overlay { Squiggle(run: 0, wave: 26).stroke(Color.line, style: .init(lineWidth: 3, lineCap: .round)).frame(width: 78, height: 14).clipped() }.frame(maxHeight: .infinity)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(27), spacing: 8), count: 4), spacing: 8) {
                        ForEach(start.sites) { site in OfferedIcon(site: site, side: 26).transition(.scale(scale: 0.4).combined(with: .opacity)) }
                    }
                    .frame(width: 138)
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.card).frame(height: 25).overlay { InkOutline(corner: 9) }
                }
                .padding(.horizontal, 12)
                .padding(.top, 30)
                .padding(.bottom, 16)
            }
            .frame(width: 164, height: 334)
            .clipShape(.rect(cornerRadius: 28, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Color.ink, lineWidth: 6).padding(-3) }
            .background { GeometryReader { Color.clear.preference(key: GrowsFrom.self, value: $0.frame(in: .global)) } }
            .modifier(SpaceInk(look: start.paint.look))
            .scaleEffect(scale)
            .frame(width: space.size.width, height: space.size.height)
        }
        .dynamicTypeSize(.large)
        .accessibilityHidden(true)
    }
}

extension FirstRunScene {
    init(_ run: PhoneSpacesRun) {
        self.init()
        switch (run.page, run.spaces) {
        case (.hello, _): hasMark = true
        case (.own, _): break
        case (_, .found(let all, let mac)):
            func paper(_ space: PhoneSync.FoundSpace, _ isDark: Bool) -> Paper? {
                let isDark = space.look.isDark(isDark)
                return space.look.page(dark: isDark).first.map { Paper(color: $0.color, isDark: isDark) }
            }
            func slip(_ id: Int, _ space: PhoneSync.FoundSpace, _ name: String, _ pins: Int) -> Slip {
                Slip(id: id, name: name, pins: pins == 0 ? "" : "\(pins) pinned", light: paper(space, false), dark: paper(space, true))
            }
            // The fourth one says how many more there are.
            let shown = all.count > 4 ? 3 : all.count
            var slips = all.prefix(shown).enumerated().map { slip($0, $1, $1.name, $1.tabs) }
            if all.count > shown { slips.append(slip(shown, all[shown], "and \(all.count - shown) more", 0)) }
            self.slips = .shown(slips)
            macs = [MachineKind(named: mac)]
            isWaiting = run.isBusy
        case (_, .looking):
            slips = .empty(isLarge: true)
            macs = [.mac]
            isWaiting = true
        case (_, .nothing):
            film = FilmReel(story: .sync)
            isWaiting = true
        case (_, .trouble):
            slips = .empty(isLarge: false)
            macs = [.mac]
        }
    }
}
