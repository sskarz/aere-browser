//
//  SpaceColorPickerViews.swift
//  Aere Browser (iPhone & iPhone Duo)
//
//  Supporting Scribble colour-picker controls extracted from `SpaceEditorView.swift` so both files stay
//  compact and focused: native UIKit colour sampler sheet, paper dot-grid harmony pad with VoiceOver actions,
//  13-wave intensity slider, 16-notch rotary grain dial, and wrapping flow layout for profile pills.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

// MARK: - Native UIKit Color Sampler Sheet (Eyedropper)

struct PhoneColorSamplerSheet: UIViewControllerRepresentable {
    let initialColor: UIColor
    let initialHex: String?
    let onPick: (UIColor) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let controller = UIColorPickerViewController()
        controller.supportsAlpha = false
        controller.selectedColor = initialColor
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: UIColorPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(initialHex: initialHex, onPick: onPick, dismiss: { dismiss() })
    }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        private var lastAppliedHex: String?
        let onPick: (UIColor) -> Void
        let dismiss: () -> Void
        init(initialHex: String?, onPick: @escaping (UIColor) -> Void, dismiss: @escaping () -> Void) {
            self.lastAppliedHex = initialHex?.uppercased()
            self.onPick = onPick
            self.dismiss = dismiss
        }

        private func emitIfChanged(_ color: UIColor) {
            guard let hex = SpaceEditorView.hexString(from: color)?.uppercased(),
                  hex != lastAppliedHex else { return }
            lastAppliedHex = hex
            onPick(color)
        }

        func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            emitIfChanged(color)
        }

        func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            emitIfChanged(viewController.selectedColor)
        }

        // Only actual selection changes apply; simply opening and closing the sheet never creates a colour stop.
        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
            dismiss()
        }
    }
}

// MARK: - Paper Dot-Grid Harmony Colour Pad

struct PhoneScribbleColorPad: View {
    let spec: PhoneSpaceColorSpec
    let onChange: (PhoneSpaceColorSpec) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var isDragging = false

    private let padHeight: CGFloat = 192

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = padHeight
            let center = CGPoint(x: w / 2, y: h / 2)
            let radius = max(24, min(w, h) / 2 - 28)
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

            ZStack {
                CheckerPaper().clipShape(shape).offset(x: 3.5, y: 3.5)
                shape.fill(Color.paper)
                PaperDots().clipShape(shape)

                Circle()
                    .stroke(Color.ink.opacity(0.28), style: StrokeStyle(lineWidth: 1.25, dash: [3, 5]))
                    .frame(width: radius * 2, height: radius * 2)
                    .position(center)

                // Dashed harmony threads from main dot to secondary stops
                if spec.stops.count > 1 {
                    let main = point(for: spec.stops[0], center: center, radius: radius)
                    Path { path in
                        for stop in spec.stops.dropFirst() {
                            path.move(to: main)
                            path.addLine(to: point(for: stop, center: center, radius: radius))
                        }
                    }
                    .stroke(Color.ink.opacity(0.55), style: StrokeStyle(lineWidth: 1.35, dash: [4, 4]))
                }

                // Paper-ringed colour stops (main dot largest & on top)
                ForEach(Array(spec.stops.enumerated().reversed()), id: \.offset) { index, stop in
                    let p = point(for: stop, center: center, radius: radius)
                    let d: CGFloat = index == 0 ? 34 : 22
                    let ring: CGFloat = index == 0 ? 4 : 3
                    let lift: CGFloat = (index == 0 && isDragging) ? 2 : 0
                    let tone = spec.dotTone(for: stop, dark: scheme == .dark)
                    ZStack {
                        CheckerPaper().clipShape(.circle).frame(width: d, height: d).offset(x: 2.5 + lift, y: 2.5 + lift)
                        Circle().fill(Color.card).frame(width: d, height: d)
                        Circle().fill(tone.color).frame(width: d - ring * 2, height: d - ring * 2)
                        Circle().strokeBorder(Color.ink, lineWidth: index == 0 ? 1.8 : 1.3).frame(width: d, height: d)
                    }
                    .position(x: p.x - lift / 2, y: p.y - lift / 2)
                }

                if spec.stops.isEmpty {
                    Text("Tap to add a colour")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.inkSoft)
                        .position(center)
                        .allowsHitTesting(false)
                }

