//
//  InstallGreeter.swift
//  Aere Browser
//
//  (Install 2026-12-16) The card Aere shows before anything else at launch, in two cases:
//
//    offer      Aere was opened straight from the disk image: "Aere is still on the disk image" with Move to
//               Applications / Not now. Moving copies it (InstallMover), a bar fills, and the copy in Applications
//               takes over (this one quits, the disk image is ejected).
//    installed  The first launch from Applications (a fresh install: no database yet), or the copy that was just
//               moved: an ink ring and a red check draw themselves in with a little burst, "Aere is installed", and
//               Let's go (onboarding comes next). Shown once; Reduce Motion shows the finished drawing.
//
//  The browser (and onboarding) starts only when the card goes, so nothing opens behind it. Never under the XCTest host
//  or UI tests, except `--install-greeter=offer|installed` (play-tests and screenshots: shows the card, moves nothing).
//

import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class InstallGreeterModel {
    enum Step: Equatable {
        case offer
        case moving
        case installed
        case failed(InstallMover.Failure)
    }

    var step: Step
    /// The copy was moved here from the disk image a moment ago (the disk image was ejected).
    var justMoved = false
    /// A mounted disk image still holds an Aere (offered as "Put away the disk image").
    var leftoverDiskImage: URL?
    /// The moving bar's fill, 0…1.
    var progress: Double = 0

    @ObservationIgnored var onMove: () -> Void = {}
    @ObservationIgnored var onLater: () -> Void = {}
    @ObservationIgnored var onContinue: () -> Void = {}
    @ObservationIgnored var onShowDiskImage: () -> Void = {}
    @ObservationIgnored var onEject: () -> Void = {}

    init(step: Step) { self.step = step }
}

@MainActor
final class InstallGreeter {
    static let celebratedKey = "aere.install.celebrated"
    static let previewPrefix = "--install-greeter="

    private(set) static var current: InstallGreeter?

    let model: InstallGreeterModel
    let window: NSWindow
    private let location: InstallLocation
    private let preview: Bool
    private var continueLaunch: (() -> Void)?

    /// What to show at this launch, if anything.
    /// `allowsPreview`: `--install-greeter=` is honoured in Dev builds only (like the other test hooks).
    static func step(arguments: [String], isXCTestHost: Bool, isUITesting: Bool, location: InstallLocation,
                     databaseExisted: Bool, celebrated: Bool,
                     allowsPreview: Bool = AereBuildIdentity.current.isDev) -> InstallGreeterModel.Step? {
        if isXCTestHost { return nil }
        if allowsPreview, let preview = arguments.first(where: { $0.hasPrefix(previewPrefix) })?.dropFirst(previewPrefix.count) {
            return preview == "offer" ? .offer : preview == "installed" ? .installed : nil
        }
        if isUITesting { return nil }
        if arguments.contains(InstallMover.installedArgument) { return .installed }
        switch location {
        case .diskImage: return .offer
        case .applications: return databaseExisted || celebrated ? nil : .installed
        case .elsewhere: return nil
        }
    }

