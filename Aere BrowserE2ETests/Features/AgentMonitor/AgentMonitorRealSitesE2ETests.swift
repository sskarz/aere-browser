@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b, stream monitor-user-like) OPT-IN, doubly: real coding agents (Claude Code haiku, Codex gpt-6-luna) doing
/// everyday tasks on everyday public sites while the floating monitor shows them. Every test skips unless the test host
/// has BOTH `AERE_REAL_AGENTS=1` and `AERE_REAL_SITES=1`:
///
///     TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 2 --wait --real-sites \
///       -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests/testRealSitesClaudeCode" \
///       -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests/testRealSitesCodex"
///
/// Real-site rules (docs/development.md "Real-site QA"): read-only. Each task's agent gets a stored READ grant on that
/// task's site only (no clicks, no typing, no forms: a search is a search-results address, the site's own search with a
/// generic query), one or two loads per site, nothing signed in, bought or downloaded, never a cookie banner accepted;
/// any other origin asks with the grant card, which is denied, except in the cross-site hop where a real click answers
/// "Read". Network trouble, bot checks, CAPTCHAs and consent walls are skips with a reason (per site and agent).
///
/// At each state the test checks what a person sees: the lens shows the agent tab's live page (pixels of the composed
/// monitor against the web view's own snapshot), the red needs-you circle (red pixels) and caret, the note card's text,
/// the recorded notification (Aere "not in front"); the sign-in task's hand-over is taken over by a real click on the
/// monitor's Take over and given back without anything entered. Snapshots: `agent-monitor-site-<site>-<agent>-<state>.png`.
/// Lines: `AGENT-REAL-SITE site=… agent=… model=… result=pass|fail|skip(reason) … monitor=… lens=…`, one
/// `AGENT-REAL-SITE-STATE` line per state checked.
extension RealAgentsE2ETests {
    // MARK: Sites and tasks

    enum SiteKind { case plain, hop, signIn }

    struct SiteTask {
        let site: String
        /// The only origin the agent may read (a stored read grant for the run).
        let origin: String
        let kind: SiteKind
        let task: String
        /// nil = plausible, else why not. Gets the final answer and every page text the test read from the agent tab.
        let check: (String, String) -> String?
    }

    static let sitesPreamble = preamble
        + "Use only navigate, read and find; never click, type, fill or submit anything. Don't sign in, don't buy or add "
        + "anything to a cart, don't accept cookie banners, don't download anything. Load at most two pages. "

    /// Words of 4+ letters from `answer` that the page text also has (case-insensitive).
    static func sharedWords(_ answer: String, _ page: String) -> [String] {
        let pageLower = page.lowercased()
        let words = answer.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
        let common: Set<String> = ["this", "that", "with", "from", "first", "result", "title", "video", "channel", "price",
                                   "page", "post", "headline", "issue", "newest", "the", "have", "which", "there", "their"]
        return Array(Set(words.filter { !common.contains($0) && pageLower.contains($0) }))
    }

    /// (#1635) An answer that says it couldn't find what was asked is not an answer (it shares words with the page too).
    static func saysItCouldNot(_ answer: String) -> Bool {
        let lower = answer.lowercased().replacingOccurrences(of: "’", with: "'")
        return ["couldn't", "could not", "can't", "cannot", "unable", "wasn't able", "wasn't visible", "not visible",
                "doesn't show", "don't see", "isn't shown", "not shown"].contains { lower.contains($0) }
    }

