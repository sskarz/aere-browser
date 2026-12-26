//
//  LookCard.swift
//  Aere Browser (iPhone)
//
//  (Settings) System, Light or Dark, for the app and for websites (`PageTurning.swift`).
//

import AereBrowserKit
import Foundation
import SwiftUI

struct LookCard: View {
    @Environment(BrowserModel.self) private var model
    @Environment(SettingsShow.self) private var show

    var body: some View {
        @Bindable var browser = model.browser
        @Bindable var languages = model.languages
        SettingsCard("Look") {
            MarkPicker(label: "Look", choices: AppLook.allCases.map { .init(id: $0, name: $0.name) },
                       chosen: Binding { browser.look } set: { browser.look = $0; show.play(.look($0, websites: browser.websitesMatch)) }) { LookMark(look: $0) }
            SettingsSwitch(.reader, "Websites Match", stamp: .web, isOn: $browser.websitesMatch) { .look(browser.look, websites: $0) }
            SettingsMenu(.translate, "Translate Into", stamp: .web, choices: languages.choices, chosen: $languages.target) { _ in .translate }
        }
    }
}

/// All there are side by side, each as a mark, and the name of the chosen one below.
struct MarkPicker<ID: Hashable, Mark: View>: View {
    struct Choice: Identifiable {
        let id: ID
        let name: String
    }

    let label: String
    let choices: [Choice]
    @Binding var chosen: ID
    @ViewBuilder let mark: (ID) -> Mark
    @Namespace private var row
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(choices) { one in
                    let isChosen = one.id == chosen
                    Button { chosen = one.id } label: {
                        mark(one.id).padding(4)
                            .overlay { if isChosen { RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.signal, lineWidth: 2.4).matchedGeometryEffect(id: isCalm ? AnyHashable(one.id) : AnyHashable("chosen"), in: row) } }
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel(one.name)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            Text(choices.first { $0.id == chosen }?.name ?? "").font(.subheadline).fontWeight(.heavy).foregroundStyle(Color.ink).contentTransition(.opacity).accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .animation(isCalm ? .fade : Feel.panel.animation, value: chosen)
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// The sun on paper, the moon at night, or half of each.
private struct LookMark: View {
    let look: AppLook
    var side: CGFloat = 36

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
        ZStack {
            if look != .dark { half(.sheet) { PenDrawing(data: Sky.sun, box: Sky.box).fill(Color.sun); PenDrawing(data: Sky.sun + Sky.rays, box: Sky.box).stroke(Color.inkLine, style: pen) } }
            if look != .light {
                half(.night) { PenDrawing(data: Sky.moon, box: Sky.box).fill(Color.sun) }
                    .mask { if look == .dark { Rectangle() } else { LowerHalf() } }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.line, lineWidth: 1.6) }
        .accessibilityHidden(true)
    }

    private var pen: StrokeStyle { .init(lineWidth: side / 24 * 1.4, lineCap: .round, lineJoin: .round) }

    private func half(_ paper: Color, @ViewBuilder _ drawing: () -> some View) -> some View {
        ZStack { paper; ZStack { drawing() }.padding(side * 0.14) }
    }
}

/// Below the line from corner to corner.
nonisolated private struct LowerHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addLines([CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)])
            path.closeSubpath()
        }
    }
}

/// 24 by 24, around the middle.
nonisolated enum Sky {
    static let box = CGSize(width: 24, height: 24)
    static let sun = "M12 7A5 5 0 1 0 12.1 7Z"
    static let rays = "M12 1.5V3.8M12 20.2V22.5M1.5 12H3.8M20.2 12H22.5M4.6 4.6L6.2 6.2M17.8 17.8L19.4 19.4M19.4 4.6L17.8 6.2M6.2 17.8L4.6 19.4"
    static let moon = "M14.5 3.5C9 3.2 4.5 7.2 4.5 12.3 4.5 17.4 8.6 21 13.4 21 16.4 21 19 19.6 20.5 17.2 14.8 18.4 9.8 14 11 8.6 11.4 6.6 12.6 4.7 14.5 3.5Z"
}
