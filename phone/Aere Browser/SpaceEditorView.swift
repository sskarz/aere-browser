//
//  SpaceEditorView.swift
//  Aere Browser (iPhone & iPhone Duo)
//
//  (2026-12-31, a20 v3 Option A · Live Tinted Studio Card) Unified Space editor matching Mac:
//  - Backed strictly by an isolated `PhoneSpaceEditorDraft` so previews never trigger disk writes, sync uploads,
//    or WebKit profile rebuilds, and Cancel never overwrites concurrent synced edits from another device.
//  - Live tinted & grained hero preview card with clickable icon badge and inline italic serif Space name
//  - Aere's original Scribble colour picker (dot-grid pad with VoiceOver actions, Light/Auto/Dark, +/−/Harmony,
//    paged 9-swatch row, eyedropper + #RRGGBB hex box, 13-wave Intensity slider, 16-notch rotary Grain dial)
//  - 48 cohesive hand-drawn ink icons across 3 paged rows (< 1/3 >) + quiet optional Emoji input
//  - Profile pills with inline "+ New" profile creation (staged in draft until Save)
//  - Quiet Delete Space / Cancel / Save footer; Save & Return validate and commit all pending inputs together
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

// MARK: - Shared Grain Tile (deterministic noise matching Mac SpaceBackdrop)

