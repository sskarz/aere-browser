//
//  PageOutputCommands.swift
//  Aere Browser
//
//  (M12b) Print… (⌘P), Export as PDF… and Save Page As… (⇧⌘S) for the window's focused tab, and the small
//  Scribble notice at the bottom of the page card that says what happened ("Saved “Article.pdf”", "This page
//  crashed. Reload it, then try again."). Nothing here is an alert: refusals and failures are that notice.
//
//  The page work is in Engine/PageOutput.swift; the save panel and print job go through WebKitTabEngine, whose
//  test hooks answer them under the test host.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

/// What the last Print / Export as PDF / Save Page As of a window came to (tests wait on it).
enum PageOutputOutcome: Equatable {
    case saved(URL)
    case printed
    case cancelled
    case refused(PageOutputError)
}

extension BrowserWindowController {
    /// ⌘P / File ▸ Print… / the Command Bar: WebKit's print operation for the focused tab, with the print panel as
    /// a sheet on this window.
    func printPage() {
        commandBar.dismiss()
        guard let tab = tabForPageOutput(.print), let engine = engine as? WebKitTabEngine else { return }
        let operation: NSPrintOperation
        do {
            operation = try tab.makePrintOperation()
        } catch {
            finishPageOutput(.print, .refused(Self.pageOutputError(error)))
            return
        }
        let request = PrintJobRequest(tabID: tab.id, title: tab.state.displayTitle, url: tab.state.url)
        runPrint(operation, request: request, engine: engine)
    }

    /// ⌘P, and a page's own Print button (`PagePrint.swift`).
    func runPrint(_ operation: NSPrintOperation, request: PrintJobRequest, engine: WebKitTabEngine,
                  completion: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard let window else { return completion(false) }
        isSavingPage = true
        engine.runPrint(operation, request: request, on: window) { [weak self] ran in
            self?.isSavingPage = false
            self?.finishPageOutput(.print, ran ? .printed : .cancelled)
            completion(ran)
        }
    }

    /// File ▸ Export as PDF… / the Command Bar: asks where, then writes the whole page as a paginated PDF.
    func exportPDF() {
        commandBar.dismiss()
        guard let tab = tabForPageOutput(.exportPDF) else { return }
        let request = SavePanelRequest(purpose: .pdf,
                                       suggestedFilename: PageOutput.suggestedFilename(title: tab.state.title, url: tab.state.url,
                                                                                       pathExtension: "pdf"),
                                       allowedContentTypes: [.pdf], directory: nil, title: "Export as PDF")
        save(.exportPDF, request: request) {
            let pdf = try await tab.makePDF()
            // (M12b QA) A page longer than the cap says so instead of quietly ending early.
            return (pdf.data, pdf.isCapped ? "the first \(pdf.pageCount) pages" : nil)
        }
    }

    /// ⇧⌘S / File ▸ Save Page As… / the Command Bar: asks where, then writes the page as a `.webarchive`. (Basics) A PDF is
    /// saved as itself: from the web it goes through Downloads, which has its progress and its notice.
    func savePageAs() {
        commandBar.dismiss()
        guard let tab = tabForPageOutput(.savePageAs) else { return }
        if tab.isShowingPDF, let url = tab.state.currentItemURL ?? tab.state.url, let webView = tab.webView {
            guard url.isFileURL else {
                tab.engine?.downloads.savePage(url, in: webView, profile: tab.profile)
                return
            }
            let request = SavePanelRequest(purpose: .pdf, suggestedFilename: url.lastPathComponent, allowedContentTypes: [.pdf],
                                           directory: nil, title: "Save Page As")
            return save(.savePageAs, request: request) {
                (try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value, nil)
            }
        }
        let request = SavePanelRequest(purpose: .webArchive,
                                       suggestedFilename: PageOutput.suggestedFilename(title: tab.state.title, url: tab.state.url,
                                                                                       pathExtension: "webarchive"),
                                       allowedContentTypes: [.webArchive], directory: nil, title: "Save Page As")
        save(.savePageAs, request: request) { (try await tab.makeWebArchive(), nil) }
    }

    // MARK: Internals

    /// The page in front — an open Peek's, else the focused tab's — if it can be printed or saved; otherwise the
    /// notice says why.
    private func tabForPageOutput(_ action: PageOutputAction) -> WebKitTab? {
        let problem: PageOutputError?
        let tab = (peek?.tab ?? selectedTab) as? WebKitTab
        if isSavingPage {
            problem = .busy
        } else if peek == nil, selectedEaselID != nil {
            problem = .easel
        } else if let tab {
            problem = tab.pageOutputProblem
        } else {
            problem = .noPage
        }
        if let problem {
            finishPageOutput(action, .refused(problem))
            return nil
        }
        return tab
    }