    /// Shows the card when this launch needs it and returns true; `continueLaunch` runs when it goes. False: launch now.
    @discardableResult
    static func startIfNeeded(options: AereLaunchOptions, continueLaunch: @escaping () -> Void) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        let location = InstallLocation.current
        let databaseExisted = FileManager.default.fileExists(atPath: options.databaseURL.path)
        guard current == nil,
              let step = step(arguments: arguments, isXCTestHost: options.isXCTestHost, isUITesting: options.isUITesting,
                              location: location, databaseExisted: databaseExisted,
                              celebrated: UserDefaults.standard.bool(forKey: celebratedKey))
        else { return false }
        let preview = AereBuildIdentity.current.isDev && arguments.contains { $0.hasPrefix(previewPrefix) }
        let greeter = InstallGreeter(step: step, location: location, preview: preview,
                                     justMoved: arguments.contains(InstallMover.installedArgument))
        greeter.continueLaunch = continueLaunch
        current = greeter
        greeter.present()
        return true
    }

    private init(step: InstallGreeterModel.Step, location: InstallLocation, preview: Bool, justMoved: Bool) {
        self.location = location
        self.preview = preview
        model = InstallGreeterModel(step: step)
        model.justMoved = justMoved
        if step == .installed, !preview { model.leftoverDiskImage = Self.mountedAereDiskImage() }
        window = InstallCardWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.title = "Aere Browser"
        window.setAccessibilityIdentifier("aere.install.card")
        window.contentView = NSHostingView(rootView: InstallCardView(model: model))
        model.onMove = { [weak self] in self?.move() }
        model.onLater = { [weak self] in self?.finish(celebrated: false) }
        model.onContinue = { [weak self] in self?.finish(celebrated: true) }
        model.onShowDiskImage = { [weak self] in self?.showDiskImage() }
        model.onEject = { [weak self] in self?.ejectLeftover() }
    }

    private func present() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// The card goes and the browser starts.
    private func finish(celebrated: Bool) {
        if celebrated, !preview { UserDefaults.standard.set(true, forKey: Self.celebratedKey) }
        window.orderOut(nil)
        Self.current = nil
        let next = continueLaunch
        continueLaunch = nil
        next?()
    }

    private func move() {
        guard model.step == .offer else { return }
        model.step = .moving   // the bar starts filling when it appears
        guard !preview, case let .diskImage(volume, app) = location else {
            // A preview fills the bar and shows the result, without touching anything.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { [weak self] in
                guard let self else { return }
                withAnimation(.easeOut(duration: 0.25)) { self.model.progress = 1 }
                self.model.justMoved = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.model.step = .installed }
            }
            return
        }
        let destination = InstallMover.destination(for: app)
        // (Review 2026-12-16) A newer Aere already in Applications stays: this older copy only hands over to it.
        let keepsInstalled = InstallMover.installedIsNewer(at: destination, than: app)
        Task.detached(priority: .userInitiated) {
            let result: InstallMover.Failure?
            do throws(InstallMover.Failure) {
                if !keepsInstalled { try InstallMover.copy(app, to: destination, isRunning: { url in
                    DispatchQueue.main.sync { MainActor.assumeIsolated { InstallMover.isRunning(at: url) } }
                }) }
                result = nil
            } catch {
                result = error
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let result {
                    self.model.step = .failed(result)
                    return
                }
                withAnimation(.easeOut(duration: 0.25)) { self.model.progress = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    InstallMover.handOver(to: destination, ejecting: volume)
                }
            }
        }
    }

    private func showDiskImage() {
        if case let .diskImage(_, app) = location { NSWorkspace.shared.activateFileViewerSelecting([app]) }
        finish(celebrated: false)
    }

    private func ejectLeftover() {
        guard let volume = model.leftoverDiskImage else { return }
        model.leftoverDiskImage = nil
        guard !preview else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)
        }
    }

    /// A mounted read-only volume that holds an Aere Browser app (the disk image someone dragged Aere out of).
    static func mountedAereDiskImage() -> URL? {
        let keys: [URLResourceKey] = [.volumeIsReadOnlyKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let ownID = Bundle.main.bundleIdentifier
        for volume in volumes where volume.path.hasPrefix("/Volumes/") {
            guard (try? volume.resourceValues(forKeys: Set(keys)))?.volumeIsReadOnly == true else { continue }
            let app = volume.appendingPathComponent("Aere Browser.app", isDirectory: true)
            guard let bundle = Bundle(url: app), bundle.bundleIdentifier == ownID else { continue }
            return volume
        }
        return nil
    }
}

/// A borderless window that still takes the keyboard (Tab, Return, VoiceOver) for the card's buttons.
final class InstallCardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - The card