@MainActor
enum PhoneGrainTile {
    static let image: UIImage = {
        let n = 128
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        var state: UInt32 = 0x9E3779B9
        for i in 0..<(n * n) {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            let v = UInt8(truncatingIfNeeded: 64 + Int(state % 128))
            let o = i * 4
            pixels[o] = v
            pixels[o + 1] = v
            pixels[o + 2] = v
            pixels[o + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let provider = CGDataProvider(data: Data(pixels) as CFData),
           let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                            space: colorSpace, bitmapInfo: bitmapInfo, provider: provider, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent) {
            return UIImage(cgImage: cg)
        }
        return UIImage()
    }()
}

struct SpaceGrainOverlay: View {
    let amount: Double
    var body: some View {
        if amount > 0.001 {
            Image(uiImage: PhoneGrainTile.image)
                .resizable(resizingMode: .tile)
                .blendMode(.overlay)
                .opacity(min(1, max(0, amount)) * 0.55)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Unified Space Editor (a20 v3 Option A)

struct SpaceEditorView: View {
    let most: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.phoneScheme) private var phoneScheme
    @Environment(\.accessibilityReduceMotion) private var isCalm

    @FocusState private var focusedField: Field?
    private enum Field: Hashable { case name, hex, emoji, newProfile }

    @State private var presetPage = 0
    @State private var iconPage = 0
    @State private var hexDraft = ""
    @State private var hexError: String?
    @State private var emojiDraft = ""
    @State private var initialEmojiDraft = ""
    @State private var iconError: String?
    @State private var nameError: String?
    @State private var isCreatingProfile = false
    @State private var newProfileDraft = ""
    @State private var profileError: String?
    @State private var isShowingSampler = false
    @State private var initializedForSpace: UUID?

    var body: some View {
        if let draft = model.spaceDraft, let space = model.sidebar.space(draft.spaceID) {
            let look = draft.previewLook
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        heroCard(draft: draft, look: look)
                        if let nameError {
                            Text(nameError)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.signal)
                                .accessibilityIdentifier("aere.spaceEditorError")
                        }
                        scribbleColorSection(draft: draft)
                        iconSection(draft: draft, look: look)
                        profileSection(draft: draft)
                    }
                    .padding(14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height + 54 } action: { stage.editHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)

                Divider().overlay(Color.line)
                footer(space: space, draft: draft)
            }
            .frame(maxHeight: max(0, most))
            .sheet(isPresented: $isShowingSampler) {
                PhoneColorSamplerSheet(
                    initialColor: currentSamplerColor(draft.colorSpec),
                    initialHex: Self.hexString(from: currentSamplerColor(draft.colorSpec))
                ) { picked in
                    if let hex = Self.hexString(from: picked), let updated = draft.colorSpec.applying(hex: hex) {
                        hexDraft = hex
                        hexError = nil
                        updateDraft { $0.setColorSpec(updated) }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .onAppear { syncInitialState(for: draft) }
            .onChange(of: draft.spaceID) { syncInitialState(for: draft) }
        }
    }

    private func updateDraft(_ body: (inout PhoneSpaceEditorDraft) -> Void) {
        guard var current = model.spaceDraft else { return }
        body(&current)
        model.spaceDraft = current
    }

    private func syncInitialState(for draft: PhoneSpaceEditorDraft) {
        guard initializedForSpace != draft.spaceID else { return }
        initializedForSpace = draft.spaceID
        presetPage = PhoneSpaceColorSpec.presetPage(matching: draft.colorSpec.stops.isEmpty ? nil : draft.colorSpec)
        hexDraft = draft.colorSpec.hexString
        hexError = nil
        nameError = nil
        switch draft.previewLook.icon {
        case .symbol(let name):
            iconPage = PhoneSpace.iconPage(containing: name)
            emojiDraft = ""
            initialEmojiDraft = ""
        case .emoji(let value):
            iconPage = 0
            emojiDraft = value
            initialEmojiDraft = value
        case nil:
            iconPage = 0
            emojiDraft = ""
            initialEmojiDraft = ""
        }
        iconError = nil
        isCreatingProfile = false
        newProfileDraft = ""
        profileError = nil
        if draft.isNew { focusedField = .name }
    }

    private func profileDisplayName(for id: UUID, in draft: PhoneSpaceEditorDraft) -> String {
        if let pending = draft.pendingProfiles.first(where: { $0.id == id }) { return pending.name }
        return model.sidebar.profile(id)?.name ?? "Personal"
    }

    // MARK: Unified Save & Validation (shared by Return and Save/Done)

    private func saveDraft() {
        guard var draft = model.spaceDraft else { return }

        // 1. Validate pending hex draft if typed or modified.
        let trimmedHex = hexDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHex.isEmpty && trimmedHex.uppercased() != draft.colorSpec.hexString.uppercased() {
            guard let applied = draft.colorSpec.applying(hex: trimmedHex) else {
                hexError = "Use #RRGGBB or #RGB"
                focusedField = .hex
                return
            }
            draft.setColorSpec(applied)
            hexDraft = applied.hexString
            hexError = nil
        } else {
            hexError = nil
        }

        // 2. Validate & apply pending emoji draft ONLY when the user actually changed it
        //    (so a name-only Save or a reverted emoji edit never overwrites a concurrent icon change
        //    and never persists an intermediate value).
        let trimmedEmoji = emojiDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedEmoji != initialEmojiDraft {
            if !trimmedEmoji.isEmpty {
                guard let cleaned = PhoneSpace.cleanIcon(trimmedEmoji) else {
                    iconError = "Single emoji only"
                    focusedField = .emoji
                    return
                }
                draft.setIcon(cleaned)
                iconError = nil
            } else {
                draft.setIcon(nil)
                iconError = nil
            }
        } else if !initialEmojiDraft.isEmpty && draft.iconEdited {
            draft.restoreInitialIcon()
            iconError = nil
        }

        // 3. Validate Space name if new or edited.
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isNew || draft.nameEdited {
            guard !trimmedName.isEmpty else {
                nameError = "Give it a name."
                focusedField = .name
                return
            }
            draft.name = trimmedName
            nameError = nil
        }

        model.spaceDraft = draft
        let result = model.finishSpace()
        if case .duplicateProfileName(let taken) = result {
            profileError = "“\(taken)” is already taken."
            isCreatingProfile = true
            newProfileDraft = taken
            focusedField = .newProfile
        }
    }

    // MARK: Hero Preview Card

    private func heroCard(draft: PhoneSpaceEditorDraft, look: PhoneLook) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let profileName = profileDisplayName(for: draft.profileID, in: draft)
        let spec = draft.colorSpec
        let modeText = spec.stops.isEmpty ? "Paper" : "\(spec.mode.displayName) · \(spec.stops.count == 1 ? "1 colour" : "\(spec.stops.count) colours")"
        let nameBinding = Binding<String> {
            model.spaceDraft?.name ?? ""
        } set: { next in
            nameError = nil
            updateDraft { $0.setName(next) }
        }
        return HStack(spacing: 11) {
            Button {
                focusedField = .emoji
            } label: {
                Group {
                    switch look.icon {
                    case .symbol(let name):
                        if let path = PhoneSpace.iconPath(name) {
                            PenDrawing(data: path, box: CGSize(width: 24, height: 24))
                                .stroke(Color.ink, style: .init(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                                .frame(width: 21, height: 21)
                        } else {
                            Image(systemName: name).font(.system(size: 17, weight: .bold))
                        }
                    case .emoji(let text):
                        Text(text).font(.system(size: 20))
                    case nil:
                        Circle().fill(Color.ink).frame(width: 10, height: 10)
                    }
                }
                .frame(width: 40, height: 40)
                .background(Color.white.opacity(look.isDark(phoneScheme == .dark) ? 0.14 : 0.34), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.6) }
            }
            .buttonStyle(.press)
            .accessibilityIdentifier("aere.spaceHeroIconButton")
            .accessibilityLabel("Space icon")

            VStack(alignment: .leading, spacing: 1) {
                TextField("Space name", text: nameBinding, prompt: Text("Space name").foregroundStyle(Color.ink.opacity(0.5)))
                    .font(.system(size: 20, weight: .bold, design: .serif).italic())
                    .foregroundStyle(Color.ink)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .name)
                    .onSubmit { saveDraft() }
                    .accessibilityIdentifier("aere.spaceNameInput")
                Text("\(profileName) · \(modeText)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.ink.opacity(0.76))
                    .lineLimit(1)
                    .accessibilityIdentifier("aere.spaceHeroMeta")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .modifier(SpaceInk(look: look))
        .background {
            SpacePaper(look: look).environment(\.colorScheme, phoneScheme)
                .clipShape(shape)
        }
        .overlay { shape.strokeBorder(Color.ink, lineWidth: 1.7) }
        .background { CheckerPaper().clipShape(shape).offset(x: 2.5, y: 2.5) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aere.spaceHeroPreview")
    }

    // MARK: Scribble Colour Picker

    private func scribbleColorSection(draft: PhoneSpaceEditorDraft) -> some View {
        let spec = draft.colorSpec
        return VStack(alignment: .leading, spacing: 10) {
            PhoneScribbleColorPad(spec: spec) { updated in
                applyDraftColor(updated)
            }

            // Paged 9-swatch visual preset row (< 9 discs >)
            HStack(spacing: 4) {
                Button {
                    presetPage = max(0, presetPage - 1)
                } label: {
                    PenDrawing(data: "M10.2 3.2L5.4 8L10.2 12.8", box: CGSize(width: 16, height: 16))
                        .stroke(presetPage == 0 ? Color.ink.opacity(0.28) : Color.ink, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 14, height: 14)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.press)
                .disabled(presetPage == 0)
                .accessibilityIdentifier("aere.spaceColorPagePrevious")
                .accessibilityLabel("Previous presets")

                let pageItems = PhoneSpaceColorSpec.presetPages[min(max(0, presetPage), PhoneSpaceColorSpec.presetPages.count - 1)]
                HStack(spacing: 0) {
                    ForEach(pageItems) { preset in
                        let isChosen = !spec.stops.isEmpty && spec == preset.spec
                        Button {
                            applyDraftColor(preset.spec)
                        } label: {
                            presetDisc(preset.discTones)
                                .frame(width: 24, height: 24)
                                .overlay { Circle().strokeBorder(Color.ink, lineWidth: 1.3) }
                                .overlay {
                                    if isChosen {
                                        Circle().stroke(Color.signal, lineWidth: 2.2).padding(-3)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(InkPress(scale: 0.88))
                        .accessibilityIdentifier("aere.spaceColorPreset.\(preset.id)")
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }

                Button {
                    presetPage = min(PhoneSpaceColorSpec.presetPages.count - 1, presetPage + 1)
                } label: {
                    PenDrawing(data: "M5.8 3.2L10.6 8L5.8 12.8", box: CGSize(width: 16, height: 16))
                        .stroke(presetPage >= PhoneSpaceColorSpec.presetPages.count - 1 ? Color.ink.opacity(0.28) : Color.ink, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 14, height: 14)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.press)
                .disabled(presetPage >= PhoneSpaceColorSpec.presetPages.count - 1)
                .accessibilityIdentifier("aere.spaceColorPageNext")
                .accessibilityLabel("Next presets")
            }

            // Eyedropper + Hex input row
            HStack(spacing: 8) {
                Button {
                    isShowingSampler = true
                } label: {
                    PenDrawing(data: "M19.5 4.5C18.7 3.7 17.4 3.7 16.6 4.5L13.5 7.6L12.1 6.2L10.7 7.6L12.1 9L5 16.1V19H7.9L15 11.9L16.4 13.3L17.8 11.9L16.4 10.5L19.5 7.4C20.3 6.6 20.3 5.3 19.5 4.5Z",
                               box: CGSize(width: 24, height: 24))
                        .stroke(Color.ink, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 16, height: 16)
                        .frame(width: 30, height: 30)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.3) }
                }
                .buttonStyle(.press)
                .accessibilityIdentifier("aere.spaceColorEyedropper")
                .accessibilityLabel("Pick a colour")

                TextField("#RRGGBB", text: $hexDraft)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.ink)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .hex)
                    .padding(.horizontal, 10)
                    .frame(width: 112, height: 30)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.4) }
                    .onSubmit {
                        let trimmed = hexDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { hexError = nil; return }
                        if let next = spec.applying(hex: trimmed) {
                            hexError = nil
                            hexDraft = next.hexString
                            applyDraftColor(next)
                        } else {
                            hexError = "Use #RRGGBB or #RGB"
                        }
                    }
                    .accessibilityIdentifier("aere.spaceColorHex")
                    .accessibilityLabel("Hex colour")

                if let hexError {
                    Text(hexError)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.signal)
                        .accessibilityIdentifier("aere.spaceColorHexError")
                }
                Spacer(minLength: 0)
            }

            // Boxed 13-wave Intensity slider + 16-notch rotary Grain dial
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Intensity")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.ink)
                    PhoneWaveSlider(value: Binding {
                        model.spaceDraft?.colorSpec.intensity ?? 0.55
                    } set: { next in
                        updateDraft {
                            var copy = $0.colorSpec
                            copy.intensity = next
                            $0.setColorSpec(copy)
                        }
                    })
                    .frame(height: 44)
                    .padding(.top, 10)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 4) {
                    Text("Grain")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.ink)
                    PhoneGrainDial(value: Binding {
                        model.spaceDraft?.colorSpec.grain ?? 0.25
                    } set: { next in
                        updateDraft {
                            var copy = $0.colorSpec
                            copy.grain = next
                            $0.setColorSpec(copy)
                        }
                    })
                    .frame(width: 72, height: 72)
                }
            }
        }
    }

