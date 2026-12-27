@testable import Aere_Browser
import AppKit
import XCTest

/// Pictures of Cue in every state, to look at and for docs/features/cue-mascot.md. Opt-in:
/// `TEST_RUNNER_AERE_RECORD_CUE=1 tools/unit.sh -only-testing:"Aere BrowserUnitTests/CueStillsUnitTests"` writes them to
/// /tmp/aere-cue-stills: each as the view draws itself for a picture ("view") and as its layers are ("layer").
@MainActor
final class CueStillsUnitTests: AereUnitTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        guard ProcessInfo.processInfo.environment["AERE_RECORD_CUE"] == "1" else { throw XCTSkip("AERE_RECORD_CUE=1 records them") }
    }

    private final class Paper: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                (AereTheme.Swatch.isDark(self.effectiveAppearance) ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.96, alpha: 1)).setFill()
                self.bounds.fill()
            }
        }
    }

    private let scale: CGFloat = 4
    private let folder = URL(fileURLWithPath: "/tmp/aere-cue-stills")

    private func shoot(_ name: String, _ size: NSSize, scale: CGFloat? = nil, _ fill: (NSView) -> Void) throws {
        let scale = scale ?? self.scale
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (mode, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: look)
            let paper = Paper(frame: NSRect(origin: .zero, size: size))
            paper.wantsLayer = true
            window.contentView = paper
            fill(paper)
            paper.layoutSubtreeIfNeeded()
            CATransaction.flush()
            for way in ["view", "layer"] {
                let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = size
                if way == "view" {
                    paper.cacheDisplay(in: paper.bounds, to: rep)
                } else {
                    let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
                    if paper.layer?.contentsAreFlipped() == true { ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1) }
                    paper.displayIfNeeded()
                    paper.layer?.render(in: ctx)
                }
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name)-\(mode)-\(way).png"))
            }
            window.close()
        }
    }

    func testButton() throws {
        let states: [(CueButtonView) -> Void] = [
            { _ in }, { $0.isHovered = true }, { $0.isHovered = true; $0.isPressed = true }, { $0.isSelected = true }, { $0.agents = .working },
            { $0.agents = .needYou }, { $0.celebrate() }, { $0.isSelected = true; $0.agents = .working }, { $0.isEnabled = false },
        ]
        try shoot("button", NSSize(width: 44 * states.count, height: 44), scale: 6) { paper in
            for (index, state) in states.enumerated() {
                let cue = CueButtonView()
                cue.frame = NSRect(origin: NSPoint(x: 5 + 44 * index, y: 8), size: CuePeek.box)
                paper.addSubview(cue)
                cue.layoutSubtreeIfNeeded()
                state(cue)
            }
        }
    }

    func testVoiceHelper() throws {
        let poses: [CueMascotView.Pose] = [.resting, .listening, .thinking, .happy, .puzzled]
        try shoot("voice", NSSize(width: 64 * poses.count, height: 64), scale: 5) { paper in
            for (index, pose) in poses.enumerated() {
                let cue = CueMascotView(frame: NSRect(x: 10 + 64 * index, y: 10, width: 44, height: 44))
                paper.addSubview(cue)
                cue.pose = pose
            }
        }
    }

    /// Every pair of eyes and what else he can show, and him bent, squashed, turning over and with his ear down.
    func testFaces() throws {
        var poses: [(CueFace, (CueBody) -> Void)] = CueFace.Eyes.allCases.map { (CueFace(eyes: $0), { _ in }) }
        poses += [(CueFace(tilt: 3, mark: .bang), { _ in }), (CueFace(eyes: .sad, tilt: -3, bend: 0.38, mark: .question), { _ in }),
                  (CueFace(eyes: .happy, tilt: -4, isStamped: true), { _ in }), (CueFace(tilt: -2, hasWords: true), { _ in }),
                  (CueFace(tilt: -2, hasWords: true, hears: true), { _ in }), (CueFace(eyes: .tired, tilt: -9, bend: 0.12, isDry: true), { _ in }),
                  (CueFace(eyes: .shut, tilt: -9, isPale: true), { _ in }), (CueFace(), { $0.set(.squash, to: 0.6) }), (CueFace(), { $0.set(.turn, to: 1.1) }),
                  (CueFace(), { $0.set(.turn, to: .pi) }), (CueFace(eyes: .happy, tilt: 6), { $0.set(.ear, to: 1) }), (CueFace(tilt: 160), { $0.set(.bend, to: -0.5) }),
                  // (With room to his right for the cloud.)
                  (CueFace(tilt: -5, thinks: true), { _ in })]
        let columns = 8, cell = NSSize(width: 130, height: 140)
        try shoot("faces", NSSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat((poses.count + columns - 1) / columns) + 30), scale: 2) { paper in
            for (index, pose) in poses.enumerated() {
                let cue = CueStageView(castsShadow: true)
                cue.frame = NSRect(x: cell.width * CGFloat(index % columns), y: cell.height * CGFloat(index / columns), width: cell.width, height: cell.height)
                paper.addSubview(cue)
                pose.1(cue.figure.play.body)
                cue.figure.stand(at: CGPoint(x: cell.width / 2 - 8, y: 130), scale: 0.95, feel: nil)
                cue.figure.rise(to: CueArt.size.height * 0.95, feel: nil)
                cue.figure.play.face = pose.0
                pose.1(cue.figure.play.body)
                // (Drawn as he is now: a new face has put him straight.)
                cue.figure.arrive()
            }
        }
    }

    func testTeacher() throws {
        try shoot("teacher", NSSize(width: 110, height: 90)) { paper in
            let cue = CueTeacherView()
            cue.frame.origin = NSPoint(x: 12, y: 12)
            paper.addSubview(cue)
        }
    }

    private let said: [AgentPaneEntry] = (0..<6).map { index in
        AgentPaneEntry(id: index, kind: index % 2 == 0 ? .user(text: "Which pages still use the old header?", context: nil)
            : .agent(text: String(repeating: "The old header is on three pages. I changed two of them and left the third. ", count: 4)))
    }

    func testPane() throws {
        let moods: [(String, AgentPaneChatStatus.Kind)] = [("rest", .ready), ("work", .working), ("ask", .needsYou), ("stuck", .failed)]
        for (isInTab, size) in [(true, NSSize(width: 900, height: 620)), (false, NSSize(width: 380, height: 620))] {
            let place = isInTab ? "tab" : "pane"
            for hasBox in [true, false] {
                try shoot("new-chat-\(place)\(hasBox ? "" : "-no-box")", size, scale: 2) { paper in
                    let pane = AgentPaneView(frame: paper.bounds)
                    pane.isInTab = isInTab
                    // (A new chat is a chat with nothing in it once its agent is there.)
                    pane.mode = hasBox ? .chat : .newChat
                    pane.showsEmpty = hasBox
                    paper.addSubview(pane)
                }
            }
            for (name, phrase) in [("thinks", "thinking"), ("writes", "writing")] {
                try shoot("chat-\(place)-\(name)", size, scale: 2) { paper in
                    let pane = AgentPaneView(frame: paper.bounds)
                    pane.isInTab = isInTab
                    pane.mode = .chat
                    pane.showsEmpty = false
                    pane.transcript.reload(said)
                    paper.addSubview(pane)
                    pane.cue.show(.working, finish: nil, chat: AnyHashable(1), doing: .init(phrase))
                }
            }
            for (name, status) in moods {
                try shoot("chat-\(place)-\(name)", size, scale: 2) { paper in
                    let pane = AgentPaneView(frame: paper.bounds)
                    pane.isInTab = isInTab
                    pane.mode = .chat
                    pane.showsEmpty = false
                    pane.transcript.reload(said)
                    paper.addSubview(pane)
                    pane.cue.show(status, finish: nil, chat: AnyHashable(1))
                }
            }
            try shoot("chat-\(place)-done", size, scale: 2) { paper in
                let pane = AgentPaneView(frame: paper.bounds)
                pane.isInTab = isInTab
                pane.mode = .chat
                pane.showsEmpty = false
                pane.transcript.reload(said)
                paper.addSubview(pane)
                pane.cue.show(.working, finish: nil, chat: AnyHashable(1))
                pane.cue.show(.ready, finish: Date(), chat: AnyHashable(1))
            }
        }
    }
}
