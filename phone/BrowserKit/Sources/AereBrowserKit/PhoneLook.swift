//
//  PhoneLook.swift
//  AereBrowserKit
//
//  (iPhone browser) A Space's color and icon in plain numbers, worked out as on the Mac (`SpaceColor`), for SwiftUI to draw.
//

import Foundation

/// Public SwiftUI-friendly mirror of `SpaceColor` so the iPhone/Duo app can render and edit Aere's original
/// Scribble colour picker without exposing internal Mac model types.
public nonisolated struct PhoneSpaceColorSpec: Equatable, Sendable {
    public nonisolated enum Mode: String, CaseIterable, Sendable {
        case light, auto, dark
        public var displayName: String {
            switch self {
            case .light: "Light"
            case .auto: "Auto"
            case .dark: "Dark"
            }
        }
        var raw: SpaceColor.Mode { SpaceColor.Mode(rawValue: rawValue) ?? .auto }
        init(_ mode: SpaceColor.Mode) { self = Mode(rawValue: mode.rawValue) ?? .auto }
    }

    public nonisolated enum Harmony: String, CaseIterable, Sendable {
        case complementary, singleAnalogous, splitComplementary, analogous, triadic
        var raw: SpaceColor.Harmony { SpaceColor.Harmony(rawValue: rawValue) ?? .complementary }
        init(_ harmony: SpaceColor.Harmony) { self = Harmony(rawValue: harmony.rawValue) ?? .complementary }
    }

    public nonisolated struct Stop: Equatable, Sendable {
        public var hue: Double
        public var saturation: Double
        public init(hue: Double, saturation: Double) {
            let s = SpaceColor.Stop(hue: hue, saturation: saturation)
            self.hue = s.hue
            self.saturation = s.saturation
        }
        var raw: SpaceColor.Stop { SpaceColor.Stop(hue: hue, saturation: saturation) }
        init(_ stop: SpaceColor.Stop) { (hue, saturation) = (stop.hue, stop.saturation) }
    }

    public nonisolated struct Preset: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let spec: PhoneSpaceColorSpec
        public let discTones: [PhoneLook.Tone]
    }

    public var stops: [Stop]
    public var harmony: Harmony?
    public var intensity: Double
    public var grain: Double
    public var mode: Mode

    public init(stops: [Stop] = [], harmony: Harmony? = nil, intensity: Double = 0.55, grain: Double = 0.25, mode: Mode = .auto) {
        self.stops = Array(stops.prefix(SpaceColor.maxStops))
        self.harmony = harmony
        self.intensity = intensity.isFinite ? min(max(intensity, 0), 1) : 0.55
        self.grain = grain.isFinite ? min(max(grain, 0), 1) : 0.25
        self.mode = mode
        if let raw = rawColor {
            self.stops = raw.stops.map(Stop.init)
            self.harmony = raw.harmony.map(Harmony.init)
        }
    }

    init(_ color: SpaceColor) {
        let norm = color.normalized
        stops = norm.stops.map(Stop.init)
        harmony = norm.harmony.map(Harmony.init)
        intensity = norm.intensity
        grain = norm.grain
        mode = Mode(norm.mode)
    }

    var rawColor: SpaceColor? {
        guard !stops.isEmpty else { return nil }
        return SpaceColor(stops: stops.map(\.raw), harmony: harmony?.raw, intensity: intensity, grain: grain, mode: mode.raw)
    }

    public var hexString: String {
        guard let first = stops.first else { return "" }
        return SpaceColor.dotColor(first.raw, dark: false).hexString
    }

    public var summary: String {
        rawColor?.summary ?? "empty"
    }

    public func isDark(systemDark: Bool) -> Bool {
        rawColor?.isDark(systemDark: systemDark) ?? systemDark
    }

    public func resolvedTones(dark: Bool) -> [PhoneLook.Tone] {
        guard let raw = rawColor else { return [PhoneLook.Tone(dark ? SpaceColor.darkPaper : SpaceColor.lightPaper)] }
        return raw.tints(dark: dark).map(PhoneLook.Tone.init)
    }

    public func dotTone(for stop: Stop, dark: Bool) -> PhoneLook.Tone {
        PhoneLook.Tone(SpaceColor.dotColor(stop.raw, dark: dark))
    }

    public func movingPrimary(to stop: Stop) -> PhoneSpaceColorSpec {
        var copy = self
        if copy.stops.isEmpty {
            copy.stops = [stop]
        } else if copy.harmony == nil, copy.stops.count > 1 {
            let dh = stop.hue - copy.stops[0].hue
            let ds = stop.saturation - copy.stops[0].saturation
            copy.stops = copy.stops.enumerated().map { i, s in
                i == 0 ? stop : Stop(hue: s.hue + dh, saturation: s.saturation + ds)
            }
        } else {
            copy.stops[0] = stop
        }
        return PhoneSpaceColorSpec(stops: copy.stops, harmony: copy.harmony, intensity: copy.intensity, grain: copy.grain, mode: copy.mode)
    }

    public func promotingStop(at index: Int) -> PhoneSpaceColorSpec {
        guard stops.indices.contains(index), index > 0 else { return self }
        var copy = self
        copy.stops.swapAt(0, index)
        return PhoneSpaceColorSpec(stops: copy.stops, harmony: copy.harmony, intensity: copy.intensity, grain: copy.grain, mode: copy.mode)
    }

    public func addingStop() -> PhoneSpaceColorSpec {
        guard (1..<SpaceColor.maxStops).contains(stops.count) else { return self }
        let next = stops.count + 1
        let nextHarmony: SpaceColor.Harmony? = (harmony == .singleAnalogous && next == 3)
            ? .analogous : SpaceColor.Harmony.options(forCount: next).first
        var nextStops = stops
        nextStops.append(stops[0])
        return PhoneSpaceColorSpec(stops: nextStops, harmony: nextHarmony.map(Harmony.init),
                                   intensity: intensity, grain: grain, mode: mode)
    }

    public func removingStop() -> PhoneSpaceColorSpec {
        guard !stops.isEmpty else { return self }
        var nextStops = stops
        nextStops.removeLast()
        let nextHarmony: SpaceColor.Harmony? = nextStops.count == 2
            ? (harmony == .analogous ? .singleAnalogous : SpaceColor.Harmony.options(forCount: 2).first)
            : nil
        return PhoneSpaceColorSpec(stops: nextStops, harmony: nextHarmony.map(Harmony.init),
                                   intensity: intensity, grain: grain, mode: mode)
    }

    public func cyclingHarmony() -> PhoneSpaceColorSpec {
        let options = SpaceColor.Harmony.options(forCount: stops.count)
        guard !options.isEmpty else { return self }
        let current = harmony.flatMap { options.firstIndex(of: $0.raw) } ?? -1
        let next = options[(current + 1) % options.count]
        return PhoneSpaceColorSpec(stops: stops, harmony: Harmony(next), intensity: intensity, grain: grain, mode: mode)
    }

    public func applying(hex text: String) -> PhoneSpaceColorSpec? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 3 || digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        let hsb = SpaceRGB(hex: value).hsb
        let stop = Stop(hue: hsb.h, saturation: hsb.s)
        var nextStops = stops
        if nextStops.isEmpty { nextStops = [stop] } else { nextStops[0] = stop }
        return PhoneSpaceColorSpec(stops: nextStops, harmony: harmony, intensity: intensity, grain: grain, mode: mode)
    }

    public static let presetPages: [[Preset]] = SpaceColor.presetPages.map { page in
        page.map { preset in
            let spec = PhoneSpaceColorSpec(preset.color)
            let dark = preset.color.isDark(systemDark: false)
            let discs = zip(preset.color.tints(dark: dark), preset.color.stops).map { tint, stop in
                PhoneLook.Tone(tint.mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.35))
            }
            return Preset(id: preset.key, name: preset.name, spec: spec, discTones: discs)
        }
    }

    public static func presetPage(matching spec: PhoneSpaceColorSpec?) -> Int {
        guard let spec else { return 0 }
        return presetPages.firstIndex { $0.contains { $0.spec == spec } } ?? 0
    }
}