                // Top appearance mode icons: Light / Auto / Dark
                HStack(spacing: 5) {
                    modeButton(.light, icon: "M8 1.8V3.2M8 12.8V14.2M1.8 8H3.2M12.8 8H14.2M3.6 3.6L4.6 4.6M11.4 11.4L12.4 12.4M12.4 3.6L11.4 4.6M4.6 11.4L3.6 12.4M8 4.9A3.1 3.1 0 1 0 8.1 4.9Z")
                    modeButton(.auto, icon: "M8 2.4A5.6 5.6 0 1 0 8.1 2.4ZM8 2.4V13.6")
                    modeButton(.dark, icon: "M10.8 2.8A5.4 5.4 0 1 0 13.2 11.1A4.4 4.4 0 0 1 10.8 2.8Z")
                }
                .position(x: center.x, y: 20)

                // Bottom harmony controls: + / − / Harmony
                HStack(spacing: 5) {
                    padActionButton("M2.5 8H13.5M8 2.5V13.5", id: "aere.spaceColorAdd", label: "Add colour",
                                    enabled: spec.stops.count >= 1 && spec.stops.count < 3) {
                        onChange(spec.addingStop())
                    }
                    padActionButton("M2.5 8H13.5", id: "aere.spaceColorRemove", label: "Remove colour",
                                    enabled: !spec.stops.isEmpty) {
                        onChange(spec.removingStop())
                    }
                    padActionButton("M8 2.8A5.2 5.2 0 1 0 8.1 2.8ZM8 1.2A1.6 1.6 0 1 0 8.1 1.2ZM12.5 9.2A1.6 1.6 0 1 0 12.6 9.2ZM3.5 9.2A1.6 1.6 0 1 0 3.6 9.2Z",
                                    id: "aere.spaceColorHarmony", label: "Change colour harmony",
                                    enabled: spec.stops.count > 1) {
                        onChange(spec.cyclingHarmony())
                    }
                }
                .position(x: center.x, y: h - 20)