    /// Save panel first (so the window answers at once), then the page's data, then the file. Nothing is written
    /// unless the data was made; a failure at any step leaves no file behind. `make` gives the data and an optional
    /// note for the "Saved" notice.
    private func save(_ action: PageOutputAction, request: SavePanelRequest,
                      make: @escaping @MainActor () async throws -> (data: Data, note: String?)) {
        guard let engine = engine as? WebKitTabEngine else { return }
        isSavingPage = true
        engine.presentSavePanel(request, for: window) { [weak self] destination in
            guard let self else { return }
            guard let destination else {
                self.isSavingPage = false
                self.finishPageOutput(action, .cancelled)
                return
            }
            Task { @MainActor [weak self] in
                let outcome: PageOutputOutcome
                var note: String?
                do {
                    let made = try await make()
                    note = made.note
                    let data = made.data
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: destination, options: .atomic)
                    }.value
                    outcome = .saved(destination)
                } catch {
                    outcome = .refused(Self.pageOutputError(error))
                }
                self?.isSavingPage = false
                self?.finishPageOutput(action, outcome, note: note)
            }
        }
    }

    private static func pageOutputError(_ error: Error) -> PageOutputError {
        if let error = error as? PageOutputError { return error }
        return .failed(error.localizedDescription)
    }

    private func finishPageOutput(_ action: PageOutputAction, _ outcome: PageOutputOutcome, note: String? = nil) {
        lastPageOutput = outcome
        pageOutputCount += 1
        switch outcome {
        case .saved(let url):
            rootView.pageNotice.show("Saved “\(url.lastPathComponent)”" + (note.map { " (\($0))" } ?? ""), kind: .saved)
        case .refused(let error):
            rootView.pageNotice.show(error.message(for: action), kind: .problem)
        case .printed, .cancelled:
            break
        }
    }
}

/// A short note at the bottom of the page card: a saved file's name, or why a page couldn't be printed or saved.
/// Hides itself after a few seconds; its message is also its accessibility value.
final class PageNoticeView: TransientCardView {
    override var hasInkPop: Bool { true }
    /// `info`: a plain fact (nothing went wrong, nothing was saved), marked with a quiet dot. `ready`: something that
    /// was waiting works now ("Apple Intelligence is ready"), a red tick.
    enum Kind { case saved, problem, info, ready }

    private let label = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private(set) var message: String?
    private(set) var kind = Kind.saved

