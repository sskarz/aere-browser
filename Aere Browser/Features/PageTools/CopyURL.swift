//
//  CopyURL.swift
//  Aere Browser
//
//  (M13b) ⇧⌘C / Edit ▸ Copy URL / the Command Bar's "Copy URL": copies the page in front's address and shows a
//  small Scribble "Copied" toast (`aere.copiedToast`) that fades.
//
//  The page in front is an open Peek's, else the focused tab's (an Easel has none); in a key Little Arc window it
//  is that window's page (its own Copy URL button does the same). Incognito windows copy too (nothing is recorded).
//  The shortcut is intercepted in `BrowserWindow.performKeyEquivalent` / `LittleArcPanel.performKeyEquivalent`,
//  so a focused web field never sees it (its own ⌘C is untouched).
//
//  Under tests (XCTest host / `--ui-testing`) the URL goes to a private named pasteboard
//  (`<bundle id>.test-url.<storage id>`), released when the session ends — never `NSPasteboard.general`.
//

import AppKit
import Foundation

@MainActor
enum URLCopier {
    private static var testPasteboard: NSPasteboard?
    private static var testPasteboardName: String?
    /// URLs copied in this session, oldest first (tests).
    private(set) static var copied: [URL] = []

    private static var isTesting: Bool {
        AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting
    }

    /// Where Copy URL writes: the general pasteboard, or this test session's private one.
    static var pasteboard: NSPasteboard {
        guard isTesting else { return .general }
        let name = "\(AereBuildIdentity.current.testNamePrefix).test-url.\(AereLaunchOptions.current.storageID)"
        if let testPasteboard, testPasteboardName == name { return testPasteboard }
        testPasteboard?.releaseGlobally()
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        testPasteboard = board
        testPasteboardName = name
        return board
    }

    /// (M13b QA, #236) The address as it may be shared: a user name and password in it (`https://alice:pw@host/`)
    /// are dropped, so Copy URL never puts a password on the clipboard (or in the toast). Everything else (path,
    /// query, fragment) stays.
    /// (Privacy 2026-12-10) With a `profile`, tracking parameters are removed too (`LinkCleaner`), unless link
    /// cleaning is off globally or for the page's site in that profile. Without one only the credentials go.
    static func shareable(_ url: URL) -> URL { shareable(url, profile: nil) }

    static func shareable(_ url: URL, profile: TabProfile?) -> URL {
        var url = url
        if let profile, PrivacyNavigation.isEnabled(.linkCleaning, for: url, profile: profile),
           let cleaned = LinkCleaner.clean(url) {
            url = cleaned
        }
        guard url.user != nil || url.password != nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.user = nil
        parts.password = nil
        return parts.url ?? url
    }

    /// Writes `url` (without credentials, and without tracking parameters when `profile` is given) as text and as a
    /// URL (one pasteboard item). Returns what was written.
    @discardableResult
    static func copy(_ url: URL, profile: TabProfile? = nil) -> URL {
        let shared = shareable(url, profile: profile)
        let board = pasteboard
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(shared.absoluteString, forType: .string)
        item.setString(shared.absoluteString, forType: .URL)
        board.writeObjects([item])
        // (M13b QA) Only tests keep a list; the app never holds on to what was copied (incognito pages included).
        if isTesting { copied.append(shared) }
        return shared
    }

    /// The test session ended: release its pasteboard and forget its copies.
    static func endTestSession() {
        testPasteboard?.releaseGlobally()
        testPasteboard = nil
        testPasteboardName = nil
        copied.removeAll()
    }
}

// MARK: - The toast

/// A small card with a hand-drawn tick: "Copied" and the address, at the top of the page. It fades out after
/// `visibleDuration` (no animation under Reduce Motion or tests: it just goes). Its accessibility value is the
/// message, so VoiceOver reads what was copied.
final class CopiedToastView: TransientCardView {
    static let identifier = "aere.copiedToast"

    private let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private let detailLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    /// False for "Nothing to copy" (an amber stroke instead of the tick).
    private(set) var isSuccess = true
    /// How many times it was shown (tests).
    private(set) var shownCount = 0
    var visibleDuration: TimeInterval = 1.6
    static let fadeDuration: TimeInterval = AereMotion.Timing.toastFade

