//
//  AgentInput+Mouse.swift
//  Aere Browser
//
//  (2026-12-22) The mouse beyond a single click (AgentInput.swift): a double click, the pointer resting on something, and
//  a drag. As there, every event goes straight to the tab's web view inside `AgentInputHooks.deliveringAgentInput`,
//  never through the window, `CGEvent` or the real pointer.
//

import AppKit
import Foundation
import WebKit

extension AgentInput {
    private static var mouseNumber = 1_000_000

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in webView: WKWebView, number: Int, clicks: Int = 1,
                              pressure: Float = 0) -> NSEvent? {
        guard let window = webView.shownWindow else { return nil }
        return NSEvent.mouseEvent(with: type, location: webView.convert(point, to: nil), modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: number, clickCount: clicks, pressure: pressure)
    }

    private static func nextMouseNumber() -> Int {
        mouseNumber += 1
        return mouseNumber
    }

    /// The pointer moves to `point` (the web view's own, flipped coordinates) and stays there for the page.
    /// In a window that isn't the key one (an agent's usually isn't) WebKit shows a plain move to the scroll bars only, so
    /// nothing on the page is hovered. A dragged event reaches the page there too; with no press before it, it is only a move.
    static func move(to point: CGPoint, in webView: WKWebView) {
        AgentInputHooks.deliveringAgentInput {
            if webView.shownWindow?.isKeyWindow == true {
                if let event = mouse(.mouseMoved, at: point, in: webView, number: nextMouseNumber(), clicks: 0) { webView.mouseMoved(with: event) }
            } else if let event = mouse(.leftMouseDragged, at: point, in: webView, number: nextMouseNumber(), clicks: 0) {
                webView.mouseDragged(with: event)
            }
        }
    }

    /// The second click of a double click at `point`, after `click(at:in:)`: the same events with a click count of 2, which
    /// is what WebKit makes a `dblclick` of.
    static func secondClick(at point: CGPoint, in webView: WKWebView) {
        AgentInputHooks.deliveringAgentInput {
            let number = nextMouseNumber()
            if let down = mouse(.leftMouseDown, at: point, in: webView, number: number, clicks: 2, pressure: 1) { webView.mouseDown(with: down) }
            if let up = mouse(.leftMouseUp, at: point, in: webView, number: number, clicks: 2) { webView.mouseUp(with: up) }
        }
    }

    /// One step of a drag: the button goes down, moves while down, or comes up. `number` is the press's own
    /// (`beginPress`), the same for all of its events.
    enum DragStep { case press, move, release }

    static func beginPress(at point: CGPoint, in webView: WKWebView) -> Int {
        let number = nextMouseNumber()
        AgentInputHooks.deliveringAgentInput {
            if let window = webView.shownWindow, window.firstResponder !== webView { window.makeFirstResponder(webView) }
        }
        move(to: point, in: webView)
        drag(.press, at: point, in: webView, number: number)
        return number
    }

    static func drag(_ step: DragStep, at point: CGPoint, in webView: WKWebView, number: Int) {
        AgentInputHooks.deliveringAgentInput {
            switch step {
            case .press:
                if let event = mouse(.leftMouseDown, at: point, in: webView, number: number, pressure: 1) { webView.mouseDown(with: event) }
            case .move:
                if let event = mouse(.leftMouseDragged, at: point, in: webView, number: number, pressure: 1) { webView.mouseDragged(with: event) }
            case .release:
                if let event = mouse(.leftMouseUp, at: point, in: webView, number: number) { webView.mouseUp(with: event) }
            }
        }
    }
}