/// The buttons call the model when pressed (`{ model.onMove() }`, never `model.onMove`): InstallGreeter sets the callbacks
/// after the window has drawn this view, and a captured one would still be the empty default.
struct InstallCardView: View {
    let model: InstallGreeterModel

    var body: some View {
        ZStack {
            Canvas { context, size in
                let face = CGRect(x: 18, y: 18, width: size.width - 40, height: size.height - 40)
                context.withCGContext { ctx in
                    ScribbleCardPainter.drawCard(ctx, rect: face, seed: 4_217, dark: isDark)
                }
            }
            .accessibilityHidden(true)
            .gesture(WindowDragGesture())   // the card has no title bar; SwiftUI content ignores isMovableByWindowBackground
            content
                .padding(.horizontal, 48)
                .padding(.vertical, 40)
        }
        .frame(width: 480, height: 400)
    }

    @Environment(\.colorScheme) private var scheme
    private var isDark: Bool { scheme == .dark }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .offer:
            VStack(spacing: 12) {
                appIcon
                title("Aere is still on the disk image")
                bodyText("Move it to Applications so it stays after you eject the disk image and keeps getting updates.")
                HStack(spacing: 10) {
                    ScribbleActionButton(title: "Not now", identifier: "aere.install.later", action: { model.onLater() })
                    ScribbleActionButton(title: "Move to Applications", identifier: "aere.install.move", style: .primary,
                                         isDefault: true, action: { model.onMove() })
                }
                .fixedSize()
                .padding(.top, 6)
            }
        case .moving:
            VStack(spacing: 14) {
                appIcon
                title("Moving Aere…")
                InstallProgressBar(progress: model.progress)
                    .frame(width: 260, height: 12)
                    .accessibilityIdentifier("aere.install.progress")
                    // Not in `move()`: a bar that appears with its fill already set shows that fill, unanimated.
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.6)) { model.progress = max(model.progress, 0.85) }
                    }
                bodyText("Copying to Applications, then reopening from there.")
            }
        case .installed:
            InstallCelebration(model: model)
        case let .failed(failure):
            VStack(spacing: 12) {
                appIcon
                title("Aere couldn’t move itself")
                bodyText(Self.failureText(failure))
                HStack(spacing: 10) {
                    ScribbleActionButton(title: "Not now", identifier: "aere.install.later", action: { model.onLater() })
                    ScribbleActionButton(title: "Show the disk image", identifier: "aere.install.show", style: .primary,
                                         isDefault: true, action: { model.onShowDiskImage() })
                }
                .fixedSize()
                .padding(.top, 6)
            }
        }
    }

    static func failureText(_ failure: InstallMover.Failure) -> String {
        switch failure {
        case .noPermission:
            "This account can’t add apps to Applications. Drag Aere into Applications in the disk image window instead."
        case .inUse:
            "Another copy of Aere is open from Applications. Quit it, then try again, or drag Aere into Applications yourself."
        case .anotherApp(let name):
            "Applications already has a different app named “\(name)”, so Aere left it alone. Download Aere again and open that copy."
        case .copyFailed:
            "Something got in the way. Drag Aere into Applications in the disk image window instead."
        }
    }

    private var appIcon: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(AereTheme.titleFont(.title2)).foregroundStyle(AereTheme.ink).multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    private func bodyText(_ text: String) -> some View {
        Text(text).font(AereTheme.bodyFont(.body)).foregroundStyle(AereTheme.inkSecondary)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340)
    }
}

/// The ink-outlined bar that fills red while Aere copies itself.
private struct InstallProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(AereTheme.accent).frame(width: max(0, proxy.size.width * progress))
                Capsule().strokeBorder(AereTheme.ink, lineWidth: AereTheme.line)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Moving Aere")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

/// "Aere is installed": the ring and tick draw in, a burst of ink marks pops, the words rise in.
private struct InstallCelebration: View {
    let model: InstallGreeterModel

