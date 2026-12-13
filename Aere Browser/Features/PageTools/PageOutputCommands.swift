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
        guard let tab = tabForPageOutput(.print), let window, let engine = engine as? WebKitTabEngine else { return }
        let operation: NSPrintOperation
        do {
            operation = try tab.makePrintOperation()
        } catch {
            finishPageOutput(.print, .refused(Self.pageOutputError(error)))
            return
        }
        isSavingPage = true
        let request = PrintJobRequest(tabID: tab.id, title: tab.state.displayTitle, url: tab.state.url)
        engine.runPrint(operation, request: request, on: window) { [weak self] ran in
            self?.isSavingPage = false
            self?.finishPageOutput(.print, ran ? .printed : .cancelled)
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

    /// ⇧⌘S / File ▸ Save Page As… / the Command Bar: asks where, then writes the page as a `.webarchive`.
    func savePageAs() {
        commandBar.dismiss()
        guard let tab = tabForPageOutput(.savePageAs) else { return }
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
    /// `info`: a plain fact (nothing went wrong, nothing was saved), marked with a quiet dot.
    enum Kind { case saved, problem, info }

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

    func show(_ message: String, kind: Kind, duration: TimeInterval? = nil) {
        self.message = message
        self.kind = kind
        label.stringValue = message
        setAccessibilityValue(message)
        isHidden = false
        superview?.needsLayout = true
        needsLayout = true
        needsDisplay = true
        scheduleHide(after: duration ?? (kind == .problem ? 6 : 4))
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
        guard let (ctx, face, dark) = drawCardFace(seed: "pageNotice") else { return }
        // A hand-drawn mark at the left: a tick for a saved file, an amber stroke for a problem, a dot for a plain fact.
        if kind == .info {
            ctx.setFillColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.fillEllipse(in: CGRect(x: face.minX + 12, y: face.midY - 3, width: 6, height: 6))
            return
        }
        ScribbleCardPainter.drawStatusMark(ctx, success: kind == .saved, in: face, tickX: (10, 14, 20), problemX: 14,
                                           seed: AereTheme.seed(for: kind == .saved ? "pageNotice.saved" : "pageNotice.problem"),
                                           color: (kind == .saved ? AereTheme.Swatch.ink : AereTheme.Swatch.warningText).cgColor(dark: dark))
    }
}
