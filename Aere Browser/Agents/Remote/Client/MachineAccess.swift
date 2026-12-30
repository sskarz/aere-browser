//
//  MachineAccess.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Whether another Mac's terminals or its screen can be shown here now, and what is in the way if not: the
//  line to it, a yes that the person at that Mac has to give, Touch ID here. The same for both, in words and looks (`MachineObstacleView`).
//

import AereAgentKit
import AppKit
import Foundation

/// What is in the way.
enum MachineObstacle: Equatable {
    /// The line isn't there yet, or not again.
    case connecting(String)
    /// What is wrong, in words.
    case away(String)
    /// The Aere there can't, or its agents are off.
    case cannot(String)
    /// The person at that Mac has to say yes first. `isAsked`: the question is on its screen.
    case asks(name: String, isAsked: Bool, saidNo: Bool)
    /// Touch ID or the password of this one first.
    case locked(name: String)

    /// What the page says of it. `title`: what its button does.
    func says(isUnlocking: Bool, isAsking: Bool) -> (text: String, title: String?, isWorking: Bool) {
        switch self {
        case .connecting(let words): return (words, nil, true)
        case .away(let words), .cannot(let words): return (words, nil, false)
        case .locked: return ("", isUnlocking ? nil : "Unlock", false)
        case .asks(let name, let isAsked, let saidNo):
            if isAsked || isAsking { return ("Allow it on \(name).", nil, true) }
            return saidNo ? ("It wasn\u{2019}t allowed on \(name).", "Ask Again", false) : ("", "Ask \(name)", false)
        }
    }
}

/// One page's way to one of the two on `machine`.
@MainActor
final class MachineAccess {
    let machine: UUID
    private let grant: RemoteGrantAsk
    private var kind: RemoteBytesKind { grant == .terminal ? .terminal : .screen }
    private var isUnlocked = false

    init(_ machine: UUID, _ grant: RemoteGrantAsk) {
        self.machine = machine
        self.grant = grant
    }
    isolated deinit { lock() }

    var link: RemoteMachineLink? { RemoteMachines.shared.link(machine) }
    private var name: String { RemoteMachines.shared.machine(machine)?.name ?? "that Mac" }

    /// That one has it to offer: there is something to press for it.
    static func isOffered(_ kind: RemoteBytesKind, by machine: UUID) -> Bool { RemoteMachines.shared.link(machine)?.grants?.offers(kind) == true }

    var obstacle: MachineObstacle? {
        guard isUnlocked else { return .locked(name: name) }
        guard let link else { return .away("\(name) isn\u{2019}t connected.") }
        switch link.state {
        case .on: if !link.hasLine { return .connecting("Connecting to \(name)\u{2026}") }
        case .connecting: return .connecting("Connecting to \(name)\u{2026}")
        case .waiting, .off: return .away("\(name) isn\u{2019}t connected.")
        case .trouble(let why):
            return .away(RemoteMachines.shared.machine(machine).map { RemoteTroubleText(why, machine: $0).title + "." } ?? "\(name) isn\u{2019}t connected.")
        }
        guard let state = link.grants else { return .connecting("Connecting to \(name)\u{2026}") }
        guard state.offers(kind) else { return .cannot("\(name) has no \(kind == .terminal ? "terminal" : "screen") to offer.") }
        return state.grants.has(grant) ? nil : .asks(name: name, isAsked: state.asking == grant, saidNo: state.saidNo == grant)
    }

    /// Asks the person at that Mac. `more`: for something else than this page needs. `done`: why it couldn't.
    func ask(_ more: RemoteGrantAsk? = nil, done: @escaping (String?) -> Void) {
        guard let link else { return done("\(name) isn\u{2019}t connected.") }
        link.press({ [ask = more ?? grant] in .askGrant(id: $0, ask) }, done: done)
    }

    /// Asks for Touch ID; false: it wasn't given.
    func unlock() async -> Bool {
        guard !isUnlocked else { return true }
        guard await RemoteUnlock.open(machine, name: name) else { return false }
        // Asked for twice at once: one yes, one close.
        if isUnlocked { RemoteUnlock.close(machine) } else { isUnlocked = true }
        return true
    }

    /// The page is away: it is asked for again next time.
    func lock() {
        guard isUnlocked else { return }
        isUnlocked = false
        RemoteUnlock.close(machine)
    }
}

/// In the middle of the page while there is nothing else on it: words, Aere's trail while something is on its way, a button.
///   `<id>.words`, `<id>.button`
final class MachineObstacleView: FlippedDrawnView {
    private let words = SettingsText.wrapping(ScribbleLabels.body("", size: 13.5, swatch: .inkSecondary))
    private let trail = ArtifactTrailView(showsPen: false)
    let button = ScribbleNSButton(frame: .zero)
    var onPress: (() -> Void)?

    init(id: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(words, id + ".words")
        words.alignment = .center
        button.style = .primary
        button.target = self
        button.action = #selector(pressed)
        ScribbleLabels.identify(button, id + ".button")
        [words, trail, button].forEach(addSubview)
        show(("", nil, false))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed() { onPress?() }

    func show(_ says: (text: String, title: String?, isWorking: Bool)) {
        words.stringValue = says.text
        words.isHidden = says.text.isEmpty
        trail.isHidden = !says.isWorking
        button.isHidden = says.title == nil
        if let title = says.title {
            button.title = title
            button.setAccessibilityLabel(title)
        }
        isHidden = words.isHidden && trail.isHidden && button.isHidden
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = min(420, max(80, bounds.width - 48)), height = words.isHidden ? 0 : SettingsText.height(words, width)
        let size = button.isHidden ? .zero : button.intrinsicContentSize, loop: CGFloat = trail.isHidden ? 0 : 26
        let gaps: CGFloat = (height > 0 && size.height > 0 ? 14 : 0) + (loop > 0 && height > 0 ? 12 : 0)
        var y = max(0, (bounds.height - height - size.height - loop - gaps) / 2 - 10)
        if loop > 0 {
            trail.frame = NSRect(x: (bounds.width - 92) / 2, y: y, width: 92, height: loop)
            y += loop + 12
        }
        if height > 0 {
            words.frame = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
            y += height + 14
        }
        if !button.isHidden { button.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height) }
    }
}