                shape.strokeBorder(Color.ink, lineWidth: 1.7).allowsHitTesting(false)
            }
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let loc = value.location
                        if !isDragging && loc.y > 38 && loc.y < h - 38 {
                            if let hit = spec.stops.indices.dropFirst().first(where: {
                                let p = point(for: spec.stops[$0], center: center, radius: radius)
                                return hypot(p.x - loc.x, p.y - loc.y) <= 18
                            }) {
                                if hypot(value.translation.width, value.translation.height) < 5 {
                                    onChange(spec.promotingStop(at: hit))
                                    return
                                }
                            }
                        }
                        if loc.y < 36 || loc.y > h - 36, !isDragging { return }
                        isDragging = true
                        onChange(spec.movingPrimary(to: stop(at: loc, center: center, radius: radius)))
                    }
                    .onEnded { _ in isDragging = false }
            )
        }
        .frame(height: padHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aere.spaceColorPad")
        .accessibilityLabel("Colour pad")
        .accessibilityValue(spec.summary)
        .accessibilityAction(named: spec.stops.isEmpty ? "Add colour" : "Next hue") {
            if spec.stops.isEmpty {
                onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: 0.54, saturation: 0.56)))
            } else {
                let first = spec.stops[0]
                onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: first.hue + 1.0 / 12.0, saturation: first.saturation)))
            }
        }
        .accessibilityAction(named: "Previous hue") {
            let first = spec.stops.first ?? PhoneSpaceColorSpec.Stop(hue: 0.54, saturation: 0.56)
            onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: first.hue - 1.0 / 12.0, saturation: first.saturation)))
        }
        .accessibilityAction(named: "More vivid") {
            let first = spec.stops.first ?? PhoneSpaceColorSpec.Stop(hue: 0.54, saturation: 0.56)
            onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: first.hue, saturation: min(1, first.saturation + 0.15))))
        }
        .accessibilityAction(named: "Softer") {
            let first = spec.stops.first ?? PhoneSpaceColorSpec.Stop(hue: 0.54, saturation: 0.56)
            onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: first.hue, saturation: max(0, first.saturation - 0.15))))
        }
        .accessibilityAdjustableAction { direction in
            let first = spec.stops.first ?? PhoneSpaceColorSpec.Stop(hue: 0.54, saturation: 0.56)
            let delta = direction == .increment ? 1.0 / 12.0 : -1.0 / 12.0
            onChange(spec.movingPrimary(to: PhoneSpaceColorSpec.Stop(hue: first.hue + delta, saturation: first.saturation)))
        }
    }

    private func modeButton(_ mode: PhoneSpaceColorSpec.Mode, icon: String) -> some View {
        let isOn = spec.mode == mode
        return Button {
            var copy = spec
            copy.mode = mode
            onChange(copy)
        } label: {
            PenDrawing(data: icon, box: CGSize(width: 16, height: 16))
                .stroke(Color.ink, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 28)
                .background(isOn ? Color.card.opacity(0.9) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    if isOn { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.4) }
                }
        }
        .buttonStyle(.press)
        .accessibilityIdentifier("aere.spaceColorMode.\(mode.rawValue)")
        .accessibilityLabel(mode.displayName)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func padActionButton(_ icon: String, id: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PenDrawing(data: icon, box: CGSize(width: 16, height: 16))
                .stroke(enabled ? Color.ink : Color.ink.opacity(0.28), style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.press)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
        .accessibilityLabel(label)
    }

    private func point(for stop: PhoneSpaceColorSpec.Stop, center: CGPoint, radius: CGFloat) -> CGPoint {
        let a = 2 * Double.pi * stop.hue
        let d = radius * CGFloat(stop.saturation)
        return CGPoint(x: center.x + d * CGFloat(sin(a)), y: center.y - d * CGFloat(cos(a)))
    }

    private func stop(at point: CGPoint, center: CGPoint, radius: CGFloat) -> PhoneSpaceColorSpec.Stop {
        let dx = Double(point.x - center.x), dy = Double(center.y - point.y)
        var hue = atan2(dx, dy) / (2 * Double.pi)
        if hue < 0 { hue += 1 }
        return PhoneSpaceColorSpec.Stop(hue: hue, saturation: min(1, hypot(dx, dy) / Double(radius)))
    }
}

// MARK: - Boxed 13-Wave Intensity Slider

struct PhoneWaveSlider: View {
    @Binding var value: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let midY = h / 2
            let tx0: CGFloat = 14, tw = max(1, w - 28)
            let thumbX = tx0 + tw * value
            let capW: CGFloat = 9 + 4 * value
            let capH: CGFloat = min(h - 4, 26 + 8 * value)
            let wave = wavePath(tx0: tx0, tw: tw, midY: midY, value: value)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.paper)
                    .frame(height: 26)
                    .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.35) }

                wave.stroke(Color.ink.opacity(0.28), style: .init(lineWidth: 1.8, lineCap: .round))
                wave.stroke(Color.ink, style: .init(lineWidth: 2.2, lineCap: .round))
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, thumbX)) }

                CheckerPaper()
                    .clipShape(Capsule())
                    .frame(width: capW, height: capH)
                    .position(x: thumbX + 2.2, y: midY + 2.2)

                Capsule()
                    .fill(Color.ink)
                    .frame(width: capW, height: capH)
                    .position(x: thumbX, y: midY)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        value = min(max(Double((drag.location.x - tx0) / tw), 0), 1)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityIdentifier("aere.spaceColorIntensity")
        .accessibilityLabel("Intensity")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { dir in
            value = min(max(value + (dir == .increment ? 0.1 : -0.1), 0), 1)
        }
    }

    private func wavePath(tx0: CGFloat, tw: CGFloat, midY: CGFloat, value: Double) -> Path {
        let amp = CGFloat(value) * 7.0
        let steps = 72
        return Path { path in
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = tx0 + t * tw
                let wob = sin(x * 0.17) * 0.35
                let y = midY - amp * sin(t * 13 * .pi) + wob
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
        }
    }
}

