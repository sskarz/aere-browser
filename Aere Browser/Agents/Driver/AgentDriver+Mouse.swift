//
//  AgentDriver+Mouse.swift
//  Aere Browser
//
//  (2026-12-22) hover and drag. Both look their elements up like a click (`locate`: scrolled into view, not disabled or
//  hidden, not covered) and answer like every action (effect line, changes).
//
//  Drag has two ways, chosen by what the page made of the element:
//    • inside something with `draggable="true"` (HTML5 drag and drop): the page gets the events of a drag from its agent
//      world (`dragHTML5` in AgentActionScript.swift). A real one can't be used: WebKit hands it to the system, which
//      drags with the user's own pointer;
//    • anything else (sortable lists, sliders, boards that listen to the pointer): real mouse events, press, moves in
//      small steps, release. WebKit may not start a system drag of a link or picture meanwhile (`guardDrag`), and the
//      button always comes up again, also when the person takes over halfway.
//

import AppKit
import Foundation
import WebKit

extension AgentDriver {
    /// Steps between the press and the drop, and the pause after each: libraries start a drag only after a few pixels
    /// and follow it once per frame.
    static let dragSteps = 12
    static let dragStepPause: Duration = .milliseconds(12)
    /// What the page gets to make room under the pointer before the release.
    static let dropPause: Duration = .milliseconds(60)

    func hover(_ id: AgentTabID, ref: AgentRef) async throws -> AgentActionReply {
        try await performAction(id, realInput: true) { ctx in try await self.doHover(ctx, ref: ref) }
    }

    func drag(_ id: AgentTabID, ref: AgentRef, to: AgentRef, place: AgentDropPlace?) async throws -> AgentActionReply {
        try await performAction(id, realInput: true) { ctx in try await self.doDrag(ctx, ref: ref, to: to, place: place) }
    }

    func doHover(_ ctx: AgentActionContext, ref: AgentRef) async throws -> String {
        let target = try await locate(ref, ctx: ctx)
        try ctx.ensureStillDriving("hover")
        let webView = try webViewForInput(ctx.tab)
        let point = try viewPoint(for: target, in: webView)
        AgentMarkingHooks.showCursor(at: point, tabID: ctx.tab.id, action: .rest)
        // Two moves: a page that listens for movement needs one that starts somewhere else.
        AgentInput.move(to: CGPoint(x: point.x - 1, y: point.y), in: webView)
        AgentInput.move(to: point, in: webView)
        // Nothing in the page counts a move as seen (`awaitInput` counts clicks and keys): the full quiet rule instead.
        await settle(ctx, paint: false)
        return "hover \(ref)"
    }

    func doDrag(_ ctx: AgentActionContext, ref: AgentRef, to: AgentRef, place: AgentDropPlace?) async throws -> String {
        let tab = ctx.tab
        guard ref != to else {
            throw AgentError(code: .invalidArguments, message: "drag needs two different elements.", nextStep: "Give what to drag and what to drop it on.")
        }
        let effect = "drag \(ref) \(place.map { "\($0.rawValue) " } ?? "onto ")\(to)"
        let goal = try await resolve(to, in: tab)
        let source = try await locate(ref, ctx: ctx)
        let kind = try await actionsCall("dragKind(args.ref)", in: tab, frame: source.frame, arguments: ["ref": source.localRef])
        /// The page's own drag events (HTML5 drag and drop). A page that puts up a dialog on the drop ends the wait: the reply
        /// says the dialog is there.
        func dragInPage() async throws -> String {
            guard goal.frame.id == source.frame.id else {
                throw AgentError(code: .unsupported, message: "\(ref) and \(to) are in different frames.", nextStep: "Drop it on something in the same frame.")
            }
            try ctx.ensureStillDriving("drag")
            if let webView = tab.webView, let point = try? viewPoint(for: source, in: webView) { AgentMarkingHooks.showCursor(at: point, tabID: tab.id) }
            let answer = try await raced(tab, timeout: 10) {
                try await self.actionsCall("dragHTML5(args.from, args.to, args.place)", in: tab, frame: source.frame,
                                           arguments: ["from": source.localRef, "to": goal.localRef, "place": place?.rawValue ?? ""])
            }
            guard let answer else { return effect }
            guard answer["ok"] as? Bool == true else { throw dragError(answer, ref: ref, to: to, prefix: source.frame.refPrefix) }
            return effect
        }
        if kind["html5"] as? Bool == true { return try await dragInPage() }

        // Bring the target into view, then see where both are now (the page may have scrolled the first one away).
        _ = try await locate(to, ctx: ctx, scroll: true, hit: false)
        var from = source
        if let again = try? await locate(ref, ctx: ctx, scroll: false) { from = again } else { from = try await locate(ref, ctx: ctx) }
        func dropPoint() async throws -> CGPoint {
            let answer = try await actionsCall("dropAt(args.ref, args.place)", in: tab, frame: goal.frame,
                                               arguments: ["ref": goal.localRef, "place": place?.rawValue ?? ""])
            guard answer["ok"] as? Bool == true, let x = answer["x"] as? Double, let y = answer["y"] as? Double else {
                if answer["reason"] as? String == "stale" { throw staleError(to, nearest: answer["nearest"] as? String, prefix: goal.frame.refPrefix) }
                throw AgentError(code: .notInteractable, message: "\(ref) and \(to) aren't on screen together.",
                                 nextStep: "Drag it part of the way first, onto something nearer.")
            }
            let offset = try await frameOffset(goal.frame, in: tab)
            return CGPoint(x: x + offset.x, y: y + offset.y)
        }
        var drop = from
        drop.ref = to
        drop.point = try await dropPoint()
        try ctx.ensureStillDriving("drag")
        for frame in [from.frame, goal.frame] { _ = try await callAgent("return __aereAgentActions.guardDrag(true);", in: tab, frame: frame) }
        do {
            try await dragWithMouse(ctx, from: from, drop: drop)
        } catch {
            for frame in [from.frame, goal.frame] { _ = try? await callAgent("return __aereAgentActions.guardDrag(false);", in: tab, frame: frame) }
            throw error
        }
        await awaitInput(tab, frame: goal.frame, key: false, baseline: goal.frame.id == from.frame.id ? from.inputs : (0, 0))
        let wanted = try? await callAgent("return __aereAgentActions.guardDrag(false);", in: tab, frame: from.frame) as? Bool
        if goal.frame.id != from.frame.id { _ = try? await callAgent("return __aereAgentActions.guardDrag(false);", in: tab, frame: goal.frame) }
        // Pressed, the page made it draggable after all (SortableJS and the like): nothing has moved yet, so its own way.
        if wanted == true { return try await dragInPage() }
        return effect
    }

