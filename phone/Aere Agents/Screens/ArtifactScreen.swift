//
//  ArtifactScreen.swift
//  Aere Agents
//
//  Something an agent made, opened (docs/features/artifacts.md, "On the iPhone"). Its files stay on the Mac and come from there one by one. What
//  agents make is untrusted: the view is held to the Mac's own rules for it (`ArtifactRules`), and a link in it opens nothing before the person
//  has read where it leads.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import Network
import SwiftUI
import UIKit
import WebKit

struct ArtifactScreen: View {
    let link: PhoneLink
    let project: UUID
    /// Or the project itself: opened from its list.
    let chat: UUID
    let artifact: UUID
    /// The version on screen, and one that comes over it.
    @State private var pages: [ArtifactPage] = []
    /// Where a link that was pressed leads.
    @State private var leads: URL?
    @State private var isSharing = false
    @State private var showsCoverage = false
    /// A design's frame that is tried.
    @State private var played: ArtifactPage?
    /// An older version the person looks at. Nil: the newest, also the next one. (`AppModel.pickedVersions` has it for the screen that comes after this one.)
    @State private var picked: Int?
    private let app = AppModel.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.homeRoom) private var room
    @Environment(\.barLift) private var lift
    @Environment(\.isOverKeyboard) private var isOverKeyboard
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(link: PhoneLink, project: UUID, chat: UUID, artifact: UUID, picked: Int?) {
        (self.link, self.project, self.chat, self.artifact) = (link, project, chat, artifact)
        _picked = State(initialValue: picked)
    }

    private var place: Page { .artifact(mac: link.id, project: project, chat: chat, artifact) }
    private var isFromList: Bool { chat == project }
    /// Nobody says anything of it here any more.
    private var isPlaceGone: Bool { isFromList ? project != RemoteWire.noProject && link.isFresh && link.project(project) == nil : link.gone.contains(chat) }
    private var item: RemoteArtifactItem? { link.artifacts(of: project).first { $0.id == artifact } }

    var body: some View {
        let one = link.artifacts.item(artifact, in: chat), title = item?.title ?? one.about?.title ?? "Artifact", canShare = pages.contains(where: \.isThere)
        let isPlaceGone = isPlaceGone, isGone = one.isGone || isPlaceGone
        let currentCanvas = pages.last(where: \.isThere).flatMap { $0.design != nil && Self.usesCanvas($0.about) && $0.about.kind != ArtifactRules.slides ? $0 : nil }
        let showsModePalette = !isGone && currentCanvas != nil && !isOverKeyboard
        let paletteInset = max(8, Floating.belowBar(room) + lift + 8 - room)
        let dockBelow = max(0, (room + paletteInset + CanvasModeToggle.height + 10) - max(14, room))
        ZStack {
            if isGone { GoneView(text: isPlaceGone ? "This \(isFromList ? "project" : "chat") isn\u{2019}t on \(link.name) any more." : "\(title) was deleted on \(link.name).").transition(.opacity) } else {
                ForEach(pages) { ArtifactView(page: $0, below: showsModePalette ? dockBelow : lift, hostModeBar: showsModePalette, asks: { leads = $0 }, comes: comes).opacity($0.isThere ? 1 : 0).accessibilityHidden(!$0.isThere).ignoresSafeArea(.container, edges: .bottom).transition(.opacity) }
                if !canShare { waiting(one).transition(.opacity) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isGone {
                let shownAbout = about(one)
                let shownVersion = shownAbout?.version
                let shownStamp = shownVersion.flatMap { ver in
                    one.about?.versions?.first(where: { $0.version == ver })?.stamp ?? (ver == one.about?.version ? one.about?.stamp : nil)
                }
                let coverage = shownVersion.flatMap { ver in
                    one.about?.coverage.flatMap { cov in
                        !cov.isComplete && cov.matches(version: ver, stamp: shownStamp, latestVersion: one.about?.version) ? cov : nil
                    }
                }
                if let coverage {
                    let canvasPages = currentCanvas?.design?.pages ?? []
                    Button {
                        showsCoverage = true
                    } label: {
                        Text(verbatim: coverage.pillText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.card, in: Capsule())
                            .overlay { Capsule().strokeBorder(Color.line, lineWidth: 1) }
                    }
                    .buttonStyle(.press)
                    .accessibilityIdentifier("aere.artifact.coverage")
                    .accessibilityLabel("Spec coverage \(coverage.matched) of \(coverage.total)")
                    .popover(isPresented: $showsCoverage) {
                        ArtifactCoverageChecklist(coverage: coverage)
                    }
                    .padding(.top, canvasPages.count >= 2 ? 44 : 10)
                    .padding(.trailing, 14)
                    .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if showsModePalette, let design = currentCanvas?.design {
                CanvasModeToggle(
                    mode: design.mode,
                    commentCount: design.commentCount,
                    zoomPercent: design.zoomPercent,
                    onSelect: { design.setMode($0) },
                    onResetZoom: { design.resetZoom() }
                )
                .padding(.bottom, paletteInset)
                .transition(isCalm ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(isCalm ? .fade : Feel.quiet.animation, value: showsModePalette)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.fade, value: isGone)
        .animation(.fade, value: canShare)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                TopLine(title: title, rename: app.naming == Naming(chat: artifact, place: .top) ? { app.rename(artifact: artifact, of: project, $0, on: link) } : nil) { item.map { app.acts(for: $0, of: project, on: link, in: .top) } ?? [] }
                if !isGone, let design = currentCanvas?.design, design.pages.count >= 2 {
                    CanvasPageTabs(pages: design.pages, active: design.activePage ?? design.pages.first ?? "") { picked in
                        design.setPage(picked)
                    }
                }
            }
        }
        .onPaper()
        .navigationTitle(title)
        .toolbar(.hidden, for: .navigationBar)
        .alert(leads.map(PhoneText.site) ?? "", isPresented: Binding { leads != nil } set: { if !$0 { leads = nil } }, presenting: leads) { url in
            Button("Open") { openURL(url) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: PhoneText.address($0)) }
        .inkQuestion()
        .coversPages(leads != nil || played != nil)
        .watching(isFromList ? nil : chat, on: link)
        // Again when the chat was left and is looked at anew: what was known of it is gone then.
        .task(id: "\(ObjectIdentifier(one)) \(link.isOn)") {
            guard !isPlaceGone, link.isOn || one.about == nil else { return }
            await one.look()
            // (A new version that broke down behind the one on screen is tried again.)
            if canShare { show(one) }
        }
        .onChange(of: "\(one.about?.version ?? 0) \(one.about?.stamp ?? "") \(picked ?? 0) \(isGone)", initial: true) { show(one) }
        // What stands on a design, and whether it can be changed from here now.
        .onChange(of: one.about) { pages.last?.design?.follow() }
        .onChange(of: link.mayEditArtifacts(of: project)) { pages.last?.design?.follow() }
        .fullScreenCover(item: $played) { PlayScreen(page: $0) }
        .onChange(of: "\(isSharing) \(title) \(pages.last(where: \.isThere)?.version ?? 0)", initial: true) { app.shares[place] = canShare && !isSharing ? shares(one) : nil }
        .onChange(of: "\(one.about?.versions?.map(\.version) ?? []) \(pages.last?.version ?? 0) \(isGone)", initial: true) { app.versions[place] = isGone ? nil : versions(one) }
        // Nothing is taken back when this goes: an iPhone Duo that is turned or folded makes a new screen for the same page, and iOS may say that one
        // went when it didn't. `AppModel` forgets it with the page.
        .onAppear {
            app.shares[place] = canShare && !isSharing ? shares(one) : nil
            app.versions[place] = isGone ? nil : versions(one)
        }
    }

    /// True when the host serves this artifact on the unified pan/zoom canvas (compatible with both new and older hosts).
    private static func usesCanvas(_ about: RemoteArtifact) -> Bool {
        ArtifactRules.isDesign(about.kind) || (ArtifactRules.usesCanvas(about.kind) && about.view == ArtifactRules.viewFile)
    }

    /// The new version is made ready behind the one on screen.
    private func show(_ one: PhoneArtifact) {
        guard !one.isGone, !isPlaceGone else { return pages = [] }
        // (The chat was left and is looked at anew: what is on screen stays until that Mac has said.)
        guard let about = about(one), let version = about.version else { return }
        let last = pages.last, isLatest = version == one.about?.version, isStuck = last?.isBroken == true && last?.isThere == false
        // (The canvas of the newest stays, whatever comes: it is told.)
        guard isStuck || (last?.design.map { $0.isLatest && isLatest } != true && last?.version != version) else { return }
        guard let new = ArtifactPage(one, about, version, design: Self.usesCanvas(about) || about.isTypedIn == true ? PhoneDesign(link, one, of: project, version: version, isLatest: isLatest) : nil) else { return }
        new.design?.onProblem = { [app] in app.editProblem = $0 }
        new.design?.onPlay = { [weak new] frame in if let new { play(frame, of: one, on: new) } }
        pages = pages.filter(\.isThere).suffix(1) + [new]
    }

    /// The real page. What was changed on it a moment ago is saved first.
    private func play(_ frame: String, of one: PhoneArtifact, on page: ArtifactPage) {
        guard played == nil else { return }
        Task {
            await page.settled()
            guard let version = page.design?.version, let about = one.about else { return app.editProblem = "It couldn\u{2019}t be opened." }
            let frames: [ArtifactDesign.Frame]
            if let file = await one.file(ArtifactRules.designFile, version: version),
               let state = try? JSONDecoder().decode(RemoteDesignState.self, from: file.data) {
                frames = ArtifactDesign(reading: Data(state.design.utf8)).frames
            } else if about.kind == "page", let entry = about.file {
                frames = [ArtifactDesign.Frame(id: "page", name: "Page", file: entry, width: 1_280, x: 0, y: 0, height: nil)]
            } else {
                return app.editProblem = "It couldn\u{2019}t be opened."
            }
            guard played == nil, pages.last === page, let found = frames.first(where: { $0.id == frame }) ?? frames.first else { return }
            played = ArtifactPage(one, about, version, playing: found, of: frames)
        }
    }

    private func comes(_ new: ArtifactPage) {
        // (What came after it is on its way over it.)
        withAnimation(.fade) { new.isThere = true } completion: { if let at = pages.firstIndex(where: { $0 === new }) { pages.removeFirst(at) } }
    }

    /// Of the version that is to be on screen.
    private func about(_ one: PhoneArtifact) -> RemoteArtifact? {
        guard var about = one.about, let picked, let old = about.versions?.first(where: { $0.version == picked }) else { return one.about }
        // (Whether an older one is a single file isn't said.)
        (about.version, about.view, about.file, about.isAlone) = (old.version, old.view, old.file, old.version == one.about?.version ? about.isAlone : nil)
        return about
    }

    /// Nil: there is only one.
    private func versions(_ one: PhoneArtifact) -> ArtifactVersions? {
        guard let all = one.about?.versions, all.count > 1, let newest = one.about?.version else { return nil }
        let shown = about(one)?.version ?? newest
        return ArtifactVersions(all: all, shown: shown, pick: { pick($0 == newest ? nil : $0) }, makeLatest: shown == newest || !link.mayEditArtifacts(of: project) ? nil : {
            Task {
                if let problem = await link.edit(artifact: artifact, of: project, .makeLatest(version: shown)) { app.editProblem = problem } else { pick(nil) }
            }
        })
    }

    private func pick(_ version: Int?) { (picked, app.pickedVersions[place]) = (version, version) }

    @ViewBuilder private func waiting(_ one: PhoneArtifact) -> some View {
        if link.troubleText != nil { ScrollView { MacTrouble(link: link).padding(20) } }
        else if pages.last?.isBroken == true || (one.isSilent && one.about == nil && link.isOn) {
            Button("Try Again") {
                pages = []
                Task {
                    await one.look()
                    show(one)
                }
            }
            .buttonStyle(.inkSmall)
        } else { LoopMark(side: 30).accessibilityLabel("Loading") }
    }

    // MARK: Sharing

    private func shares(_ one: PhoneArtifact) -> [HoldAct] {
        guard let about = pages.last(where: \.isThere)?.about, let file = about.file else { return [] }
        if ArtifactRules.isDesign(about.kind) {
            guard link.changesDesigns else { return [] }
            return [about.kind == ArtifactRules.slides ? ("PowerPoint", "pptx") : ("PNG", "png"), ("PDF", "pdf"), ("ZIP", "zip")].map { name, ending in
                HoldAct(name: name, icon: .file) {
                    share(one, ending) { page in
                        await page.settled()
                        return await one.file(ArtifactRules.exportFile(ending), version: page.version)?.data
                    }
                }
            }
        }
        let ending = (file as NSString).pathExtension.lowercased()
        let own = HoldAct(name: ["html": "HTML", "htm": "HTML", "md": "Markdown", "mmd": "Mermaid", "svg": "SVG"][ending] ?? "Image", icon: .file) {
            share(one, ending) { page in await one.file(file, version: page.version)?.data }
        }
        if about.kind == "image" { return [own] }
        let pdf = HoldAct(name: "PDF", icon: .file) { share(one, "pdf") { await $0.pdf(isInLight: about.kind != "page") } }
        // (One of several files is nothing without the others.)
        return about.isAlone == true ? [pdf, own] : [pdf]
    }

    private func share(_ one: PhoneArtifact, _ ending: String, _ make: @escaping (ArtifactPage) async -> Data?) {
        guard !isSharing, let page = pages.last(where: \.isThere) else { return }
        isSharing = true
        Task {
            let data = await make(page)
            isSharing = false
            guard let data, app.share(data, named: PhoneArtifacts.fileName(one.about?.title ?? "", ending)) else { return app.editProblem = "It couldn\u{2019}t be shared." }
        }
    }
}

struct ArtifactCoverageChecklist: View {
    let coverage: RemoteArtifactCoverage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: "\(coverage.kind.capitalized) spec · \(coverage.matched)/\(coverage.total)")
                    .font(.subheadline.weight(.bold))
                ForEach([("surfaces", "Surfaces"), ("modes", "Modes"), ("states", "States"), ("sections", "Sections")], id: \.0) { key, title in
                    let groupItems = coverage.items.filter { $0.group == key }
                    if !groupItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: title.uppercased())
                                .font(.caption2.weight(.semibold))
                                .soft()
                            ForEach(Array(groupItems.enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 8) {
                                    Image(systemName: item.matched ? "checkmark.circle.fill" : "circle")
                                        .font(.caption)
                                        .foregroundStyle(item.matched ? Color.secondary : Color.accentColor)
                                    Text(verbatim: item.name)
                                        .font(.subheadline)
                                        .foregroundStyle(item.matched ? .secondary : .primary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 230, maxHeight: 420, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }
}

/// One version, and the view that shows it.
@Observable
final class ArtifactPage: NSObject, Identifiable {
    /// Of a design's canvas the one it shows by now.
    var version: Int { design?.version ?? first }
    private let first: Int
    /// A design's canvas, or the page of a doc that is typed in. Nil: anything else, also a frame of a design that is played.
    let design: PhoneDesign?
    /// A frame that is played, and what its links may lead to.
    @ObservationIgnored private let frames: [ArtifactDesign.Frame]
    var isPlayed: Bool { !frames.isEmpty }
    /// Slides, shown one after another. Which one is on screen (`frames`), and how often it was touched.
    var isSlides: Bool { isPlayed && about.kind == ArtifactRules.slides }
    private(set) var shown = 0
    private(set) var touches = 0
    /// As it was when this version was the newest.
    let about: RemoteArtifact
    /// It is drawn.
    var isThere = false
    private(set) var isBroken = false
    @ObservationIgnored var asks: (URL) -> Void = { _ in }
    @ObservationIgnored var comes: (ArtifactPage) -> Void = { _ in }

    @ObservationIgnored private let artifact: PhoneArtifact
    @ObservationIgnored private let url: URL
    @ObservationIgnored private weak var web: WKWebView?
    @ObservationIgnored private var files: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// The last time a finger was on it: a page can press its own links.
    @ObservationIgnored private var touched = Date.distantPast
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var hasEnded = false

    init?(_ artifact: PhoneArtifact, _ about: RemoteArtifact, _ version: Int, design: PhoneDesign? = nil) {
        guard let view = about.view, let url = ArtifactRules.url(artifact.id, version: version, file: view) else { return nil }
        (self.artifact, self.about, self.first, self.url, self.design, self.frames) = (artifact, about, version, url, design, [])
    }

    init?(_ artifact: PhoneArtifact, _ about: RemoteArtifact, _ version: Int, playing frame: ArtifactDesign.Frame, of frames: [ArtifactDesign.Frame]) {
        guard let url = ArtifactRules.url(artifact.id, version: version, file: frame.file) else { return nil }
        (self.artifact, self.about, self.first, self.url, self.design, self.frames) = (artifact, about, version, url, nil, frames)
        shown = frames.firstIndex { $0.id == frame.id } ?? 0
    }

    private static var siteRules: WKContentRuleList?

    func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration(), store = WKWebsiteDataStore.nonPersistent()
        // What the rules allow comes from a few sites. Anything else goes to an address where nobody is, also what a page may ask for without the
        // rules having a say in it (a connection made ahead of time).
        var nowhere = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: 9))
        nowhere.excludedDomains = ArtifactRules.libraries
        store.proxyConfigurations = [nowhere]
        configuration.websiteDataStore = store
        // The one public switch that turns WebRTC off. (It takes 3D graphics and fast scripts with it.)
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.setURLSchemeHandler(self, forURLScheme: ArtifactRules.scheme)
        configuration.userContentController.addUserScript(WKUserScript(source: ArtifactRules.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.allowsPictureInPictureMediaPlayback = false
        if let design {
            // The canvas is Aere's own page, and no script of the design's runs in it: this is no door for what an agent made.
            configuration.userContentController.add(CanvasListener { [weak design] in design?.hear($0) }, name: "aereCanvas")
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        if let design {
            if ArtifactRules.usesCanvas(about.kind) {
                // (It has the whole view, and moves by itself.)
                web.scrollView.contentInsetAdjustmentBehavior = .never
                web.scrollView.isScrollEnabled = false
                web.isOpaque = false
                web.backgroundColor = .clear
            } else { web.scrollView.keyboardDismissMode = .interactive }
            design.call = { [weak web] name, json, then in
                guard let web else { return then(true) }
                web.callAsyncJavaScript("return window.aereCanvas?.[name](JSON.parse(value)) !== false", arguments: ["name": name, "value": json], in: nil, in: .page) { found in
                    then((try? found.get()) as? Bool != false)
                }
            }
            design.onReady = { [weak self, weak design] in design?.call("view", "null") { _ in self?.isDrawn() } }
        }
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        let touch = UITapGestureRecognizer(target: self, action: #selector(isTouched))
        touch.cancelsTouchesInView = false
        touch.delegate = self
        web.addGestureRecognizer(touch)
        if isSlides {
            web.scrollView.isScrollEnabled = false
            web.isOpaque = false
            web.backgroundColor = .clear
            for (way, action) in [(UISwipeGestureRecognizer.Direction.left, #selector(turnsOn)), (.right, #selector(turnsBack))] {
                let swipe = UISwipeGestureRecognizer(target: self, action: action)
                swipe.direction = way
                swipe.delegate = self
                web.addGestureRecognizer(swipe)
            }
        }
        (self.web, hasEnded) = (web, false)
        load()
        return web
    }

    private func load() {
        Task { [weak self] in
            if Self.siteRules == nil {
                Self.siteRules = try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "artifacts", encodedContentRuleList: ArtifactRules.siteRules)
            }
            guard let self, let web, !hasEnded else { return }
            guard let rules = Self.siteRules else { return isBroken = true }
            web.configuration.userContentController.removeAllContentRuleLists()
            web.configuration.userContentController.add(rules)
            // (A frame that is played is fitted to the view.)
            for _ in 0..<50 where isPlayed && web.bounds.width < 1 { try? await Task.sleep(for: .milliseconds(10)) }
            web.load(URLRequest(url: url))
        }
    }

    func ends() {
        // (What was changed on a canvas last is told first. It and this stay until then.)
        if let design, isThere, !hasEnded, let web {
            hasEnded = true
            (asks, comes, design.onPlay) = ({ _ in }, { _ in }, { _ in })
            return design.call("flush", "null") { [self] _ in
                Task {
                    await design.settled()
                    design.leaves()
                    withExtendedLifetime(web) { stop() }
                }
            }
        }
        hasEnded = true
        stop()
    }

    /// What was changed on the canvas is stored on that Mac, or can't be.
    func settled() async {
        guard let design else { return }
        await withCheckedContinuation { go in design.call("flush", "null") { _ in go.resume() } }
        await design.settled()
    }

    private func stop() {
        // (They know the screen, which has this.)
        (asks, comes) = ({ _ in }, { _ in })
        files.values.forEach { $0.cancel() }
        files = [:]
        web?.pauseAllMediaPlayback(completionHandler: nil)
        web?.stopLoading()
    }

    @objc func isTouched() {
        touched = Date()
        touches += 1
    }

    @objc private func turnsOn() { turn(1) }
    @objc private func turnsBack() { turn(-1) }

    func canTurn(_ by: Int) -> Bool { frames.indices.contains(shown + by) }

    func turn(_ by: Int) {
        guard canTurn(by), let web, let to = ArtifactRules.url(artifact.id, version: first, file: frames[shown + by].file) else { return }
        shown += by
        web.load(URLRequest(url: to))
    }

    private func isDrawn() { if !isThere, !isBroken { comes(self) } }

    /// The frame that is played, from its beginning.
    func startOver() { web?.load(URLRequest(url: url)) }

    /// One of the design's own frames at that address.
    private func frame(at to: URL?) -> ArtifactDesign.Frame? {
        guard isPlayed, let to, to.host?.lowercased() == url.host?.lowercased() else { return nil }
        let file = String(to.path.drop { $0 == "/" })
        return frames.first { $0.file == file }
    }

    /// One drawn for a wider screen is as wide as it was drawn, and all of it fits.
    private func fit(_ frame: ArtifactDesign.Frame) {
        guard let web else { return }
        let all = web.configuration.userContentController, isWide = frame.width > web.bounds.width + 1 && web.bounds.width > 0
        all.removeAllUserScripts()
        all.addUserScript(WKUserScript(source: ArtifactRules.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let width = isWide ? "width=\(Int(frame.width))" : "width=device-width,initial-scale=1"
        all.addUserScript(WKUserScript(source: "{ const all = document.createElement('meta'); all.name = 'viewport'; all.content = '\(width)'; document.head?.append(all) }", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// All of it on one long page. A doc or a drawing in ink on white (`isInLight`), as the Mac makes it.
    func pdf(isInLight: Bool) async -> Data? {
        guard let web else { return nil }
        guard isInLight, web.traitCollection.userInterfaceStyle == .dark else { return try? await web.pdf() }
        // (Nobody sees it turn white.)
        let cover = web.snapshotView(afterScreenUpdates: false)
        cover?.frame = web.frame
        cover.map { web.superview?.addSubview($0) }
        web.overrideUserInterfaceStyle = .light
        defer {
            web.overrideUserInterfaceStyle = .unspecified
            // (Its colors are back a moment later.)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { cover?.removeFromSuperview() }
        }
        // (Its drawings are made anew for the other colors.)
        try? await Task.sleep(for: .milliseconds(700))
        return try? await web.pdf()
    }
}

extension ArtifactPage: WKURLSchemeHandler {
    /// As that Mac knows the file. Nil: not one of this version's.
    private func name(of url: URL) -> String? {
        let host = url.host?.lowercased(), path = String(url.path.drop { $0 == "/" })
        if host == ArtifactRules.kit { return path == ArtifactRules.kitFile ? ArtifactRules.kitName : nil }
        return host == self.url.host?.lowercased() && !path.isEmpty ? path : nil
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        files[key] = Task { [artifact] in
            let file = if let name = name(of: url) { await artifact.file(name, version: version) } else { nil as PhoneArtifactFile? }
            // (One that was stopped may not be answered any more.)
            guard !Task.isCancelled else { return }
            files[key] = nil
            if url == self.url, let file { design?.begins(from: file) }
            var headers = file.map { ArtifactRules.headers(type: $0.type, bytes: $0.data.count) } ?? ["Content-Type": "text/plain", "Content-Security-Policy": ArtifactRules.csp]
            var body = file?.data ?? Data()
            if design != nil, !isPlayed, ArtifactRules.usesCanvas(about.kind), url == self.url, let file {
                body = ArtifactRules.upgradingCanvasHTML(file.data, artifact: artifact.id, version: version)
                headers["Content-Security-Policy"] = ArtifactRules.canvasCSP(artifact: artifact.id, version: version)
                headers["Content-Length"] = String(body.count)
            }
            guard let answer = HTTPURLResponse(url: url, statusCode: file == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers) else { return task.didFailWithError(URLError(.badServerResponse)) }
            if file == nil, url == self.url { isBroken = true }
            task.didReceive(answer)
            task.didReceive(body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { files.removeValue(forKey: ObjectIdentifier(task))?.cancel() }
}

extension ArtifactPage: WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    /// Its own page, and jumps in it. The rest is a link.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let to = action.request.url
        if design != nil, !isPlayed,
           action.targetFrame?.isMainFrame == false,
           action.sourceFrame.isMainFrame,
           action.navigationType == .other,
           !action.shouldPerformDownload,
           to?.absoluteString == "about:srcdoc" {
            return decisionHandler(.allow)
        }
        if !isPlayed, action.targetFrame?.isMainFrame == true, !action.shouldPerformDownload, to?.absoluteString.prefix(while: { $0 != "#" }) == url.absoluteString[...] { return decisionHandler(.allow) }
        // From one of a design's frames to the next.
        if let frame = frame(at: to), action.targetFrame?.isMainFrame != false, !action.shouldPerformDownload {
            fit(frame)
            // (A link that wants a window of its own gets this one.)
            guard action.targetFrame == nil else { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            if let to { webView.load(URLRequest(url: to)) }
            return
        }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated, let to = to.flatMap(PhoneText.withoutName), ArtifactRules.opensOutside(to), Date().timeIntervalSince(touched) < 2 || UIAccessibility.isVoiceOverRunning else { return }
        touched = .distantPast
        asks(to)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // (A canvas says itself when it is drawn.)
        guard design == nil else { return }
        // (A link may have led there.)
        if isSlides, let on = frame(at: webView.url), let at = frames.firstIndex(where: { $0.id == on.id }) { shown = at }
        // A library that comes slowly doesn't keep the page from being seen.
        Task {
            try? await Task.sleep(for: .seconds(1))
            isDrawn()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard design != nil else { return isDrawn() }
        Task {
            try? await Task.sleep(for: .seconds(8))
            if !isThere { isBroken = true }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { if !isThere { isBroken = true } }

    /// iOS took its memory, or it broke down.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        restarts += 1
        if restarts < 4 { load() } else { (isThere, isBroken) = (false, true) }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    /// iOS would offer the camera and the photos.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// What a design's canvas says, as JSON. (The page keeps this, not the other way round.)
private final class CanvasListener: NSObject, WKScriptMessageHandler {
    let hear: (Data) -> Void
    init(_ hear: @escaping (Data) -> Void) { self.hear = hear }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, JSONSerialization.isValidJSONObject(message.body), let data = try? JSONSerialization.data(withJSONObject: message.body) else { return }
        hear(data)
    }
}

struct ArtifactView: UIViewRepresentable {
    let page: ArtifactPage
    var below: CGFloat? = nil
    var hostModeBar: Bool = false
    let asks: (URL) -> Void
    let comes: (ArtifactPage) -> Void
    @Environment(\.barLift) private var lift
    func makeCoordinator() -> ArtifactPage { page }
    func makeUIView(context: Context) -> WKWebView { page.makeView() }
    func updateUIView(_ web: WKWebView, context: Context) {
        (page.asks, page.comes) = (asks, comes)
        page.design?.below = below ?? lift
        page.design?.hostModeBar = hostModeBar
    }
    static func dismantleUIView(_ web: WKWebView, coordinator: ArtifactPage) { coordinator.ends() }
}

/// The menu of its versions, the newest first.
struct ArtifactVersions: View {
    let all: [RemoteArtifactVersion]
    let shown: Int
    let pick: (Int) -> Void
    /// Nil: it is.
    let makeLatest: (() -> Void)?

    var body: some View {
        ForEach(all) { one in
            Toggle(isOn: Binding { one.version == shown } set: { _ in pick(one.version) }) {
                Text(verbatim: "v\(one.version) \u{00B7} \(PhoneText.ago(one.made))")
                Text(verbatim: [one.by, one.note].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
            }
        }
        if let makeLatest {
            Divider()
            Button("Make v\(shown) the Latest", action: makeLatest)
        }
    }
}

// MARK: - Its card in a chat

struct ArtifactRow: View {
    let card: RemoteCard.Artifact
    /// The same in words.
    let words: String
    let link: PhoneLink
    let project: UUID
    let chat: UUID
    @State private var picture: UIImage?
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 64
    private let app = AppModel.shared

    var body: some View {
        let one = card.artifact.map { link.artifacts.item($0, in: chat) }, title = one?.about?.title ?? card.title
        if card.state == "refused" || !link.showsArtifacts { NoticeView(text: words, isProblem: card.state == "refused") }
        else if one?.isGone == true { NoticeView(text: "\(title) was deleted") }
        else if let id = card.artifact, let one {
            Button { app.open(artifact: id, in: chat, of: project, on: link.id) } label: {
                row(title) { PenMark(.next, side: 14).opacity(0.5) }.contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .task(id: ObjectIdentifier(one)) { await one.look() }
            .task(id: one.about?.picture) {
                let new = one.about?.picture.flatMap(UIImage.init(data:))
                withAnimation(.fade) { picture = new }
            }
        } else { row(title) { InkTrail().frame(width: 44, height: 14).accessibilityElement().accessibilityLabel("Being made") } }
    }

    private func row(_ title: String, @ViewBuilder _ end: () -> some View) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Color.ink.opacity(0.06)
                if let picture { Image(uiImage: picture).resizable().scaledToFill().transition(.opacity) } else { PenMark(card.kind == "image" ? .picture : ArtifactRules.usesCanvas(card.kind) ? .grid : .file, side: 20).opacity(0.55) }
            }
            .frame(width: width, height: width * 0.625)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line, lineWidth: 1.5) }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).bold().lineLimit(2)
                Text(verbatim: about).font(.small).soft().lineLimit(2)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            end()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.card).strokeBorder(Color.line, lineWidth: 2) }
    }

    /// "Page", "t3: Page", "t3: Shorter now".
    private var about: String {
        let what = card.state != "updated" ? (card.kind ?? "artifact").capitalized : card.note.isEmpty ? "Updated" : card.note
        return card.isFromThread && !card.by.isEmpty ? "\(card.by): \(what)" : what
    }
}

extension AppModel {
    /// Over its chat. Beside a project's own chat where its threads stand.
    func open(artifact: UUID, in chat: UUID, of project: UUID, on mac: UUID) {
        let page = Page.artifact(mac: mac, project: project, chat: chat, artifact)
        guard path.last != page else { return }
        stopWriting()
        setup = nil
        path.append(page)
    }
}

/// Compact floating Scribble bottom tool palette (`a21` Option C) for unified canvas artifacts on Standard iPhone and iPhone Duo.
private struct CanvasModeToggle: View {
    static let height: CGFloat = 46

    let mode: String
    let commentCount: Int
    let zoomPercent: Int
    let onSelect: (String) -> Void
    let onResetZoom: () -> Void

    @Namespace private var sliderSpace
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private static let modes: [(id: String, title: String, path: String)] = [
        ("interact", "Interact", "M6.5 4.2L17.5 11.4 11.8 12.6 9.3 18.2Z"),
        ("edit", "Edit", "M5 19L6.2 14.8 15.8 5.2 18.8 8.2 9.2 17.8ZM13.8 7.2L16.8 10.2"),
        ("comment", "Comment", "M5 5.5H19V15.5H11.5L7.2 19.5V15.5H5Z"),
    ]

    private var activeTitle: String {
        Self.modes.first(where: { $0.id == mode })?.title ?? "Interact"
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Self.modes, id: \.id) { entry in
                    modeButton(entry)
                }
            }
            Rectangle()
                .fill(Color.line)
                .frame(width: 1.5, height: 18)
                .padding(.leading, 5)
                .padding(.trailing, 6)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                Text(verbatim: activeTitle)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .accessibilityHidden(true)
                Button(action: onResetZoom) {
                    Text(verbatim: "\(zoomPercent)%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Color.inkSoft)
                        .lineLimit(1)
                        .frame(minWidth: 38, minHeight: 34)
                        .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityIdentifier("aere.artifact.zoom")
                .accessibilityLabel("Zoom \(zoomPercent)%")
                .accessibilityHint("Show everything")
            }
            .padding(.leading, 2)
            .padding(.trailing, 10)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .frame(height: Self.height)
        .background {
            Color.clear
                .contentShape(Capsule())
                .onTapGesture {}
        }
        .onInk(corner: Self.height / 2, fill: .card, shadow: 3)
        .contentShape(Capsule())
        .animation(Feel.quiet.moving(isCalm), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Canvas mode")
        .accessibilityIdentifier("aere.artifact.mode")
    }

    private func modeButton(_ entry: (id: String, title: String, path: String)) -> some View {
        let isActive = mode == entry.id
        let isComment = entry.id == "comment"
        return Button {
            guard mode != entry.id else { return }
            onSelect(entry.id)
        } label: {
            ZStack {
                if isActive {
                    Capsule()
                        .fill(Color.ink)
                        .matchedGeometryEffect(id: "activeMode", in: sliderSpace)
                }
                PenDrawing(data: entry.path, box: CGSize(width: 24, height: 24))
                    .stroke(style: .init(lineWidth: 2 * 16 / 24, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(isActive ? Color.card : Color.inkSoft)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            .frame(width: 40, height: 38)
            .overlay(alignment: .topTrailing) {
                if isComment && commentCount > 0 {
                    Text(verbatim: commentCount > 99 ? "99+" : "\(commentCount)")
                        .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.card)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Color.signal, in: Capsule())
                        .overlay { Capsule().strokeBorder(Color.card, lineWidth: 1.8) }
                        .offset(x: 3, y: -3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.press)
        .accessibilityIdentifier("aere.artifact.mode.\(entry.id)")
        .accessibilityLabel(entry.title)
        .accessibilityValue(isComment && commentCount > 0 ? (commentCount == 1 ? "1 comment" : "\(commentCount) comments") : "")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

/// Minimal horizontal page tab strip shown below the header when a design defines >= 2 `"pages"`.
private struct CanvasPageTabs: View {
    let pages: [String]
    let active: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(pages, id: \.self) { page in
                    let isOn = page == active
                    Button { onSelect(page) } label: {
                        Text(verbatim: page)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isOn ? Color.ink : Color.inkSoft)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .overlay(alignment: .bottom) {
                                if isOn { Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 6) }
                            }
                    }
                    .buttonStyle(.press)
                    .accessibilityIdentifier("aere.artifact.page.\(page)")
                    .accessibilityAddTraits(isOn ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 34)
        .background(Color.paper)
        .overlay(alignment: .bottom) { Color.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aere.artifact.pages")
    }
}