// MARK: - 16-Notch Rotary Grain Dial

struct PhoneGrainDial: View {
    @Binding var value: Double
    private let notches = 16
    @State private var dragged = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let cx = side / 2, cy = side / 2
            let ringR = side / 2 - 4
            let knobR = side * 0.28
            let active = Int((value * Double(notches)).rounded())
            let ang = -Double.pi / 2 + value * 2 * Double.pi

            ZStack {
                Canvas { ctx, _ in
                    var unlit = Path(), lit = Path()
                    for k in 0..<notches {
                        let a = -Double.pi / 2 + Double(k) / Double(notches) * 2 * Double.pi
                        let r0 = ringR - (k % 4 == 0 ? 5.2 : 3.2)
                        let r1 = ringR + 1
                        let p0 = CGPoint(x: cx + r0 * cos(a), y: cy + r0 * sin(a))
                        let p1 = CGPoint(x: cx + r1 * cos(a), y: cy + r1 * sin(a))
                        if k >= 1 && k <= active { lit.move(to: p0); lit.addLine(to: p1) }
                        else { unlit.move(to: p0); unlit.addLine(to: p1) }
                    }
                    ctx.stroke(unlit, with: .color(Color.ink.opacity(0.28)), style: .init(lineWidth: 1.45, lineCap: .round))
                    ctx.stroke(lit, with: .color(Color.ink), style: .init(lineWidth: 1.75, lineCap: .round))
                }

                CheckerPaper()
                    .clipShape(.circle)
                    .frame(width: knobR * 2, height: knobR * 2)
                    .position(x: cx + 2, y: cy + 2)

                ZStack {
                    Circle().fill(Color.card)
                    SpaceGrainOverlay(amount: active > 0 ? (0.4 + 0.6 * value) : 0)
                        .clipShape(.circle)
                    Circle().strokeBorder(Color.ink, lineWidth: 1.7)
                    Path { p in
                        let r0 = knobR - 8, r1 = knobR - 1.5
                        p.move(to: CGPoint(x: knobR + r0 * cos(ang), y: knobR + r0 * sin(ang)))
                        p.addLine(to: CGPoint(x: knobR + r1 * cos(ang), y: knobR + r1 * sin(ang)))
                    }
                    .stroke(Color.ink, style: .init(lineWidth: 3, lineCap: .round))
                }
                .frame(width: knobR * 2, height: knobR * 2)
                .position(x: cx - 1, y: cy - 1)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if hypot(drag.translation.width, drag.translation.height) > 3 {
                            dragged = true
                            var turn = atan2(Double(drag.location.y - cy), Double(drag.location.x - cx)) / (2 * .pi) + 0.25
                            if turn < 0 { turn += 1 }
                            let stepped = (turn * Double(notches)).rounded() / Double(notches)
                            value = stepped >= 1 ? 0 : stepped
                        }
                    }
                    .onEnded { _ in
                        if !dragged {
                            let next = (Int((value * Double(notches)).rounded()) + 1) % notches
                            value = Double(next) / Double(notches)
                        }
                        dragged = false
                    }
            )
        }
        .accessibilityElement()
        .accessibilityIdentifier("aere.spaceColorGrain")
        .accessibilityLabel("Grain")
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { dir in
            let n = Double(notches)
            let next = (value * n).rounded() + (dir == .increment ? 1 : -1)
            value = min(max(next, 0), n - 1) / n
        }
    }
}

// MARK: - Compact Wrapping Flow Layout for Profile Pills

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxW {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: maxW.isFinite ? maxW : x, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