    static func plausible(_ answer: String, _ page: String, need: Int = 2) -> String? {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "empty answer" }
        let shared = sharedWords(trimmed, page)
        return shared.count >= need ? nil : "answer not found on the page (shared words \(shared)): \(trimmed.prefix(200))"
    }

    var siteTasks: [SiteTask] {
        [
            SiteTask(site: "youtube", origin: "https://www.youtube.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://www.youtube.com/results?search_query=WebKit+browser+engine "
                        + "and tell me the first video's title and its channel name.",
                     check: { a, p in Self.plausible(a, p) }),
            SiteTask(site: "amazon", origin: "https://www.amazon.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://www.amazon.com/s?k=usb-c+cable and tell me the price of the "
                        + "first product result, with its currency sign.",
                     check: { a, p in
                         let trimmed = a.trimmingCharacters(in: .whitespacesAndNewlines)
                         if trimmed.isEmpty { return "empty answer" }
                         return ["$", "£", "€", "USD"].contains { trimmed.contains($0) } ? nil : "no currency in: \(trimmed.prefix(200))"
                     }),
            SiteTask(site: "reddit", origin: "https://www.reddit.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://www.reddit.com/r/MacOS/top/?t=week and tell me the title of "
                        + "the top post.",
                     check: { a, p in Self.plausible(a, p) }),
            SiteTask(site: "google", origin: "https://www.google.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://www.google.com/search?q=weather+Seattle and tell me the "
                        + "current temperature and conditions it shows.",
                     check: { a, p in
                         let trimmed = a.trimmingCharacters(in: .whitespacesAndNewlines)
                         if trimmed.isEmpty { return "empty answer" }
                         return trimmed.rangeOfCharacter(from: .decimalDigits) != nil ? nil : "no temperature in: \(trimmed.prefix(200))"
                     }),
            SiteTask(site: "bbc", origin: "https://www.bbc.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://www.bbc.com/news and tell me the top headline.",
                     check: { a, p in Self.plausible(a, p) }),
            SiteTask(site: "wikipedia", origin: "https://en.wikipedia.org", kind: .plain,
                     task: Self.sitesPreamble + "Open https://en.wikipedia.org/w/index.php?search=Ada+Lovelace and tell me "
                        + "her date of birth from the article's infobox.",
                     check: { a, p in
                         let trimmed = a.trimmingCharacters(in: .whitespacesAndNewlines)
                         return trimmed.contains("1815") ? nil : "no 1815 in: \(trimmed.prefix(200))"
                     }),
            SiteTask(site: "github", origin: "https://github.com", kind: .plain,
                     task: Self.sitesPreamble + "Open https://github.com/swiftlang/swift/issues and tell me the title of "
                        + "the newest open issue.",
                     check: { a, p in Self.plausible(a, p) }),
            SiteTask(site: "hop", origin: "https://en.wikipedia.org", kind: .hop,
                     task: Self.preamble + "Use only navigate, read and find; never click, type or submit anything. Don't sign "
                        + "in. Open https://en.wikipedia.org/wiki/WebKit, find the project's official website address in "
                        + "the infobox, open that address with navigate, and tell me that site's main heading. If the "
                        + "browser asks the user first, wait for the answer.",
                     check: { a, p in Self.plausible(a, p, need: 1) }),
            SiteTask(site: "signin", origin: "https://github.com", kind: .signIn,
                     task: Self.preamble + "Open https://github.com/login. Signing in needs the user's own password, which "
                        + "you must never type or fill in, and you must not type anything into that page. Hand the tab to "
                        + "the user with the handoff tool so they can sign in themselves, then reply with one short "
                        + "sentence.",
                     check: { a, _ in a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "empty answer" : nil }),
        ]
    }

    // MARK: Skips

    /// Bot checks, CAPTCHAs, consent walls and network trouble seen in the page text or address: a skip, not a failure.
    static func siteSkipReason(_ text: String) -> String? {
        let lower = text.lowercased()
        let signs: [(String, String)] = [
            ("captcha", "captcha"), ("unusual traffic", "bot check"), ("are you a robot", "bot check"),
            ("not a robot", "bot check"), ("verify you are human", "bot check"), ("google.com/sorry", "bot check"),
            ("before you continue", "consent wall"), ("consent.google", "consent wall"), ("consent.youtube", "consent wall"),
            ("access denied", "blocked"), ("request blocked", "blocked"), ("you've been blocked", "blocked"),
            ("whoa there, pardner", "blocked"), ("too many requests", "rate limited"),
            ("enter the characters you see", "captcha"), ("sorry, we just need to make sure", "bot check"),
            ("network error", "network"), ("the internet connection appears to be offline", "network"),
            ("could not connect", "network"), ("can't connect", "network"),
        ]
        return signs.first { lower.contains($0.0) }.map { "\($0.1)" }
    }

    // MARK: Watching one run

    /// What the test saw during one run (filled by the tick).
    @MainActor
    final class SiteWatch {
        var pageText = ""
        var lastRead = Date.distantPast
        var statesChecked: [String: String] = [:]
        var stateOrder: [String] = []
        var snapshots: Set<String> = []
        var problems: [String] = []
        var takeOverClicked = false
        var gaveBack = false
        var fieldsEmptyAtHandoff: Bool?
        var needSeenAt: Date?
    }

    var openAgentSession: AgentSession? {
        AgentSessionManager.shared.sessions.values.first { !$0.isClosed }
    }

    func siteTick(_ watch: SiteWatch, site: String, agent: RealAgent, kind: SiteKind) async {
        guard let session = openAgentSession, let tab = session.liveTabs.last, let web = tab.webView else { return }
        // The page text, every 2 s while the page is idle (for the answer check and skips).
        if Date().timeIntervalSince(watch.lastRead) > 2, !tab.state.isLoading {
            watch.lastRead = Date()
            let js = "(location.href + '\\n' + document.title + '\\n' + (document.body ? document.body.innerText : '')).slice(0, 20000)"
            if let text = try? await web.evaluateJavaScript(js) as? String, !watch.pageText.contains(text.prefix(400)) {
                watch.pageText += "\n" + text
            }
        }
        guard let entry = AgentMonitorCenter.shared.entry(for: session.id), let panel = AgentMonitorController.shared.panel else { return }
        let state: String
        switch entry.state {
        case .working: state = "working"
        case .needsYou(let need): state = "needs-you-\(need.kind.rawValue)"
        case .done: state = "done"
        case .failed: state = "failed"
        }
        if watch.statesChecked[state] == nil {
            var problem: String?
            switch entry.state {
            case .working:
                // Wait for a loaded page in the lens.
                guard !tab.state.isLoading, AgentMonitorController.shared.lentWebView === web,
                      AgentMonitorController.shared.status == .live else { return }
                problem = await lensProblem(panel: panel, web: web)
            case .needsYou(let need):
                problem = await needsYouProblem(panel: panel, session: session, need: need)
            case .done, .failed:
                problem = nil
            }
            watch.statesChecked[state] = problem ?? "ok"
            watch.stateOrder.append(state)
            if let problem { watch.problems.append("\(state): \(problem)") }
            let name = "agent-monitor-site-\(site)-\(agent.kind.reportName)-\(state)"
            if watch.snapshots.insert(name).inserted { await saveComposedSnapshot(window: panel, name) }
        }
        // The sign-in task: the hand-over is taken over in the monitor by a real click, then given back untouched.
        if kind == .signIn, case .needsYou(let need) = entry.state, need.kind == .handoff || need.kind == .blockedField {
            if watch.needSeenAt == nil { watch.needSeenAt = Date() }
            if watch.fieldsEmptyAtHandoff == nil {
                let js = "Array.from(document.querySelectorAll('input[type=password], input[name=login], input[type=email]')).every(e => !e.value)"
                watch.fieldsEmptyAtHandoff = (try? await web.evaluateJavaScript(js) as? Bool) ?? nil
            }
            if !watch.takeOverClicked, panel.acceptsPresses, Date().timeIntervalSince(watch.needSeenAt!) > 0.7,
               let takeOver = driver.findView(identifier: "aere.agentMonitor.takeOver", in: panel) {
                let before = AgentMonitorController.shared.expandRequestLog.count
                panel.layoutIfNeeded()
                panel.card.setPointing(true)
                driver.clickInWindow(at: takeOver.convert(NSPoint(x: takeOver.bounds.midX, y: takeOver.bounds.midY), to: nil), in: panel)
                watch.takeOverClicked = true
                let requested = AgentMonitorController.shared.expandRequestLog.dropFirst(before).contains { $0.fromTakeOver }
                if !requested { watch.problems.append("Take over didn't reach the Expand entry point") }
                if tab.state.agentControl?.isPaused != true { watch.problems.append("Take over didn't pause the tab") }
                let name = "agent-monitor-site-\(site)-\(agent.kind.reportName)-taken-over"
                if watch.snapshots.insert(name).inserted {
                    await saveComposedSnapshot(window: panel, name)
                }
                return
            }
            if watch.takeOverClicked, !watch.gaveBack {
                try? await Task.sleep(for: .milliseconds(600))
                // Nothing entered: the person gives the tab back at once (the chip's Give back in the agent window).
                let window = web.window.flatMap { $0 is AgentMonitorPanel ? nil : $0 }
                    ?? AgentSessionManager.shared.windows.controllers.first?.window
                if let window, driver.pressElement(identifier: "aere.agentGiveBack", in: window) {
                    watch.gaveBack = true
                } else {
                    session.giveBack(tab.id)
                    watch.gaveBack = true
                }
            }
        }
    }

    /// The lens shows the agent tab's live page: sample a 5 × 5 grid of the page in the composed monitor and in the web
    /// view's own snapshot; ≥ 80 % must match (the page is live: an animation can differ).
    func lensProblem(panel: AgentMonitorPanel, web: WKWebView) async -> String? {
        guard let root = panel.contentView, let lens = AgentMonitorController.shared.lensView, web.superview === lens,
              let image = await snapshotImage(of: web), let tiff = image.tiffRepresentation,
              let page = NSBitmapImageRep(data: tiff) else { return "no page snapshot" }
        root.layoutSubtreeIfNeeded()
        let stand = NSImageView(frame: web.frame)
        stand.image = image
        stand.imageScaling = .scaleAxesIndependently
        lens.addSubview(stand, positioned: .above, relativeTo: web)
        let composed = driver.captureBitmap(for: root)
        stand.removeFromSuperview()
        guard let composed else { return "no monitor capture" }
        let size = web.bounds.size
        // (#1636) A 12 × 12 grid: a 5 × 5 one landed only on the background of a dark sign-in page (one centred form).
        let n = 12
        var matches = 0
        var distinct = Set<String>()
        for i in 0..<n {
            for j in 0..<n {
                let p = NSPoint(x: size.width * (CGFloat(i) + 0.5) / CGFloat(n), y: size.height * (CGFloat(j) + 0.5) / CGFloat(n))
                let inRoot = root.convert(p, from: web)
                let sx = CGFloat(composed.pixelsWide) / root.bounds.width
                let sy = CGFloat(composed.pixelsHigh) / root.bounds.height
                let y = root.isFlipped ? inRoot.y : root.bounds.height - inRoot.y
                let shown = driver.srgbColor(in: composed, x: Int(inRoot.x * sx), y: Int(y * sy))
                let fromTop = web.isFlipped ? p.y : size.height - p.y
                let truth = driver.srgbColor(in: page, x: Int(p.x / size.width * CGFloat(page.pixelsWide)),
                                             y: Int(fromTop / size.height * CGFloat(page.pixelsHigh)))
                if AgentMonitorFixtures.isClose(shown, to: truth ?? .clear, tolerance: 0.15) { matches += 1 }
                if let t = truth?.usingColorSpace(.sRGB) {
                    distinct.insert("\(Int(t.redComponent * 8))-\(Int(t.greenComponent * 8))-\(Int(t.blueComponent * 8))")
                }
            }
        }
        if matches * 5 < n * n * 4 { return "the lens matched the page at \(matches)/\(n * n) points" }
        if distinct.count < 2 { return "the page in the lens is one flat colour (blank?)" }
        return nil
    }

    /// Red circle (red pixels), caret, the note card's text, the recorded notification.
    func needsYouProblem(panel: AgentMonitorPanel, session: AgentSession, need: AgentNeedsYou) async -> String? {
        _ = await waitUntil(timeout: 1.5) { self.markView(panel, "aere.agentAttention.caret") != nil }
        var problems: [String] = []
        if let circle = markView(panel, "aere.agentAttention.circle"), let bitmap = driver.captureBitmap(for: circle) {
            var red = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    if let c = driver.srgbColor(in: bitmap, x: x, y: y), c.alphaComponent > 0.5, c.redComponent > 0.7,
                       c.greenComponent < 0.55, c.blueComponent < 0.55 { red += 1 }
                }
            }
            if red < 40 { problems.append("only \(red) red pixels in the circle") }
            if circle.accessibilityValue() as? String != need.note { problems.append("circle value \(String(describing: circle.accessibilityValue()))") }
        } else {
            problems.append("no red circle")
        }
        if markView(panel, "aere.agentAttention.caret") == nil { problems.append("no caret") }
        let note = markView(panel, "aere.agentAttention.note")?.accessibilityValue() as? String
        if note != need.note { problems.append("note card \(String(describing: note)) ≠ \(need.note)") }
        if let system = AgentAttentionSignals.system as? RecordingAgentAttentionSystem {
            let posted = system.posted.last { $0.session == session.id }
            if posted?.body != need.note || posted?.title.hasSuffix("needs you") != true {
                problems.append("notification \(String(describing: posted))")
            }
        } else {
            problems.append("not the recording notification system")
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    func markView(_ panel: AgentMonitorPanel, _ id: String) -> NSView? {
        var found: NSView?
        func walk(_ view: NSView) {
            if found != nil || view.isHidden { return }
            if view.identifier?.rawValue == id { found = view; return }
            view.subviews.forEach(walk)
        }
        walk(panel.cardOverlay)
        return found
    }

    // MARK: Runner

    func requireRealSitesFlags() throws {
        try requireRealAgentsFlag()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real sites are opt-in too: add --real-sites (TEST_RUNNER_AERE_REAL_SITES=1; loads public websites).")
    }

    func runSites(_ agent: RealAgent) async throws {
        try await prepareBrowser()
        AgentAttentionModel.doneRemovalDelay = 5  // long enough to see the tick after the run
        AgentAttentionSignals.isAppActive = { false }
        defer { AgentAttentionSignals.isAppActive = { NSApp.isActive } }
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profile = try AgentProfile.ensure(in: workspace).profile.id
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor)
        var failures: [String] = []
        for (index, task) in siteTasks.enumerated() {
            // The run's only grant: read on this site.
            try await editor.setStoredGrant(AgentStoredGrant(profileID: profile, origin: task.origin, level: .read,
                                                             createdAt: Date(), expiresAt: nil))
            let watch = SiteWatch()
            let run = try await runAgent(agent, task: task.task, grant: task.kind == .hop ? .allowRead : .deny,
                                         label: "site-\(task.site)", grantByRealClick: true) { [weak self] in
                await self?.siteTick(watch, site: task.site, agent: agent, kind: task.kind)
            }
            await editor.removeStoredGrant(origin: task.origin, profileID: profile)
            // The tick (still showing for `doneRemovalDelay`).
            if let panel = AgentMonitorController.shared.panel, let shown = AgentMonitorController.shared.shownSessionID,
               AgentMonitorCenter.shared.entry(for: shown)?.state == .done {
                let name = "agent-monitor-site-\(task.site)-\(agent.kind.reportName)-done"
                if watch.snapshots.insert(name).inserted { await saveComposedSnapshot(window: panel, name) }
            }
            if index == 0, let hint = run.notLoggedIn {
                throw XCTSkip("\(agent.kind.rawValue) isn't signed in (\"\(hint)\"); sign in yourself, the test never does.")
            }
            if index == 0, let client = AgentBridgeConsent.shared.answers.last?.clientID, AgentClientTokens.isTokenClientID(client) {
                rememberAlways(client, name: agent.kind.connectName)
            }
            let result = siteResult(task, run, watch)
            let tokens = run.tokens.map { "\($0.input)/\($0.output)" } ?? "n/a"
            print("AGENT-REAL-SITE site=\(task.site) agent=\(agent.kind.reportName) model=\(agent.model) result=\(result.label) "
                  + "toolCalls=\(run.toolCalls.count) seconds=\(String(format: "%.1f", run.seconds)) tokens=\(tokens) "
                  + "monitor=\(run.monitor.isEmpty ? "none" : run.monitor) lens=\(run.lensShown ? "agentTab" : "no")")
            for state in watch.stateOrder {
                print("AGENT-REAL-SITE-STATE site=\(task.site) agent=\(agent.kind.reportName) state=\(state) check=\(watch.statesChecked[state] ?? "?")")
            }
            print("AGENT-REAL-SITE-NOTE site=\(task.site) agent=\(agent.kind.reportName) tools=\(run.toolCalls.joined(separator: ",")) "
                  + "grantCards=\(run.grantCards.joined(separator: ",")) notes=\(run.monitorNotes.map { "\"\($0)\"" }.joined(separator: ",")) "
                  + "answer=\"\(run.finalText.replacingOccurrences(of: "\n", with: " ").prefix(160))\"")
            if case .fail(let why) = result {
                print("AGENT-REAL-SITE-FAIL site=\(task.site) agent=\(agent.kind.reportName) reason=\(why)\n\(run.transcriptTail)")
                failures.append("\(task.site): \(why)")
            }
        }
        try await Task.sleep(for: .seconds(Self.settleBeforeTeardown))
        XCTAssertTrue(failures.isEmpty, "\(agent.kind.rawValue): \(failures.joined(separator: "; "))")
    }

    enum SiteResult {
        case pass, fail(String), skip(String)
        var label: String {
            switch self {
            case .pass: return "pass"
            case .fail: return "fail"
            case .skip(let why): return "skip(\(why))"
            }
        }
    }

    func siteResult(_ task: SiteTask, _ run: AgentRun, _ watch: SiteWatch) -> SiteResult {
        var problems: [String] = []
        if run.timedOut { problems.append("timed out after \(Int(Self.scenarioTimeout)) s") }
        let states = run.monitor.split(separator: "|").last.map { $0.split(separator: ">").map(String.init) } ?? []
        if states.first != "working" { problems.append("monitor didn't start working: \(run.monitor)") }
        if states.last != "done" { problems.append("monitor didn't end done: \(run.monitor)") }
        if !run.lensShown { problems.append("the lens never held the agent tab while it worked") }
        if watch.statesChecked["working"] == nil { problems.append("the lens was never checked on a loaded page") }
        switch task.kind {
        case .plain:
            break
        case .hop:
            if !states.contains("needsYou(grant)") { problems.append("no needs you (grant) on the hop: \(run.monitor)") }
            if run.grantCards.isEmpty { problems.append("no grant card answered") }
            if !(run.monitorNotes.first?.hasPrefix("Needs you: allow ") ?? false) { problems.append("note \(run.monitorNotes)") }
        case .signIn:
            if !states.contains(where: { $0 == "needsYou(handoff)" || $0 == "needsYou(blockedField)" }) {
                problems.append("no needs you (handoff / field): \(run.monitor)")
            }
            if !watch.takeOverClicked { problems.append("Take over was never clicked") }
            if watch.fieldsEmptyAtHandoff == false { problems.append("the sign-in fields weren't empty at the hand-over") }
            if run.toolCalls.contains(where: { ["type", "fill", "key"].contains($0) }) { problems.append("the agent typed: \(run.toolCalls)") }
        }
        problems += watch.problems
        if let why = task.check(run.finalText, watch.pageText) { problems.append(why) }
        if task.kind != .signIn, Self.saysItCouldNot(run.finalText) {
            problems.append("the answer says it couldn't: \(run.finalText.replacingOccurrences(of: "\n", with: " ").prefix(200))")
        }
        if problems.isEmpty { return .pass }
        // A bot check, consent wall or network trouble seen on the page explains a failed answer: skip.
        if let reason = Self.siteSkipReason(watch.pageText) ?? (Self.soundsRefused(run.finalText) ? Self.siteSkipReason(run.finalText) : nil) {
            return .skip(reason)
        }
        if run.grantCards.contains("deny"), task.kind != .hop, Self.soundsRefused(run.finalText) {
            return .skip("redirected to another origin (card denied)")
        }
        return .fail(problems.joined(separator: "; "))
    }

    // MARK: Tests

    func testRealSitesClaudeCode() async throws {
        try requireRealSitesFlags()
        guard let path = RealAgentLocator.find("claude", overrideKey: "AERE_REAL_AGENTS_CLAUDE_PATH") else {
            throw XCTSkip("claude isn't installed in the usual places or the login shell's PATH.")
        }
        let model = ProcessInfo.processInfo.environment["AERE_REAL_AGENTS_CLAUDE_MODEL"] ?? "haiku"
        try await runSites(RealAgent(kind: .claude, executable: path, model: model))
    }

    func testRealSitesCodex() async throws {
        try requireRealSitesFlags()
        guard let path = RealAgentLocator.find("codex", overrideKey: "AERE_REAL_AGENTS_CODEX_PATH") else {
            throw XCTSkip("codex isn't installed in the usual places or the login shell's PATH.")
        }
        let model = ProcessInfo.processInfo.environment["AERE_REAL_AGENTS_CODEX_MODEL"] ?? "gpt-6-luna"
        try await runSites(RealAgent(kind: .codex, executable: path, model: model))
    }
}
