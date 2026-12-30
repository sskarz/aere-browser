//
//  TabPage.swift
//  Aere Browser (iPhone)
//
//  One tab's web page: WebKit, and what it asks of the app. Only what Apple documents, so that the App Store takes it.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
import UIKit
import WebKit

@Observable
final class TabPage: NSObject {
    /// The tab's.
    let id: UUID
    /// Whose cookies and sign-ins it uses.
    let website: UUID
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored private(set) weak var model: BrowserModel?
    @ObservationIgnored var used = Date()
    /// The tab whose page opened this one.
    @ObservationIgnored var opener: UUID?
    /// It lies over a pinned tab: pulled down it goes, so it isn't reloaded by that, and its bar stays.
    @ObservationIgnored var isFold = false { didSet { stopReading() } }
    /// Pulled down from its beginning it is loaded again.
    @ObservationIgnored private(set) lazy var pulling = PagePull(page: self)

    private(set) var url: URL?
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var problem: PhonePageRules.Problem? { didSet { if problem != nil { putDown() } } }
    /// What is behind the page, in its own color.
    private(set) var ground = Ground(color: .card, isDark: false)
    /// The same behind a Duo's camera, in a corner of the page. Nil: a picture, or nobody knows yet.
    var cornerGround: Ground? { cornerTone?.ground(toneTurn) }
    private var cornerTone: Tone?
    /// What the page starts with where it starts below the clock or the camera: its color goes on up to the edge.
    var topGround: Ground? { topTone?.ground(toneTurn) }
    private var topTone: Tone?
    /// The page there was made in one look and is shown in the other (`PageTurning.swift`). Nil: as it was made.
    var turn: PageTurn? {
        didSet {
            // (What is known of the page before stays as it was seen, until the new one says something.)
            guard turn != oldValue, toneCommit == commits else { return }
            toneTurn = turn
            if topTone != nil { paintTop(topTone) }
        }
    }
    /// The one that `cornerTone` and `topTone` were seen with, and the page they are of.
    private var toneTurn: PageTurn?
    @ObservationIgnored private var toneCommit = 0
    @ObservationIgnored var turning = PageTurning()
    /// That is to be seen, not scrolled on.
    private(set) var isAtTop = true
    /// The page's header makes room for that corner. Or it can't, and the page starts below it.
    private(set) var isCornerFree = true
    /// The person reads down: the bar gives way.
    private(set) var isReading = false
    /// iOS's box for Find in Page is there, also while its keyboard is away.
    private(set) var isFinding = false
    /// What the person presses on it is hidden (`PageParts.swift`).
    var isHiding = false
    var justHidden: [PhonePart] = []
    /// What it says is in the bar (`PageAsk.swift`).
    var asking: PageAsk?
    /// The highlight whose card is in the bar (`PageMarks.swift`).
    var marking: PageMark?
    /// What the page's script was told of them last.
    @ObservationIgnored var writtenMarks: [String] = []
    /// What the page asks with a box of its own.
    private(set) var question: Question?
    /// A video plays in it, or in iOS's small window.
    private(set) var video: PhoneVideoScript.State?
    /// What each of its frames said, by the name the script there gave itself.
    @ObservationIgnored private var videos: [String: FrameVideo] = [:]
    @ObservationIgnored private var isOver = false
    /// The small window showed this tab, and since then the person didn't.
    @ObservationIgnored private var cameBack = false

    /// Its article, while the person reads that instead of the page.
    private(set) var reader: ReaderContent?
    /// There is one. (Asked when the page is there, and again with each menu.)
    private(set) var hasArticle = false

    let translation = PageTranslation()
    /// In percent, the site's.
    private(set) var textSize = 100

    /// It plays, also in the small window, or has the camera or the microphone.
    var isBusy: Bool {
        get async {
            if video == .small || model?.listener.tab == id || web.cameraCaptureState != .none || web.microphoneCaptureState != .none { return true }
            return await web.requestMediaPlaybackState() == .playing
        }
    }

    struct Ground: Equatable {
        let color: Color
        let isDark: Bool

        init(color: Color, isDark: Bool) {
            self.color = color
            self.isDark = isDark
        }

        init(red: Double, green: Double, blue: Double) {
            color = Color(.sRGB, red: red, green: green, blue: blue)
            isDark = PhonePageRules.isDark(red: red, green: green, blue: blue)
        }
    }

    /// A color as the page says it. Turned, it is seen as another one.
    struct Tone: Equatable {
        let red: Double, green: Double, blue: Double

        /// `parts`: red, green and blue. `most`: what the largest of them can be.
        init?(_ parts: [Double]?, most: Double) {
            guard let parts, parts.count == 3 else { return nil }
            (red, green, blue) = (parts[0] / most, parts[1] / most, parts[2] / most)
        }

        func ground(_ turn: PageTurn?) -> Ground {
            guard let turn else { return Ground(red: red, green: green, blue: blue) }
            let seen = PhoneLookScript.seen(red: red, green: green, blue: blue, soft: turn.soft)
            return Ground(red: seen.red, green: seen.green, blue: seen.blue)
        }
    }

    private struct FrameVideo {
        let state: PhoneVideoScript.State
        let frame: WKFrameInfo
    }

    struct Question: Identifiable {
        enum Kind { case alert, confirm, prompt(String), leave(URL), login(name: String) }
        let id = UUID()
        let kind: Kind
        let title: String
        let text: String
        /// It asked a few times already: the person can end it.
        let canSilence: Bool
        /// Called once, whatever happens. Nil: the person said no.
        let answer: (String?) -> Void
    }