    init() {
        super.init(identifier: Self.identifier, label: "Copied")
        detailLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String { titleLabel.stringValue }
    var detail: String { detailLabel.stringValue }

    /// The toast of `host` (made on first use), shown over `anchor` (in `host`'s coordinates).
    @discardableResult
    static func show(_ title: String, detail: String, success: Bool = true, in host: NSView,
                     anchor: NSRect) -> CopiedToastView {
        let toast = host.subviews.compactMap { $0 as? CopiedToastView }.first ?? CopiedToastView()
        // On top of everything in the window (a Peek card, overlays), every time.
        toast.removeFromSuperview()
        host.addSubview(toast)
        toast.present(title, detail: detail, success: success, anchor: anchor, flipped: host.isFlipped)
        return toast
    }

    /// (M13b QA, #237) The longest address the toast holds: a 2 MB data: URL is cut in the middle first, so the
    /// label and VoiceOver never lay out megabytes of text.
    static let maxDetailLength = 600

    static func shortened(_ text: String) -> String {
        guard text.count > maxDetailLength else { return text }
        let half = maxDetailLength / 2
        return String(text.prefix(half)) + "…" + String(text.suffix(half))
    }

    private func present(_ title: String, detail fullDetail: String, success: Bool, anchor: NSRect, flipped: Bool) {
        let detail = Self.shortened(fullDetail)
        isSuccess = success
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        detailLabel.isHidden = detail.isEmpty
        setAccessibilityValue(detail.isEmpty ? title : "\(title): \(detail)")
        let off = AereTheme.compactShadowOffset
        let textWidth = max(titleLabel.fittingSize.width, detail.isEmpty ? 0 : min(320, detailLabel.fittingSize.width))
        let width = min(max(120, anchor.width - 24), max(132, ceil(textWidth) + 52 + off))
        let height: CGFloat = (detail.isEmpty ? 38 : 52) + off
        let y = flipped ? anchor.minY + 14 : anchor.maxY - 14 - height
        frame = NSRect(x: (anchor.midX - width / 2).rounded(), y: y.rounded(), width: width, height: height)
        autoresizingMask = flipped ? [.minXMargin, .maxXMargin, .maxYMargin] : [.minXMargin, .maxXMargin, .minYMargin]
        shownCount += 1
        alphaValue = 1
        isHidden = false
        needsLayout = true
        needsDisplay = true
        scheduleHide(after: visibleDuration) { [weak self] in self?.fadeOut() }
    }

    private func fadeOut() {
        let instant = AereTheme.reduceMotion || AereLaunchOptions.current.isXCTestHost
        guard !instant else {
            isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alphaValue < 0.05 else { return }
                self.isHidden = true
                self.alphaValue = 1
            }
        })
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let leading: CGFloat = 32
        let width = max(0, bounds.width - off - leading - 12)
        let titleHeight = titleLabel.fittingSize.height
        if detailLabel.isHidden {
            titleLabel.frame = NSRect(x: leading, y: (bounds.height - off - titleHeight) / 2, width: width, height: titleHeight)
        } else {
            let detailHeight = detailLabel.fittingSize.height
            let top = (bounds.height - off - titleHeight - detailHeight) / 2
            titleLabel.frame = NSRect(x: leading, y: top, width: width, height: titleHeight)
            detailLabel.frame = NSRect(x: leading, y: top + titleHeight, width: width, height: detailHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let (ctx, face, dark) = drawCardFace(seed: Self.identifier) else { return }
        // The tick is the toast's one accent (red, like the text cursor); a problem is amber.
        ScribbleCardPainter.drawStatusMark(ctx, success: isSuccess, in: face, tickX: (11, 15, 22), problemX: 16,
                                           seed: AereTheme.seed(for: isSuccess ? "copiedToast.tick" : "copiedToast.problem"),
                                           color: (isSuccess ? AereTheme.Swatch.accent : AereTheme.Swatch.warningText).cgColor(dark: dark))
    }
}

// MARK: - Browser windows

extension BrowserWindowController {
    /// The URL Copy URL would copy here: the Peek's page, else the focused tab's (nil for an Easel or no page).
    var urlToCopy: URL? {
        if let peek { return peek.tab.state.url }
        guard selectedEaselID == nil else { return nil }
        return selectedTab?.state.url
    }

    /// The profile of the page `urlToCopy` comes from (its link-cleaning switch applies).
    var profileToCopy: TabProfile? {
        if let peek { return peek.tab.profile }
        return selectedTab?.profile
    }

    /// ⇧⌘C / Edit ▸ Copy URL / the Command Bar.
    func copyURL() {
        copyURL(urlToCopy, profile: profileToCopy)
    }

    /// (Playtest 2026-12-12) The tab row menu's Copy URL (`aere.menu.copyURL`): that row's page, selected or not (the
    /// committed page; an unloaded tab's saved address, without waking it), copied and shown as ⇧⌘C does.
    func copyURL(ofItem id: UUID) {
        guard let item = workspace.items[id], item.kind == .tab else { return }
        let tab = item.tab
        let url = tab.flatMap(Workspace.pageOnScreenURL(of:)) ?? tab?.state.url ?? item.url
        copyURL(url, profile: tab?.profile ?? workspace.profile(item.webDataProfileID)?.tabProfile)
    }

    private func copyURL(_ url: URL?, profile: TabProfile?) {
        let anchor = rootView.container.convert(rootView.container.cardRect, to: rootView)
        guard let url else {
            AereSound.beep()
            CopiedToastView.show("Nothing to copy", detail: "This page has no address.", success: false, in: rootView,
                                 anchor: anchor)
            return
        }
        let shared = URLCopier.copy(url, profile: profile)
        CopiedToastView.show("Copied", detail: shared.absoluteString, in: rootView, anchor: anchor)
    }

    /// This window's toast, if it was ever shown (tests).
    var copiedToast: CopiedToastView? { rootView.subviews.compactMap { $0 as? CopiedToastView }.first }
}

// MARK: - App

extension AereAppController {
    /// Edit ▸ Copy URL: a key Little Arc window copies its own page; otherwise the browser window in front.
    func copyCurrentURL() {
        if let panel = NSApp.keyWindow as? LittleArcPanel,
           let littleArc = littleArcControllers.first(where: { $0.window === panel }) {
            littleArc.copyURL()
            return
        }
        currentBrowser?.copyURL()
    }
}
