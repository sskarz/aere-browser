//
//  PageDownloadStarts.swift
//  Aere Browser
//
//  (2026-12-24, EN-5) Who started a download: the person, or the page by itself. A page's script or an ad's frame can start
//  one just because the page is open; Aere asks then. What counts as the person's:
//  • an address they typed or a link they pressed, when the answer is a file;
//  • a download WebKit says came from a press, or the first one within a minute of a press on the page (an export takes
//    its time);
//  • the first one of a page a press led to, also through redirects and pages that go on by themselves ("your download
//    will start shortly").
//  An answer holds for the page. An agent's tab has its own gate (`AgentNavigationHooks`), which lets everything through
//  while the person uses a tab they lent: that one asks here like any other.
//

import Foundation
import WebKit

nonisolated struct PageDownloadStarts: Equatable, Sendable {
    /// How a main-frame load came about.
    enum Load: Equatable, Sendable {
        /// Typed, or opened from Aere (a bookmark, a tab): the address itself is what the person asked for.
        case address
        /// A press on a page led here.
        case press
        /// The page, a restore, Back or Reload.
        case byItself
    }

    enum Verdict: Equatable, Sendable { case start, ask, refuse }

    /// The load Aere is about to make, or that carries another one on: taken by the next main-frame decision.
    private(set) var next: Load?
    /// The main-frame load that was decided last. It counts (`load`) once it is allowed: one that is stopped changes nothing.
    private var decided = Load.byItself
    /// When the press behind it was, if the page made the load by itself afterwards: it gets no new minute.
    private var pressedAt: TimeInterval?
    /// The main-frame load on its way.
    private(set) var load = Load.byItself
    /// The page on screen was reached by a press, and that hasn't paid for a download yet.
    private(set) var arrivalPays = false
    /// The person's answer for this page.
    private(set) var answer: Bool?
    /// The last press that paid for a download.
    private var spentPress: TimeInterval?
    /// When the page on screen came, or the press it still lives on. Times are the system's uptime, like a press's.
    private var arrivedAt: TimeInterval = 0
    /// How long a press counts for what the page does by itself: an old click must not pay for a file an ad starts.
    static let pressCounts: TimeInterval = 60

    /// Aere loads an address: the person's, unless it is the first one of a tab a press on a link opened.
    mutating func willLoadAddress() {
        guard next != .press else { return }
        next = .address
        pressedAt = nil
    }

    /// The address is on the page that is open (`#part`): nothing is loaded.
    mutating func staysOnPage() { next = nil }

    /// A press on a link opened this tab.
    mutating func openedByPress() {
        next = .press
        pressedAt = nil
    }

    /// The load being decided is cancelled and made again at another address (https, a cleaned address, another Mac's).
    mutating func carriesOn() { next = decided }

    /// A main-frame load of a new document is being decided. `pressed`: WebKit's word for a press behind it.
    mutating func decides(redirect: Bool, history: Bool, pressed: Bool, lastPress: TimeInterval?, now: TimeInterval = uptime) {
        if redirect { return }
        defer { next = nil }
        if let next {
            decided = next
        } else {
            let isPress = !history && (pressed || isUnspent(lastPress, now))
            let isPassedOn = !history && !isPress && doesArrivalPay(now)
            pressedAt = isPassedOn ? arrivedAt : isPress && !pressed ? lastPress : nil
            decided = isPress || isPassedOn ? .press : .byItself
        }
    }

    /// The load on its way is the person's own, not one the page made from an earlier press.
    var isPersonsLoad: Bool { load != .byItself && pressedAt == nil }

    /// The load decided last goes ahead.
    mutating func wasAllowed() { load = decided }

    mutating func pageDidCommit(now: TimeInterval = uptime) {
        arrivalPays = load == .press
        arrivedAt = (arrivalPays ? pressedAt : nil) ?? now
        load = .byItself
        decided = .byItself
        answer = nil
        spentPress = nil
    }

    /// `isMainLoad`: the main frame's own load turned out to be a file.
    mutating func verdict(isMainLoad: Bool, pressed: Bool, lastPress: TimeInterval?, now: TimeInterval = uptime) -> Verdict {
        if pressed || (isMainLoad && load != .byItself) || isUnspent(lastPress, now) {
            spentPress = lastPress
            arrivalPays = false
            return .start
        }
        if let answer { return answer ? .start : .refuse }
        if doesArrivalPay(now) {
            arrivalPays = false
            return .start
        }
        return .ask
    }

    mutating func answered(_ allowed: Bool) { answer = allowed }

    static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func isUnspent(_ press: TimeInterval?, _ now: TimeInterval) -> Bool {
        guard let press, now - press <= Self.pressCounts else { return false }
        return press > (spentPress ?? -.infinity)
    }

    private func doesArrivalPay(_ now: TimeInterval) -> Bool { arrivalPays && now - arrivedAt <= Self.pressCounts }
}

extension WebKitTab {
    /// Hands `decide` true when the download may start: at once, or once the person has answered.
    func mayStartDownload(isMainLoad: Bool, pressed: Bool, isUnasked: Bool = false, name: String?, from host: String?,
                          _ decide: @escaping @MainActor (Bool) -> Void) {
        guard !isAgentControlled || AgentSafety.shared?.isPersonBrowsing(self) == true else { return decide(true) }
        let verdict = downloadStarts.verdict(isMainLoad: isMainLoad, pressed: pressed,
                                             lastPress: (webView as? AereWebView)?.lastUserInputAt)
        switch isUnasked && verdict == .start ? .ask : verdict {
        case .start: return decide(true)
        case .refuse: return decide(false)
        case .ask: break
        }
        // One question for all the files a page starts at once.
        downloadsWaitingForAnswer.append(decide)
        guard downloadsWaitingForAnswer.count == 1 else { return }
        let file = PageText.singleLine(name ?? "", limit: 80)
        let site = PageText.singleLine(host.flatMap { $0.isEmpty ? nil : $0 } ?? state.pageHost, limit: 80)
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .permission, title: file.isEmpty ? "Download a file?" : "Download “\(file)”?",
                           message: site) { [weak self] allowed, _ in
            guard let self else { return }
            self.finishPrompt(prompt)
            if prompt.wasAnswered { self.downloadStarts.answered(allowed) }
            let waiting = self.downloadsWaitingForAnswer
            self.downloadsWaitingForAnswer = []
            waiting.forEach { $0(allowed && !self.isClosed) }
        }
        present(prompt)
    }
}