    /// What it gets against ads and cookie banners.
    @ObservationIgnored private(set) var blocking: PhonePageBlocking?
    @ObservationIgnored private var corner: PageCorner?
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private let band = UIView()
    /// Another page is on its way to the screen, and the old one is still to be seen for a moment: that keeps its place and its colors until the new one says its own.
    @ObservationIgnored private var isArriving = false
    @ObservationIgnored private var hasAsked = false
    /// What comes instead of a page: a PDF, a picture. Nil: a page.
    @ObservationIgnored private var fileKind: String?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    @ObservationIgnored private var reading = PhoneReading()
    /// Below the page's end with only the site's name there. The same while the whole bar is there: an end that moved with the bar would move the
    /// bar again, and a page that springs back to the nearer end would look like the person turning around.
    @ObservationIgnored private var belowEnd: CGFloat = 0
    /// WebKit's own swipe goes back inside the page. This one goes on to the page that opened it.
    @ObservationIgnored private let edge = UIScreenEdgePanGestureRecognizer()
    /// A page was asked for and hasn't answered yet: until then the old one is on screen.
    @ObservationIgnored private var isOnItsWay = false
    @ObservationIgnored private var failed: URL?
    @ObservationIgnored private var hasCrashed = false
    /// It comes back as it was left, and isn't there yet.
    @ObservationIgnored private var isRestoring = false
    /// The page on its way has no place of its own to begin at: no `#section`, not Back, and not a Reload from further down. (Amazon reloads itself right away.)
    @ObservationIgnored private var startsAtTop = false
    @ObservationIgnored private var holdsTopUntil = Date.distantPast
    /// For so long after a page began, a point or two down is still its top.
    @ObservationIgnored private var nudgedUntil = Date.distantPast
    /// The person deleted History while it was ready.
    @ObservationIgnored var forgetsPlace = false
    @ObservationIgnored private var lastCrash = Date.distantPast
    @ObservationIgnored private var visited: URL?
    /// How often this page asked, since a page of another site was here.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var isSilenced = false
    @ObservationIgnored private var isAboutToAsk = false
    /// Its own Print button.
    @ObservationIgnored var prints = PhonePrints()
    @ObservationIgnored var printsSince: Date?
    /// The next page is the person's doing, so it may print by itself at once.
    @ObservationIgnored private var opensByPerson = false
    /// Its script went on and closed it while it is printed ("print(); close()").
    @ObservationIgnored var closesAfterPrint = false
    /// When the person last answered whether another app may open.
    @ObservationIgnored private var answered = Date.distantPast
    /// How many pages were here.
    @ObservationIgnored private(set) var commits = 0
    /// A page is drawn, also when the next one didn't open.
    @ObservationIgnored private var isDrawn = false
    /// A button of the page can open another app too: then its script does, right after the person's press.
    @ObservationIgnored private let tap = UITapGestureRecognizer()
    @ObservationIgnored private(set) var tapped = Date.distantPast
    /// The press that is followed here at the moment. (For where a server sends it on to, WebKit says "a link was pressed" once more.)
    @ObservationIgnored private var followed: Date?
    @ObservationIgnored private var committedHost: String?
    /// In the box for a name and password, until the site has it.
    @ObservationIgnored private var typed: (name: String, password: String)?
    @ObservationIgnored private var lastName = ""
    /// Plain http was tried for what was typed.
    @ObservationIgnored private var didTryPlain = false

    static let agentName = "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Mobile/15E148 Safari/604.1"
    /// What sites get for a computer: Safari's on a Mac. (WebKit would add this app's own words to its desktop one, "Mobile" among them.)
    private static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15"

