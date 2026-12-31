//
//  AgentMachineChip.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-29) In a chat's header, while its agent may work on another Mac of the person's: which one, and a
//  press takes that back (`aere.menu.agentMachine.stop.<n>`). Hidden otherwise.
//

import AereAgentKit
import AppKit

final class AgentMachineChip: FlippedDrawnView {
    private let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private let icon = RemoteMachineIconView(.mac, width: 20)
    private(set) var machines: [RemoteChatMachine] = []
    /// "Stop Working There". Whoever shows it says who it goes to.
    private var onStop: ((UUID) -> Void)?
    var hasMachines: Bool { !machines.isEmpty }
    static let height: CGFloat = 24, compactWidth: CGFloat = 30
    /// Only the picture, for a header without room for the name.
    var isCompact = false { didSet { if isCompact != oldValue { label.isHidden = isCompact; needsLayout = true } } }
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    init(identifier: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: "Works on")
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        [icon, label].forEach(addSubview)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A chat of this Mac's.
    func show(_ chat: UUID?) {
        show(chat.map(AgentMachineWork.shared.shown(for:)) ?? []) { machine in
            if let chat { AgentMachineWork.shared.stop(chat, on: machine) }
        }
    }

    func show(_ new: [RemoteChatMachine], onStop: @escaping (UUID) -> Void) {
        self.onStop = onStop
        guard new != machines else { return }
        let appears = machines.isEmpty && !new.isEmpty
        machines = new
        label.stringValue = new.count == 1 ? new[0].name : "\(new.count) Macs"
        icon.kind = new.first.map { RemoteMachineKind(said: $0.kind) } ?? .mac
        toolTip = "Works on " + new.map(\.name).formatted(.list(type: .and))
        setAccessibilityValue(new.map(\.name).joined(separator: ", "))
        isHidden = new.isEmpty
        superview?.needsLayout = true
        guard appears, window != nil, !AereTheme.reduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            animator().alphaValue = 1
        }
    }

    var preferredWidth: CGFloat { min(180, ceil(label.attributedStringValue.size().width) + 44) }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: isCompact ? 5 : 8, y: 4, width: 20, height: 16)
        label.frame = NSRect(x: 32, y: 4, width: max(0, bounds.width - 32 - 8), height: 16)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { openMenu() }
    override func accessibilityPerformPress() -> Bool { openMenu(); return true }

    private func openMenu() {
        menuForChat()?.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    func menuForChat() -> NSMenu? {
        ItemMenu(own: machines.enumerated().map { index, machine in
            let id = machine.id
            return ItemMenu.Entry.action(.init(machines.count == 1 ? "Stop Working There" : "Stop Working on \(machine.name)", "aere.menu.agentMachine.stop.\(index)") { [weak self] in
                self?.onStop?(id)
            })
        }).build()
    }

    override func draw(_ dirtyRect: NSRect) {
        let faceRect = bounds.insetBy(dx: 1, dy: 1)
        guard ScribblePen.isFiniteRect(faceRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: faceRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
        ScribbleFlat.fill(ctx, face, isHovered ? .hover : .card, dark: dark)
        ScribbleFlat.stroke(ctx, face, .inkFaint, width: 1.3, dark: dark)
    }
}