    init() {
        super.init(identifier: "aere.pageNotice", label: "Notice")
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let height: CGFloat = 42
    private static let leading: CGFloat = 28
    override var motionEdge: ToastMotion.Edge { .bottom }

    /// (Ink Pop) The marks: a tick (ink when saved, red when ready), the amber "!", the grey dot.
    private(set) lazy var tick = ink.stroke(.ink)
    private(set) lazy var problemBar = ink.stroke(.warningText)
    private(set) lazy var problemDot = ink.dot(.warningText, radius: ToastMarks.problemDotRadius)
    private(set) lazy var infoDot = ink.dot(.inkSecondary, radius: 3)

    func show(_ message: String, kind: Kind, duration: TimeInterval? = nil) {
        let again = motor.isShowing
        self.message = message
        self.kind = kind
        label.stringValue = message
        setAccessibilityValue(message)
        isHidden = false
        superview?.needsLayout = true
        needsLayout = true
        needsDisplay = true
        scheduleHide(after: duration ?? (kind == .problem ? 6 : 4))
        // (Ink Pop) Rises from the bottom of the page; its mark draws itself with the kind's flourish. Replaced while
        // it shows: a pulse, and the mark draws again.
        motor.show(again: again) { [weak self] show in self?.flourish(kind, show) }
    }

    private func flourish(_ kind: Kind, _ show: ToastMotor.Show) {
        typealias T = AereMotion.Timing.Toast
        let face = faceRect
        let markCenter = CGPoint(x: face.minX + 14, y: face.midY)
        switch kind {
        case .saved:
            ToastMotion.draw(tick, delay: T.markStart, duration: T.markDraw)
            guard !show.again else { return }
            ToastMotion.burst(in: ink.root, center: markCenter, count: 7, inner: 9, length: 9,
                              color: AereTheme.Swatch.accent.cgColor(dark: show.dark), delay: T.burstStart)
        case .problem:
            ToastMarks.problemFlourish(motor, bar: problemBar, dot: problemDot, again: show.again)
        case .info:
            ToastMotion.add(ToastMotion.spring("position.y", from: infoDot.position.y - T.infoDrop, to: infoDot.position.y,
                                               zeta: 0.32, omega: 30, duration: 0.6),
                            to: infoDot, key: "aere.toast.drop", delay: T.infoDropStart)
            guard !show.again else { return }
            ripple(at: infoDot.position, dark: show.dark)
        case .ready:
            if show.again {
                ToastMotion.draw(tick, delay: T.markStart, duration: T.markDraw)
                return
            }
            gather(at: markCenter, dark: show.dark)
            ToastMotion.draw(tick, delay: T.readyTickStart, duration: T.readyTick)
            sparkle(at: CGPoint(x: face.minX + 21, y: face.midY - 11), dark: show.dark)
            ToastMotion.burst(in: ink.root, center: markCenter, count: 5, inner: 10, length: 6,
                              color: AereTheme.Swatch.accent.cgColor(dark: show.dark), delay: T.readyBurstAt)
        }
    }

    /// Info: one ring ripples out of the dot and fades.
    private func ripple(at center: CGPoint, dark: Bool) {
        typealias T = AereMotion.Timing.Toast
        let ring = ToastMotion.shapeLayer(stroke: AereTheme.Swatch.inkSecondary.cgColor(dark: dark), width: 1.4)
        ring.frame = ink.root.bounds
        func circle(_ r: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r), transform: nil)
        }
        ring.path = circle(12)
        ring.opacity = 0
        ToastMotion.add(ToastMotion.basic("path", from: circle(3), to: circle(12), duration: T.infoRipple, timing: ToastMotion.easeOut),
                        to: ring, key: "aere.toast.ripple", delay: T.infoRippleStart)
        ToastMotion.add(ToastMotion.basic("opacity", from: 0.7, to: 0, duration: T.infoRipple, timing: ToastMotion.linear),
                        to: ring, key: "aere.toast.rippleFade", delay: T.infoRippleStart, unseenUntilStart: true)
        ToastMotion.addTemporary(ring, to: ink.root, lifetime: T.infoRippleStart + T.infoRipple)
    }

    /// Ready: the three waiting dots (ink, ink, red) slide together where the tick grows.
    private func gather(at center: CGPoint, dark: Bool) {
        typealias T = AereMotion.Timing.Toast
        for i in 0..<3 {
            let swatch: AereTheme.Swatch = i == 2 ? .accent : .ink
            let start = CGPoint(x: center.x - 8 + CGFloat(i) * 8, y: center.y)
            let dot = ToastMotion.dotLayer(center: center, radius: 2.4, color: swatch.cgColor(dark: dark))
            dot.opacity = 0
            ToastMotion.add(ToastMotion.basic("position.x", from: start.x, to: center.x, duration: T.readyGather),
                            to: dot, key: "aere.toast.gather")
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.83, 1]
            fade.duration = T.readyGather + 0.04
            ToastMotion.add(fade, to: dot, key: "aere.toast.gatherFade")
            ToastMotion.addTemporary(dot, to: ink.root, lifetime: T.readyGather + 0.04)
        }
    }

    /// Ready: a small red four-point sparkle springs in at the tick's top right, turns and twinkles out.
    private func sparkle(at center: CGPoint, dark: Bool) {
        typealias T = AereMotion.Timing.Toast
        let star = ToastMotion.shapeLayer(stroke: nil, fill: AereTheme.Swatch.accent.cgColor(dark: dark), width: 0)
        star.bounds = CGRect(x: -6, y: -6, width: 12, height: 12)
        star.position = center
        star.path = ToastMotion.sparklePath(size: 5)
        star.opacity = 0
        ToastMotion.add(ToastMotion.spring("transform.scale", from: 0, to: 1, zeta: 0.4, omega: 26, duration: 0.5),
                        to: star, key: "aere.toast.sparkle", delay: T.sparkleAt)
        ToastMotion.add(ToastMotion.basic("transform.rotation.z", from: 0, to: 1.8, duration: T.sparkle, timing: ToastMotion.linear),
                        to: star, key: "aere.toast.sparkleTurn", delay: T.sparkleAt)
        let twinkle = CAKeyframeAnimation(keyPath: "opacity")
        twinkle.values = [1, 1, 0]
        twinkle.keyTimes = [0, 0.55, 1]
        twinkle.timingFunctions = [ToastMotion.linear, ToastMotion.easeIn]
        twinkle.duration = T.sparkle
        ToastMotion.add(twinkle, to: star, key: "aere.toast.sparkleFade", delay: T.sparkleAt)
        ToastMotion.addTemporary(star, to: ink.root, lifetime: T.sparkleAt + T.sparkle)
    }

    override func layoutMarks() {
        let face = faceRect
        tick.isHidden = kind != .saved && kind != .ready
        problemBar.isHidden = kind != .problem
        problemDot.isHidden = kind != .problem
        infoDot.isHidden = kind != .info
        switch kind {
        case .saved, .ready:
            ink.setSwatch(kind == .ready ? .accent : .ink, of: tick)
            tick.path = ToastMarks.tick(x: (10, 14, 20), midY: face.midY,
                                        seed: AereTheme.seed(for: kind == .ready ? "pageNotice.ready" : "pageNotice.saved"))
        case .problem:
            let mark = ToastMarks.problem(x: 14, in: face, seed: AereTheme.seed(for: "pageNotice.problem"))
            problemBar.path = mark.bar
            problemDot.position = mark.dotCenter
        case .info:
            infoDot.position = CGPoint(x: face.minX + 15, y: face.midY)
        }
    }

    /// Width for the message, at most `maxWidth`.
    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        let off = AereTheme.compactShadowOffset
        return min(maxWidth, max(160, label.fittingSize.width + Self.leading + 18 + off))
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let height = label.fittingSize.height
        label.frame = NSRect(x: Self.leading, y: (bounds.height - off - height) / 2,
                             width: max(0, bounds.width - off - Self.leading - 14), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The mark at the left (a tick for a saved file, red when something is ready, an amber "!" for a problem, a
        // dot for a plain fact) is shape layers (`layoutMarks`), so it can draw itself.
        drawCardFace(seed: "pageNotice")
    }
}