    init(id: UUID, website: UUID, model: BrowserModel, configuration given: WKWebViewConfiguration? = nil) {
        self.id = id
        self.website = website
        self.model = model
        let configuration = given ?? WKWebViewConfiguration()
        if given == nil {
            configuration.websiteDataStore = model.websiteData(for: website)
            // Sites that look for Safari's name give others an old page. It is WebKit, as Safari is.
            configuration.applicationNameForUserAgent = Self.agentName
            configuration.allowsInlineMediaPlayback = true
            configuration.defaultWebpagePreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        }
        // Its own, also in a window that a page opened: that one comes with its opener's.
        let scripts = WKUserContentController()
        let printEvent = UUID().uuidString
        // (The first one: it keeps a wrong size from all the others.)
        scripts.addUserScript(WKUserScript(source: PhoneSizeScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhoneCornerScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhonePlaceScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhoneIcons.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .corner))
        #if DEBUG
        if UserDefaults.standard.string(forKey: "smallvideo") == "made-up" { scripts.addUserScript(WKUserScript(source: Self.madeUpSmallVideo, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .corner)) }
        #endif
        scripts.addUserScript(WKUserScript(source: PhoneVideoScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhonePrintScript.pageSource(event: printEvent), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        scripts.addUserScript(WKUserScript(source: PhonePrintScript.source(event: printEvent), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhoneParts.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .corner))
        scripts.addUserScript(WKUserScript(source: PhoneMarkScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .corner))
        scripts.addUserScript(WKUserScript(source: PageTranslation.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .corner))
        configuration.userContentController = scripts
        web = PageWeb(frame: .zero, configuration: configuration)
        super.init()
        (web as? PageWeb)?.page = self
        // (Before WebKit has drawn its first, empty page in white. `prepareLook`. A window that a page opened may never load anything.)
        if given == nil, model.isDark {
            turning.paper = .some(web.backgroundColor)
            web.backgroundColor = PageTurning.dark
            web.isOpaque = false
        }
        scripts.addScriptMessageHandler(CornerMessages(page: self), contentWorld: .corner, name: PhoneCornerScript.name)
        scripts.add(IconMessages(page: self), contentWorld: .corner, name: PhoneIcons.name)
        scripts.add(VideoMessages(page: self), contentWorld: .corner, name: PhoneVideoScript.name)
        scripts.add(PrintMessages(page: self), contentWorld: .corner, name: PhonePrintScript.name)
        scripts.add(PageTranslation.Messages(translation), contentWorld: .corner, name: PageTranslation.name)
        scripts.addScriptMessageHandler(MarkMessages(page: self), contentWorld: .corner, name: PhoneMarkScript.name)
        scripts.add(PartMessages(page: self), contentWorld: .corner, name: PhoneParts.messageName)
        scripts.add(TurnMessages(page: self), contentWorld: .corner, name: PhoneLookScript.name)
        translation.page = self
        blocking = PhonePageBlocking(model.browser.blocking, controller: scripts, more: { [weak self] url in [self?.partsScript(for: url), self?.lookScript].compactMap { $0 } }) { [weak model] in model?.sidebar[id].flatMap { model?.sidebar.profile(of: $0) }?.id }
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsLinkPreview = true
        web.isFindInteractionEnabled = true
        #if DEBUG
        web.isInspectable = true
        #endif
        // (Above the page's beginning, and it goes up with the page.)
        band.frame = CGRect(x: 0, y: -1000, width: web.scrollView.bounds.width, height: 1000)
        band.autoresizingMask = .flexibleWidth
        band.isUserInteractionEnabled = false
        band.isHidden = true
        web.scrollView.insertSubview(band, at: 0)
        web.scrollView.delegate = self
        // What is in front of the page is said by `keepClear`.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        // Or iOS adds what it keeps free beside the page, and the scroll bar runs through the middle of it (an iPhone Duo's strip).
        web.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        edge.edges = web.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        edge.addTarget(self, action: #selector(swiped))
        web.addGestureRecognizer(edge)
        web.scrollView.panGestureRecognizer.require(toFail: edge)
        web.scrollView.panGestureRecognizer.addTarget(self, action: #selector(panned))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tap.addTarget(self, action: #selector(pressed))
        web.addGestureRecognizer(tap)
        watch(\.url)
        watch(\.title)
        watch(\.isLoading)
        watch(\.estimatedProgress)
        watch(\.canGoBack)
        watch(\.canGoForward)
        watch(\.underPageBackgroundColor)
    }

    private func watch<Value>(_ path: KeyPath<WKWebView, Value>) {
        watching.append(web.observe(path) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } })
    }

    private func refresh() {
        isLoading = web.isLoading
        progress = web.estimatedProgress
        canGoBack = web.canGoBack
        canGoForward = web.canGoForward
        edge.isEnabled = !canGoBack && opener != nil
        paint()
        if !isLoading { pulling.arrived() }
        // The address of the page that is there, never of one that was only asked for (`web.url` says that one at once): a page could
        // otherwise show itself under an address that never answers.
        guard !isOnItsWay, let item = web.backForwardList.currentItem else { return }
        let isElsewhere = url != item.url, isAnother = !PhonePageRules.isSamePage(url, item.url)
        url = item.url
        // (A site can go from page to page without loading one. What is hidden on one of them only is another thing there.)
        if isElsewhere {
            if isAnother { stopAsking() }
            writeParts()
            checkMarks()
        }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let model else { return }
        let title = web.title ?? ""
        model.browser.change { $0.moved(id, to: url, title: title, from: item.initialURL) }
        // (Private: written down nowhere.)
        guard !model.sidebar.isPrivate(website: website), let profile = model.sidebar[id].flatMap({ model.sidebar.profile(of: $0) })?.id else { return }
        if visited != url, !isLoading {
            visited = url
            model.browser.store.visited(url, title: title, profile: profile)
        } else if visited == url {
            model.browser.store.name(url, title, profile: profile)
        }
    }

    /// `page`: the one that names them, which may not be there any more.
    fileprivate func heardIcons(_ icons: Any, of page: URL?) {
        guard let model, !model.sidebar.isPrivate(website: website), let profile = model.sidebar[id].flatMap({ model.sidebar.profile(of: $0) })?.id else { return }
        model.browser.icons.said(icons, page: page, profile: profile)
    }

    // MARK: The whole screen

    /// The page runs on behind what is in front of it, and what it pins to its edges stays clear of that. `least` and `most`: with the site's
    /// name only and with the whole bar, for pages that ask how high the screen is at least (`svh`) and at most (`lvh`).
    /// `card`: how much more the questions about it take. The page goes on that much further, and isn't told of it: it would be laid out anew.
    func keepClear(_ insets: UIEdgeInsets, least: UIEdgeInsets, most: UIEdgeInsets, card: CGFloat = 0) {
        let scroll = web.scrollView, all = UIEdgeInsets(top: insets.top, left: insets.left, bottom: insets.bottom + card, right: insets.right)
        guard web.obscuredContentInsets != insets || scroll.contentInset != all, web.bounds.width > most.left + most.right, web.bounds.height > most.top + most.bottom else { return }
        let old = scroll.contentInset, isAtTop = scroll.contentOffset.y <= -old.top || (scroll.contentOffset.y <= 2 && Date() < nudgedUntil), isAtSide = scroll.contentOffset.x <= -old.left
        let isAtEnd = scroll.contentOffset.y >= scroll.contentSize.height + old.bottom - scroll.bounds.height - 1
        belowEnd = least.bottom
        web.setMinimumViewportInset(least, maximumViewportInset: most)
        web.obscuredContentInsets = insets
        scroll.contentInset = all
        scroll.verticalScrollIndicatorInsets = insets
        if isAtTop, old.top != insets.top {
            scroll.contentOffset.y = -insets.top
            if startsAtTop { holdsTopUntil = Date(timeIntervalSinceNow: 4) }
            // A page that is still loading can put itself in between once more.
            for delay in [0.05, 0.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak scroll] in
                    guard let scroll, scroll.contentInset.top == insets.top, !scroll.isTracking, !scroll.isDecelerating else { return }
                    if scroll.contentOffset.y > -insets.top, scroll.contentOffset.y < 0 { scroll.contentOffset.y = -insets.top }
                }
            }
        }
        // The bar comes back over the last line: that goes up with it.
        if isAtEnd, !isAtTop, all.bottom > old.bottom { scroll.contentOffset.y += all.bottom - old.bottom }
        // The card has gone from under it.
        let end = max(-all.top, scroll.contentSize.height + all.bottom - scroll.bounds.height)
        if all.bottom < old.bottom - 60, scroll.contentOffset.y > end + 1, !scroll.isTracking { scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: !UIAccessibility.isReduceMotionEnabled) }
        if isAtSide, old.left != insets.left { scroll.contentOffset.x = -insets.left }
    }

    /// What is behind the clock where that lies on the page.
    func clockGround(inCorner: Bool) -> Ground { reader != nil ? Ground(color: .paper, isDark: model?.isDark == true) : (inCorner && isCornerFree ? cornerGround : isAtTop ? topGround : nil) ?? ground }

    func stopReading() {
        reading.show()
        if isReading { isReading = false }
    }

    func paint() {
        let color = web.underPageBackgroundColor ?? .systemBackground
        var red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1
        color.resolvedColor(with: web.traitCollection).getRed(&red, green: &green, blue: &blue, alpha: nil)
        let new = Ground(red: red, green: green, blue: blue)
        if new != ground { ground = new }
    }

    // MARK: The corner

    /// Pages whose header couldn't make room, for as long as the app runs: they start below the corner at once.
    private static var crowded: [String: Tone?] = [:]
    /// PDFs and pictures, and which they are: no header, and no script to ask.
    private static var files: [String: String] = [:]
    /// Private pages were among them. (Of the others it is found out again.)
    static func forgetPages() { (crowded, files) = ([:], [:]) }

    /// Nil: a page. Otherwise what it is instead ("application/pdf").
    var kindOfFile: String? { Self.files[pageName(of: web.backForwardList.currentItem?.url)] }
    /// It has no words that could be read out, translated or made larger here.
    var isFile: Bool { url != nil && kindOfFile != nil }

    private func pageName(of url: URL?) -> String { "\(url?.host() ?? "")\(url?.path() ?? "")" }
    private func crowdedName(of url: URL?) -> String { "\(Int(corner?.page ?? 0)) \(pageName(of: url))" }

    /// The phone was opened, closed or turned, or this is the first time.
    func makeRoom(for new: PageCorner?) {
        var new = new
        new?.page = web.bounds.width
        let old = size, now = web.bounds.size
        size = now
        if old.width > 0, now.width > 0, old != now {
            // WebKit can tell a page a wrong size, and never the right one.
            web.callAsyncJavaScript("window.aereSize?.watch()", in: nil, in: .corner)
            // The line that is read stays where it is.
            if abs(old.width - now.width) >= 1 { web.callAsyncJavaScript("window.aerePlace?.turned()", in: nil, in: .corner) }
        }
        guard corner != new, web.bounds.width > 0 else { return }
        corner = new
        startCorner()
        let value: Any = cornerForScript ?? NSNull()
        web.callAsyncJavaScript("window.aereCorner?.start(corner)", arguments: ["corner": value], in: nil, in: .corner)
    }

    /// Calls back once WebKit has drawn the page as wide as it is now, or takes too long. It can call twice.
    func whenLaidOut(_ done: @escaping @MainActor () -> Void) {
        let insets = web.obscuredContentInsets, width = web.bounds.width
        web.callAsyncJavaScript(PhonePlaceScript.laidOut, arguments: ["widths": [width, width - insets.left - insets.right].map(Double.init)], in: nil, in: .corner) { _ in done() }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            done()
        }
    }

    private func startCorner() {
        (toneTurn, toneCommit) = (turn, commits)
        cornerTone = nil
        isCornerFree = known == nil
        paintTop(known ?? nil)
    }

    /// What was found out about this page before: it starts below the corner, with that color. Nil: nothing, so its script is asked.
    private var known: Tone?? {
        guard let corner else { return nil }
        let url = web.backForwardList.currentItem?.url
        if Self.files[pageName(of: url)] != nil { return .some(nil) }
        if let found = Self.crowded[crowdedName(of: url)] { return .some(found) }
        return corner.isRow ? .some(nil) : nil
    }

    /// The new page is there without having said anything. (`isLate`. Otherwise its script has only asked, and says more once the page has drawn something.)
    fileprivate func arrive(isLate: Bool = false) {
        if !isLate { hasAsked = true }
        guard isArriving, isLate || corner == nil else { return }
        isArriving = false
        startCorner()
    }

    private func paintTop(_ new: Tone?) {
        topTone = new
        band.backgroundColor = topGround.map { UIColor($0.color) }
        band.isHidden = new == nil
    }

    /// The color it begins with, for as long as it is pulled down. (Where it starts below the clock that is there already.)
    func goesOnAbove(_ tone: Tone?) {
        guard topTone == nil else { return }
        band.backgroundColor = tone.map { UIColor($0.ground(turn).color) }
        band.isHidden = tone == nil
    }

    /// The script's answer is on its way when it has asked. When not, or when it takes too long, the page takes its place without it.
    private func arriveSoon() {
        guard isArriving, hasAsked else { return arrive(isLate: true) }
        let page = web.backForwardList.currentItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if let self, web.backForwardList.currentItem === page { arrive(isLate: true) }
        }
    }

    fileprivate var cornerForScript: [String: Any]? {
        guard let corner else { return nil }
        return PhoneCornerScript.corner(width: corner.width, height: corner.height, isLeft: corner.isLeft, page: corner.page, isKnown: known != nil, isRow: corner.isRow)
    }

    fileprivate func heard(isFree: Bool, isAtTop: Bool, color: [Double]?, address: String, width: Double) {
        // Said about the page before, or before the phone was folded.
        let url = web.backForwardList.currentItem?.url, name = crowdedName(of: url)
        guard let corner, abs(corner.page - width) < 1, let there = URL(string: address), pageName(of: there) == pageName(of: url) else { return }
        let new = Tone(color, most: 255)
        let wasArriving = isArriving
        isArriving = false
        (toneTurn, toneCommit) = (turn, commits)
        if isFree {
            Self.crowded.removeValue(forKey: name)
            if !isCornerFree { isCornerFree = true }
            if topTone != nil { paintTop(nil) }
            cornerTone = new
        } else {
            // (Scrolled on, its beginning can't be asked for its color.)
            let kept = isAtTop ? new : new ?? Self.crowded[name] ?? nil
            // (One that only changed its address was never tried under the new one.)
            if isCornerFree || wasArriving || Self.crowded[name] != nil { Self.crowded[name] = .some(kept) }
            if isCornerFree { isCornerFree = false }
            paintTop(kept)
        }
    }

    @objc private func swiped() {
        guard edge.state == .ended, abs(edge.translation(in: web).x) > 60, let model, model.isInFront(self) else { return }
        model.touched(self)
        model.back()
    }

    @objc private func pressed() {
        tapped = Date()
        model?.touched(self)
    }

    // MARK: Going

    func load(_ url: URL) {
        didTryPlain = false
        go(to: url)
    }

    /// As it was left, with what is behind Back.
    func restore(_ state: Data, at address: URL?) {
        url = address
        isRestoring = true
        web.interactionState = state
        // A newer iOS may not read it any more.
        if web.backForwardList.currentItem == nil, let address { load(address) }
    }

    /// For `restore`. Nil: it never got anywhere.
    var place: Data? { forgetsPlace || web.backForwardList.currentItem == nil ? nil : web.interactionState as? Data }

    private func go(to url: URL) {
        problem = nil
        failed = nil
        isRestoring = false
        isOnItsWay = true
        self.url = url
        opensByPerson = true
        web.load(URLRequest(url: url))
    }

    func reload() {
        if let failed { load(failed) } else if web.backForwardList.currentItem == nil, let url { load(url) } else { web.reload() }
        problem = nil
    }

    /// Nobody asked for it: what a form led to isn't sent again.
    func reloadByItself() {
        isRestoring = web.backForwardList.currentItem != nil
        reload()
    }

    /// Back from "didn't open" to the page that was there before.
    var hasPageBehindProblem: Bool { problem != nil && isDrawn }
    func leaveProblem() {
        problem = nil
        failed = nil
        isOnItsWay = false
        isRestoring = false
        refresh()
    }

    /// It is on screen again. iOS may have ended it meanwhile.
    func showAgain() {
        stopReading()
        findText()
        guard hasCrashed else { return }
        hasCrashed = false
        reloadByItself()
    }

    /// The tab is closed or its page isn't kept.
    func end() {
        answer(nil)
        stopAsking()
        stopMarking()
        isOver = true
        translation.reset()
        if model?.listener.tab == id { model?.listener.stop() }
        if video == .small { web.closeAllMediaPresentations {} }
        watching = []
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }

    // MARK: The small video window

    fileprivate func heardVideo(_ news: [String: Any], in frame: WKFrameInfo) {
        guard !isOver, let id = news["id"] as? String else { return }
        // (A page can't reach this script's world, but one with a thousand frames has a thousand of them.)
        guard videos[id] != nil || videos.count < 50 else { return }
        videos[id] = (news["state"] as? String).flatMap(PhoneVideoScript.State.init(rawValue:)).map { FrameVideo(state: $0, frame: frame) }
        video = .most(videos.values.lazy.map { $0.state })
        guard news["isBack"] as? Bool == true, let model, !model.onScreen.contains(self.id), model.sidebar[self.id] != nil else { return }
        // iOS's button in the small window: back to where it plays. A page can end the window itself, and nothing says who did: so it can't bring itself back again and again.
        guard !cameBack else { return model.say("The video is back in its tab", button: "Show") { [weak model, id = self.id] in model?.show(id) } }
        model.sheet = nil
        model.show(self.id)
        cameBack = true
    }

    /// `isLeaving`: another tab comes on screen. iOS only takes a video out of a page that is in a window, so this one goes behind everything for a moment.
    func shrinkVideo(isLeaving: Bool = false) {
        guard let state = video, state != .small, !isLeaving || state == .heard else { return }
        if isLeaving, let window = web.window {
            Task { [weak self] in
                // (Until then the other page fades in over it, `PageScreen`.)
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, !isOver, model?.onScreen.contains(id) != true else { return }
                window.insertSubview(web, at: 0)
                // (It says so when it is asked for, before iOS has begun.)
                for _ in 0..<20 where video != .small { try? await Task.sleep(for: .milliseconds(100)) }
                // (iOS's own movement into the corner.)
                try? await Task.sleep(for: .milliseconds(1500))
                if web.superview === window { web.removeFromSuperview() }
            }
        }
        guard let frame = videos.values.first(where: { $0.state == state })?.frame else { return }
        // (WebKit takes what an app runs in a page as the person's own press, which this is.)
        web.callAsyncJavaScript("window.aereVideo?.shrink()", in: frame, in: .corner)
    }

    #if DEBUG
    /// The simulator has no small window: `-smallvideo made-up` says yes to all of it, and shows none. A page's own event "giveback" is iOS's button in it.
    private static let madeUpSmallVideo = """
        (() => {
          const modes = new WeakMap(), all = HTMLVideoElement.prototype;
          const turn = (video, mode) => setTimeout(() => { if ((modes.get(video) ?? "inline") === mode) return; modes.set(video, mode); video.dispatchEvent(new Event("webkitpresentationmodechanged")); }, 300);
          Object.defineProperty(all, "webkitPresentationMode", { configurable: true, get() { return modes.get(this) ?? "inline"; } });
          all.webkitSupportsPresentationMode = () => true;
          all.webkitSetPresentationMode = function (mode) { turn(this, mode); };
          document.addEventListener("giveback", () => { for (const video of document.querySelectorAll("video")) turn(video, "inline"); });
        })();
        """
    #endif

    fileprivate func forgetVideos() {
        videos = [:]
        video = nil
    }

    /// (Not only the frame that says it has a small one: gone and back at once, that isn't here yet.)
    func growVideo() {
        cameBack = false
        for video in videos.values { web.callAsyncJavaScript("window.aereVideo?.grow()", in: video.frame, in: .corner) }
    }

    // MARK: What is done to a page

    var isPrivate: Bool { model?.sidebar.isPrivate(website: website) == true }

    func run(_ script: String, _ arguments: [String: Any] = [:]) async -> Any? { try? await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .corner) }
    func say(_ text: String) { if model?.isInFront(self) == true { model?.say(text) } }

    func setText(_ size: Int) {
        textSize = size
        model?.textSizes.set(size, for: web.backForwardList.currentItem?.url, isPrivate: isPrivate)
        writeText()
    }

    /// What the site has now. (Always written: a page that comes back with Back has the size it was left with.)
    private func findText() {
        textSize = model?.textSizes.of(web.backForwardList.currentItem?.url, isPrivate: isPrivate) ?? 100
        writeText()
    }

    private func writeText() {
        web.callAsyncJavaScript(Self.textScript, arguments: ["size": textSize], in: nil, in: .corner)
    }

    /// What is at `url`, as a file, with what the site knows of the person.
    func fetch(_ url: URL) {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        Task { [weak self] in
            guard let self else { return }
            let download = await web.startDownload(using: request)
            model?.downloads.take(download, website: website, isPrivate: !web.configuration.websiteDataStore.isPersistent)
        }
    }

    /// False: there is no room for it.
    func keepFile(_ data: Data, named name: String) -> Bool {
        guard let model, let id = model.downloads.files.add(data, named: "\(name).pdf", website: website, isPrivate: isPrivate), let file = model.downloads.files[id] else { return false }
        model.arrived(file)
        return true
    }

    // MARK: Reader

    func lookForArticle() {
        let commit = commits
        Task { [weak self] in
            guard let self, problem == nil else { return }
            let has = await run(ReaderExtraction.availabilityScript) as? Bool == true
            if commit == commits, has != hasArticle { hasArticle = has }
        }
    }

    func article() async -> ReaderContent? {
        guard let found = await run(ReaderExtraction.extractionScript) as? [String: Any], let content = ReaderContent(json: found), !content.blocks.isEmpty else { return nil }
        return content
    }

    /// What the bar has for this page alone ends.
    func putDown() {
        stopHiding()
        stopAsking()
        stopMarking()
    }

    func openReader() {
        let commit = commits
        Task { [weak self] in
            guard let self else { return }
            let content = await article()
            guard commit == commits, problem == nil else { return }
            guard let content else { return model?.say("Reader found no article here") ?? () }
            stopReading()
            // (What plays or is written there goes on, unseen: only the keyboard goes.)
            web.endEditing(true)
            putDown()
            reader = content
        }
    }

    func closeReader() {
        guard reader != nil else { return }
        reader = nil
        stopReading()
    }
    /// Read down, the bar gives way here as over a page.
    func readerMoved(to offset: CGFloat, end: CGFloat, isTouched: Bool) {
        guard reader != nil else { return }
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return stopReading() }
        reading.moved(to: offset, end: end, isTouched: isTouched)
        if isReading != reading.isReading { isReading = reading.isReading }
    }
    /// The page's words are others now.
    func refreshReader() { if reader != nil { openReader() } }

    // MARK: Finding

    /// iOS's own box for it, above the keyboard.
    func find() {
        putDown()
        // It looks in the page.
        closeReader()
        Task { [weak self] in
            // The menu it was asked for in goes first.
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, web.window != nil, problem == nil else { return }
            // Empty: iOS puts the old word there and writes the new one behind it.
            web.findInteraction?.searchText = ""
            web.findInteraction?.presentFindNavigator(showingReplace: false)
            watchFinding()
        }
    }

    /// Nothing says when it is closed.
    func watchFinding() {
        guard !isFinding, web.findInteraction?.isFindNavigatorVisible == true else { return }
        isFinding = true
        Task { [weak self] in
            while let self, let find = web.findInteraction, find.isFindNavigatorVisible {
                if web.window == nil { find.dismissFindNavigator() }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.isFinding = false
        }
    }

    // MARK: Questions

    /// One box at a time, and only for the page that is on screen: another one can't talk over it.
    var mayAsk: Bool { question == nil && !isSilenced && model?.isInFront(self) == true && model?.asked == nil && model?.canAsk == true }

    private func ask(_ kind: Question.Kind, title: String, text: String) async -> String? {
        guard mayAsk || model?.screen == .menu && model?.page === self && question == nil && !isSilenced, !isAboutToAsk else { return nil }
        // A menu is open, or the box before this one is still leaving: another one wouldn't come up, or with the old one's words.
        isAboutToAsk = true
        let commit = commits
        for _ in 0..<50 where (BrowserModel.isPresenting || model?.screen == .menu) && commit == commits { try? await Task.sleep(for: .milliseconds(200)) }
        isAboutToAsk = false
        guard mayAsk, commit == commits, !BrowserModel.isPresenting else { return nil }
        asked += 1
        return await withCheckedContinuation { done in
            question = Question(kind: kind, title: title, text: text, canSilence: asked > 2) { done.resume(returning: $0) }
        }
    }

    /// `id`: of the box that was answered. Another one may be there by now.
    func answer(_ text: String?, to id: UUID? = nil) {
        guard id == nil || id == question?.id else { return }
        let asked = question
        question = nil
        asked?.answer(text)
    }

    /// It went away without a button: after the button's own answer, if there was one.
    func dismissed(_ gone: UUID?) {
        Task { if question?.id == gone { answer(nil) } }
    }

    func logIn(_ name: String, _ password: String, to id: UUID) {
        guard id == question?.id else { return }
        typed = (name, password)
        answer("", to: id)
    }

    func silence(_ id: UUID) {
        guard id == question?.id else { return }
        isSilenced = true
        answer(nil, to: id)
    }

    private func host(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin.host
        return origin.isEmpty ? "This page" : origin
    }

    private func fail(_ error: any Error) {
        isOnItsWay = false
        settle()
        let error = error as NSError
        // (WebKit's own errors have the same numbers in another domain; those are "it became a download" and "stopped by us".)
        let isNetwork = error.domain == NSURLErrorDomain
        let address = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? web.url ?? url
        guard isNetwork, let problem = PhonePageRules.problem(code: error.code, host: PhonePageRules.shownHost(address)) else { return refresh() }
        if !didTryPlain, let address, let plain = PhonePageRules.plainAddress(for: address, code: error.code) {
            didTryPlain = true
            return go(to: plain)
        }
        failed = address
        url = address
        self.problem = problem
        refreshStateOnly()
    }

    /// What was on its way didn't come. (Unless the next is already: that one has its rules.)
    fileprivate func settle() {
        guard !web.isLoading else { return }
        blocking?.settle(at: web.backForwardList.currentItem?.url)
        settleLook()
    }

    private func refreshStateOnly() {
        isLoading = web.isLoading
        canGoBack = web.canGoBack
        canGoForward = web.canGoForward
        pulling.arrived()
    }
}

