//
//  SyncSetup.swift
//  Aere Browser
//
//  (Sync) Turning sync on and what may have to be asked on the way: put two Macs together, bring everything in on a new Mac,
//  another Apple Account. The questions are cards over the front browser window (`SyncCard`).
//

import AppKit

final class SyncSetup {
    static let shared = SyncSetup()

    /// Asking iCloud, or turning on or off.
    private(set) var isWorking = false { didSet { if isWorking != oldValue { changed() } } }
    /// Why it wasn't turned on (nil: nothing went wrong).
    private(set) var message: String? { didSet { if message != oldValue { changed() } } }
    /// Notices that wait for the window to be free.
    private var notices: [SyncCenter.Notice] = []
    private var isWaitingForWindow = false

    private func changed() { NotificationCenter.default.post(name: SyncCenter.didChangeNotification, object: SyncCenter.shared) }

    private func work(_ body: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        message = nil
        isWorking = true
        Task {
            do { try await body() } catch SyncCenter.TurnOnError.noBackup {
                message = "Sync is still off, because Aere couldn’t make a backup of this Mac first. Nothing was changed."
            } catch SyncCenter.TurnOnError.accountChanged {
                message = "Sync is still off, because the Apple Account changed. Nothing was changed. Try again."
            } catch {
                message = "Sync couldn’t be turned on. Nothing was changed. Try again in a moment."
            }
            isWorking = false
        }
    }

    // MARK: On and off

    /// Turns it on. When both this Mac and iCloud have things of their own, the person is asked first.
    func turnOn() {
        guard let center = SyncCenter.shared, !center.isOn else { return }
        work { [self] in
            switch await center.look() {
            case .problem(let problem):
                let (title, detail) = SyncText.lines(problem)
                // Nothing is on yet that would try again by itself.
                message = switch problem {
                case .offline: "\(title). Try again when you’re back online."
                case .failed: "\(title). Try again in a moment."
                default: "\(title). \(detail)"
                }
            case .first, .resume: try await center.turnOn()
            case .join(let preview, _, _) where preview.hasNothingOfItsOwn: try await center.turnOn()
            case let .join(preview, mac, _): ask(center, preview, mac)
            }
        }
    }

    func turnOff() {
        guard let center = SyncCenter.shared, center.isOn else { return }
        work { await center.turnOff() }
    }

    func deleteCloudCopy() {
        guard let center = SyncCenter.shared else { return }
        work { [self] in
            let problem = await center.deleteCloudCopy()
            let words = problem.map { "The copy in iCloud is still there. \(SyncText.lines($0).title)." }
                ?? "The copy in iCloud was deleted. Everything on this Mac stays."
            message = words
            // Then the line says again what sync is doing.
            Task {
                try? await Task.sleep(for: .seconds(20))
                if message == words { message = nil }
            }
        }
    }

    // MARK: Cards

    private func present(_ card: SyncCard, in controller: BrowserWindowController) {
        card.onSecondary = { [weak controller] in controller?.dismissOverlay() }
        controller.presentCard(card, .centered)
    }

    private func ask(_ center: SyncCenter, _ preview: SyncJoin.Preview, _ mac: String?) {
        AereAppController.shared.showFromSettings { controller in
            let ways: [SyncJoin.Way] = [.keepBoth, .useCloud]
            let card = SyncCard(identifier: "aere.sync.joinCard", title: "Put your two Macs together?",
                                message: "Your \(mac ?? "other Mac") is already in iCloud. This Mac has Spaces of its own.",
                                options: [("Keep everything from both", "Spaces with the same name become one. A page pinned on both shows once."),
                                          ("Use what’s in iCloud", "This Mac’s Spaces go into a backup first, so you can get them back for 30 days.")],
                                resultTitle: "What you’ll have on both Macs", result: { SyncText.result(preview, ways[$0], mac: mac) },
                                secondary: "Not Now", primary: "Turn On Sync")
            present(card, in: controller)
            card.onPrimary = { [weak controller, weak card] in
                controller?.dismissOverlay()
                let way = ways[card?.chosen ?? 0]
                self.work { try await center.turnOn(way) }
            }
        }
    }

