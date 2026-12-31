//
//  KeepWorkingMark.swift
//  Aere Browser
//
//  (Your Machines, step 3) Aere's mark in the menu bar while agents work and Aere is closed: how many work, a way back in, and
//  a way to really quit. It isn't there otherwise.
//    `aere.menuBar.mark`                                       the mark
//    `aere.menuBar.needsYou`, `.open`, `.quit`                 the rows of its menu
//

import AppKit

@MainActor
final class KeepWorkingMark: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private let menu = NSMenu()

    override init() {
        super.init()
        menu.delegate = self
    }

    /// nil: no mark.
    func show(_ work: KeepWorking.Work?) {
        guard let work else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        let item = item ?? make()
        self.item = item
        let count = work.working + work.needsYou
        item.button?.image = Self.image(needsYou: work.needsYou > 0)
        item.button?.title = count > 0 ? " \(count)" : ""
        item.button?.toolTip = "Aere: " + Self.line(work)
        item.button?.setAccessibilityLabel("Aere, " + Self.line(work))
    }

    private func make() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        item.button?.setAccessibilityIdentifier("aere.menuBar.mark")
        item.menu = menu
        return item
    }

    /// "2 agents are working, 1 needs you".
    static func line(_ work: KeepWorking.Work) -> String {
        var parts: [String] = []
        if work.working > 0 { parts.append(work.working == 1 ? "1 agent is working" : "\(work.working) agents are working") }
        if work.needsYou > 0 {
            let who = parts.isEmpty ? (work.needsYou == 1 ? "1 agent needs" : "\(work.needsYou) agents need")
                : (work.needsYou == 1 ? "1 needs" : "\(work.needsYou) need")
            parts.append(who + " you")
        }
        if parts.isEmpty { return work.isShared ? "Ready for your other devices" : "Your agents are done" }
        return parts.joined(separator: ", ")
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) { Self.fill(menu, KeepWorking.shared.work()) }

    static func fill(_ menu: NSMenu, _ work: KeepWorking.Work) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: line(work), action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for chat in waiting() {
            let row = row("Answer \u{201C}\(name(chat))\u{201D}", "aere.menuBar.needsYou", #selector(KeepWorkingActions.answer(_:)))
            row.representedObject = ObjectIdentifier(chat)
            menu.addItem(row)
        }
        menu.addItem(.separator())
        menu.addItem(row("Open Aere", "aere.menuBar.open", #selector(KeepWorkingActions.open)))
        menu.addItem(row(work.isAny ? "Quit and Stop Agents" : "Quit Aere", "aere.menuBar.quit", #selector(KeepWorkingActions.quit)))
    }

    /// The chats that wait for the person, a few at most.
    private static func waiting() -> [AgentPaneChat] {
        Array(ProjectSpaces.allChats.filter { ProjectSpaces.status(of: $0).kind == .needsYou }.prefix(5))
    }

    private static func name(_ chat: AgentPaneChat) -> String {
        AgentAttentionCaption.singleLine(ProjectSpaces.title(of: chat), limit: 40)
    }

    private static func row(_ title: String, _ identifier: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = KeepWorkingActions.shared
        item.identifier = NSUserInterfaceItemIdentifier(identifier)
        return item
    }

    // MARK: The picture

    /// The window with the cursor in it, in one colour (macOS picks it for the menu bar). A dot: someone needs the person.
    static func image(needsYou: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(.black)
            ctx.setFillColor(.black)
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 2, y: 3.5, width: 14, height: 11.5), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil))
            ctx.move(to: CGPoint(x: 2, y: 7))
            ctx.addLine(to: CGPoint(x: 16, y: 7))
            ctx.move(to: CGPoint(x: 5.8, y: 9.4))
            ctx.addLine(to: CGPoint(x: 5.8, y: 12.4))
            ctx.strokePath()
            if needsYou {
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: CGRect(x: 11, y: 0, width: 7, height: 7))
                ctx.setBlendMode(.normal)
                ctx.fillEllipse(in: CGRect(x: 12.2, y: 1.2, width: 4.6, height: 4.6))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// What the rows do (a menu item's target has to be an object that stays).
@MainActor
final class KeepWorkingActions: NSObject {
    static let shared = KeepWorkingActions()

    @objc func open() {
        if KeepWorking.shared.comeBack() == nil { AereAppController.shared.openBrowserWindow() }
    }

    @objc func quit() { KeepWorking.shared.quitForReal() }

    @objc func answer(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? ObjectIdentifier, let chat = ProjectSpaces.chat(key), show(chat) else { return open() }
    }

    /// A click on the notification of a chat's question ("aere.keepWorking.question.<chat>|<question>", and a project's own),
    /// of a thread that is stuck, or of an agent's `notify_person` alert. False: it isn't one, or the chat is gone.
    func follow(note: String?) -> Bool {
        let prefixes = ["aere.keepWorking.question.", "aere.project.question.", "aere.project.stuck.", "aere.notify."]
        guard let note, let prefix = prefixes.first(where: note.hasPrefix),
              let key = UUID(uuidString: String(note.dropFirst(prefix.count).prefix { $0 != "|" })),
              let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) else { return false }
        return show(chat)
    }

    private func show(_ chat: AgentPaneChat) -> Bool {
        guard let window = ProjectSpaces.controller(of: chat)?.browser else { return false }
        KeepWorking.shared.comeBack()
        KeepWorking.shared.returned(window)
        if !AereLaunchOptions.current.isNonIntrusiveTesting {
            NSApp.activate()
            window.window?.makeKeyAndOrderFront(nil)
        }
        window.openProjectThread(ObjectIdentifier(chat))
        return true
    }
}