// MARK: - The corner

/// Where the camera of a closed iPhone Duo is, in the page's upper left or right.
struct PageCorner: Equatable {
    let width: CGFloat
    let height: CGFloat
    let isLeft: Bool
    /// The clock has the whole row above the page: only the color the page starts with is of interest.
    var isRow = false
    /// How wide the page is.
    var page: CGFloat = 0
}

extension WKContentWorld {
    /// The page can't see or call what is in it.
    static let corner = WKContentWorld.world(name: PhoneCornerScript.name)
}

/// WebKit keeps whoever it tells, and a page keeps WebKit: so not the page itself.
private final class CornerMessages: NSObject, WKScriptMessageHandlerWithReply {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let page, message.frameInfo.isMainFrame else { return (nil, nil) }
        if let news = message.body as? [String: Any] {
            page.heard(isFree: news["isFree"] as? Bool ?? false, isAtTop: news["isAtTop"] as? Bool ?? false, color: news["color"] as? [Double],
                       address: news["address"] as? String ?? "", width: news["page"] as? Double ?? 0)
            return (nil, nil)
        }
        page.arrive()
        return (page.cornerForScript, nil)
    }
}

private final class IconMessages: NSObject, WKScriptMessageHandler {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        let origin = message.frameInfo.securityOrigin
        page?.heardIcons(message.body, of: PhoneIcons.page(scheme: origin.protocol, host: origin.host, port: origin.port))
    }
}

