//
//  ArtifactTab.swift
//  Aere Browser
//
//  (Agent experience PR C, mockup 15) An artifact's own tab. To the shell it is a tab like any other (a `.tab` row whose
//  address is `aere://artifact/…`: it restores at launch, sleeps, pins, splits and reopens), but there is no WebKitTab
//  behind it: its content is an `ArtifactViewerView`, and every web feature (Reader, Find, extensions, passwords) skips it.
//  Its title is the artifact's and the project's, its icon the project's stamp with a small page on it.
//

import AppKit

@MainActor
final class ArtifactTab: NSObject, BrowserTabHandle {
    let id: UUID
    let profile: TabProfile
    let state = TabWebState()
    var openerID: UUID?
    weak var host: TabHost?
    var pageZoom = 1.0 { didSet { viewer?.surface.zoom = pageZoom } }
    var spaceID: UUID?
    private weak var engine: WebKitTabEngine?
    private var address: ArtifactAddress?
    private(set) var artifactID: UUID?
    private(set) var viewer: ArtifactViewerView?
    private var iconShown: ProjectIcon?
    private var hasIcon = false
    private var isClosed = false

    init(id: UUID, engine: WebKitTabEngine, profile: TabProfile, spaceID: UUID?, url: URL, title: String) {
        self.id = id
        self.engine = engine
        self.profile = profile
        self.spaceID = spaceID
        super.init()
        state.url = url
        state.title = title
        state.isHibernated = true
        address = ArtifactAddress(url)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(somethingChanged), name: AereArtifacts.changed, object: nil)
        center.addObserver(self, selector: #selector(somethingChanged), name: RemoteArtifactStore.changed, object: nil)
        center.addObserver(self, selector: #selector(somethingChanged), name: ProjectSpaces.didChangeNotification, object: nil)
        refresh()
    }

    var contentView: NSView? { viewer }
    var isLoaded: Bool { viewer != nil }

    // MARK: What it shows

    @objc private func somethingChanged() { refresh() }

    private func refresh() {
        guard !isClosed else { return }
        if case .remote(let machine, _) = address?.place, case .id(let id) = address?.item {
            artifactID = id
            let title = RemoteArtifactStore.store(for: machine)?.artifactModel(id)?.title ?? "Artifact"
            let macName = RemoteMachines.shared.machine(machine)?.name ?? "other Mac"
            let full = "\(title) · \(macName)"
            if state.title != full {
                state.title = full
                host?.tabDidChangeTitle(self)
            }
            if !hasIcon {
                hasIcon = true
                state.favicon = ArtifactLook.tabIcon(nil)
            }
            showInViewer()
            return
        }
        if let artifact = address?.resolve(profileID: profile.id), !profile.isIncognito, artifact.profileID == profile.id {
            artifactID = artifact.id
            if state.url != artifact.tabURL { state.url = artifact.tabURL }
            address = ArtifactAddress(artifact.tabURL)
            let project = AereProjects.project(artifact.projectID)
            let title = artifact.title + (project.map { " · \($0.name)" } ?? "")
            if state.title != title {
                state.title = title
                host?.tabDidChangeTitle(self)
            }
            if !hasIcon || iconShown != project?.icon {
                hasIcon = true
                iconShown = project?.icon
                state.favicon = ArtifactLook.tabIcon(project?.icon)
            }
        }
        showInViewer()
    }

    private func showInViewer() {
        guard let viewer else { return }
        if profile.isIncognito {
            viewer.showMessage("Artifacts aren’t available in private windows.")
        } else if case .remote(let machine, let project) = address?.place, case .id(let id) = address?.item {
            guard let store = RemoteArtifactStore.store(for: machine) else {
                viewer.showMessage("That Mac isn\u{2019}t connected.")
                return
            }
            if viewer.artifactID != id || viewer.remote !== store {
                viewer.showRemote(id, in: project, store: store)
            }
        } else if let artifactID {
            if viewer.artifactID != artifactID { viewer.show(artifactID) }
        } else if case .id(let id)? = address?.item {
            // Another profile's, deleted, or the artifacts are still being read: the viewer says which.
            if viewer.artifactID != id { viewer.show(id) }
        } else if address == nil || AereArtifacts.isLoaded {
            viewer.showMessage("There’s no artifact at this address.")
        }
    }

    // MARK: BrowserTabHandle

    func wake() {
        guard viewer == nil, !isClosed else { return }
        let viewer = ArtifactViewerView(place: .tab)
        viewer.profileID = profile.id
        viewer.onClose = { [weak self] in
            guard let self else { return }
            self.host?.tabDidRequestClose(self)
        }
        viewer.surface.zoom = pageZoom
        self.viewer = viewer
        state.isHibernated = false
        showInViewer()
        // The row's address and title are saved once the tab has its host.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosed, self.viewer != nil else { return }
            self.host?.tabDidCommitNavigation(self)
            self.host?.tabDidFinishNavigation(self)
        }
    }

    func load(_ url: URL) {
        guard !isClosed else { return }
        guard ArtifactAddress.isAere(url) else {
            // A web page never replaces an artifact: it opens in a tab of its own, beside this one.
            guard let host, let engine else { return }
            host.tab(self, didOpen: engine.makeTab(url: url, profile: profile, spaceID: spaceID), inBackground: false)
            return
        }
        state.url = url
        address = ArtifactAddress(url)
        artifactID = nil
        wake()
        refresh()
        host?.tabDidCommitNavigation(self)
    }

    func goBack() {}
    func goForward() {}
    func reload() {
        wake()
        viewer?.reload()
    }
    func stopLoading() {}
    func recoverFromCrash() { reload() }
    func setAudioMuted(_ muted: Bool) {}
    func captureInteractionState() -> Data? { nil }
    func checkCanHibernate(_ completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func checkCanSleep(_ completion: @escaping @MainActor (Bool) -> Void) { completion(viewer?.isRenaming != true) }
    func consumeSessionRestoreFlag() -> Bool { false }

    func hibernate() {
        guard let viewer else { return }
        viewer.close()
        self.viewer = nil
        state.isHibernated = true
    }

    func close() {
        isClosed = true
        NotificationCenter.default.removeObserver(self)
        viewer?.close()
        viewer = nil
    }
}

extension ArtifactLook {
    /// The tab's icon: the project's stamp with a small page in its corner (a chat's artifact: the page alone).
    static func tabIcon(_ icon: ProjectIcon?) -> NSImage {
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let dark = AereTheme.Swatch.isDark(NSAppearance.currentDrawing())
            if let icon { ProjectStampPainter.draw(icon, in: rect, ctx: ctx, dark: dark) }
            let page = icon == nil ? rect.insetBy(dx: 5, dy: 3) : CGRect(x: rect.maxX - 13, y: rect.maxY - 14, width: 12, height: 13)
            ctx.addPath(CGPath(roundedRect: page, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: page, cornerWidth: 2, cornerHeight: 2, transform: nil))
            for step in 1...3 {
                let y = page.minY + page.height * CGFloat(step) / 4
                ctx.move(to: CGPoint(x: page.minX + page.width * 0.25, y: y))
                ctx.addLine(to: CGPoint(x: page.maxX - page.width * 0.25, y: y))
            }
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(icon == nil ? 2 : 1.4)
            ctx.strokePath()
            return true
        }
        image.cacheMode = .never  // light and dark
        return image
    }
}
