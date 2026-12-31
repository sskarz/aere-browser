//
//  RemotePlaces.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) Where a new project or chat can live: this Mac and the person's other machines, each with its
//  picture, and in words why one can't be picked now.
//

import AereAgentKit
import AppKit

struct RemotePlace: Equatable {
    /// Nil: this Mac.
    var id: UUID?
    var name: String
    var kind: RemoteMachineKind
    /// Under its name: "This Mac", "Connected", "asleep".
    var note: String
    /// Why nothing can be started there now, and what helps. Nil: it can.
    var problem: String?
    /// A project there needs a folder: a Linux machine has no place of its own for one without.
    var needsFolder = false
}

@MainActor
enum RemotePlaces {
    static var thisMac: RemotePlace { .init(id: nil, name: RemoteMac.name, kind: RemoteMac.kind, note: "This Mac") }

    /// This Mac alone while there are no others: then nobody is asked.
    static var all: [RemotePlace] { [thisMac] + RemoteMachines.shared.list.map(place) }

    static func place(_ machine: RemoteMachine) -> RemotePlace {
        let link = RemoteMachines.shared.link(machine.id), name = machine.name
        var place = RemotePlace(id: machine.id, name: name, kind: machine.shownKind, note: "Connected", needsFolder: machine.isLinux == true)
        switch link?.state {
        case .on:
            if let agents = link?.agents {
                guard agents.isEmpty else { break }
                if link?.looksForAgents == true {
                    place.note = "Looking for its agents"
                    place.problem = "\(name) is still looking for its agents. This takes a moment."
                } else {
                    place.note = "No agent yet"
                    place.problem = machine.isLinux == true ? "Aere found no agent on \(name) yet. Install one there and sign in to it."
                        : "No agent is signed in on \(name) yet. Open Settings, AI Agents in Aere there."
                }
            } else if link?.projects == nil {
                place.note = "Connecting\u{2026}"
                place.problem = "\(name) is just connecting."
            } else {
                place.note = "Needs a newer Aere"
                place.problem = "Update Aere on \(name) to start something there from here: Aere, Check for Updates."
            }
        case .connecting:
            place.note = "Connecting\u{2026}"
            place.problem = "\(name) is just connecting."
        case .waiting(let code):
            place.note = "Waits for Allow"
            place.problem = machine.isLinux == true ? "Run \u{201C}aere devices allow\u{201D} in a terminal on \(name). It shows \(code)." : "Press Allow on \(name) first. It shows \(code)."
        case .trouble(let trouble):
            let words = RemoteTroubleText(trouble, machine: machine)
            place.note = RemoteTroubleText.short(trouble, machine: machine).localizedCapitalizedFirst
            place.problem = words.title + ". " + words.detail
        case .off, nil:
            place.note = "Not connected"
            place.problem = "\(name) isn\u{2019}t connected."
        }
        return place
    }

    /// Its person may have signed in to an agent since: that machine looks again.
    static func lookForAgents(on id: UUID) {
        guard let link = RemoteMachines.shared.link(id), link.isOn, link.agents?.isEmpty == true, !link.looksForAgents else { return }
        link.press({ .project(id: $0, .lookForAgents) }, done: { _ in })
    }
}

private extension String {
    var localizedCapitalizedFirst: String { prefix(1).localizedUppercase + dropFirst() }
}

/// One machine to pick: its picture, its name, how it is.
final class RemotePlaceTile: FlippedDrawnView {
    var onPick: (() -> Void)?
    private(set) var place: RemotePlace
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? "chosen" : "")
            if isChosen != oldValue { needsDisplay = true }
        }
    }
    private let icon: RemoteMachineIconView
    private let name = ScribbleLabels.body("", size: 12.5, swatch: .ink, weight: .semibold)
    private let note = ScribbleLabels.body("", size: 11)
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    static let height: CGFloat = 52

    init(_ place: RemotePlace, identifier: String) {
        self.place = place
        icon = RemoteMachineIconView(place.kind, width: 34)
        super.init(frame: .zero)
        [icon, name, note].forEach(addSubview)
        ScribbleLabels.identify(self, identifier, label: place.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        for label in [name, note] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
        }
        show(place)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ place: RemotePlace) {
        self.place = place
        icon.kind = place.kind
        icon.alphaValue = place.problem == nil ? 1 : 0.5
        name.stringValue = place.name
        note.stringValue = place.note
        toolTip = place.problem ?? place.name
        setAccessibilityLabel("\(place.name), \(place.note)")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick?() } }
    override func accessibilityPerformPress() -> Bool { onPick?(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 9, y: (bounds.height - 30) / 2, width: 34, height: 30)
        let room = max(0, bounds.width - 52 - 8)
        name.frame = NSRect(x: 52, y: bounds.height / 2 - 17, width: room, height: 17)
        note.frame = NSRect(x: 52, y: bounds.height / 2 + 1, width: room, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        let faceRect = bounds.insetBy(dx: 1, dy: 1)
        guard ScribblePen.isFiniteRect(faceRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: faceRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        if isChosen || isHovering { ScribbleFlat.fill(ctx, face, .rowPicked, dark: dark) }
        ScribbleFlat.stroke(ctx, face, isChosen ? .ink : .inkFaint, width: isChosen ? AereTheme.line : 1.2, dark: dark)
    }
}
