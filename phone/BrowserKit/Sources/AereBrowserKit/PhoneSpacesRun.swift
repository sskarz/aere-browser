//
//  PhoneSpacesRun.swift
//  AereBrowserKit
//
//  (First run, 2026-12-24) Which page of Aere Browser's first run is on screen, what it says and where its buttons lead
//  (docs/features/iphone-first-run.md). No views in here, so every path is tried in tests.
//
//  Settings opens the page for Spaces later.
//

import Foundation
import Observation

@MainActor @Observable
public final class PhoneSpacesRun {
    /// `whole`: the first time.
    public enum Part: Sendable { case whole, spaces }
    /// `own`: nobody's Spaces come, so the person makes the phone theirs.
    public enum Page: String, Sendable { case hello, spaces, own, done }

    public enum Spaces: Equatable, Sendable {
        case looking
        case found([PhoneSync.FoundSpace], mac: String?)
        /// No Mac has put any there.
        case nothing
        case trouble(PhoneSync.Trouble)
    }

    /// What it needs of the app.
    public struct World {
        /// What the person's Macs put into their iCloud.
        public var look: () async -> PhoneSync.Look
        /// What only this phone has pinned, in words, once `look` found something. Nil: nothing.
        public var own: () -> String?
        /// With what only this phone has, or without. False: something changed meanwhile, so it has to be shown anew.
        public var bringIn: (_ keepsOwn: Bool) async -> Bool
        /// The color and the sites picked on the last page.
        public var begin: (PhoneStart) -> Void
        /// The page, over a restart.
        public var keep: (String) -> Void
        /// How long a second of waiting takes.
        public var second: Double

        public init(look: @escaping () async -> PhoneSync.Look, own: @escaping () -> String? = { nil }, bringIn: @escaping (_ keepsOwn: Bool) async -> Bool,
                    begin: @escaping (PhoneStart) -> Void = { _ in }, keep: @escaping (String) -> Void = { _ in }, second: Double = 1) {
            self.look = look
            self.own = own
            self.bringIn = bringIn
            self.begin = begin
            self.keep = keep
            self.second = second
        }
    }

    public struct Words: Equatable, Sendable {
        public var title: String
        public var detail = ""
        /// What there is to do on the Mac, one after the other.
        public var steps: [String] = []
        /// What it waits for, where a button would be.
        public var wait: String?
        /// Nil: there is nothing to do but wait.
        public var button: String?
        public var other: String?
        /// The drawing, for people who can't see it.
        public var picture: String
    }

    public let part: Part
    public private(set) var page: Page
    public private(set) var spaces = Spaces.looking
    /// A button was pressed, and it isn't done yet.
    public private(set) var isBusy = false
    public private(set) var broughtIn = false
    /// What only this phone has: the person says whether it goes to their Macs too.
    public private(set) var own: String?
    /// What was picked on the page of that name.
    public var start = PhoneStart()
    /// Nothing is lost unless they say so.
    public var keepsOwn = true
    /// iCloud takes its time with them. The person can go on, and they come by themselves.
    public private(set) var takesLong = false
    /// They saw them and went on without: nobody offers them again by itself.
    public var isDeclined: Bool { isFound && !broughtIn && !isBusy && !takesLong }

    @ObservationIgnored private let world: World
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var patience: Task<Void, Never>?
    /// The button became another one a moment ago: a press was meant for the one before.
    @ObservationIgnored private var changed = Date.distantPast

    /// `place`: where it was left the last time (`World.keep`).
    public init(_ part: Part, place: String? = nil, world: World) {
        self.part = part
        self.world = world
        page = part == .spaces ? .spaces : place.flatMap(Page.init(rawValue:)) ?? .hello
    }

    public enum Start: Equatable, Sendable {
        case at(String?)
        /// It is over, or never was: that is kept.
        case never
        /// Nobody can tell what is on this phone.
        case notNow
    }

    /// Who sees it: a phone with nothing of the person's on it. `place`: where it was left the last time. `wasAsked`: Spaces were offered here already.
    public static func start(place: String?, isOn: Bool, isEmpty: Bool, wasAsked: Bool, isBroken: Bool) -> Start {
        if place == Page.done.rawValue { return .never }
        if isBroken { return .notNow }
        return isOn || !isEmpty || (place == nil && wasAsked) ? .never : .at(place)
    }

    // MARK: The app comes and goes

    /// On screen, also from the Settings app: iCloud may be on by now.
    public func active() {
        if !isStarted {
            isStarted = true
            pageChanged()
        } else { look() }
    }

    /// The page was closed from outside.
    public func close() {
        looking?.cancel()
        patience?.cancel()
    }

    private func go(to next: Page) {
        page = next
        isBusy = false
        pageChanged()
    }

    private func pageChanged() {
        if part == .whole { world.keep(page.rawValue) }
        guard page != .done, page != .own else { return close() }
        look()
        guard page == .spaces, spaces == .looking else { return }
        // iCloud can take its time. The person can go on, and what comes later is shown then.
        patience?.cancel()
        patience = Task { [weak self] in
            guard await self?.wait(3) == true, let self, spaces == .looking else { return }
            spaces = .nothing
        }
    }