    @State private var ring: CGFloat = 0
    @State private var tick: CGFloat = 0
    @State private var burst: CGFloat = 0.35
    @State private var burstOpacity: Double = 0
    @State private var words: Double = 0

    var body: some View {
        VStack(spacing: 28) {   // the burst reaches 94 pt from the ring's centre: clear of the title
            ZStack {
                InstallBurst().stroke(AereTheme.ink, style: StrokeStyle(lineWidth: AereTheme.marker, lineCap: .round))
                    .scaleEffect(burst).opacity(burstOpacity)
                InstallBurst(accentOnly: true).stroke(AereTheme.accent, style: StrokeStyle(lineWidth: AereTheme.marker, lineCap: .round))
                    .scaleEffect(burst).opacity(burstOpacity)
                ScribblePen.loop(in: CGRect(x: 22, y: 22, width: 96, height: 96), seed: 31, extraTurn: 0.08)
                    .trim(from: 0, to: ring)
                    .stroke(AereTheme.ink, style: StrokeStyle(lineWidth: AereTheme.marker, lineCap: .round, lineJoin: .round))
                ScribblePen.checkmark(in: CGRect(x: 48, y: 50, width: 46, height: 38), seed: 7)
                    .trim(from: 0, to: tick)
                    .stroke(AereTheme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 140, height: 140)
            .accessibilityElement()
            .accessibilityLabel("Installed")
            .accessibilityIdentifier("aere.install.check")
            VStack(spacing: 8) {
                Text(model.justMoved ? "Aere is in Applications" : "Aere is installed")
                    .font(AereTheme.titleFont(.title2)).foregroundStyle(AereTheme.ink).accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(AereTheme.bodyFont(.body)).foregroundStyle(AereTheme.inkSecondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 340)
                HStack(spacing: 10) {
                    if model.leftoverDiskImage != nil {
                        ScribbleActionButton(title: "Put away the disk image", identifier: "aere.install.eject",
                                             action: { model.onEject() })
                    }
                    ScribbleActionButton(title: "Let’s go", identifier: "aere.install.continue", style: .primary,
                                         isDefault: true, action: { model.onContinue() })
                }
                .fixedSize()
                .padding(.top, 6)
            }
            .opacity(words)
            .offset(y: (1 - words) * 6)
        }
        .onAppear(perform: play)
    }

    private var message: String {
        if model.leftoverDiskImage != nil { return "All set. You can put the disk image away now." }
        if model.justMoved { return "All set. The disk image was put away, and Aere keeps itself up to date." }
        return "All set. Let’s make it yours."
    }

    private func play() {
        guard !AereTheme.reduceMotion else {
            ring = 1; tick = 1; words = 1
            return
        }
        withAnimation(.easeOut(duration: 0.55)) { ring = 1 }
        withAnimation(.easeOut(duration: 0.4).delay(0.45)) { tick = 1 }
        withAnimation(.easeOut(duration: 0.35).delay(0.6)) { burst = 1; burstOpacity = 1 }
        withAnimation(.easeIn(duration: 0.45).delay(0.95)) { burstOpacity = 0; burst = 1.15 }
        withAnimation(.easeOut(duration: 0.4).delay(0.7)) { words = 1 }
    }
}

/// Ten short ink marks around the ring (every third one red: `accentOnly` draws just those).
private nonisolated struct InstallBurst: Shape {
    var accentOnly = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        for index in 0..<10 where (index % 3 == 0) == accentOnly {
            let angle = (Double(index) * 36 + 8) * .pi / 180
            let inner: Double = 62, outer: Double = index % 2 == 0 ? 82 : 74
            path.move(to: CGPoint(x: center.x + inner * cos(angle), y: center.y + inner * sin(angle)))
            path.addLine(to: CGPoint(x: center.x + outer * cos(angle), y: center.y + outer * sin(angle)))
        }
        return path
    }
}
