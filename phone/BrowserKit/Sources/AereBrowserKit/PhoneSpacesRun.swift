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
    public enum Page: String, Sendable { case hello, spaces, done }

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
        /// False: something changed meanwhile, so it has to be shown anew.
        public var bringIn: () async -> Bool
        /// The page, over a restart.
        public var keep: (String) -> Void
        /// How long a second of waiting takes.
        public var second: Double

        public init(look: @escaping () async -> PhoneSync.Look, bringIn: @escaping () async -> Bool, keep: @escaping (String) -> Void = { _ in }, second: Double = 1) {
            self.look = look
            self.bringIn = bringIn
            self.keep = keep
            self.second = second
        }
    }

    public struct Words: Equatable, Sendable {
        public var title: String
        public var detail: String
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

    @ObservationIgnored private let world: World
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var patience: Task<Void, Never>?

    /// `place`: where it was left the last time (`World.keep`).
    public init(_ part: Part, place: String? = nil, world: World) {
        self.part = part
        self.world = world
        page = part == .spaces || place == Page.spaces.rawValue ? .spaces : .hello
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
        guard page != .done else { return close() }
        look()
        guard page == .spaces, spaces == .looking else { return }
        // iCloud can take its time. The person can go on, and what comes later is shown then.
        patience?.cancel()
        patience = Task { [weak self] in
            guard await self?.wait(5) == true, let self, spaces == .looking else { return }
            spaces = .nothing
        }
    }

    private func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds * world.second))
        return !Task.isCancelled
    }

    private var isFound: Bool { if case .found = spaces { true } else { false } }

    private func look() {
        guard page != .done, !isBusy, !isFound, looking == nil else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let answer: Spaces = switch await world.look() {
                case .found(let all, _, let mac): all.isEmpty ? .nothing : .found(all, mac: mac)
                case .nothing: .nothing
                case .trouble(let why): .trouble(why)
                }
                guard !Task.isCancelled else { return }
                if !isBusy, answer != spaces { spaces = answer }
                // Sync may be turned on at the Mac while this page is open: then it changes by itself.
                guard !isFound, page == .spaces, await wait(5) else { break }
            }
            if !Task.isCancelled { self?.looking = nil }
        }
    }

    // MARK: Buttons

    public func press() {
        guard !isBusy else { return }
        switch page {
        case .hello: go(to: .spaces)
        case .spaces: if isFound { bringIn() } else { go(to: .done) }
        case .done: break
        }
    }

    public func pressOther() {
        guard !isBusy, page == .spaces else { return }
        go(to: .done)
    }

    private func bringIn() {
        isBusy = true
        Task {
            let isIn = await world.bringIn()
            guard page == .spaces else { return }
            if isIn {
                broughtIn = true
                go(to: .done)
            } else {
                // Changed meanwhile, or another account: what is there now.
                isBusy = false
                spaces = .looking
                pageChanged()
            }
        }
    }

    // MARK: What it says

    /// The app is called that on the Home Screen.
    public static let app = "Aere Browser"

    public var words: Words {
        let empty = "A Mac, and empty outlines where the Spaces will be", end = part == .whole ? "Start Browsing" : "Done"
        func say(_ title: String, _ detail: String) -> Words { Words(title: title, detail: detail, button: end, picture: empty) }
        switch (page, spaces) {
        case (.done, _): return Words(title: "", detail: "", picture: "")
        case (.hello, _): return Words(title: Self.app, detail: "Untangle the web.", button: "Get Started", picture: "Aere\u{2019}s mark, a hand-drawn browser window with a red cursor")
        case (.spaces, .looking): return Words(title: "Looking for your Spaces", detail: "In your own iCloud.", other: "Not Now", picture: "Empty outlines where the Spaces will be")
        case (.spaces, .found(let all, let mac)):
            return Words(title: all.count == 1 ? "Your Space is here" : all.count > 3 ? "Your \(all.count) Spaces are here" : "Your Spaces are here",
                         detail: "\(mac.map { "From \($0), through" } ?? "Through") your own iCloud. Pins stay the same on both. Sign-ins don\u{2019}t come along.",
                         button: isBusy ? "One Moment" : all.count == 1 ? "Bring It In" : "Bring Them In", other: "Not Now",
                         picture: "As slips of paper: " + all.prefix(4).map(\.name).joined(separator: ", ") + (all.count > 4 ? " and \(all.count - 4) more" : ""))
        case (.spaces, .nothing): return say("Aere on your Mac?", "Turn on Sync there, in Settings. Your Spaces come here by themselves, now or later.")
        case (.spaces, .trouble(.offline)): return say("No internet right now", "If you use Aere on a Mac, your Spaces come by themselves once you\u{2019}re online.")
        case (.spaces, .trouble(.signedOut)): return say("No iCloud here", "Spaces from your Mac come through iCloud. Sign in with the same Apple Account in the Settings app, any time.")
        case (.spaces, .trouble(let why)): return say(why.words.title, why.words.detail)
        }
    }
}