    @ViewBuilder
    private func presetDisc(_ tones: [PhoneLook.Tone]) -> some View {
        let colors = tones.map(\.color)
        if colors.count > 1 {
            Circle().fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            Circle().fill(colors.first ?? Color.paper)
        }
    }

    private func applyDraftColor(_ next: PhoneSpaceColorSpec) {
        updateDraft { $0.setColorSpec(next) }
        if focusedField != .hex {
            hexDraft = next.hexString
            hexError = nil
        }
    }

    private func currentSamplerColor(_ spec: PhoneSpaceColorSpec) -> UIColor {
        guard let first = spec.stops.first else { return UIColor(Color.paper) }
        let tone = spec.dotTone(for: first, dark: false)
        return UIColor(red: tone.red, green: tone.green, blue: tone.blue, alpha: 1)
    }

    static func hexString(from color: UIColor) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        let ri = Int((max(0, min(1, r)) * 255).rounded())
        let gi = Int((max(0, min(1, g)) * 255).rounded())
        let bi = Int((max(0, min(1, b)) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    // MARK: 48 Cohesive Hand-Drawn Ink Icons across 3 Paged Rows (< 1/3 >)

    private func iconSection(draft: PhoneSpaceEditorDraft, look: PhoneLook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                sectionHeading("Icon")
                Spacer(minLength: 4)
                Button {
                    iconPage = max(0, iconPage - 1)
                } label: {
                    PenDrawing(data: "M10.2 3.2L5.4 8L10.2 12.8", box: CGSize(width: 16, height: 16))
                        .stroke(iconPage == 0 ? Color.ink.opacity(0.28) : Color.ink, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.press)
                .disabled(iconPage == 0)
                .accessibilityIdentifier("aere.spaceIconPagePrevious")
                .accessibilityLabel("Previous icons")

                Text("\(iconPage + 1)/\(PhoneSpace.iconPageCount)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.inkSoft)
                    .frame(minWidth: 26)
                    .accessibilityIdentifier("aere.spaceIconPageLabel")

                Button {
                    iconPage = min(PhoneSpace.iconPageCount - 1, iconPage + 1)
                } label: {
                    PenDrawing(data: "M5.8 3.2L10.6 8L5.8 12.8", box: CGSize(width: 16, height: 16))
                        .stroke(iconPage >= PhoneSpace.iconPageCount - 1 ? Color.ink.opacity(0.28) : Color.ink, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.press)
                .disabled(iconPage >= PhoneSpace.iconPageCount - 1)
                .accessibilityIdentifier("aere.spaceIconPageNext")
                .accessibilityLabel("Next icons")

                TextField("Emoji", text: $emojiDraft)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focusedField, equals: .emoji)
                    .frame(width: 56, height: 24)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.line, lineWidth: 1.2) }
                    .onSubmit { saveDraft() }
                    .onChange(of: emojiDraft) { _, next in
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed == initialEmojiDraft {
                            iconError = nil
                            if !initialEmojiDraft.isEmpty {
                                updateDraft { $0.restoreInitialIcon() }
                            } else if case .emoji = draft.previewLook.icon {
                                let openedWithEmoji = draft.initialIcon.map { !$0.hasPrefix("sf:") } ?? false
                                updateDraft { if openedWithEmoji { $0.setIcon(nil) } else { $0.restoreInitialIcon() } }
                            }
                            return
                        }
                        if trimmed.isEmpty {
                            iconError = nil
                            if case .emoji = draft.previewLook.icon {
                                updateDraft { $0.setIcon(nil) }
                            }
                        } else if let cleaned = PhoneSpace.cleanIcon(trimmed) {
                            iconError = nil
                            updateDraft { $0.setIcon(cleaned) }
                        } else {
                            iconError = "Single emoji only"
                        }
                    }
                    .accessibilityIdentifier("aere.spaceIconEmojiField")
                    .accessibilityLabel("Emoji icon")
            }

            if let iconError {
                Text(iconError)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.signal)
            }

            let items = PhoneSpace.iconPages[min(max(0, iconPage), PhoneSpace.iconPages.count - 1)]
            let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 8)
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(items, id: \.self) { token in
                    let isDot = token == PhoneSpace.iconDotToken
                    let isChosen: Bool = {
                        if isDot { return look.icon == nil && emojiDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        if case .symbol(let name) = look.icon {
                            return PhoneSpace.canonicalIconID(name) == token && emojiDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                        return false
                    }()
                    Button {
                        emojiDraft = ""
                        initialEmojiDraft = ""
                        iconError = nil
                        updateDraft { $0.setIcon(isDot ? nil : token) }
                    } label: {
                        Group {
                            if isDot {
                                Circle().fill(Color.ink).frame(width: 9, height: 9)
                            } else if let path = PhoneSpace.iconPath(token) {
                                PenDrawing(data: path, box: CGSize(width: 24, height: 24))
                                    .stroke(Color.ink, style: .init(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                                    .frame(width: 18, height: 18)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(isChosen ? Color.card : Color.paper.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(isChosen ? Color.ink : Color.clear, lineWidth: 1.5)
                        }
                    }
                    .buttonStyle(InkPress(scale: 0.9))
                    .accessibilityIdentifier(isDot ? "aere.spaceIconClear" : "aere.spaceIcon.sf.\(token)")
                    .accessibilityLabel(PhoneSpace.iconName(token))
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
    }

    // MARK: Profile Row with Inline "+ New" Creation (staged in draft until Save)

    private func profileSection(draft: PhoneSpaceEditorDraft) -> some View {
        let allProfiles: [(id: UUID, name: String)] =
            model.sidebar.keptProfiles.map { ($0.id, $0.name) } + draft.pendingProfiles.map { ($0.id, $0.name) }

        return VStack(alignment: .leading, spacing: 6) {
            sectionHeading("Profile")
            FlowLayout(spacing: 6) {
                ForEach(allProfiles, id: \.id) { profile in
                    let isChosen = profile.id == draft.profileID
                    Button {
                        updateDraft { $0.selectProfile(profile.id) }
                    } label: {
                        Text(profile.name)
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundStyle(isChosen ? Color.card : Color.inkSoft)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(isChosen ? Color.ink : Color.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isChosen ? Color.ink : Color.line, lineWidth: 1.4)
                            }
                    }
                    .buttonStyle(InkPress(scale: 0.94))
                    .accessibilityIdentifier("aere.spaceProfileOption.\(profile.name)")
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }

                Button {
                    withAnimation(Feel.quiet.moving(isCalm)) {
                        isCreatingProfile.toggle()
                        profileError = nil
                        if isCreatingProfile {
                            newProfileDraft = ""
                            focusedField = .newProfile
                        }
                    }
                } label: {
                    Text("+ New")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.ink, style: StrokeStyle(lineWidth: 1.4, dash: isCreatingProfile ? [] : [4, 3]))
                        }
                }
                .buttonStyle(InkPress(scale: 0.94))
                .accessibilityIdentifier("aere.spaceProfileNewButton")
                .accessibilityValue(isCreatingProfile ? "expanded" : "")
            }

            if isCreatingProfile {
                HStack(spacing: 6) {
                    TextField("New profile name…", text: $newProfileDraft)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.ink)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .newProfile)
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .onSubmit { addInlineProfile(draft: draft) }
                        .accessibilityIdentifier("aere.spaceProfileNewNameInput")
                    Button("Add") {
                        addInlineProfile(draft: draft)
                    }
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.card)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Color.ink, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityIdentifier("aere.spaceProfileNewAddButton")

                    Button {
                        withAnimation(Feel.quiet.moving(isCalm)) {
                            isCreatingProfile = false
                            profileError = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.inkSoft)
                            .frame(width: 26, height: 28)
                    }
                    .accessibilityIdentifier("aere.spaceProfileNewCancelButton")
                    .accessibilityLabel("Cancel new profile")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.ink, lineWidth: 1.5) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("aere.spaceProfileCreateBar")
                .transition(.opacity)
            }

            if let profileError {
                Text(profileError)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.signal)
            }
        }
    }

    private func addInlineProfile(draft: PhoneSpaceEditorDraft) {
        let trimmed = newProfileDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            profileError = "Give it a name."
            return
        }
        var copy = draft
        let existingNames = model.sidebar.keptProfiles.map(\.name)
        if copy.stageNewProfile(named: trimmed, existingNames: existingNames) != nil {
            model.spaceDraft = copy
            withAnimation(Feel.quiet.moving(isCalm)) {
                isCreatingProfile = false
                newProfileDraft = ""
                profileError = nil
            }
        } else {
            profileError = "“\(trimmed)” is already taken."
        }
    }

    // MARK: Footer

    private func footer(space: PhoneSpace, draft: PhoneSpaceEditorDraft) -> some View {
        HStack(spacing: 8) {
            if !draft.isNew && model.sidebar.keptSpaces.count > 1 {
                Button("Delete Space") {
                    model.deletingSpace = space
                }
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(Color.signal)
                .padding(.horizontal, 8)
                .frame(height: 34)
                .accessibilityIdentifier("aere.spaceDeleteButton")
            }
            Spacer(minLength: 4)
            Button("Cancel") {
                model.cancelSpaceEdit()
            }
            .font(.system(size: 12.5, weight: .bold, design: .rounded))
            .foregroundStyle(Color.inkSoft)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.line, lineWidth: 1.4) }
            .accessibilityIdentifier("aere.spaceCancelButton")

            Button(draft.isNew ? "Save" : "Done") {
                saveDraft()
            }
            .font(.system(size: 12.5, weight: .bold, design: .rounded))
            .foregroundStyle(Color.card)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityIdentifier("aere.spaceSaveButton")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.paper.opacity(0.6))
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .tracking(0.55)
            .foregroundStyle(Color.inkSoft)
    }
}
