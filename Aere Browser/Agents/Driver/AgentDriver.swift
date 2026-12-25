//
//  AgentDriver.swift
//  Aere Browser
//
//  (M18 Phase 1) The agent driver: policy-free perception (and, from the actions stream, actions) on one tab.
//  `AgentDriver.shared` is `AgentServices.shared.driver`. Sessions decide whether a call may run; the driver only
//  requires the tab to be agent-controlled (`TabWebState.agentControl`) and attached.
//
//  Perception (docs/features/m18-agent-driver.md):
//    • `attach` adds the `aere-agent` world scripts to this tab only (all frames) and injects them into the document
//      already shown (WebKit private `-[WKUserContentController _addUserScriptImmediately:]`, guarded; without it the
//      main frame is injected on the first read). `detach` removes them for the next document and disarms the
//      current one (`__aereAgent.disarm()` in every known frame).
//    • `read` joins the frames' snapshots (child refs get an `f<id>` prefix), puts a header line in front
//      (`page r7 host/path "Title"`), keeps a revision per tab and answers a diff against the last full read of the
//      same mode and document when that is shorter.
//    • Frames: each frame says hello (`AgentPageFeature`); the driver keeps its `WKFrameInfo` under a new id. The
//      parent's snapshot names each iframe's frame path (`window.frames` indices, computed in the agent world), and
//      the child's snapshot is placed under it.
//
//  Helpers other driver files use: `webTab(_:)`, `evaluate(_:in:frame:arguments:)`, `callAgent(_:in:frame:arguments:)`,
//  `resolve(_:in:)`, `snapshotDiff(tab:)`, `frameOffset(_:in:)`.
//

import AppKit
import Foundation
import WebKit

/// One child frame that said hello (the main frame is id 0 and needs no entry).
@MainActor
struct AgentFrame {
    let id: Int
    var info: WKFrameInfo
    var path: [Int]
}

/// A frame to run agent-world JS in: id 0 with no info is the main frame.
@MainActor
struct AgentFrameHandle {
    let id: Int
    let info: WKFrameInfo?

    static let main = AgentFrameHandle(id: 0, info: nil)
    var refPrefix: String { id == 0 ? "" : "f\(id)" }
}

/// The driver's memory of one attached tab.
@MainActor
final class AgentDriverTabState {
    var frames: [Int: AgentFrame] = [:]
    var nextFrameID = 1
    /// The highest ref number seen in this tab, passed to each new document so its refs never reuse an old number.
    private(set) var refFloor = 0
    /// (2026-12-23) The numbers this tab's refs have had. A session's tabs share one count (`AgentDriver.refFloor(of:)`), so a ref
    /// used on another tab than its own is told apart instead of hitting whatever has that number there.
    private(set) var refNumbers: [ClosedRange<Int>] = []
    var revision = 0
    /// The last full read the agent got, per mode (body without the header), and its revision.
    var lastBody: [AgentSnapshotMode: String] = [:]
    var lastRevision: [AgentSnapshotMode: Int] = [:]
    /// (2026-12-23) Modes whose last read a script took: the agent may never have seen it, so its own next read isn't told
    /// as changes from it.
    var readByScript: Set<AgentSnapshotMode> = []
    /// Bumped on every main-frame commit.
    var documentGeneration = 0
    /// Frame hellos received (tests).
    var helloCount = 0
    /// (Actions stream) What the actions remember for this tab: developer data, armed upload, speculative snapshot.
    let actions = AgentActionsState()
    /// (Integration) The frame filter in effect: set by every `read(…, allowedFrameOrigins:)` (nil = every frame) and
    /// by the `find` / `batch` overloads with a filter; `find`, actions and their diffs without their own filter use
    /// this one. A change of filter forgets the diff baselines and the speculative snapshot (no diff or cached answer
    /// is ever computed against a read made under another filter).
    var allowedFrameOrigins: Set<String>?
    /// The main frame's `WKFrameInfo` from its last hello and the document generation it belongs to.
    var mainFrameInfo: WKFrameInfo?
    var mainFrameInfoGeneration = -1
    /// (Review round 2026-12-11, #1696) The document generation the tab was woken into after sleeping (a stale ref
    /// in it says why), nil when it never slept.
    var wokeGeneration: Int?

    func frame(path: [Int]) -> AgentFrame? { frames.values.first { $0.path == path } }

    /// The page's count after a read that started from `floor`.
    func noteRefs(upTo counter: Int, from floor: Int) {
        guard counter > refFloor else { return }
        let first = max(refFloor, floor) + 1
        if first <= counter {
            if let last = refNumbers.last, last.upperBound + 1 == first {
                refNumbers[refNumbers.count - 1] = last.lowerBound...counter
            } else {
                refNumbers.append(first...counter)
                if refNumbers.count > 200 { refNumbers.removeFirst() }
            }
        }
        refFloor = counter
    }
}

/// How a call changes the tab's frame filter: `.keep` (the last read's) or `.set` (its own, which then stays).
enum AgentFrameFilterChange {
    case keep
    case set(Set<String>?)
}

/// One frame's snapshot answer.
@MainActor
struct AgentFrameSnapshot {
    var text: String
    var path: [Int]
    /// Frame markers in `text` (`\u{1}F<marker>` lines) with the child path each one shows.
    var markers: [Int: [Int]]
    var modal: Bool
}

@MainActor
final class AgentDriver: AgentDriving {
    static let shared = AgentDriver()

    /// Screenshots are at most this many pixels wide.
    static let maxScreenshotWidth = 1280
    /// Marker of a child frame's place in a parent's snapshot text.
    nonisolated static let frameMarkerPrefix = "\u{1}F"

    private(set) var states: [UUID: AgentDriverTabState] = [:]
    /// The console switch as last seen (see `consoleSettingMayHaveChanged`).
    var consoleCaptureWasOn = true

    /// (Actions stream) Folders the user shared for uploads, per agent tab (Agents/Sessions sets it). Files in them go in
    /// without a question; the user is asked about any other (`AgentDriveGuard.askUpload`).
    var uploadFolders: (@MainActor (AgentTabID) -> [URL])?

    /// Forgets a closed tab's state (called by the actions before each action).
    func forgetState(of id: UUID) { states[id] = nil }

    private init() {}

    // MARK: Tab state

    func isAttached(_ tab: WebKitTab) -> Bool { states[tab.id] != nil }

    func state(of tab: WebKitTab) -> AgentDriverTabState? { states[tab.id] }