private final class VideoMessages: NSObject, WKScriptMessageHandler {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let news = message.body as? [String: Any] else { return }
        page?.heardVideo(news, in: message.frameInfo)
    }
}

// MARK: - Reading

extension TabPage: UIScrollViewDelegate {
    /// The clock was pressed.
    func scrollViewShouldScrollToTop(_ scroll: UIScrollView) -> Bool {
        web.callAsyncJavaScript("window.aerePlace?.stop()", in: nil, in: .corner)
        return true
    }

    func scrollViewDidScroll(_ scroll: UIScrollView) {
        // (Which calls this again.)
        if pulling.keep(scroll) { return }
        // When the room above a page goes while it is still growing, WebKit scrolls it on once, by hundreds of points (Amazon on an open iPhone Duo, iOS 27.3).
        if scroll.isTracking || scroll.isDecelerating { holdsTopUntil = .distantPast; nudgedUntil = .distantPast }
        // Some old phone pages scroll on by a point once they are there, to hide the address bar (cart.microcenter.com). That is still the top.
        if scroll.contentInset.top > 0, Date() < nudgedUntil, scroll.contentOffset.y >= 0, scroll.contentOffset.y <= 2 {
            scroll.contentOffset.y = -scroll.contentInset.top
            return
        }
        if scroll.contentOffset.y > -scroll.contentInset.top + 1, Date() < holdsTopUntil {
            holdsTopUntil = .distantPast
            scroll.contentOffset.y = -scroll.contentInset.top
            return
        }
        let isUp = scroll.contentOffset.y < -scroll.contentInset.top / 2 + 1
        if isAtTop != isUp { isAtTop = isUp }
        // (Under Reader the page may still move by itself.)
        guard reader == nil else { return }
        // Who can't see the page finds the bar where it always is.
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return stopReading() }
        guard !isFold else { return }
        let inset = scroll.contentInset
        reading.moved(to: scroll.contentOffset.y + inset.top, end: scroll.contentSize.height + inset.top + belowEnd - scroll.bounds.height, isTouched: scroll.isTracking || scroll.isDecelerating)
        if isReading != reading.isReading { isReading = reading.isReading }
    }
}

