//
//  BrowserWindowController+Plume.swift
//  Aere Browser
//
//  (Plume, 2026-12-18) What Plume does in this window: the same paths as the person's own keys and clicks
//  (`perform(_:)` for Aere's commands, `switchToSpace`, `openTab`), and on the shown page a scroll or a real click
//  (PlumePage.swift). See PlumeController.swift.
//

import AppKit
import Foundation
import WebKit

extension BrowserWindowController: PlumeActing {
    /// Wires Plume into this window: ⌃⌥ and Esc from the window, a click on the mascot, the Settings switch.
    func startPlume() {
        guard let window = window as? BrowserWindow else { return }
        window.plumeEventHandler = { [weak self] event in
            guard let self, !self.privateLock.isLocked else { return false }
            return self.plume.handle(event)
        }
        rootView.plume.onClick = { [weak self] in self?.plume.toggleFromClick() }
        plume.clickIsOnPlume = { [weak self] event in
            guard let view = self?.rootView.plume, !view.isHidden, view.window === event.window else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        }
        plume.refresh()
    }

    var plumeSpaces: [(id: UUID, name: String)] {
        workspace.visibleSpaces.map { (id: $0.id, name: $0.name) }
    }

    var plumeIsPrivate: Bool { isIncognito }

    func plumePerform(_ shortcut: BrowserShortcut) -> Bool {
        // ⌘T opens the Command Bar to type into; a spoken "new tab" means the tab itself.
        if shortcut == .newTab {
            openTab(url: nil)
            return true
        }
        return perform(shortcut)
    }

    func plumeSwitchSpace(_ id: UUID) {
        switchToSpace(id, animated: true)
    }

    func plumeOpen(_ url: URL) {
        openTab(url: url)
    }

    func plumeShow(_ state: PlumeState) {
        rootView.plume.show(state)
    }

    // MARK: The shown page (step 2)

    /// The web page the person is looking at, when it has loaded.
    private var plumeTab: WebKitTab? {
        guard let tab = selectedTab as? WebKitTab, !tab.isClosed, tab.isLoaded, tab.state.url != nil else { return nil }
        return tab
    }

    func plumeScroll(_ scroll: PlumeScroll) async -> PlumeScrollResult {
        guard let tab = plumeTab else { return .noPage }
        let answer = await tab.evaluateInAereWorld(PlumePageScript.scroll, arguments: ["dir": scroll.rawValue])
        guard let object = PlumePageScript.object(answer) else { return .noPage }
        if object["scrollable"] as? Bool == false { return .cannotScroll }
        return object["moved"] as? Bool == true ? .moved : .alreadyThere
    }

    func plumePageItems() async -> PlumePageList? {
        guard let tab = plumeTab else { return nil }
        let answer = await tab.evaluateInAereWorld(PlumePageScript.items,
                                                   arguments: ["gen": PlumePageScript.nextGeneration()])
        return PlumePageScript.list(from: answer, tabID: tab.id)
    }

    func plumePress(_ item: PlumePageItem, in list: PlumePageList,
                    stillWanted: @escaping () -> Bool) async -> PlumePressResult {
        // Only the tab the list was read from, while it is still the one shown.
        guard let tab = plumeTab, tab.id == list.tabID, let webView = tab.webView, webView.window != nil else { return .gone }
        guard abs(webView.magnification - 1) < 0.001 else { return .magnified }
        guard stillWanted() else { return .stopped }
        let answer = PlumePageScript.object(await tab.evaluateInAereWorld(PlumePageScript.locate,
                                                                          arguments: ["gen": list.generation, "i": item.index]))
        guard let answer else { return .failed }
        guard answer["ok"] as? Bool == true else { return answer["why"] as? String == "covered" ? .covered : .gone }
        guard let x = (answer["x"] as? NSNumber)?.doubleValue, let y = (answer["y"] as? NSNumber)?.doubleValue else {
            return .failed
        }
        // Esc, a tab switch or a pinch while the page answered: nothing is clicked.
        guard stillWanted() else { return .stopped }
        guard (selectedTab as? WebKitTab) === tab, tab.webView === webView, webView.window != nil else { return .gone }
        guard abs(webView.magnification - 1) < 0.001 else { return .magnified }
        let point = CGPoint(x: x * webView.pageZoom, y: y * webView.pageZoom)
        guard webView.bounds.insetBy(dx: 1, dy: 1).contains(point) else { return .failed }
        PlumePageInput.click(at: point, in: webView)
        return .pressed
    }

    // MARK: Handing over to the agent (step 3)

    /// "ask my agent to …": the words go in the agent pane's message box (after anything already typed there), the
    /// pane opens with the focus in it, and the person sends it. Never sent from here.
    func plumeHandOff(_ request: String) -> Bool {
        guard !isIncognito else { return false }
        let pane = agentPaneController
        if !pane.isOpen { pane.open(animated: true) }
        guard let view = pane.view, view.mode != .unavailable, view.window != nil else { return false }
        let composer = view.composer
        // Added after anything already typed, as an edit the person can undo (⌘Z).
        let length = (composer.string as NSString).length
        let typed = composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let insertion = typed.isEmpty ? request : "\n" + request
        let range = typed.isEmpty ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0)
        view.window?.makeFirstResponder(composer)
        if composer.shouldChangeText(in: range, replacementString: insertion) {
            composer.replaceCharacters(in: range, with: insertion)
            composer.didChangeText()
        }
        composer.setSelectedRange(NSRange(location: (composer.string as NSString).length, length: 0))
        return true
    }
}