    /// The other tabs of the session that has `tab`.
    func siblings(of tab: WebKitTab) -> [(tab: WebKitTab, state: AgentDriverTabState)] {
        guard let session = tab.state.agentControl?.sessionID else { return [] }
        return states.compactMap { uuid, state in
            guard uuid != tab.id, let other = AgentTabLookup.tab(AgentTabID(uuid)), !other.isClosed,
                  other.state.agentControl?.sessionID == session else { return nil }
            return (other, state)
        }
    }

    /// The highest ref number each session's tabs have had, closed ones too: a number is never given out twice.
    private var refFloors: [AgentSessionID: Int] = [:]

    /// The number a page's next refs start after.
    func refFloor(of tab: WebKitTab) -> Int {
        max(states[tab.id]?.refFloor ?? 0, tab.state.agentControl.flatMap { refFloors[$0.sessionID] } ?? 0)
    }

    private func noteRefs(of tab: WebKitTab, upTo counter: Int, from floor: Int) {
        states[tab.id]?.noteRefs(upTo: counter, from: floor)
        if let session = tab.state.agentControl?.sessionID { refFloors[session] = max(refFloors[session] ?? 0, counter) }
    }

    /// The agent-controlled tab with this id, else an error that says what to do.
    func webTab(_ id: AgentTabID) throws -> WebKitTab {
        guard let tab = AgentTabLookup.tab(id), !tab.isClosed else {
            throw AgentError(code: .noSuchTab, message: "No open tab \(id).",
                             nextStep: "List the tabs with `tabs` and use one of their ids.")
        }
        guard tab.isAgentControlled else {
            throw AgentError(code: .notAllowed, message: "Tab \(id) isn't under agent control.",
                             nextStep: "Open your own tab with `navigate` (newTab), or ask the user to give you this tab.")
        }
        return tab
    }

    /// `webTab` plus the attached state (attaching on the way, as a session would have).
    func attachedTab(_ id: AgentTabID, allowingPrompt: Bool = false) async throws -> (WebKitTab, AgentDriverTabState) {
        purgeClosedTabs()  // (QA) a read frees the state of tabs that closed, not only an action
        let tab = try webTab(id)
        // (Actions) A JavaScript dialog stops the page's script: nothing can be read from it until it is answered.
        if !allowingPrompt, let prompt = blockingPrompt(tab) { throw dialogError(prompt) }
        if states[tab.id] == nil { try await attach(id) }
        guard let state = states[tab.id] else {
            throw AgentError(code: .internalError, message: "Tab \(id) could not be attached.", nextStep: "Try again.")
        }
        if tab.webView == nil, tab.state.url != nil { try await wake(tab, state: state) }
        guard tab.webView != nil else {
            throw AgentError(code: .pageError, message: "Tab \(id) has no page loaded.", nextStep: "Navigate it first.")
        }
        return (tab, state)
    }

