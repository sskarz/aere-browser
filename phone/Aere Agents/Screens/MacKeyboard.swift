//
//  MacKeyboard.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) A Mac's whole keyboard on the lower half of an iPhone Duo that stands half open like a laptop: for a Mac's
//  screen and for a terminal. Keys answer when a finger comes down, not when it leaves, and several at a time, so that nobody types faster than it.
//  ⇧, ⌃, ⌥ and ⌘ are held for the next key after a tap, or for as long as a finger is on them.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

struct MacKeyboard: UIViewRepresentable {
    /// `shown`: as it is printed on the key now.
    enum Press { case letter(plain: String, shown: String), key(MacKey) }
    /// Whoever keeps what is held (`PhoneModifiers`).
    struct Holder {
        /// (Asked at every key: a page draws itself too late for fast fingers.)
        let held: () -> RemoteModifiers
        let tap: (RemoteModifiers) -> Void
        let down: (RemoteModifiers, AnyHashable) -> Void
        /// `true`: the finger was taken away, or its key.
        let up: (AnyHashable, Bool) -> Void
    }

    var modifiers: RemoteModifiers = [.shift, .control, .option, .command]
    /// For the page to follow.
    let held: RemoteModifiers
    let holder: Holder
    /// With what was held as the key came down.
    let press: (Press, RemoteModifiers) -> Void

    func makeUIView(context: Context) -> MacKeyboardView { MacKeyboardView(modifiers, holder) }

    func updateUIView(_ view: MacKeyboardView, context: Context) {
        view.holder = holder
        view.onPress = press
        view.follow()
    }
}

final class MacKeyboardView: UIView {
    fileprivate enum Cap: Equatable {
        case letter(String, String)
        case key(MacKey)
        case modifier(RemoteModifiers)
        case caps
    }

    var holder: MacKeyboard.Holder
    var onPress: ((MacKeyboard.Press, RemoteModifiers) -> Void)?
    private var isCaps = false { didSet { follow() } }

    private let rows: [[MacKeyView]]
    /// What each finger is on.
    private var fingers: [UITouch: MacKeyView] = [:]
    /// The one that goes on by itself, and whose finger that is.
    private var repeating: (finger: UITouch, goes: Task<Void, Never>)? { didSet { oldValue?.goes.cancel() } }
    private let tick = UIImpactFeedbackGenerator(style: .light)

    init(_ modifiers: RemoteModifiers, _ holder: MacKeyboard.Holder) {
        self.holder = holder
        func letters(_ plain: String, _ shifted: String) -> [MacKeyView] { zip(plain, shifted).map { MacKeyView(.letter(String($0), String($1)), String($0), name: String($0)) } }
        func key(_ key: MacKey, _ word: String, _ name: String, _ wide: CGFloat = 1) -> MacKeyView { MacKeyView(.key(key), word, name: name, wide: wide) }
        func modifier(_ one: RemoteModifiers, _ word: String, _ name: String, _ wide: CGFloat = 1) -> [MacKeyView] { modifiers.contains(one) ? [MacKeyView(.modifier(one), word, name: name, wide: wide)] : [] }
        // (Row by row: as one expression it takes the compiler too long.)
        var top = [key(.escape, "esc", "Escape", 1.2)]
        top += letters("1234567890-=", "!@#$%^&*()_+")
        top += [key(.delete, "\u{232B}", "Delete", 1.4)]
        var upper = [key(.tab, "tab", "Tab", 1.4)]
        upper += letters("qwertyuiop[]\\", "QWERTYUIOP{}|")
        var middle = [MacKeyView(.caps, "caps", name: "Caps Lock", wide: 1.7)]
        middle += letters("asdfghjkl;'", "ASDFGHJKL:\"")
        middle += [key(.return, "return", "Return", 1.7)]
        var lower = modifier(.shift, "⇧", "Shift", 2.2)
        lower += letters("zxcvbnm,./", "ZXCVBNM<>?")
        lower += modifier(.shift, "⇧", "Shift", 2.2)
        var last = letters("`", "~")
        last += modifier(.control, "⌃", "Control")
        last += modifier(.option, "⌥", "Option")
        last += modifier(.command, "⌘", "Command", 1.3)
        last += [MacKeyView(.letter(" ", " "), "", name: "Space", wide: 4.6)]
        last += modifier(.command, "⌘", "Command", 1.3)
        last += [key(.left, "←", "Left"), key(.up, "↑", "Up"), key(.down, "↓", "Down"), key(.right, "→", "Right")]
        rows = [top, upper, middle, lower, last]
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        accessibilityIdentifier = "screen.keyboard"
        for view in rows.joined() {
            view.onActivate = { [weak self, weak view] in
                guard let self, let view else { return }
                down(view, by: nil)
            }
            addSubview(view)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = 6, height = max(0, (bounds.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count))
        for (index, row) in rows.enumerated() {
            let all = row.reduce(0) { $0 + $1.wide }, one = max(0, (bounds.width - gap * CGFloat(row.count - 1)) / all)
            var x: CGFloat = 0
            for key in row {
                key.frame = CGRect(x: x, y: CGFloat(index) * (height + gap), width: one * key.wide, height: height)
                x += one * key.wide + gap
            }
        }
    }

    /// As they are printed now.
    func follow() {
        let held = holder.held()
        for key in rows.joined() {
            switch key.cap {
            case .letter(let plain, let shifted): key.show(shows(plain, shifted, held))
            case .modifier(let one): key.isHeld = held.contains(one)
            case .caps: key.isHeld = isCaps
            case .key: break
            }
        }
    }

    /// (⌘⇧Z is Z with both held.)
    private func shows(_ plain: String, _ shifted: String, _ held: RemoteModifiers) -> String {
        if held.contains(.shift) { return shifted }
        return isCaps && shifted == plain.uppercased() ? shifted : plain
    }

    // MARK: Fingers

    /// The nearest one: there is nothing between the keys.
    private func key(at point: CGPoint) -> MacKeyView? {
        guard bounds.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        func way(_ frame: CGRect) -> CGFloat { hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY)) }
        return rows.joined().min { way($0.frame) < way($1.frame) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let key = key(at: touch.location(in: self)) else { continue }
            fingers[touch] = key
            key.isDown = true
            tick.impactOccurred(intensity: 0.6)
            down(key, by: touch)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { touches.forEach { up($0, isCancelled: false) } }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touches.forEach { up($0, isCancelled: true) } }

