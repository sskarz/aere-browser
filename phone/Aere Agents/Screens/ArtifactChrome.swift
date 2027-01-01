//
//  ArtifactChrome.swift
//  Aere Agents
//
//  The quiet chrome of an opened artifact's full-screen canvas (`a26`): the minimal top bar, the Duo 84 pt strip controls and the
//  Dials popover. The floating bottom tool dock and zoom pill are drawn by the canvas page itself, shared with the Mac.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import Observation
import SwiftUI

/// Shared between an open artifact and the Duo's side strip: whether Comment is on, and how to toggle it.
@Observable
final class ArtifactChromeState {
    var isCommentOn = false
    @ObservationIgnored var toggleComment: (() -> Void)?
}

// MARK: - Top bar

struct ArtifactTopBar: View {
    let link: PhoneLink
    let project: UUID
    let artifact: UUID
    let title: String
    let shownVersion: Int
    let item: RemoteArtifactItem?
    let versions: ArtifactVersions?
    let shares: [HoldAct]
    let pages: [String]
    let activePage: String?
    let design: PhoneDesign?
    let isCanvas: Bool
    let onRename: (String) -> Void
    let onPlay: () -> Void

    @State private var showsDials = false
    @State private var pendingAct: HoldAct?
    @Environment(\.clockStrip) private var strip
    @Environment(\.isDuo) private var isDuo
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.clockCorner) private var corner
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private let app = AppModel.shared

    private var isNaming: Bool { app.naming == Naming(chat: artifact, place: .top) }
    private var artifactActs: [HoldAct] { item.map { app.acts(for: $0, of: project, on: link, in: .top) } ?? [] }

    var body: some View {
        HStack(spacing: 4) {
            titleChrome
            Spacer(minLength: 8)
            trailing
        }
        .padding(.leading, 12 + (corner?.isLeading == true ? corner?.size.width ?? 0 : 0))
        .padding(.trailing, 12 + (corner?.isLeading == false ? corner?.size.width ?? 0 : 0))
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(.large)
        .animation(isCalm ? .fade : Feel.quiet.animation, value: isNaming)
        .confirmationDialog(pendingAct?.question ?? "", isPresented: Binding { pendingAct != nil } set: { if !$0 { pendingAct = nil } }, titleVisibility: .visible) {
            Button(pendingAct?.name ?? "Delete", role: .destructive) { if let act = pendingAct { runAct(act) }; pendingAct = nil }
            Button("Cancel", role: .cancel) { pendingAct = nil }
        }
    }

    // MARK: Title + version dropdown

    @ViewBuilder private var titleChrome: some View {
        if isNaming {
            titleLabel.onInk(corner: 21, fill: .card, shadow: 2)
        } else {
            Menu { menuContent } label: { titleLabel }
                .buttonStyle(.press)
                .onInk(corner: 21, fill: .card, shadow: 2)
                .accessibilityLabel("\(title), version \(shownVersion)")
                .accessibilityHint("Versions, pages and actions")
        }
    }

    private var titleLabel: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(shownVersion)")
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.ink)
                .frame(width: 24, height: 24)
                .background(Color.ink.opacity(0.08), in: Circle())
                .overlay { Circle().strokeBorder(Color.line, lineWidth: 1) }
            if isNaming {
                NameField(name: title) { onRename($0) }
            } else {
                Text(verbatim: title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                PenMark(.down, side: 11, weight: 2.6)
                    .foregroundStyle(Color.inkSoft)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(minHeight: 44)
        .contentShape(.capsule)
    }

    @ViewBuilder private var menuContent: some View {
        if let versions {
            Section { versions }
        }
        if pages.count >= 2, let design {
            Section("Pages") {
                ForEach(pages, id: \.self) { page in
                    Button { design.setPage(page) } label: {
                        Text(verbatim: page == activePage ? "✓ \(page)" : page)
                    }
                }
            }
        }
        if !artifactActs.isEmpty {
            Section {
                ForEach(artifactActs) { act in actRow(act) }
            }
        }
        if !shares.isEmpty {
            Section("Share") {
                ForEach(shares) { way in
                    Button { way.run() } label: { Text(verbatim: way.name) }
                }
            }
        }
    }

    // MARK: Top-right actions

    @ViewBuilder private var trailing: some View {
        HStack(spacing: 2) {
            if isCanvas, design != nil {
                iconButton(.play, "Play") { onPlay() }
            }
            if let design, !design.dials.isEmpty {
                Button { showsDials.toggle() } label: { iconMark(.dials, active: showsDials) }
                    .buttonStyle(.press)
                    .accessibilityLabel("Dials")
                    .accessibilityValue(showsDials ? "On" : "Off")
                    .popover(isPresented: $showsDials) { ArtifactDialsPanel(design: design) }
            }
            if strip == nil {
                if isDuo && width == .regular {
                    if let design {
                        Button { design.setMode(design.mode == "comment" ? "interact" : "comment") } label: {
                            iconMark(.comment, active: design.mode == "comment")
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel("Comment")
                        .accessibilityValue(design.mode == "comment" ? "On" : "Off")
                    }
                    if !shares.isEmpty {
                        Menu { ForEach(shares) { way in Button { way.run() } label: { Text(verbatim: way.name) } } } label: { iconMark(.share) }
                            .accessibilityLabel("Share")
                    }
                    if !artifactActs.isEmpty {
                        Menu { ForEach(artifactActs) { act in actRow(act) } } label: { iconMark(.more) }
                            .accessibilityLabel("More")
                    }
                }
                iconButton(.close, "Close") { app.goBack() }
            }
        }
    }

    @ViewBuilder private func actRow(_ act: HoldAct) -> some View {
        if act.question == nil {
            Button { runAct(act) } label: { Text(verbatim: act.name) }
        } else {
            Button(role: .destructive) { pendingAct = act } label: { Text(verbatim: act.name) }
        }
    }

    private func iconMark(_ icon: PenIcon, active: Bool = false) -> some View {
        PenMark(icon, side: 20, weight: 2.1)
            .foregroundStyle(active ? Color.accentColor : Color.ink)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }

    private func iconButton(_ icon: PenIcon, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { iconMark(icon) }
            .buttonStyle(.press)
            .accessibilityLabel(label)
    }
}

// MARK: - Dials popover

struct ArtifactDialsPanel: View {
    let design: PhoneDesign

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(design.dials) { dial in
                    ArtifactDialRow(dial: dial, design: design)
                }
            }
            .padding(16)
            .frame(minWidth: 240, alignment: .leading)
        }
        .frame(maxHeight: 380)
        .presentationCompactAdaptation(.popover)
    }
}