    /// The welcome screens of a fresh Aere are done, and the person's iCloud may have their Spaces already.
    func offerOnNewMac(in controller: BrowserWindowController) {
        guard let center = SyncCenter.shared, !center.isOn else { return }
        // (Learn Aere) The five quick moves are in a window over this one, a note about Learn Aere follows them, and opening
        // Learn Aere puts away what lies over the page.
        func isCovered(_ controller: BrowserWindowController?) -> Bool {
            AereAppController.shared.browserControllers.contains { $0.workspace.isPractice } || controller?.rootView.overlay != nil
                || controller?.rootView.subviews.contains { $0.accessibilityIdentifier() == "aere.learnReminder" } == true
        }
        Task { [weak controller] in
            var found: (preview: SyncJoin.Preview, mac: String?, lastChange: Date?)?
            // Asking iCloud takes a while. When something else has opened meanwhile, the card waits for that too.
            while found == nil || isCovered(controller) {
                while isCovered(controller) {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard controller?.window != nil, SyncCenter.shared === center, !center.isOn else { return }
                }
                guard !isWorking, case let .join(preview, mac, lastChange) = await center.look(),
                      preview.tabsInCloud > 0 || preview.spacesInCloud.count > 1 else { return }
                found = (preview, mac, lastChange)
            }
            guard let (preview, mac, lastChange) = found, let controller, controller.window != nil, !center.isOn, !isWorking else { return }
            let spaces = SyncText.count(preview.spacesInCloud.count, "Space"), tabs = SyncText.count(preview.tabsInCloud, "pinned tab")
            let when = lastChange.map { ", last changed \(SyncText.when($0)) on your \(mac ?? "other Mac")" } ?? ""
            let card = SyncCard(identifier: "aere.sync.newMacCard", title: "Your Aere is here already",
                                message: "\(spaces) and \(tabs) are waiting in your iCloud\(when).",
                                footnote: "You’ll sign in to websites again on this Mac. Sign-ins never leave the Mac you made them on.",
                                secondary: "Start Fresh", primary: "Bring It In")
            present(card, in: controller)
            // What was made or imported in the welcome screens a minute ago stays too.
            card.onPrimary = { [weak controller] in
                controller?.dismissOverlay()
                self.work { try await center.turnOn(.keepBoth) }
            }
        }
    }

    /// Another person's iCloud, or this one's other account.
    func chooseAccount() {
        guard let center = SyncCenter.shared, center.isOn, center.problem == .otherAccount else { return }
        AereAppController.shared.showFromSettings { controller in
            let card = SyncCard(identifier: "aere.sync.accountCard", title: "A different Apple Account is signed in",
                                message: "Everything on this Mac stays as it is. Aere can sync it with the account that is signed in now, or stop syncing.",
                                secondary: "Turn Sync Off", primary: "Use This Account")
            present(card, in: controller)
            card.onSecondary = { [weak self, weak controller] in
                controller?.dismissOverlay()
                self?.turnOff()
            }
            card.onPrimary = { [weak self, weak controller] in
                controller?.dismissOverlay()
                center.switchAccount()
                self?.turnOn()
            }
        }
    }

    /// Says that another Mac deleted a Space, once the front window has nothing else over it.
    func show(_ notice: SyncCenter.Notice) {
        notices.append(notice)
        showNext()
    }

    private func showNext() {
        guard !isWaitingForWindow, !notices.isEmpty else { return }
        guard let controller = AereAppController.shared.currentBrowser, !controller.isIncognito, controller.window?.isVisible == true,
              controller.rootView.overlay == nil else {
            isWaitingForWindow = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                isWaitingForWindow = false
                // The session it was about is over.
                if SyncCenter.shared == nil { notices = [] }
                showNext()
            }
            return
        }
        let notice = notices.removeFirst()
        let card = SyncCard(identifier: "aere.sync.deletedCard", title: notice.title, message: notice.message,
                            secondary: notice.recordName == nil ? nil : "Put It Back", primary: "OK")
        controller.presentCard(card, .centered)
        card.onGone = { [weak self] in DispatchQueue.main.async { self?.showNext() } }
        card.onPrimary = { [weak controller] in controller?.dismissOverlay() }
        card.onSecondary = { [weak controller] in
            controller?.dismissOverlay()
            notice.recordName.map { SyncCenter.shared?.putBack($0) }
        }
    }
}
