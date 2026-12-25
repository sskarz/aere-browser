//
//  BrowserFirstRun.swift
//  Aere Browser
//
//  (First run, 2026-12-24) Aere Browser's first run: its name, the person's Spaces from iCloud, then the page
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
        }, bringIn: { await model.browser.sync.turnOn(keepsOwn: $0) }, keep: keep)
    }

    func finish() {
        guard let run, let model else { return }
        if run.isDeclined { model.declineSpaces() }
        Tip.tabs.start()
        if run.broughtIn {
            model.tidyPages()
            model.showTabs()
        } else if model.page == nil { model.newTab() }
        self.run = nil
    }
}

/// Over the browser while the first run is on.
struct BrowserFirstRunView: View {
    let firstRun: BrowserFirstRun
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack {
            if let run = firstRun.run { SpacesPage(run: run, done: firstRun.finish).transition(isCalm ? .opacity : .opacity.combined(with: .scale(scale: 1.04))) }
        }
        .animation(.easeOut(duration: 0.4), value: firstRun.run == nil)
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
    @Environment(\.scenePhase) private var phase

    var body: some View {
        FirstRunPage(content: run.page == .done ? nil : content, isBusy: run.isBusy, canLeave: !run.isBusy || run.takesLong, belowStays: true, press: run.press, pressOther: run.pressOther) { below } instead: { EmptyView() }
            .onChange(of: phase, initial: true) { _, phase in if phase == .active { run.active() } }
            .onChange(of: run.page) { _, page in if page == .done { done() } }
    }

    /// What only this phone has goes to the Macs as well, or makes room.
    @ViewBuilder private var below: some View {
        if let words = run.ownWords {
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
        let text = FirstRunText(title: words.title, detail: words.detail, button: words.button, other: words.other, picture: words.picture, isName: run.page == .hello)
        return FirstRunContent(scene: FirstRunScene(run), text: text, page: page)
    }

    private var page: String {
        switch (run.page, run.spaces) {
        case (.hello, _): "hello"
        case (_, .looking): "looking"
        case (_, .found): "found"
        case (_, .nothing): "nothing"
        case (_, .trouble): "trouble"
        }
    }
}

extension FirstRunScene {
    init(_ run: PhoneSpacesRun) {
        self.init()
        switch (run.page, run.spaces) {
        case (.hello, _): hasMark = true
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
        case (_, .nothing), (_, .trouble):
            slips = .empty(isLarge: false)
            macs = [.mac]
        }
    }
}