private struct ArtifactDialRow: View {
    let dial: ArtifactDesign.Dial
    let design: PhoneDesign

    var body: some View {
        switch dial.kind {
        case .color(let value, let options):
            VStack(alignment: .leading, spacing: 8) {
                label
                HStack(spacing: 10) {
                    ForEach(options.isEmpty ? [value] : options, id: \.self) { option in
                        Button { design.setDial(dial.id, color: option) } label: {
                            Circle().fill(cssColour(option)).frame(width: 28, height: 28)
                                .overlay { Circle().strokeBorder(Color.line, lineWidth: 1.5) }
                                .overlay { if option == value { Circle().strokeBorder(Color.ink, lineWidth: 2).padding(-3) } }
                                .frame(width: 44, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(option)
                        .accessibilityAddTraits(option == value ? [.isSelected] : [])
                    }
                }
            }
        case .range(let value, let low, let high, let step, let unit):
            ArtifactDialRange(dialID: dial.id, name: dial.name, value: value, low: low, high: high, step: step, unit: unit, design: design)
        case .toggle(let on):
            Toggle(isOn: Binding { on } set: { design.setDial(dial.id, on: $0) }) {
                Text(verbatim: dial.name).font(.footnote.weight(.semibold))
            }
            .tint(.accentColor)
        case .choice(let value, let options):
            VStack(alignment: .leading, spacing: 8) {
                label
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(options, id: \.self) { option in
                            Button { design.setDial(dial.id, choice: option) } label: {
                                Text(verbatim: option)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(option == value ? Color.card : Color.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(option == value ? Color.ink : Color.ink.opacity(0.07), in: Capsule())
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.press)
                            .accessibilityAddTraits(option == value ? [.isSelected] : [])
                        }
                    }
                }
            }
        }
    }

    private var label: some View {
        Text(verbatim: dial.name).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink)
    }
}

private struct ArtifactDialRange: View {
    let dialID: String
    let name: String
    let value: Double
    let low: Double
    let high: Double
    let step: Double
    let unit: String
    let design: PhoneDesign
    @State private var draft: Double
    @State private var isEditing = false

    init(dialID: String, name: String, value: Double, low: Double, high: Double, step: Double, unit: String, design: PhoneDesign) {
        (self.dialID, self.name, self.value, self.low, self.high, self.step, self.unit, self.design) = (dialID, name, value, low, high, step, unit, design)
        _draft = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: name).font(.footnote.weight(.semibold))
                Spacer()
                Text(verbatim: "\(shown(draft))\(unit)").font(.caption.monospacedDigit()).soft()
            }
            Slider(value: $draft, in: low...high, step: max(step, 0.0001)) { editing in
                isEditing = editing
                if !editing { design.setDial(dialID, number: draft) }
            }
            .tint(.accentColor)
        }
        .onChange(of: value) { _, now in
            if !isEditing, abs(draft - now) > 0.0001 { draft = now }
        }
    }

    private func shown(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(format: "%.1f", number)
    }
}