extension TabPage {
    func scrollViewWillBeginDragging(_ scroll: UIScrollView) {
        model?.touched(self)
        pulling.began(scroll)
    }

    /// Pulled down from its top, a page that lies over a pinned tab goes.
    func scrollViewDidEndDragging(_ scroll: UIScrollView, willDecelerate: Bool) {
        if isFold, scroll.contentOffset.y < -scroll.contentInset.top - 70 { model?.closeFold() }
        pulling.ended(scroll, rolls: willDecelerate)
    }

    func scrollViewWillEndDragging(_ scroll: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) { pulling.willEnd(scroll, target: target) }

    func scrollViewDidEndDecelerating(_ scroll: UIScrollView) { pulling.rested() }

    @objc fileprivate func panned() { pulling.panned(web.scrollView) }
}

extension TabPage: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { recognizer === tap }
}

// MARK: - Where it goes

extension TabPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload { return (.download, preferences) }
        let isDesktop = model?.isDesktop == true
        preferences.preferredContentMode = isDesktop ? .desktop : .mobile
        if action.targetFrame?.isMainFrame == true {
            let scroll = web.scrollView, isAtTop = scroll.contentOffset.y <= -scroll.contentInset.top + 1
            startsAtTop = !isRestoring && action.navigationType != .backForward && (action.navigationType != .reload || isAtTop) && action.request.url?.fragment() == nil
        }
        // (No target: a new window. `createWebViewWith` decides about that one.)
        switch PhonePageRules.answer(for: action.request.url, isTouched: isTouched(action)) {
        case .load:
            let request = action.request
            if let url = request.url, action.targetFrame?.isMainFrame == true, request.httpMethod ?? "GET" == "GET", !isRestoring {
                // (Pressed by the person: a page that goes somewhere by itself does that in its own tab.)
                if action.navigationType == .linkActivated, isTouched(action), followed != tapped, model?.openFold(url, from: self) == true { return (.cancel, preferences) }
                if isFold, model?.takesBack(url, from: self) == true { return (.cancel, preferences) }
            }
            // (Only for another page: the one that is there keeps what it began with.)
            let isPage = action.targetFrame?.isMainFrame == true && (isRestoring || action.navigationType == .reload || !PhonePageRules.isWithinPage(to: request.url, from: web.backForwardList.currentItem?.url))
            if isPage {
                web.customUserAgent = isDesktop ? Self.desktopAgent : nil
                if action.navigationType == .linkActivated { followed = tapped }
                if isTouched(action) { opensByPerson = true }
            }
            // What a form led to is only sent again when the person asks for it, never because the app started. (The Mac's lesson 312.)
            // One that the person sends off meanwhile, from the page that is still there, does go.
            if isRestoring, action.targetFrame?.isMainFrame == true, action.navigationType != .formSubmitted, action.navigationType == .formResubmitted || request.httpMethod?.uppercased() == "POST", let url = request.url {
                load(url)
                return (.cancel, preferences)
            }
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true, request.httpMethod ?? "GET" == "GET",
               PhonePageRules.isLeft(to: request.url, from: web.backForwardList.currentItem?.url) {
                webView.load(request)
                return (.cancel, preferences)
            }
            if isPage, let blocking {
                await model?.browser.blocking.ready()
                // (Only what is asked for anew: not Back, and nothing a form sends.)
                if !isRestoring, ![.backForward, .formSubmitted, .formResubmitted].contains(action.navigationType), request.httpMethod ?? "GET" == "GET", let url = request.url, let cleaned = blocking.cleaned(url) {
                    var request = request
                    request.url = cleaned
                    webView.load(request)
                    return (.cancel, preferences)
                }
                prepareLook(for: request.url, isBack: action.navigationType == .backForward)
                blocking.prepare(for: request.url)
            }
            return (.allow, preferences)
        case .refuse: return (.cancel, preferences)
        case .ask(let url):
            // Answered at once: the page doesn't wait for the person.
            Task { await self.leave(to: url) }
            return (.cancel, preferences)
        }
    }

    /// The person's own press, or what a script does right after it, often in a hidden frame. (Not `.linkActivated`: a script can press its own link.
    /// VoiceOver's press is no touch, so there the page itself may ask, but no frame in it.)
    private func isTouched(_ action: WKNavigationAction) -> Bool {
        if Date().timeIntervalSince(tapped) < 3 { return true }
        return action.sourceFrame.isMainFrame && action.targetFrame?.isMainFrame != false && (UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning)
    }

    private func leave(to url: URL) async {
        let words = PhonePageRules.question(for: url, from: web.url)
        // One press asks once. After the answer it takes another press, or with VoiceOver a few seconds.
        guard tapped > answered || Date().timeIntervalSince(answered) > 5, mayAsk else { return }
        let commit = commits
        guard await ask(.leave(url), title: words.title, text: words.detail) != nil else {
            // (Unless the box went because another page came.)
            if commit == commits { answered = Date() }
            return
        }
        // (Not there: the site may offer the shop's page for it next.)
        if await UIApplication.shared.open(url) { answered = Date() } else { model?.say("No app on this iPhone opens that") }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let isFile = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        guard !isFile, response.canShowMIMEType else { return .download }
        // A PDF or a picture has no header, and no script runs in it.
        if response.isForMainFrame { lookIsNext() }
        if response.isForMainFrame { fileKind = response.response.mimeType.flatMap { ["text/html", "application/xhtml+xml"].contains($0) ? nil : $0 } }
        return .allow
    }

    /// A box for a name and password. "Cancel" shows what the site says then.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard [NSURLAuthenticationMethodDefault, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(space.authenticationMethod), !space.isProxy() else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let hasFailed = challenge.previousFailureCount > 0
        guard challenge.previousFailureCount < 3,
              let words = PhonePageRules.login(scheme: space.protocol, host: space.host, port: space.port, page: web.url, hasFailed: hasFailed) else { return completionHandler(.useCredential, nil) }
        Task {
            guard await ask(.login(name: hasFailed ? lastName : ""), title: words.title, text: words.detail) != nil, let typed else { return completionHandler(.useCredential, nil) }
            self.typed = nil
            lastName = typed.name
            // Until the app is closed. Aere doesn't write it down.
            completionHandler(.useCredential, URLCredential(user: typed.name, password: typed.password, persistence: .forSession))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isOnItsWay = true
        problem = nil
        // The bar has the line that says something is coming, and where the person is now has to be plain to see.
        stopReading()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        followed = nil
        isOnItsWay = false
        isRestoring = false
        holdsTopUntil = .distantPast
        nudgedUntil = startsAtTop ? Date(timeIntervalSinceNow: 10) : .distantPast
        isDrawn = true
        commits += 1
        if opensByPerson { prints.personOpenedPage() }
        opensByPerson = false
        pulling.forgetSite()
        whenLaidOut { [weak self] in self?.pulling.drawn() }
        (reader, hasArticle) = (nil, false)
        translation.reset()
        findText()
        // (One that comes back with Back is as it was left, with the glass over it.)
        (isHiding, justHidden) = (false, [])
        stopAsking()
        stopMarking()
        Task { _ = await run("window.aereParts?.stop()") }
        writeParts()
        model?.listener.moved(id, to: webView.backForwardList.currentItem?.url)
        // It was for the page before.
        if isFinding { web.findInteraction?.dismissFindNavigator() }
        failed = nil
        problem = nil
        let isFile = fileKind != nil, name = pageName(of: web.backForwardList.currentItem?.url)
        Self.files[name] = fileKind
        fileKind = nil
        isArriving = true
        hasAsked = false
        if isFile { arrive(isLate: true) }
        lookArrived(isFile: isFile)
        blocking?.arrived(at: web.url)
        // (What a form led to: the page it is over is signed in by now.)
        if isFold, let url = web.url { model?.cameBack(to: url, from: self) }
        // A box of the page that is gone.
        answer(nil)
        let host = web.backForwardList.currentItem?.url.host()
        if host != committedHost {
            committedHost = host
            asked = 0
            isSilenced = false
        }
        refresh()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        arriveSoon()
        lookIsDue()
        refresh()
        lookForArticle()
        translation.look()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        arriveSoon()
        fail(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        followed = nil
        fail(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        answer(nil)
        putDown()
        isDrawn = false
        // Once by itself. A page that ends again within a minute would go on doing so.
        if model?.onScreen.contains(id) == true, UIApplication.shared.applicationState == .active {
            if Date().timeIntervalSince(lastCrash) > 60 { reloadByItself() } else {
                failed = web.url ?? url
                problem = .keepsStopping
            }
            lastCrash = Date()
        } else { hasCrashed = true }
        forgetVideos()
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { becameFile(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { becameFile(download) }
}

extension TabPage {
    private func becameFile(_ download: WKDownload) {
        isOnItsWay = false
        settle()
        // (The Space may be gone already.)
        model?.downloads.take(download, website: website, isPrivate: !web.configuration.websiteDataStore.isPersistent)
        refresh()
        guard web.backForwardList.currentItem == nil else { return }
        // A window or tab that was opened only for the file has nothing to show, and would get the file again at the next start.
        if opener != nil { webViewDidClose(web) } else { model?.closeEmpty(id) }
    }
}

// MARK: - What it asks

extension TabPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        switch PhonePageRules.answer(for: action.request.url ?? URL(string: "about:blank"), isTouched: isTouched(action)) {
        case .load:
            if action.navigationType == .linkActivated, action.request.httpMethod ?? "GET" == "GET", let url = action.request.url, model?.takePath(url, from: self) == true { return nil }
            return model?.makePage(for: configuration, from: self)?.web
        case .refuse: return nil
        case .ask(let url):
            Task { await self.leave(to: url) }
            return nil
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        // Only a window a page opened may be closed by a page.
        guard let opener else { return }
        if isPrinting { return closesAfterPrint = true }
        if model?.page === self, model?.sidebar[opener] != nil { model?.show(opener) }
        model?.closeEmpty(id)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(.alert, title: "\(host(of: frame)) says", text: PhonePageRules.dialog(message))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(.confirm, title: "\(host(of: frame)) asks", text: PhonePageRules.dialog(message)) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(.prompt(defaultText ?? ""), title: "\(host(of: frame)) asks", text: PhonePageRules.dialog(prompt))
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement element: WKContextMenuElementInfo, completionHandler: @escaping @MainActor @Sendable (UIContextMenuConfiguration?) -> Void) {
        guard let url = element.linkURL, PhonePageRules.answer(for: url, isTouched: false) == .load else { return completionHandler(nil) }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            let open = UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { _ in
                guard let self, let model = self.model else { return }
                if !model.takePath(url, from: self, behind: true) { model.open(url, behind: true) }
            }
            return UIMenu(children: [open] + suggested)
        })
    }
}
