//
//  PageTurning.swift
//  Aere Browser (iPhone)
//
//  Websites in the app's own look, System, Light or Dark (Settings), or the one chosen for a site (Look, in the page's menu). A site with both
//  shows the right one by itself, and one made in only one of them is turned over by `PhoneLookScript`. All of it changes where the page is,
//  without a reload. docs/features/page-look.md, "On the iPhone".
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit
import WebKit

/// What the script made of a page.
struct PageTurn: Equatable {
    let soft: Double
}

struct PageTurning {
    /// Of the page that is there.
    var look = SiteLook()
    /// Of the one on its way, as its scripts have it.
    var next = SiteLook()
    /// It comes out of WebKit's own memory, with its script as it was left.
    var isBack = false
    /// The page hasn't said yet how it is drawn.
    var isDue = false
    /// It is as its makers drew it for a moment, and on the screen nothing changes.
    var isOff = false
    /// WebKit's own color behind everything, while ours is there.
    var paper: UIColor??
    /// It stays until the page is drawn.
    var isHeld = false
    /// Those of the page's frames that said hello: an app can't ask for them.
    var frames: [WKFrameInfo] = []

    /// Behind a page that will be dark, until it is there.
    static let dark = UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
}

extension TabPage {
    /// The red of the app's pen, to be drawn on the page: "201 42 42".
    var penRed: String {
        var red = (red: 201.0 / 255, green: 42.0 / 255, blue: 42.0 / 255)
        if let turn { red = PhoneLookScript.drawn(red: red.red, green: red.green, blue: red.blue, soft: turn.soft) }
        return [red.red, red.green, red.blue].map { String(Int(($0 * 255).rounded())) }.joined(separator: " ")
    }

    /// For each page from its start, in all of its frames.
    var lookScript: WKUserScript { WKUserScript(source: PhoneLookScript.source(for: turning.next), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .corner) }

    private func isDark(_ look: SiteLook) -> Bool { look.isDark(app: model?.isDark == true) }
    private var here: URL? { web.backForwardList.currentItem?.url ?? url }

    /// Before a page is loaded. The one that is there stays as it is.
    func prepareLook(for url: URL?, isBack: Bool) {
        turning.next = model?.look(of: url, on: self) ?? SiteLook()
        turning.isBack = isBack
        guard commits == 0 else { return }
        wear(turning.next)
        // (Nothing is there yet: WebKit's white would be.)
        guard isDark(turning.next) else { return getPaper() }
        web.underPageBackgroundColor = PageTurning.dark
        if !turning.next.isTurned { getPaper() }
    }

    /// The page is drawn on WebKit's own paper again, white or black. (Not one that is turned: what it has drawn already would stay on the other paper.)
    private func getPaper() {
        if !web.isOpaque { web.isOpaque = true }
        // (`isRight` gives it back a moment later.)
        guard !turning.isHeld, let paper = turning.paper else { return }
        turning.paper = nil
        web.backgroundColor = paper
    }

    /// And here is one that is turned again. (WebKit would mix a frame's shade with its own white where the page goes on behind the clock and the app's bar.)
    private func putPaperAway() {
        guard isDark(turning.look), web.isOpaque else { return }
        if turning.paper == nil { turning.paper = .some(web.backgroundColor) }
        web.backgroundColor = PageTurning.dark
        web.isOpaque = false
    }

    /// It has answered, and is read now: a site with both looks asks for the right one from its first line on.
    func lookIsNext() { wear(turning.next) }

    private func wear(_ look: SiteLook) {
        // (The app's own too: a page that isn't on screen has no window to get it from.)
        let style: UIUserInterfaceStyle = switch look.answer {
        case true?: .dark
        case false?: .light
        case nil: switch model?.browser.look {
            case .light: .light
            case .dark: .dark
            case .system, nil: .unspecified
            }
        }
        if web.overrideUserInterfaceStyle != style { web.overrideUserInterfaceStyle = style }
    }

    private func wearHere() {
        turning.look = model?.look(of: here, on: self) ?? SiteLook()
        wear(turning.look)
    }

    /// What was on its way didn't come.
    func settleLook() { if web.backForwardList.currentItem != nil { wearHere() } }

    /// The page is there, and what is on the screen for a moment longer is the one before.
    func lookArrived(isFile: Bool) {
        turning.frames = []
        // (It may have been chosen while the page was on its way.)
        wearHere()
        let isBaked = turning.next.isLike(turning.look)
        guard turning.look.isTurned, !isFile else {
            turning.isDue = false
            if !isBaked || turning.isBack { runLook() }
            return show(nil, behind: nil)
        }
        turning.isDue = true
        if turning.isBack || !isBaked { runLook(andAsks: true) }
        web.underPageBackgroundColor = isDark(turning.look) ? ground.isDark ? UIColor(ground.color) : PageTurning.dark : nil
    }