    /// The phone is unfolded under the fingers, or the page goes: nothing goes on by itself, and nothing stays held.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { Array(fingers.keys).forEach { up($0, isCancelled: true) } }
    }

    /// `finger`: nil by VoiceOver.
    private func down(_ key: MacKeyView, by finger: UITouch?) {
        repeating = nil
        switch key.cap {
        case .caps: isCaps.toggle()
        case .modifier(let one): if let finger { holder.down(one, ObjectIdentifier(finger)) } else { holder.tap(one) }
        case .letter, .key:
            let held = holder.held()
            let what: MacKeyboard.Press
            switch key.cap {
            case .letter(let plain, let shifted): what = .letter(plain: plain, shown: shows(plain, shifted, held))
            case .key(let one): what = .key(one)
            case .modifier, .caps: return
            }
            onPress?(what, held)
            // (A ⌘ shortcut is for once, as from a real keyboard: ⌘W must not close window after window.)
            guard let finger, !held.contains(.command) || key.cap.movesOn else { break }
            repeating = (finger, Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                while !Task.isCancelled, let self {
                    // As it began: ⌥← goes on as ⌥←, not as ←.
                    onPress?(what, held)
                    try? await Task.sleep(for: .milliseconds(55))
                }
            })
        }
        follow()
    }

    private func up(_ touch: UITouch, isCancelled: Bool) {
        guard let key = fingers.removeValue(forKey: touch) else { return }
        key.isDown = fingers.values.contains { $0 === key }
        // (Only its own: the last letter's finger often leaves after the next key came down.)
        if repeating?.finger === touch { repeating = nil }
        if case .modifier = key.cap { holder.up(ObjectIdentifier(touch), isCancelled) }
        follow()
    }
}

private extension MacKeyboardView.Cap {
    /// Those that go on with ⌘ too.
    var movesOn: Bool {
        switch self {
        case .key(.left), .key(.right), .key(.up), .key(.down), .key(.delete): true
        default: false
        }
    }
}

/// One key, by the pen.
private final class MacKeyView: UIView {
    let cap: MacKeyboardView.Cap
    let wide: CGFloat
    var onActivate: (() -> Void)?
    var isDown = false { didSet { if isDown != oldValue { draw(fades: !isDown) } } }
    var isHeld = false {
        didSet {
            guard isHeld != oldValue else { return }
            accessibilityTraits = isHeld ? [.keyboardKey, .selected] : .keyboardKey
            draw(fades: true)
        }
    }
    private let label = UILabel()

    init(_ cap: MacKeyboardView.Cap, _ word: String, name: String, wide: CGFloat = 1) {
        self.cap = cap
        self.wide = wide
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1.8
        label.text = word
        label.textAlignment = .center
        let base = UIFont.systemFont(ofSize: word.count > 1 ? 12.5 : 16, weight: .bold)
        label.font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: base.pointSize) } ?? base
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = name
        accessibilityTraits = .keyboardKey
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MacKeyView, _: UITraitCollection) in view.draw(fades: false) }
        draw(fades: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }

    /// A letter, as it would be written now.
    func show(_ word: String) {
        guard word != " ", label.text != word else { return }
        label.text = word
        accessibilityLabel = word
    }

    private func draw(fades: Bool) {
        let ink = UIColor(Color.ink), card = UIColor(Color.card), isFull = isDown || isHeld
        let change = { [self] in
            backgroundColor = isFull ? ink : card
            layer.borderColor = ink.resolvedColor(with: traitCollection).cgColor
        }
        label.textColor = isFull ? card : ink
        if fades { UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change) } else { change() }
    }

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}
