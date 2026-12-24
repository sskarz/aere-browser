//
//  WakingPage.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/smooth-transitions.md) What the card shows while a sleeping tab's page loads again. It used to
//  be an empty card, then the page, all at once.
//
//    • `SleepPictures`: a picture of the page is taken when an unused tab goes to sleep. Only in memory, at one pixel a point
//      and as a JPEG (about 0.1-0.2 MB), the newest few; gone with the tab, when browsing data is cleared, and when memory
//      runs short.
//    • `WakeCover`: that picture stands over the page until WebKit has painted it, then fades. Without one (a tab restored at
//      launch) the card's own face does, so the page fades in rather than popping.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

@MainActor
final class SleepPictures {
    static let shared = SleepPictures()

    struct Picture {
        let jpeg: Data
        let url: URL?
        /// The page's size in points when it was taken, and Aere's look then.
        let size: CGSize
        let isDark: Bool
        /// The page's own colour, round the picture in a larger card.
        let color: NSColor?

        var image: CGImage? {
            CGImageSourceCreateWithData(jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
    }

    static let maxKept = 24
    /// Longest a tab waits for its picture before it goes to sleep without one.
    static let wait: TimeInterval = 0.4
    /// A card this much wider or narrower than the picture lays the page out differently.
    static let widthTolerance: CGFloat = 0.25

    private var pictures: [UUID: Picture] = [:]
    /// Oldest first.
    private var order: [UUID] = []
    /// Bumped when a tab's picture is dropped or taken again, so a late one isn't kept.
    private var turns: [UUID: Int] = [:]
    private var lastTurn = 0

    var count: Int { pictures.count }
    var bytes: Int { pictures.values.reduce(0) { $0 + $1.jpeg.count } }

    /// Takes the picture of `web`, which is about to go; `completion` runs once it isn't needed any more (or is late).
    func take(of web: AereWebView, for tab: UUID, url: URL?, completion: @escaping @MainActor () -> Void) {
        let hasRoom = AereAppController.shared.memoryPressure.level == .normal
        // A page that was never shown has no size or picture worth keeping. The one from before it slept last still stands for it.
        guard hasRoom, web.pageWasInWindow, web.bounds.width > 200, web.bounds.height > 100 else {
            if !hasRoom || !has(tab, at: url) { drop(tab) }
            return completion()
        }
        drop(tab)
        lastTurn += 1
        let turn = lastTurn
        turns[tab] = turn
        let answer = Answer(completion)
        let size = web.bounds.size, color = web.underPageBackgroundColor
        let isDark = Self.isDark
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        // (The width is in points: a picture has the screen's pixels for each.)
        configuration.snapshotWidth = NSNumber(value: Double(size.width / (NSScreen.main?.backingScaleFactor ?? 2)))
        web.takeSnapshot(with: configuration) { [weak self] image, _ in
            MainActor.assumeIsolated {
                defer { answer.give() }
                guard !answer.isGiven, let self, let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                let box = SleepImage(image: image)
                Task { [weak self] in
                    guard let jpeg = await Task.detached(priority: .utility, operation: { Self.jpeg(box.image) }).value,
                          let self, self.turns[tab] == turn else { return }
                    self.keep(Picture(jpeg: jpeg, url: url, size: size, isDark: isDark, color: color), for: tab)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wait) { MainActor.assumeIsolated { answer.give() } }
    }

    private func keep(_ picture: Picture, for tab: UUID) {
        guard AereAppController.shared.memoryPressure.level == .normal else { return drop(tab) }
        pictures[tab] = picture
        order.append(tab)
        while order.count > Self.maxKept { drop(order[0]) }
    }

    /// The picture that can stand for `tab`'s page at `url` in a card of `size`, in this look.
    func picture(for tab: UUID, url: URL?, size: CGSize, isDark: Bool) -> Picture? {
        guard let picture = pictures[tab], picture.url == url, picture.isDark == isDark,
              abs(size.width - picture.size.width) <= picture.size.width * Self.widthTolerance else { return nil }
        return picture
    }

    /// The picture kept for `tab` is of the page at `url`.
    func has(_ tab: UUID, at url: URL?) -> Bool { pictures[tab].map { $0.url == url } ?? false }

    func drop(_ tab: UUID) {
        turns[tab] = nil
        guard pictures.removeValue(forKey: tab) != nil else { return }
        order.removeAll { $0 == tab }
    }

    func dropAll() {
        pictures = [:]
        order = []
        turns = [:]
    }

    /// Aere's own look, not the web view's: Force Dark sets that one, and only once its page loads.
    static var isDark: Bool { AereTheme.Swatch.isDark(NSApp.effectiveAppearance) }

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Runs `body` once: with the picture there, or too late for it.
@MainActor
private final class Answer {
    private var body: (@MainActor () -> Void)?
    var isGiven: Bool { body == nil }
    init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    func give() {
        let body = body
        self.body = nil
        body?()
    }
}

private nonisolated struct SleepImage: @unchecked Sendable { let image: CGImage }

/// Stands over the page of a tab that was just woken, in a pane of the card, until the page is there.
@MainActor
final class WakeCover {
    /// Longest it stays without a word from the page: a picture of a page that doesn't come would pass for the page.
    static let longestPicture: TimeInterval = 10
    static let longestPlain: TimeInterval = 3

    /// It shows the page as it was (else the card's plain face).
    let hasPicture: Bool
    let view: InkGhostView
    private let tab: WebKitTab
    private weak var web: AereWebView?
    private weak var pane: NSView?
    private var waiting: ObservationLoop?
    private var commitNotice: UUID?
    private var hasBegun = false
    private(set) var isOver = false
    private var onEnd: () -> Void
    /// Covers that left because the page was painted (tests).
    private(set) static var endedByPaint = 0

    /// nil: `tab` wasn't asleep, or its page is there (or was, before it came to this pane).
    init?(over web: AereWebView, of tab: WebKitTab, in pane: NSView, onEnd: @escaping () -> Void) {
        guard web.waitsBehindCover || (tab.state.wokeFromSleep && !web.hasCommittedPage), !Self.hasSomethingToSay(tab.state), pane.bounds.width > 0 else { return nil }
        let dark = AereTheme.Swatch.isDark(pane.effectiveAppearance)
        let picture = SleepPictures.shared.picture(for: tab.id, url: tab.state.url, size: pane.bounds.size, isDark: SleepPictures.isDark)
        if let picture, let image = picture.image {
            let width = pane.bounds.width
            let part = InkGhostView(picture: image, frame: NSRect(x: 0, y: 0, width: width, height: width * picture.size.height / picture.size.width))
            view = InkGhostView(opening: pane.bounds)
            view.layer?.backgroundColor = (picture.color ?? AereTheme.Swatch.card.resolved(dark: dark)).cgColor
            view.addSubview(part)
            hasPicture = true
        } else {
            view = InkGhostView(opening: pane.bounds)
            // (Force Dark gave the view a colour of its own.)
            let forced = web.appearance != nil && web.supportsPrivateBackground ? web.privateBackground : nil
            view.layer?.backgroundColor = (forced ?? AereTheme.Swatch.card.resolved(dark: dark)).cgColor
            hasPicture = false
        }
        (self.tab, self.web, self.pane, self.onEnd) = (tab, web, pane, onEnd)
        view.autoresizingMask = [.width, .height]
        web.wakeCover = self
        web.waitsBehindCover = true
        pane.addSubview(view, positioned: .above, relativeTo: web)
        watch(web)
    }

    /// Something to read or answer, or no page coming.
    private static func hasSomethingToSay(_ state: TabWebState) -> Bool {
        state.isCrashed || state.navigationFailure != nil || state.pendingPrompt != nil || state.httpAuthPrompt != nil
    }

    private func watch(_ web: AereWebView) {
        waiting = ObservationLoop { [weak self] in
            guard let self else { return }
            let state = self.tab.state
            // Stopped (⌘.) before anything arrived, or it became a download: no page is coming.
            let isGivenUp = self.hasBegun && !state.isLoading && self.web?.hasCommittedPage != true
            if state.isLoading { self.hasBegun = true }
            guard isGivenUp || Self.hasSomethingToSay(state) else { return }
            DispatchQueue.main.async { [weak self] in self?.end(fades: false) }
        }
        // WebKit holds a new page's updates back until it has something to show.
        let painted: @MainActor () -> Void = { [weak self] in
            guard let self, !self.isOver else { return }
            Self.endedByPaint += 1
            self.end(fades: true)
        }
        if web.hasCommittedPage {
            // Twice: the first can be from before it came to this pane (as in the tab blend).
            web.afterNextPresentationUpdate { [weak web] in web?.afterNextPresentationUpdate(painted) }
        } else {
            commitNotice = tab.notifyOnNextCommit { [weak web] in web?.afterNextPresentationUpdate(painted) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (hasPicture ? Self.longestPicture : Self.longestPlain)) { [weak self] in
            MainActor.assumeIsolated { self?.end(fades: true) }
        }
    }

    /// The page is there (or won't be): the cover fades off it, or is gone at once.
    func end(fades: Bool) {
        guard !isOver else { return }
        SleepPictures.shared.drop(tab.id)
        web?.waitsBehindCover = false
        // (With the whole pane still out of sight under the page that is leaving, there is nothing to fade from.)
        let run = fades && view.superview === pane && pane?.layer?.opacity != 0 ? pane.flatMap { InkSettle(in: $0) } : nil
        leave()
        guard let run else { return view.removeFromSuperview() }
        run.leave(view, fade: InkSettle.T.pageFade)
        run.start()
    }

    /// The pane shows something else: the cover goes with the page (its picture stays, for where the page goes next).
    func leavePane() {
        guard !isOver else { return }
        leave()
        view.removeFromSuperview()
    }

    private func leave() {
        isOver = true
        if web?.wakeCover === self { web?.wakeCover = nil }
        waiting?.cancel()
        waiting = nil
        commitNotice.map(tab.cancelCommitNotice)
        commitNotice = nil
        onEnd()
        onEnd = {}
    }
}