public nonisolated struct PhoneLook: Equatable, Sendable {
    public nonisolated struct Tone: Hashable, Sendable {
        public let red: Double, green: Double, blue: Double
        init(_ rgb: SpaceRGB) { (red, green, blue) = (rgb.r, rgb.g, rgb.b) }
    }

    public nonisolated enum Icon: Equatable, Sendable { case symbol(String), emoji(String) }

    private let theme: SpaceTheme
    private let color: SpaceColor?
    public let icon: Icon?
    /// Dark, whatever the phone is.
    private let isPrivate: Bool

    /// The custom Scribble colour spec (nil when using plain paper or private chrome).
    public var colorSpec: PhoneSpaceColorSpec? { isPrivate ? nil : color.map(PhoneSpaceColorSpec.init) }
    /// Film grain amount (0…1) for the Space surface.
    public var grain: Double { isPrivate ? 0 : (color?.grain ?? 0) }
    /// Appearance override mode (`.light`, `.auto`, `.dark`).
    public var appearanceMode: PhoneSpaceColorSpec.Mode { color.map { PhoneSpaceColorSpec.Mode($0.mode) } ?? .auto }

    init(theme: String, color: String?, icon: String?) {
        isPrivate = theme == PhoneSpace.privateTheme
        self.theme = SpaceTheme(rawValue: theme) ?? .paper
        self.color = SpaceColor.decode(color)
        self.icon = isPrivate ? .symbol("theatermasks.fill") : SpaceIcon.clean(icon).map { value in SpaceIcon.symbolName(of: value).map(Icon.symbol) ?? .emoji(value) }
    }

    /// Canonical hand-drawn ink SVG path for this Space's icon, if it is a Space ink symbol (nil for private mask / emoji / dot).
    public var inkPath: String? {
        guard case .symbol(let name) = icon else { return nil }
        return SpaceIcon.inkPath(for: name)
    }

    /// Vivid colour of a harmony pad dot.
    public static func dotTone(for stop: PhoneSpaceColorSpec.Stop, dark: Bool) -> Tone {
        Tone(SpaceColor.dotColor(stop.raw, dark: dark))
    }

    /// Whether this Space is dark, given what the phone is.
    public func isDark(_ systemDark: Bool) -> Bool { isPrivate || color?.isDark(systemDark: systemDark) ?? systemDark }

    /// Nobody gave it a color: it is the phone's own paper.
    public var isPlain: Bool { color == nil && !isPrivate }

    /// Behind everything: one tone, or two or three from the top to the bottom. Ink stays readable on each.
    public func page(dark: Bool) -> [Tone] {
        if isPrivate { return Self.privateTones }
        if let color { return color.tints(dark: dark).map(Tone.init) }
        return [Tone(dark ? SpaceColor.darkPaper : SpaceColor.lightPaper)]
    }

    private static let privateTones = [SpaceRGB(hex: 0x34322F), SpaceRGB(hex: 0x242321)].map(Tone.init)

    /// Its dot in the row of Spaces.
    public func dot(dark: Bool) -> Tone {
        if isPrivate { return Self.privateTones[0] }
        guard let color, let stop = color.stops.first else { return Tone(SpaceRGB(hex: dark ? theme.faceHex.dark : theme.faceHex.light)) }
        return Tone(color.tint(stop, dark: dark).mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.35))
    }
}

extension PhoneSpace {
    public nonisolated var look: PhoneLook { PhoneLook(theme: theme, color: color, icon: icon) }
}
