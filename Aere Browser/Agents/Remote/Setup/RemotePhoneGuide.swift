//
//  RemotePhoneGuide.swift
//  Aere Browser
//
//  (Your Machines, 2026-12-24) This Mac's code for Aere Agents on an iPhone that doesn't see it: on another network, or on one that
//  passes nothing on. The code says where this Mac is, and nothing in it is a secret (`RemoteDirectInvite`). The question whether the
//  phone may come in is on the page underneath, as for every other device, so this closes when it comes up.
//
//  ids: `aere.guide.phone` and `.qr`, `.copy`, `.problem`, `.tailscale`, `.close`.
//

import AereAgentKit
import AppKit

@MainActor
final class RemotePhoneGuide: NSObject {
    private static var current: RemotePhoneGuide?
    /// (Tests) The one on screen.
    static var shown: RemotePhoneGuide? { current }

    let view = RemoteGuideView(identifier: "aere.guide.phone", label: "Connect an iPhone")
    private var sheet: RemoteGuideSheet?
    private var poll: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private(set) var invite: RemoteDirectInvite?
    private var isCopied = false
    private lazy var qr = RemoteGuideQR("In Aere Agents on your iPhone: It Doesn\u{2019}t Show Up, Scan Its Code.", identifier: "aere.guide.phone.qr")
    private lazy var copyButton = ScribbleNSButton.flat("Copy Link", identifier: "aere.guide.phone.copy", target: self, action: #selector(copyPressed))
    private let title = RemoteGuideText("Connect an iPhone", .title)
    private let tailscale = RemoteGuideText("Tailscale is off on this Mac. Turn it on here and on your iPhone if they aren\u{2019}t on the same Wi-Fi, or if it keeps devices apart.",
                                            identifier: "aere.guide.phone.tailscale")
    private let problem = RemoteGuideText("This Mac can\u{2019}t be reached right now. Look whether it is online. This page goes on by itself.", .problem, identifier: "aere.guide.phone.problem")

    static func show(in window: NSWindow?) {
        guard current == nil, let window else { return }
        let guide = RemotePhoneGuide()
        current = guide
        guide.sheet = RemoteGuideSheet(guide.view)
        guide.showPage()
        guide.sheet?.begin(in: window) { guide.ended() }
        guide.start()
    }

    private func start() {
        observer = NotificationCenter.default.addObserver(forName: RemoteHost.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if RemoteHost.shared.asking != nil { self?.sheet?.end() } }
        }
        // Tailscale may come on while the person reads this, and then the code says more.
        poll = Task { [weak self] in
            while !Task.isCancelled {
                let invite = await RemoteDirectCenter.shared.invite()
                guard let self, !Task.isCancelled else { return }
                self.hasLooked = true
                if invite != self.invite { self.isCopied = false }
                self.invite = invite
                self.showPage()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    private var hasLooked = false

    private func ended() {
        poll?.cancel()
        observer.map(NotificationCenter.default.removeObserver)
        Self.current = nil
    }

    private func showPage() {
        guard let invite else { return view.show(hasLooked ? [title, problem] : [title], close: "Close") }
        qr.show(link: invite.text)
        copyButton.title = isCopied ? "Copied" : "Copy Link"
        view.show([title, qr] + (RemoteMac.isOnTailscale ? [] : [tailscale]), buttons: [copyButton], close: "Close")
    }

    @objc private func copyPressed() {
        guard let invite else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(invite.text, forType: .string)
        isCopied = true
        showPage()
    }
}