    /// It is all there. A page with nothing for the script (plain text) doesn't say anything. (Nor does one that isn't on screen: it will.)
    func lookIsDue() {
        let commit = commits
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, commits == commit, turning.isDue, web.window != nil else { return }
            turning.isDue = false
            show(nil, behind: nil)
        }
    }

    private func show(_ new: PageTurn?, behind color: UIColor?) {
        if web.underPageBackgroundColor != color {
            web.underPageBackgroundColor = color
            // (Or WebKit keeps the old one behind the clock, where a site's own bar has no color.)
            web.setNeedsLayout()
        }
        if turn != new { turn = new }
        if new == nil { getPaper() } else { putPaperAway() }
        paint()
    }

    /// It has the look already, and is about to be drawn. (Until then WebKit has no color for it but white.)
    private func isRight(on ground: Tone?) {
        guard isDark(turning.look) else { return show(nil, behind: nil) }
        let commit = commits
        // (And our dark stays behind it that long.)
        turning.isHeld = true
        show(nil, behind: ground.map { UIColor($0.ground(nil).color) } ?? web.underPageBackgroundColor)
        DispatchQueue.main.asyncAfter(deadline: .now() + (ground == nil ? 0.15 : 1)) { [weak self] in
            guard let self else { return }
            turning.isHeld = false
            guard turn == nil else { return }
            if commits == commit { show(nil, behind: nil) } else if web.isOpaque { getPaper() }
        }
    }

    /// Something was chosen in Settings or for the site.
    func followLook() {
        let old = turning.look
        wearHere()
        guard !old.isLike(turning.look) else { return }
        runLook()
        if !turning.look.isTurned { show(nil, behind: nil) }
    }

    /// `andAsks`: the page says once more how it is drawn.
    private func runLook(andAsks: Bool = false) {
        let source = PhoneLookScript.source(for: turning.look)
        web.callAsyncJavaScript(source + (andAsks ? "\nwindow.__aereLookTell?.();" : ""), in: nil, in: .corner)
        for frame in turning.frames { run(source, in: frame) }
    }

    private func run(_ source: String, in frame: WKFrameInfo) {
        web.callAsyncJavaScript(source, in: frame, in: .corner) { [weak self] answer in
            // (The frame is gone.)
            if case .failure = answer { self?.turning.frames.removeAll { $0 === frame } }
        }
    }

    fileprivate func heardLook(_ news: [String: Any], in frame: WKFrameInfo) {
        switch news["kind"] as? String {
        case "look":
            guard !frame.isMainFrame, let on = news["on"] as? Bool, let isChosen = news["chosen"] as? Bool else { return }
            // (One that loads again and again is here each time: the oldest go first.)
            if turning.frames.count >= 300 { turning.frames.removeFirst() }
            turning.frames.append(frame)
            if on != turning.look.isTurned || isChosen != turning.look.isChosen { run(PhoneLookScript.source(for: turning.look), in: frame) }
        case "paint":
            guard frame.isMainFrame, turning.look.isTurned, !turning.isOff else { return }
            turning.isDue = false
            let ground = Tone(news["ground"] as? [Double], most: 1)
            guard news["turned"] as? Bool == true, let soft = news["soft"] as? Double, let ground else { return isRight(on: ground) }
            let new = PageTurn(soft: soft)
            show(new, behind: UIColor(ground.ground(new).color))
        default: break
        }
    }

    /// The page as its makers drew it, for as long as nobody calls the answer. On the screen nothing changes.
    func turnOff() -> @MainActor () -> Void {
        guard turn != nil else { return {} }
        let picture = web.snapshotView(afterScreenUpdates: false)
        if let picture {
            picture.frame = web.frame
            web.superview?.insertSubview(picture, aboveSubview: web)
        }
        turning.isOff = true
        let off = PhoneLookScript.source(for: SiteLook())
        web.callAsyncJavaScript(off, in: nil, in: .corner)
        for frame in turning.frames { run(off, in: frame) }
        return { [weak self] in
            self?.turning.isOff = false
            self?.runLook()
            // (Until it is drawn again.)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { picture?.removeFromSuperview() }
        }
    }
}

/// WebKit keeps whoever it tells.
final class TurnMessages: NSObject, WKScriptMessageHandler {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let news = message.body as? [String: Any] { page?.heardLook(news, in: message.frameInfo) }
    }
}