private func cssColour(_ value: String) -> Color {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if text.hasPrefix("#") {
        let digits = String(text.dropFirst())
        let padded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : digits
        if let number = UInt32(padded.prefix(6), radix: 16), padded.count >= 6 {
            return Color(.sRGB, red: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255, blue: Double(number & 255) / 255)
        }
    }
    if text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), let close = text.firstIndex(of: ")") {
        let parts = text[text.index(after: open)..<close].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count >= 3 { return Color(.sRGB, red: min(1, parts[0] / 255), green: min(1, parts[1] / 255), blue: min(1, parts[2] / 255)) }
    }
    let named: [String: Color] = ["white": .white, "black": .black, "red": .red, "green": .green, "blue": .blue,
                                  "gray": .gray, "grey": .gray, "orange": .orange, "yellow": .yellow, "purple": .purple, "pink": .pink, "brown": .brown]
    return named[text] ?? .gray
}

// MARK: - Duo 84 pt strip

/// The clean vertical stack in the Duo's 84 pt side strip: Close, Comment, Share and More.
struct ArtifactStrip: View {
    let link: PhoneLink
    let page: Page
    let edge: HorizontalEdge
    let bar: StripBar
    let size: CGSize
    let safe: EdgeInsets
    @State private var pendingAct: HoldAct?
    private let app = AppModel.shared

    private var target: (project: UUID, chat: UUID, artifact: UUID)? {
        if case .artifact(_, let project, let chat, let artifact) = page { return (project: project, chat: chat, artifact: artifact) }
        return nil
    }

    private var artifactActs: [HoldAct] {
        guard let target, let item = link.artifacts(of: target.project).first(where: { $0.id == target.artifact }) else { return [] }
        return app.acts(for: item, of: target.project, on: link, in: .top)
    }

    private var shares: [HoldAct] { app.shares[page] ?? [] }

    var body: some View {
        VStack(spacing: 11) {
            Button { app.goBack() } label: { mark(.close) }
                .buttonStyle(.press)
                .accessibilityLabel("Close Artifact")
                .onInk(corner: 23, fill: .card, shadow: 3)
            VStack(spacing: 0) {
                if app.artifactChrome.toggleComment == nil {
                    Button {} label: { stripMark(.comment).opacity(0.35) }
                        .buttonStyle(.press)
                        .disabled(true)
                        .accessibilityLabel("Comment")
                } else {
                    Button { app.artifactChrome.toggleComment?() } label: {
                        stripMark(.comment, color: app.artifactChrome.isCommentOn ? Color.accentColor : Color.ink)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel("Comment")
                    .accessibilityValue(app.artifactChrome.isCommentOn ? "On" : "Off")
                    .accessibilityAddTraits(app.artifactChrome.isCommentOn ? [.isSelected] : [])
                }
                if shares.isEmpty {
                    Button {} label: { mark(.share).opacity(0.35) }
                        .buttonStyle(.press)
                        .disabled(true)
                        .accessibilityLabel("Share")
                } else {
                    Menu { ForEach(shares) { way in Button { way.run() } label: { Text(verbatim: way.name) } } } label: { mark(.share) }
                        .accessibilityLabel("Share")
                }
                if artifactActs.isEmpty {
                    Button {} label: { mark(.more).opacity(0.35) }
                        .buttonStyle(.press)
                        .disabled(true)
                        .accessibilityLabel("More")
                } else {
                    Menu {
                        ForEach(artifactActs) { act in
                            if act.question == nil {
                                Button { runAct(act) } label: { Text(verbatim: act.name) }
                            } else {
                                Button(role: .destructive) { pendingAct = act } label: { Text(verbatim: act.name) }
                            }
                        }
                    } label: { mark(.more) }
                    .accessibilityLabel("More")
                }
            }
            .onInk(corner: 23, fill: .card, shadow: 3)
            Spacer(minLength: 0)
        }
        .frame(width: StripBar.width)
        .padding(.top, bar.top + 8)
        .padding(.bottom, bar.bottom)
        .padding(edge == .leading ? .leading : .trailing, bar.side)
        .frame(width: size.width + safe.leading + safe.trailing, height: size.height + safe.top + safe.bottom, alignment: edge == .leading ? .leading : .trailing)
        .offset(x: -safe.leading, y: -safe.top)
        .dynamicTypeSize(.large)
        .confirmationDialog(pendingAct?.question ?? "", isPresented: Binding { pendingAct != nil } set: { if !$0 { pendingAct = nil } }, titleVisibility: .visible) {
            Button(pendingAct?.name ?? "Delete", role: .destructive) { if let act = pendingAct { runAct(act) }; pendingAct = nil }
            Button("Cancel", role: .cancel) { pendingAct = nil }
        }
    }

    private func mark(_ icon: PenIcon) -> some View {
        stripMark(icon)
    }

    private func stripMark(_ icon: PenIcon, color: Color = .ink) -> some View {
        PenMark(icon, side: 21, weight: 2.1)
            .foregroundStyle(color)
            .frame(width: StripBar.width, height: 46)
            .contentShape(.rect)
    }
}

/// Runs a hold action, including async work such as Copy Image (`act.works`).
@MainActor private func runAct(_ act: HoldAct) {
    if let works = act.works {
        Task { _ = await works() }
    } else {
        act.run()
    }
}