    /// (Review round 2026-12-11, #1696) An agent tab that slept (budget, sweep, memory pressure) is woken by the next
    /// call on it: a new web view gets the agent scripts from its configuration (the tab is still attached), the page
    /// reloads from its saved back/forward state, and the call goes on once it has loaded. Refs from before are stale
    /// (`staleError` says the tab slept).
    private func wake(_ tab: WebKitTab, state: AgentDriverTabState) async throws {
        let started = Date()
        var sawLoading = false
        tab.wake()
        wokenTabs += 1
        let grace = DispatchWorkItem { AgentTabEvents.signal(tab.id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: grace)
        defer { grace.cancel() }
        let loaded = try await AgentTabEvents.waitFor(tab, timeout: 20) { () -> Bool? in
            if tab.isClosed { return false }
            if tab.state.navigationFailure != nil { return true }
            if tab.state.isLoading { sawLoading = true }
            else if tab.webView != nil, sawLoading || Date().timeIntervalSince(started) > 0.6 { return true }
            return nil
        }
        if tab.isClosed || loaded == false { throw AgentDriveGuard.closed }
        state.wokeGeneration = state.documentGeneration
    }

    // MARK: Attach / detach

    func attach(_ id: AgentTabID) async throws {
        let tab = try webTab(id)
        guard states[tab.id] == nil else { return }
        states[tab.id] = AgentDriverTabState()
        if let controller = tab.webView?.configuration.userContentController {
            AgentPageFeature.shared.installHandler(in: controller)
            // The document on screen: inject now (all frames) when WebKit lets us, then rebuild the tab's scripts
            // so the next documents get them once (the rebuild removes the immediate copies from the list).
            if Self.addUserScriptsImmediately(AgentPageFeature.makeUserScripts(), to: controller) {
                injectedImmediately += 1
            }
        }
        AerePageFeatures.refreshUserScripts(of: tab)
    }

    func detach(_ id: AgentTabID) async {
        guard let uuid = id.uuid, let state = states.removeValue(forKey: uuid) else { return }
        guard let tab = AgentTabLookup.tab(id), let webView = tab.webView else { return }
        AerePageFeatures.refreshUserScripts(of: tab)
        let disarm = "if (globalThis.__aereAgent) { globalThis.__aereAgent.disarm(); } "
            + "else if (globalThis.__aereAgentStub) { globalThis.__aereAgentStub.disarm(); } return true;"
        var handles = [AgentFrameHandle.main]
        handles += state.frames.values.map { AgentFrameHandle(id: $0.id, info: $0.info) }
        for handle in handles {
            _ = try? await Self.callAsync(disarm, arguments: [:], in: webView, frame: handle.info, tab: tab)
        }
    }

    /// Tests: forgets every attached tab at once (their scripts are rebuilt without the agent world).
    func resetForTests() {
        let ids = Array(states.keys)
        states.removeAll()
        for id in ids {
            if let tab = AgentTabLookup.tab(AgentTabID(id)) { AerePageFeatures.refreshUserScripts(of: tab) }
        }
    }

    /// Times attach injected into the current document through the private API (tests).
    private(set) var injectedImmediately = 0

    /// (WebKit private, guarded) Adds `scripts` and runs them in the documents already loaded.
    private static func addUserScriptsImmediately(_ scripts: [WKUserScript], to controller: WKUserContentController) -> Bool {
        let selector = NSSelectorFromString("_addUserScriptImmediately:")
        guard controller.responds(to: selector) else { return false }
        for script in scripts { controller.perform(selector, with: script) }
        return true
    }

    // MARK: Frames (called by AgentPageFeature)

    /// A frame's hello: keeps its `WKFrameInfo`, answers its id (nil = ignored).
    func frameSaidHello(_ tab: WebKitTab, info: WKFrameInfo, path: [Int]) -> Int? {
        guard tab.isAgentControlled, let state = states[tab.id] else { return nil }
        state.helloCount += 1
        if info.isMainFrame {
            guard path.isEmpty else { return nil }
            state.mainFrameInfo = info
            state.mainFrameInfoGeneration = state.documentGeneration
            return 0
        }
        guard !path.isEmpty else { return nil }
        // A frame at the same place again is a new document: a new id, so the old one's refs go stale.
        if let old = state.frame(path: path) { state.frames[old.id] = nil }
        let id = state.nextFrameID
        state.nextFrameID += 1
        state.frames[id] = AgentFrame(id: id, info: info, path: path)
        return id
    }

    func pageDidCommit(_ tab: WebKitTab) {
        defer { AgentTabEvents.signal(tab.id) }  // (Review round, #1647) waits on a navigation wake up
        guard let state = states[tab.id] else { return }
        state.frames.removeAll()
        state.lastBody.removeAll()
        state.readByScript.removeAll()
        state.lastRevision.removeAll()
        state.documentGeneration += 1
    }

    // MARK: Running JS (aere-agent world only)

    /// Runs `js` as an async function body in the `aere-agent` world of `frame` (main when nil). JS exceptions become
    /// `AgentError(.pageError)`.
    func evaluate(_ js: String, in tab: WebKitTab, frame: AgentFrameHandle? = nil,
                  arguments: [String: Any] = [:]) async throws -> Any? {
        guard let webView = tab.webView else {
            throw AgentError(code: .pageError, message: "The tab has no page loaded.", nextStep: "Navigate it first.")
        }
        pageCallCount += 1
        return try await Self.callAsync(js, arguments: arguments, in: webView, frame: frame?.info, tab: tab)
    }

    /// (Review round, #1646) Ends with `.noSuchTab` when `tab` closes and `.cancelled` when the caller is cancelled,
    /// whether or not WebKit ever answers; the web view isn't kept by a pending call.
    private static func callAsync(_ js: String, arguments: [String: Any], in webView: WKWebView,
                                  frame: WKFrameInfo?, tab: WebKitTab? = nil) async throws -> Any? {
        try await AgentCallShot<Any?>.run(tab: tab) { [weak webView] shot in
            guard let webView else { shot.finish(.failure(AgentDriveGuard.closed)); return }
            webView.callAsyncJavaScript(js, arguments: arguments, in: frame, in: AgentPageScripts.world) { result in
                switch result {
                case .success(let value): shot.finish(.success(value is NSNull ? nil : value))
                case .failure(let error): shot.finish(.failure(Self.pageError(error)))
                }
            }
        }
    }

    nonisolated static func pageError(_ error: Error) -> AgentError {
        let nsError = error as NSError
        let message = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String ?? nsError.localizedDescription
        if nsError.domain == WKError.errorDomain, nsError.code == WKError.javaScriptInvalidFrameTarget.rawValue {
            return AgentError(code: .staleRef, message: "That frame has gone.", nextStep: "Read the page again.")
        }
        return AgentError(code: .pageError, message: "Page script error: \(message)", nextStep: nil)
    }

    /// Runs `body` (a function body that may use `__aereAgent` and `args`) in a frame and decodes its JSON answer.
    /// Injects the agent script once when the frame doesn't have it yet (a page loaded before attach, about:blank).
    func callAgent(_ body: String, in tab: WebKitTab, frame: AgentFrameHandle? = nil,
                   arguments: [String: Any] = [:]) async throws -> Any? {
        let frame = frame ?? .main
        // (2026-12-23) Every call may give out refs (a read, but also what is in the way of a click): each starts above the
        // session's count and says where the page's count is now. Frames number their own.
        let floor = refFloor(of: tab)
        // A child frame may have gone on to another site since its hello: the script itself looks where it is.
        var origins: [String] = []
        if frame.id != 0, let filter = states[tab.id]?.allowedFrameOrigins,
           Self.isAllowed(frame.info.flatMap { Self.normalizedOrigin($0.securityOrigin) }, by: filter) { origins = Array(filter) }
        let wrapped = "if (origins.length && !origins.includes(self.origin)) { return '\\u0001moved'; }\n"
            + "if (!globalThis.__aereAgent) { return '\\u0001missing'; }\n__aereAgent.count(floor);\nconst __r = await (async () => {\n"
            + body + "\n})();\nreturn JSON.stringify({ r: __r === undefined ? null : __r, n: __aereAgent.count(0) });"
        let given: [String: Any] = ["args": arguments, "floor": frame.id == 0 ? floor : 0, "origins": origins]
        var answer = try await evaluate(wrapped, in: tab, frame: frame, arguments: given)
        if let text = answer as? String, text == "\u{1}missing" {
            try await inject(into: tab, frame: frame)
            answer = try await evaluate(wrapped, in: tab, frame: frame, arguments: given)
        }
        guard let text = answer as? String else {
            throw AgentError(code: .internalError, message: "The agent script isn't running in this frame.",
                             nextStep: "Reload the page and read it again.")
        }
        if text == "\u{1}moved" {
            throw AgentError(code: .staleRef, message: "That frame has gone.", nextStep: "Read the page again.")
        }
        if text == "\u{1}missing" {
            throw AgentError(code: .internalError, message: "The agent script couldn't start in this page.",
                             nextStep: "Reload the page and read it again.")
        }
        let both = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        if frame.id == 0, let count = both?["n"] as? Int { noteRefs(of: tab, upTo: count, from: floor) }
        return both?["r"]
    }

    private func inject(into tab: WebKitTab, frame: AgentFrameHandle) async throws {
        guard let webView = tab.webView else { return }
        for source in AgentPageFeature.agentWorldSources {
            try await AgentCallShot<Void>.run(tab: tab) { [weak webView] shot in
                guard let webView else { shot.finish(.failure(AgentDriveGuard.closed)); return }
                webView.evaluateJavaScript(source + "\n;0", in: frame.info, in: AgentPageScripts.world) { result in
                    switch result {
                    case .success: shot.finish(.success(()))
                    case .failure(let error): shot.finish(.failure(Self.pageError(error)))
                    }
                }
            }
        }
        injectedOnDemand += 1
    }

    /// Times a frame was injected on demand (tests).
    private(set) var injectedOnDemand = 0
    /// (Review round 2026-12-11, #1696) Sleeping tabs woken by a call (tests).
    private(set) var wokenTabs = 0
    /// (Review round) Page calls made through `evaluate` (tests: nothing reaches the page after a call ends).
    var pageCallCount = 0
    /// (Review round 2026-12-11, #1698) Developer-data messages that reached the driver (tests: console batching).
    var devDataMessageCount = 0
    /// (Review round, #1650) Times a tab's web view was put in a window for real input (tests).
    var hostedForInput = 0

    // MARK: Refs

    /// `f2b4` → frame 2, `b4`; `b4` → main frame. Malformed refs are `.invalidArguments`.
    nonisolated static func parse(_ ref: AgentRef) -> (frame: Int, local: String)? {
        let raw = ref.rawValue
        guard raw.count <= 24, let match = raw.wholeMatch(of: /(?:f(\d{1,6}))?([abtcrsomgLxdhie])(\d{1,9})/) else { return nil }
        let frame = match.1.flatMap { Int($0) } ?? 0
        return (frame, String(match.2) + String(match.3))
    }

    /// The frame and local ref of `ref`, checked against the live page. A ref whose element has gone is
    /// `.staleRef` with the nearest current match as the next step.
    func resolve(_ ref: AgentRef, in tab: WebKitTab) async throws -> (frame: AgentFrameHandle, localRef: String) {
        guard let parsed = Self.parse(ref) else {
            throw AgentError(code: .invalidArguments, message: "\(AgentUntrustedText.line(ref.rawValue, limit: 80)) isn't a ref.",
                             nextStep: "Use a ref from the last read, like b7 or f2b4.")
        }
        let handle: AgentFrameHandle
        if parsed.frame == 0 {
            handle = .main
        } else {
            guard let frame = states[tab.id]?.frames[parsed.frame] else {
                throw AgentError(code: .staleRef, message: "\(ref) is from a frame that has gone or reloaded.",
                                 nextStep: "Read the page again for current refs.")
            }
            handle = AgentFrameHandle(id: frame.id, info: frame.info)
        }
        let answer = try await callAgent("""
            const el = __aereAgent.element(args.ref);
            return el ? { ok: true } : { ok: false, nearest: __aereAgent.nearest(args.ref) };
            """, in: tab, frame: handle, arguments: ["ref": parsed.local]) as? [String: Any]
        if answer?["ok"] as? Bool == true { return (handle, parsed.local) }
        // (2026-12-23) A ref from another of the agent's tabs: that is where to use it.
        if parsed.frame == 0, let number = Int(parsed.local.dropFirst()),
           states[tab.id]?.refNumbers.contains(where: { $0.contains(number) }) != true,
           let other = siblings(of: tab).first(where: { $0.state.refNumbers.contains { $0.contains(number) } }) {
            throw AgentError(code: .staleRef, message: "\(ref) isn't on this tab: it is from another of your tabs, \(AgentTabID(other.tab.id)).",
                             nextStep: "Add that tab's id to the call, or read this tab for its own refs.")
        }
        if let state = states[tab.id], let woke = state.wokeGeneration, woke == state.documentGeneration {
            throw AgentError(code: .staleRef, message: "\(ref) is from before this tab slept; it reloaded when you used it again.",
                             nextStep: "Read the page again for current refs.")
        }
        throw staleError(ref, nearest: answer?["nearest"] as? String, prefix: handle.refPrefix)
    }

    func staleError(_ ref: AgentRef, nearest: String?, prefix: String) -> AgentError {
        if let nearest = nearest.map({ AgentUntrustedText.line($0, limit: 90) }), !nearest.isEmpty {
            return AgentError(code: .staleRef, message: "\(ref) is no longer on the page.",
                              nextStep: "The nearest current match is \(prefix)\(nearest): use it, or read the page again. Names keep working when a page redraws.")
        }
        return AgentError(code: .staleRef, message: "\(ref) is no longer on the page.",
                          nextStep: "Read the page again for current refs, or use its name, like button \"Save\": a name still works after the page loads or redraws.")
    }

    /// The offset of `frame`'s viewport in the main frame's viewport (CSS px), from the rects each parent reports.
    func frameOffset(_ frame: AgentFrameHandle, in tab: WebKitTab) async throws -> CGPoint {
        guard frame.id != 0, let state = states[tab.id], let entry = state.frames[frame.id] else { return .zero }
        var offset = CGPoint.zero
        for depth in 0..<entry.path.count {
            let parentPath = Array(entry.path.prefix(depth))
            let parent: AgentFrameHandle
            if parentPath.isEmpty { parent = .main } else {
                guard let found = state.frame(path: parentPath) else { break }
                parent = AgentFrameHandle(id: found.id, info: found.info)
            }
            let box = try await callAgent("return __aereAgent.frameBox(args.index);", in: tab, frame: parent,
                                          arguments: ["index": entry.path[depth]]) as? [String: Any]
            offset.x += (box?["x"] as? Double) ?? 0
            offset.y += (box?["y"] as? Double) ?? 0
        }
        return offset
    }

    // MARK: Snapshots

    private func frameSnapshot(_ handle: AgentFrameHandle, in tab: WebKitTab, state: AgentDriverTabState,
                               options: [String: Any]) async throws -> AgentFrameSnapshot? {
        var args = options
        args["refPrefix"] = handle.refPrefix
        guard let answer = try await callAgent("return __aereAgent.snapshot(args);", in: tab, frame: handle,
                                               arguments: args) as? [String: Any] else { return nil }
        if answer["stale"] as? Bool == true {
            throw staleError(AgentRef(rawValue: handle.refPrefix + ((options["ref"] as? String) ?? "")),
                             nearest: answer["nearest"] as? String, prefix: handle.refPrefix)
        }
        var markers: [Int: [Int]] = [:]
        for case let frame as [String: Any] in (answer["frames"] as? [Any]) ?? [] {
            if let marker = frame["marker"] as? Int, let path = frame["path"] as? [Int] { markers[marker] = path }
        }
        return AgentFrameSnapshot(text: (answer["text"] as? String) ?? "",
                                  path: (answer["path"] as? [Int]) ?? [], markers: markers,
                                  modal: answer["modal"] as? Bool ?? false)
    }

    /// The child frames' snapshots by path (frames that fail are forgotten).
    private func childSnapshots(in tab: WebKitTab, state: AgentDriverTabState,
                                options: [String: Any]) async -> [[Int]: AgentFrameSnapshot] {
        var results: [[Int]: AgentFrameSnapshot] = [:]
        var childOptions = options
        childOptions["ref"] = nil
        for frame in state.frames.values.sorted(by: { $0.id < $1.id }) {
            // (Integration) A frame the user didn't grant is never asked for its text: one placeholder line instead.
            let origin = Self.normalizedOrigin(frame.info.securityOrigin)
            if !Self.isAllowed(origin, by: state.allowedFrameOrigins) {
                results[frame.path] = AgentFrameSnapshot(text: Self.placeholder("f\(frame.id)", origin: origin),
                                                         path: frame.path, markers: [:], modal: false)
                continue
            }
            let handle = AgentFrameHandle(id: frame.id, info: frame.info)
            do {
                guard let snapshot = try await frameSnapshot(handle, in: tab, state: state, options: childOptions) else { continue }
                state.frames[frame.id]?.path = snapshot.path
                results[snapshot.path] = snapshot
            } catch {
                state.frames[frame.id] = nil
            }
        }
        return results
    }

    /// Replaces frame markers with the child frames' snapshots, indented under their iframe line.
    nonisolated static func expand(_ snapshot: AgentFrameSnapshot.Text, children: [[Int]: AgentFrameSnapshot.Text],
                                   depth: Int = 0) -> String {
        var lines: [String] = []
        for line in snapshot.text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            guard trimmed.hasPrefix(frameMarkerPrefix), let marker = Int(trimmed.dropFirst(2)) else {
                lines.append(String(line))
                continue
            }
            let indent = String(repeating: " ", count: line.count - trimmed.count)
            guard depth < 8, let path = snapshot.markers[marker], let child = children[path] else {
                lines.append(indent + "(frame not loaded yet)")
                continue
            }
            let inner = expand(child, children: children, depth: depth + 1)
            lines += inner.split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 }
        }
        return lines.joined(separator: "\n")
    }

    /// `whole`: with nothing folded or cut, taken beside the read of `mode` (it leaves the page's revision alone).
    private func joinedSnapshot(_ tab: WebKitTab, state: AgentDriverTabState, mode: AgentSnapshotMode,
                                ref: AgentRef? = nil, whole: Bool = false) async throws -> String {
        var options: [String: Any] = ["mode": mode == .interactive ? "interactive" : "overview"]
        if mode == .full || mode == .text || whole { options["fold"] = false; options["cut"] = false }
        if mode == .text { options["plain"] = true }
        if mode == .text || whole { options["aside"] = true }
        if whole { options["uncapped"] = true }
        var handle = AgentFrameHandle.main
        if let ref {
            let resolved = try await resolve(ref, in: tab)
            handle = resolved.frame
            options["ref"] = resolved.localRef
            try ensureGranted(handle, ref: ref, tab: tab, state: state)
        } else if let line = mainPlaceholder(tab, state: state) {
            return line
        }
        guard let top = try await frameSnapshot(handle, in: tab, state: state, options: options) else { return "" }
        // (2026-12-22) The page went on to a checkout while it was read.
        if let block = AgentDriveGuard.pageBlock?(tab) { throw block }
        guard top.text.contains(Self.frameMarkerPrefix) else { return top.text }
        let children = await childSnapshots(in: tab, state: state, options: options)
        return Self.expand(top.plain, children: children.mapValues(\.plain))
    }

    /// The address as a read shows it: host, path, the start of the query.
    static func place(of tab: WebKitTab) -> String {
        var place = ""
        if let url = tab.state.url ?? tab.webView?.url {
            if let host = url.host(percentEncoded: false) {
                place = host + (url.port.map { ":\($0)" } ?? "") + url.path(percentEncoded: false)
                if let query = url.query(percentEncoded: false), !query.isEmpty {
                    place += "?" + (query.count > 40 ? String(query.prefix(39)) + "…" : query)
                }
            } else {
                place = url.absoluteString
            }
        }
        return place.count > 120 ? String(place.prefix(119)) + "…" : place
    }

    private func header(for tab: WebKitTab, revision: Int, mode: AgentSnapshotMode) -> String {
        let place = Self.place(of: tab)
        let title = AgentDevData.oneLine(tab.webView.map { PageText.singleLine($0.title ?? "") } ?? tab.state.title).replacingOccurrences(of: "\"", with: "\\\"")
        let modeText = mode == .overview ? "" : " (\(mode.rawValue))"
        return "page r\(revision) \(place) \"\(title.prefix(120))\"\(modeText)"
    }

    /// Records `body` as the latest full read of `mode` and answers the text to send: the diff against the previous
    /// read of the same document when that is shorter, else the full snapshot.
    /// (Review round 2026-12-11, #1695) The diff runs off the main actor (`AgentSnapshotDiff` is nonisolated); the
    /// revision and the baseline are recorded before it, so the state is the same whatever the diff takes.
    /// `forScript`: everything, never changes (a script would take them for the page).
    private func answer(_ body: String, tab: WebKitTab, state: AgentDriverTabState, mode: AgentSnapshotMode,
                        forScript: Bool = false, isRead: Bool = false) async -> AgentSnapshot {
        let previous = state.lastBody[mode]
        let previousRevision = state.lastRevision[mode]
        if previous != body { state.revision += 1 }
        let revision = previous == body ? (previousRevision ?? state.revision) : state.revision
        state.lastBody[mode] = body
        state.lastRevision[mode] = revision
        let full = header(for: tab, revision: revision, mode: mode) + "\n" + body
        let unseen = isRead && state.readByScript.remove(mode) != nil
        if forScript { state.readByScript.insert(mode) }
        if !forScript, !unseen, let previous, let previousRevision, previous != body,
           let diff = await Task.detached(priority: .userInitiated, operation: {
               AgentSnapshotDiff.diff(old: previous, new: body, from: previousRevision, to: revision)
           }).value,
           diff.utf8.count < full.utf8.count {
            return AgentSnapshot(text: diff, revision: revision, mode: mode, baseRevision: previousRevision)
        }
        return AgentSnapshot(text: full, revision: revision, mode: mode, baseRevision: nil)
    }

    // MARK: Frame filter (integration)

    /// `scheme://host[:port]` of a WebKit security origin, spelled like `AgentTargetInfo.frameOrigin` and the grants
    /// (`AgentOrigin`): lower-cased host, default ports dropped, IPv6 in brackets; nil for an opaque origin or any
    /// scheme that isn't http(s).
    static func normalizedOrigin(_ origin: WKSecurityOrigin) -> String? {
        var host = origin.host
        guard !origin.`protocol`.isEmpty, !host.isEmpty else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        return AgentOrigin.normalized("\(origin.`protocol`)://\(host)" + (origin.port != 0 ? ":\(origin.port)" : ""))
    }

    /// nil filter = everything; otherwise the origin must be known and in the set.
    nonisolated static func isAllowed(_ origin: String?, by filter: Set<String>?) -> Bool {
        guard let filter else { return true }
        guard let origin else { return false }
        return filter.contains(origin)
    }

    /// The one line that stands for a frame the user didn't grant (no text, no refs).
    nonisolated static func placeholder(_ frame: String, origin: String?) -> String {
        "frame \(frame) \(origin ?? "(opaque origin)") (not granted)"
    }

    /// The main frame's origin: WebKit's `WKFrameInfo` from this document's hello, else the committed URL's origin.
    func mainFrameOrigin(_ tab: WebKitTab, state: AgentDriverTabState) -> String? {
        if let info = state.mainFrameInfo, state.mainFrameInfoGeneration == state.documentGeneration {
            return Self.normalizedOrigin(info.securityOrigin)
        }
        return tab.webView?.url.flatMap { AgentOrigin.string(of: $0) }
    }

    /// The placeholder line when a filter is in effect and the main frame isn't granted, else nil.
    private func mainPlaceholder(_ tab: WebKitTab, state: AgentDriverTabState) -> String? {
        guard state.allowedFrameOrigins != nil else { return nil }
        let origin = mainFrameOrigin(tab, state: state)
        return Self.isAllowed(origin, by: state.allowedFrameOrigins) ? nil : Self.placeholder("main", origin: origin)
    }

    /// The origin of `frame` (main or a child) as WebKit reports it.
    func frameOrigin(of frame: AgentFrameHandle, tab: WebKitTab, state: AgentDriverTabState) -> String? {
        frame.id == 0 ? mainFrameOrigin(tab, state: state) : frame.info.flatMap { Self.normalizedOrigin($0.securityOrigin) }
    }

    /// Refuses to look inside a frame the filter doesn't grant.
    func ensureGranted(_ frame: AgentFrameHandle, ref: AgentRef, tab: WebKitTab, state: AgentDriverTabState) throws {
        guard state.allowedFrameOrigins != nil else { return }
        let origin = frameOrigin(of: frame, tab: tab, state: state)
        guard !Self.isAllowed(origin, by: state.allowedFrameOrigins) else { return }
        throw AgentError(code: .notGranted,
                         message: "\(ref) is in a frame the user hasn't allowed (\(origin ?? "opaque origin")).",
                         nextStep: "Ask the user to allow that site, or use refs from the page's own frames.")
    }

    /// Puts `filter` in effect for `state`; a different filter forgets what diffs and the speculative snapshot were
    /// made under (their text may come from frames the new filter excludes).
    func setFrameFilter(_ filter: Set<String>?, state: AgentDriverTabState) {
        guard state.allowedFrameOrigins != filter else { return }
        state.allowedFrameOrigins = filter
        state.lastBody.removeAll()
        state.lastRevision.removeAll()
        state.readByScript.removeAll()
        state.actions.speculative = nil
    }

    /// Puts a frame filter in effect for `tab` without reading (what a later action's diff and `find` use).
    func setFrameFilter(_ filter: Set<String>?, for id: AgentTabID) async throws {
        let (_, state) = try await attachedTab(id, allowingPrompt: true)
        setFrameFilter(filter, state: state)
    }

    /// (Integration) Describes `ref` without acting: frame origin from WebKit, main-frame flag, field kind.
    func target(_ id: AgentTabID, ref: AgentRef) async throws -> AgentTargetInfo {
        let tab = try webTab(id)
        return try await untilTabCloses(tab) { try await self.targetNow(id, ref: ref) }
    }

    private func targetNow(_ id: AgentTabID, ref: AgentRef) async throws -> AgentTargetInfo {
        let (tab, state) = try await attachedTab(id)
        let resolved = try await resolve(ref, in: tab)
        let raw = try await callAgent("return __aereAgentTarget ? __aereAgentTarget.fieldKind(args.ref) : 'none';", in: tab,
                                      frame: resolved.frame, arguments: ["ref": resolved.localRef]) as? String
        return AgentTargetInfo(ref: ref, frameOrigin: frameOrigin(of: resolved.frame, tab: tab, state: state),
                               isMainFrame: resolved.frame.id == 0,
                               fieldKind: raw.flatMap(AgentFieldKind.init(rawValue:)) ?? .none)
    }

    // MARK: AgentDriving (perception)

    func read(_ id: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?,
              allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot {
        let tab = try webTab(id)
        return try await untilTabCloses(tab) { try await self.readNow(id, mode: mode, ref: ref, filter: allowedFrameOrigins) }
    }

    func readWhole(_ id: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?,
                   allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot {
        let tab = try webTab(id)
        return try await untilTabCloses(tab) {
            try await self.readNow(id, mode: mode, ref: ref, filter: allowedFrameOrigins, forScript: true)
        }
    }

    /// Whether a read says that something was folded or cut: `(more: L3)`, the options of a long list (`| +9 more`), a long
    /// name, value or address (`…`), or text past its limit. The page's own "…" costs one more look, nothing else.
    nonisolated static func isShortened(_ body: String) -> Bool {
        ["…", "(more: ", " | +", "(text cut at "].contains { body.contains($0) }
    }

    /// (QA) Runs `operation`; when `tab` closes meanwhile it ends with `.noSuchTab` at once: a page call on a closed web
    /// view never answers, so without this a closed tab left every pending read, find and action hanging.
    /// (Review round, #1646) Structured: `operation` runs in the caller's task (no inner task to outlive a cancelled
    /// call), and its page calls end themselves when the tab closes or the call is cancelled (`evaluate`).
    func untilTabCloses<T>(_ tab: WebKitTab, _ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        if tab.isClosed { throw AgentDriveGuard.closed }
        do {
            return try await operation()
        } catch {
            if tab.isClosed { throw AgentDriveGuard.closed }
            if Task.isCancelled, !(error is AgentError) { throw AgentDriveGuard.cancelled }
            throw error
        }
    }

    private func readNow(_ id: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?,
                         filter: Set<String>?, forScript: Bool = false) async throws -> AgentSnapshot {
        let started = Date()
        let (tab, state) = try await attachedTab(id)
        defer { lastReadMilliseconds = Date().timeIntervalSince(started) * 1000 }
        setFrameFilter(filter, state: state)
        if mode == .rows { return try await rowsNow(tab, state: state, ref: ref, forScript: forScript) }
        /// The same read whole, when `body` is only a part of it.
        func whole(_ body: String) async throws -> String {
            guard forScript, mode != .text, Self.isShortened(body) else { return body }
            return try await joinedSnapshot(tab, state: state, mode: mode, ref: ref, whole: true)
        }
        if let ref {
            let body = try await joinedSnapshot(tab, state: state, mode: mode, ref: ref)
            let head = "ref \(ref) r\(state.revision)\n"
            return AgentSnapshot(text: head + body, revision: state.revision, mode: mode, baseRevision: nil,
                                 whole: forScript ? head + (try await whole(body)) : nil)
        }
        let body: String
        if let line = mainPlaceholder(tab, state: state) {
            body = line  // (Integration) the page's own frame isn't granted: nothing of it is read
        } else if mode == .overview, let speculative = await speculativeOverviewBody(tab, state: state) {
            body = speculative  // (Actions) the snapshot computed after the last action; the page hasn't changed since
            lastReadWasSpeculative = true
        } else {
            lastReadWasSpeculative = false
            await awaitContent(tab)
            body = try await joinedSnapshot(tab, state: state, mode: mode)
        }
        let everything = forScript ? try await whole(body) : nil
        var reply = await answer(body, tab: tab, state: state, mode: mode, forScript: forScript, isRead: true)
        if let everything { reply.whole = header(for: tab, revision: reply.revision, mode: mode) + "\n" + everything }
        return reply
    }

    /// (2026-12-23) `read rows`: a table, a list or a text file as JSON, `{"rows": […], "note"?}`. Without a ref: the page's
    /// only table, else its only list; when the page's own frame has none, the same in the frames a read shows, in their
    /// order. Several are an error that says which there are.
    private func rowsNow(_ tab: WebKitTab, state: AgentDriverTabState, ref: AgentRef?, forScript: Bool) async throws -> AgentSnapshot {
        func snapshot(_ text: String) -> AgentSnapshot {
            AgentSnapshot(text: text, revision: state.revision, mode: .rows, baseRevision: nil, whole: forScript ? text : nil)
        }
        var handles = [AgentFrameHandle.main]
        var local: String?
        if let ref {
            let resolved = try await resolve(ref, in: tab)
            try ensureGranted(resolved.frame, ref: ref, tab: tab, state: state)
            handles = [resolved.frame]
            local = resolved.localRef
        } else {
            if let line = mainPlaceholder(tab, state: state) { return snapshot(line) }
            await awaitContent(tab)
        }
        var problem: AgentError?
        var closed: [String] = []  // frames that may not be read
        var seen = Set<Int>()
        while !handles.isEmpty {
            let handle = handles.removeFirst()
            guard seen.insert(handle.id).inserted else { continue }
            let origin = frameOrigin(of: handle, tab: tab, state: state)
            guard Self.isAllowed(origin, by: state.allowedFrameOrigins) else {
                closed.append(origin ?? "an opaque origin")
                continue
            }
            var args: [String: Any] = ["refPrefix": handle.refPrefix]
            if let local { args["ref"] = local }
            let answer: [String: Any]?
            do {
                answer = try await callAgent("return __aereAgent.rows(args);", in: tab, frame: handle, arguments: args) as? [String: Any]
            } catch where handle.id != 0 && ref == nil {
                continue
            }
            if let block = AgentDriveGuard.pageBlock?(tab) { throw block }
            if let ref, answer?["stale"] as? Bool == true {
                throw staleError(ref, nearest: answer?["nearest"] as? String, prefix: handle.refPrefix)
            }
            if let text = answer?["text"] as? String { return snapshot(text) }
            let choices = ((answer?["choices"] as? [String]) ?? []).map { AgentUntrustedText.line($0, limit: 80) }
            if problem == nil || !choices.isEmpty {
                problem = AgentError(code: .invalidArguments,
                                     message: AgentUntrustedText.line((answer?["error"] as? String) ?? "There is no table or list to read.", limit: 400),
                                     nextStep: choices.isEmpty ? "Read the page instead." : "Say which one: \(choices.joined(separator: "; ")).")
            }
            if !choices.isEmpty { break }
            if ref == nil {
                let paths = ((answer?["frames"] as? [Any]) ?? []).compactMap { $0 as? [Int] }
                handles = paths.compactMap { state.frame(path: $0) }.map { AgentFrameHandle(id: $0.id, info: $0.info) } + handles
            }
        }
        if var problem {
            if !closed.isEmpty { problem.message += " Not looked at, because the user hasn't allowed it: the frame of \(closed.joined(separator: ", "))." }
            throw problem
        }
        throw AgentError(code: .invalidArguments, message: "There is no table or list to read.", nextStep: "Read the page instead.")
    }

    /// (2026-12-22) A page that says it is still loading ("Loading…", a busy region, a spinner) gets up to
    /// `contentWait` seconds more before it is first read at an address: the read would only have shown the "Loading…".
    /// (2026-12-23) So does one that is still filling in: apps fetch after they load, and a read taken the moment the load
    /// ended had an empty page, or the frame of one, in most benchmark runs. Once per address, in the main frame.
    static let contentWait: TimeInterval = 1.5

    func awaitContent(_ tab: WebKitTab) async {
        _ = try? await raced(tab, timeout: Self.contentWait + 1) {
            while try await self.callAgent("return __aereAgent.contentPending(args.ms);", in: tab,
                                           arguments: ["ms": Self.contentWait * 1000]) as? Bool == true {
                try await Task.sleep(for: .milliseconds(25))
            }
            return true
        }
    }

    /// The last overview read came from the speculative snapshot (tests and `AGENT-METRIC`).
    private(set) var lastReadWasSpeculative = false

    /// Duration of the last `read` (tests and `AGENT-METRIC`).
    private(set) var lastReadMilliseconds: Double = 0

    /// Uses the frame filter of the tab's last read (none before the first read).
    func find(_ id: AgentTabID, query: String) async throws -> AgentSnapshot {
        let tab = try webTab(id)
        return try await untilTabCloses(tab) { try await self.findNow(id, query: query, change: .keep) }
    }

    /// (Integration) `find` under an explicit frame filter (also becomes the tab's filter, as a read's does).
    func find(_ id: AgentTabID, query: String, allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot {
        let tab = try webTab(id)
        return try await untilTabCloses(tab) { try await self.findNow(id, query: query, change: .set(allowedFrameOrigins)) }
    }

    private func findNow(_ id: AgentTabID, query: String, change: AgentFrameFilterChange) async throws -> AgentSnapshot {
        let (tab, state) = try await attachedTab(id)
        if case .set(let filter) = change { setFrameFilter(filter, state: state) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500 else {
            throw AgentError(code: .invalidArguments, message: "The query is empty or too long.",
                             nextStep: "Search for a short text, or a /regex/.")
        }
        var handles = [AgentFrameHandle.main]
        handles += state.frames.values.sorted { $0.id < $1.id }.map { AgentFrameHandle(id: $0.id, info: $0.info) }
        var lines: [String] = []
        var total = 0
        var loose = ""
        var placeholders: [String] = []
        for handle in handles {
            // (Integration) Frames the user didn't grant are not searched; each shows as one placeholder line.
            let origin = handle.id == 0 ? mainFrameOrigin(tab, state: state)
                : handle.info.flatMap { Self.normalizedOrigin($0.securityOrigin) }
            if !Self.isAllowed(origin, by: state.allowedFrameOrigins) {
                placeholders.append(Self.placeholder(handle.id == 0 ? "main" : "f\(handle.id)", origin: origin))
                continue
            }
            let args: [String: Any] = ["refPrefix": handle.refPrefix]
            let answer: [String: Any]?
            do {
                answer = try await callAgent("return __aereAgent.find(args.query, args);", in: tab, frame: handle,
                                             arguments: args.merging(["query": trimmed]) { $1 }) as? [String: Any]
            } catch where handle.id != 0 {
                state.frames[handle.id] = nil
                continue
            }
            if let error = answer?["error"] as? String {
                throw AgentError(code: .invalidArguments, message: "Can't search for that: \(error).",
                                 nextStep: "Fix the /regex/ or search for plain text.")
            }
            // (2026-12-22) A frame without the whole phrase answers with the lines that hold its words: kept only while no
            // frame has the phrase itself.
            let looseHere = (answer?["loose"] as? String) ?? ""
            let found = (answer?["total"] as? Int) ?? 0
            guard found > 0 else { continue }
            if looseHere.isEmpty, !loose.isEmpty { lines = []; total = 0; loose = "" }
            else if !looseHere.isEmpty, total > 0, loose != looseHere {
                guard looseHere == "all", loose == "some" else { continue }
                lines = []; total = 0
            }
            loose = looseHere
            total += found
            if let text = answer?["text"] as? String, !text.isEmpty { lines += text.split(separator: "\n").map(String.init) }
        }
        let shown = min(lines.count, 40)
        let quoted = trimmed.replacingOccurrences(of: "\"", with: "\\\"")
        var head = "find \"\(quoted)\" r\(state.revision): "
        if loose.isEmpty { head += "\(total) match\(total == 1 ? "" : "es")" }
        else { head += "0 exact matches, \(total) with \(loose == "all" ? "all" : "some") of the words" }
        if total > shown { head += ", showing \(shown) (narrow the query to see others)" }
        let text = ([head] + lines.prefix(shown) + placeholders).joined(separator: "\n")
        return AgentSnapshot(text: text, revision: state.revision, mode: .overview, baseRevision: nil)
    }

    func inspect(_ id: AgentTabID, ref: AgentRef) async throws -> String {
        let (tab, state) = try await attachedTab(id)
        let resolved = try await resolve(ref, in: tab)
        try ensureGranted(resolved.frame, ref: ref, tab: tab, state: state)
        guard let text = try await callAgent("return __aereAgent.inspect(args.ref);", in: tab, frame: resolved.frame,
                                             arguments: ["ref": resolved.localRef]) as? String else {
            throw staleError(ref, nearest: nil, prefix: resolved.frame.refPrefix)
        }
        guard !resolved.frame.refPrefix.isEmpty else { return text }
        let offset = try await frameOffset(resolved.frame, in: tab)
        return resolved.frame.refPrefix + text + "\nframe f\(resolved.frame.id) at x=\(Int(offset.x)) y=\(Int(offset.y)) in the page"
    }

    func run(_ id: AgentTabID, js: String) async throws -> String {
        let (tab, _) = try await attachedTab(id)
        guard js.utf8.count <= 100_000 else {
            throw AgentError(code: .invalidArguments, message: "The script is too long (100 KB at most).", nextStep: nil)
        }
        // Indirect eval in the aere-agent world: the page world never runs it.
        let answer = try await evaluate("""
            let value = (0, eval)(args.js);
            if (value && typeof value.then === 'function') { value = await value; }
            let text;
            try { text = JSON.stringify(value === undefined ? null : value); } catch (e) { text = JSON.stringify(String(value)); }
            return text === undefined ? 'null' : text;
            """, in: tab, arguments: ["js": js]) as? String
        let text = answer ?? "null"
        return text.count > 100_000 ? String(text.prefix(100_000)) + "…" : text
    }

    /// The longest page (UTF-8 bytes) an action's reply carries whole when a list of changes would be longer than the page.
    nonisolated static let wholePageLimit = 8_000

    /// What actions call after acting: the diff from the last overview read the agent saw to now, and the revision now.
    /// (2026-12-22) When the full snapshot would be shorter than the diff, or nothing was read in this document yet, that
    /// snapshot itself, up to `wholePageLimit` (its text begins with the `page r8 …` line, not `r7 Δ r8`): the reply used
    /// to say nothing then, so every click that opened a dialog or a page cost a read more. nil when it is longer.
    func snapshotDiff(tab: WebKitTab) async throws -> (diff: String?, revision: Int) {
        guard let state = states[tab.id] else {
            throw AgentError(code: .notAllowed, message: "The tab isn't attached.", nextStep: "Read the page first.")
        }
        let body = try await joinedSnapshot(tab, state: state, mode: .overview)
        guard let previous = state.lastBody[.overview], let previousRevision = state.lastRevision[.overview] else {
            let reply = await answer(body, tab: tab, state: state, mode: .overview)
            return (Self.wholePage(reply), reply.revision)
        }
        if previous == body { return ("r\(previousRevision) Δ r\(previousRevision): no changes", previousRevision) }
        let reply = await answer(body, tab: tab, state: state, mode: .overview)
        return (reply.baseRevision != nil ? reply.text : Self.wholePage(reply), reply.revision)
    }

    private static func wholePage(_ snapshot: AgentSnapshot) -> String? {
        snapshot.text.utf8.count <= wholePageLimit ? snapshot.text : nil
    }
}

extension AgentFrameSnapshot {
    /// The parts `expand` needs, as a plain value.
    nonisolated struct Text: Sendable {
        var text: String
        var markers: [Int: [Int]]
    }

    var plain: Text { Text(text: text, markers: markers) }
}