    /// Press, small steps, a rest over the target, release. The web view is asked for again at every step (another tab may
    /// have been shown in its window meanwhile); whatever ends the drag early, the button comes up where it is.
    private func dragWithMouse(_ ctx: AgentActionContext, from: AgentTarget, drop: AgentTarget) async throws {
        let tab = ctx.tab
        var webView = try webViewForInput(tab)
        let start = try viewPoint(for: from, in: webView)
        let end = try viewPoint(for: drop, in: webView)
        AgentMarkingHooks.showCursor(at: start, tabID: tab.id)
        let number = AgentInput.beginPress(at: start, in: webView)
        var at = start
        do {
            for step in 1...Self.dragSteps {
                try await Task.sleep(for: Self.dragStepPause)
                try ctx.ensureStillDriving("drag.step")
                webView = try webViewForInput(tab)
                let part = CGFloat(step) / CGFloat(Self.dragSteps)
                at = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
                AgentInput.drag(.move, at: at, in: webView, number: number)
            }
            AgentMarkingHooks.showCursor(at: end, tabID: tab.id, action: .rest)
            try await Task.sleep(for: Self.dropPause)
            try ctx.ensureStillDriving("drag.drop")
            webView = try webViewForInput(tab)
            AgentInput.drag(.move, at: end, in: webView, number: number)
        } catch {
            // Without a window the page wouldn't hear of it and would think the button is still down.
            if webView.shownWindow == nil { await hostForInput(tab) }
            AgentInput.drag(.release, at: at, in: tab.webView ?? webView, number: number)
            throw error is CancellationError ? AgentDriveGuard.cancelled : error
        }
        AgentInput.drag(.release, at: end, in: webView, number: number)
    }

    private func dragError(_ answer: [String: Any], ref: AgentRef, to: AgentRef, prefix: String) -> AgentError {
        switch answer["reason"] as? String {
        case "stale":
            return staleError(answer["missing"] as? String == "to" ? to : ref, nearest: answer["nearest"] as? String, prefix: prefix)
        case "same":
            return AgentError(code: .invalidArguments, message: "\(to) is inside what \(ref) drags.", nextStep: "Drop it on something else.")
        case "refused":
            return AgentError(code: .notInteractable, message: "The page didn't let \(ref) be dragged.", nextStep: "Read the page; it may need a click or a mode first.")
        case "disabled":
            return AgentError(code: .notInteractable, message: "\(ref) is disabled.", nextStep: "Read the page to see what it depends on.")
        case "target-gone":
            return AgentError(code: .staleRef, message: "\(to) went away while \(ref) was dragged.", nextStep: "Read the page again for current refs.")
        default:
            return AgentError(code: .notInteractable, message: "\(to) doesn't take what \(ref) drags: nothing was dropped.",
                              nextStep: "Drop it on the list or column itself, or on an item in it.")
        }
    }
}