    private func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds * world.second))
        return !Task.isCancelled
    }

    private var isFound: Bool { if case .found = spaces { true } else { false } }

    private func look() {
        guard page == .hello || page == .spaces, !isBusy, !isFound, looking == nil else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let answer: Spaces = switch await world.look() {
                case .found(let all, _, let mac): all.isEmpty ? .nothing : .found(all, mac: mac)
                case .nothing: .nothing
                case .trouble(let why): .trouble(why)
                }
                guard !Task.isCancelled else { return }
                if !isBusy, answer != spaces {
                    if page == .spaces, spaces != .looking { changed = Date() }
                    spaces = answer
                    own = isFound ? world.own() : nil
                    keepsOwn = true
                }
                // Sync may be turned on at the Mac while this page is open: then it changes by itself.
                guard !isFound, page == .spaces, await wait(5) else { break }
            }
            if !Task.isCancelled { self?.looking = nil }
        }
    }

    // MARK: Buttons

    public func press() {
        guard !isBusy, words.button != nil, Date().timeIntervalSince(changed) > 0.6 * world.second else { return }
        switch page {
        case .hello: go(to: .spaces)
        case .spaces: if isFound { bringIn() } else { goOn() }
        case .own:
            world.begin(start)
            go(to: .done)
        case .done: break
        }
    }

    public func pressOther() {
        guard !isBusy || takesLong, page == .spaces else { return }
        // (What still comes in is theirs already.)
        if takesLong { go(to: .done) } else { goOn() }
    }

    /// Without Spaces from a Mac.
    private func goOn() { go(to: part == .whole ? .own : .done) }

    private func bringIn() {
        isBusy = true
        patience?.cancel()
        patience = Task { [weak self] in
            guard await self?.wait(8) == true, let self, isBusy else { return }
            takesLong = true
        }
        Task {
            let isIn = await world.bringIn(keepsOwn)
            guard page == .spaces else { return }
            patience?.cancel()
            takesLong = false
            if isIn {
                broughtIn = true
                go(to: .done)
            } else {
                // Changed meanwhile, or another account: what is there now.
                isBusy = false
                spaces = .looking
                own = nil
                pageChanged()
            }
        }
    }

    // MARK: What it says

    /// The app is called that on the Home Screen.
    public static let app = "Aere Browser"

    /// Under the switch for what only this phone has.
    public var ownWords: String? {
        guard let own, isFound, !takesLong else { return nil }
        return keepsOwn ? "Your Macs get \(own) from this iPhone." : "This iPhone loses \(own). Open tabs stay."
    }

    public var words: Words {
        let empty = "A Mac, and empty outlines where the Spaces will be", end = part == .whole ? "Go On" : "Done"
        func say(_ title: String, _ detail: String) -> Words { Words(title: title, detail: detail, button: end, picture: empty) }
        switch (page, spaces) {
        case (.done, _): return Words(title: "", picture: "")
        case (.hello, _): return Words(title: Self.app, detail: "Untangle the web.", button: "Get Started", picture: "Aere\u{2019}s mark, a hand-drawn browser window with a red cursor")
        case (.own, _): return Words(title: "Make it yours", button: "Start Browsing", picture: "A small iPhone in the color you pick, with your sites on it")
        case (.spaces, .looking): return Words(title: "Looking for your Spaces", other: "Not Now", picture: "Empty outlines where the Spaces will be")
        case (.spaces, .found(let all, _)) where takesLong:
            return Words(title: "iCloud takes its time", detail: "\(all.count == 1 ? "Your Space comes" : "Your Spaces come") here by \(all.count == 1 ? "itself" : "themselves").", button: "One Moment", other: "Go On",
                         picture: "Slips of paper with the names of your Spaces")
        case (.spaces, .found(let all, let mac)):
            return Words(title: all.count == 1 ? "Your Space is here" : all.count > 3 ? "Your \(all.count) Spaces are here" : "Your Spaces are here",
                         detail: mac.map { "From \($0)" } ?? "",
                         button: isBusy ? "One Moment" : all.count == 1 ? "Bring It In" : "Bring Them In", other: "Not Now",
                         picture: "As slips of paper: " + all.prefix(4).map(\.name).joined(separator: ", ") + (all.count > 4 ? " and \(all.count - 4) more" : ""))
        case (.spaces, .nothing):
            return Words(title: "Turn on Sync on your Mac", steps: ["Open Aere\u{2019}s Settings", "Press Sync", "Turn it on"], wait: "Waiting for your Mac", other: part == .whole ? "I Don\u{2019}t Use a Mac" : "Not Now",
                         picture: "A Mac that shows how: the menu Aere Browser, Settings, Sync, and the switch")
        case (.spaces, .trouble(.offline)): return say("No internet right now", "Spaces from your Mac come by themselves once you\u{2019}re online.")
        case (.spaces, .trouble(.signedOut)): return say("No iCloud here", "Sign in with your Mac\u{2019}s Apple Account in the Settings app, and your Spaces come here.")
        case (.spaces, .trouble(let why)): return say(why.words.title, why.words.detail)
        }
    }
}
