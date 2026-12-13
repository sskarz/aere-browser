import Foundation
import Testing
import TearPBT
import TearPBTSwiftTesting
@testable import AereLogic

// Properties of SpaceColor's storage ("Aere Browser/Design/SpaceColor.swift", symlinked into AereLogic): the JSON a
// Space keeps in its record. Only the data side; the drawing code (SpaceBackdrop) isn't exercised.

struct RawColor: Sendable, CustomStringConvertible {
    var stops: [(Double, Double)]
    var harmony: SpaceColor.Harmony?
    var intensity: Double
    var grain: Double
    var mode: SpaceColor.Mode
    var description: String { "stops \(stops) harmony \(harmony.map(\.rawValue) ?? "nil") intensity \(intensity) grain \(grain) mode \(mode)" }

    /// Finite doubles of every size, with the edges that matter (0, 1, just below 1, negatives).
    static let unit = Gen.oneOf([
        Gen.float64(in: -3...3),
        Gen.float64(in: -1e12...1e12),
        Gen.constantFrom([0, 1, -1, 0.5, 1 - Double.ulpOfOne, -Double.ulpOfOne, Double.leastNonzeroMagnitude, -0.0, 1e-20, -1e-20]),
    ])

    static let gen = Gen.record { d in
        RawColor(
            stops: try d.draw(Gen.array(Gen.record { d in (try d.draw(unit), try d.draw(unit)) }, maxLength: 5)),
            harmony: try d.draw(Gen.oneOf([Gen.constantFrom([nil]), Gen.constantFrom(SpaceColor.Harmony.allCases).map { Optional($0) }])),
            intensity: try d.draw(unit),
            grain: try d.draw(unit),
            mode: try d.draw(Gen.constantFrom(SpaceColor.Mode.allCases))
        )
    }

    var color: SpaceColor {
        SpaceColor(stops: stops.map { SpaceColor.Stop(hue: $0.0, saturation: $0.1) }, harmony: harmony, intensity: intensity,
                   grain: grain, mode: mode)
    }

    /// The same values written straight into JSON, as a stored record (or a hand edit) could hold them.
    var json: String {
        var object: [String: Any] = ["stops": stops.map { ["hue": $0.0, "saturation": $0.1] }, "intensity": intensity,
                                     "grain": grain, "mode": mode.rawValue]
        if let harmony { object["harmony"] = harmony.rawValue }
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

func checkInvariants(_ c: SpaceColor, _ cx: PropertyContext) throws {
    try cx.assert((1...SpaceColor.maxStops).contains(c.stops.count), "\(c.stops.count) stops")
    for stop in c.stops {
        try cx.assert(stop.hue >= 0 && stop.hue < 1, "hue \(stop.hue) outside 0..<1")
        try cx.assert(stop.saturation >= 0 && stop.saturation <= 1, "saturation \(stop.saturation)")
    }
    try cx.assert(c.intensity >= 0 && c.intensity <= 1, "intensity \(c.intensity)")
    try cx.assert(c.grain >= 0 && c.grain <= 1, "grain \(c.grain)")
    if let harmony = c.harmony { try cx.assert(harmony.angles.count + 1 == c.stops.count, "harmony \(harmony) with \(c.stops.count) stops") }
}

/// What the app builds always saves, and loads back as the same colour.
@Test(.tearProperty(maxRuns: 5000))
func spaceColorJSONRoundTrips() throws {
    try checkProperty(RawColor.gen) { cx, raw in
        let color = raw.color
        try checkInvariants(color, cx)
        guard let text = color.encoded else { try cx.fail("encoded is nil for \(color)"); return }
        let back = SpaceColor.decode(text)
        try cx.assert(back == color, "decode(encoded) changed \(color) into \(String(describing: back)) via \(text)")
    }
}

/// Whatever numbers a stored record holds, decoding gives a colour inside the documented ranges. Records Aere
/// itself wrote (hues already in 0..<1) are stable: saving and loading again changes nothing.
@Test(.tearProperty(maxRuns: 5000))
func storedSpaceColorDecodesNormalized() throws {
    try checkProperty(RawColor.gen) { cx, raw in
        guard let color = SpaceColor.decode(raw.json) else { try cx.fail("valid JSON rejected: \(raw.json)"); return }
        try checkInvariants(color, cx)
        let written = raw.stops.allSatisfy { $0.0 >= 0 && $0.0 < 1 }
        cx.collect(written ? "hues in 0..<1" : "other hues")
        if written {
            try cx.assert(color.encoded.flatMap(SpaceColor.decode) == color, "second round trip changed \(color)")
        }
    }
}

/// KNOWN ISSUE (found by this property, not fixed in the app): `Stop(hue:)` folds a hue into 0..<1 with
/// `(h mod 1 + 1) mod 1`, which is not idempotent for hues in (-1, 0). The first pass leaves e.g. -0.5009741967045739
/// as 0.4990258032954261; a second pass rounds `h + 1` again and moves it one ulp (0.49902580329542606). So a
/// colour normalised once and saved can load back unequal (`!=`) to itself. `SpaceColor.init` happens to normalise
/// twice, so colours the app builds are stable; a Stop made directly (SpaceColorPicker.movePrimary adds `dh`, which
/// can be negative) and compared before `init` is the only exposure. Cosmetic: a 1e-16 hue difference.
/// When this starts passing, `withKnownIssue` reports it: drop the wrapper then.
@Test(.tearProperty(maxRuns: 2000))
func stopNormalisationIsIdempotent() throws {
    withKnownIssue("Stop(hue:) drifts by one ulp on a second pass for hues in (-1, 0)") {
        try checkProperty(RawColor.unit) { cx, hue in
            let once = SpaceColor.Stop(hue: hue, saturation: 0.5)
            let twice = SpaceColor.Stop(hue: once.hue, saturation: once.saturation)
            try cx.assert(once == twice, "hue \(hue) -> \(once.hue) -> \(twice.hue)")
        }
    }
}

@Test(.tearProperty(maxRuns: 3000))
func spaceColorDecodeOfJunkNeverCrashes() throws {
    let gen = Gen.oneOf([
        Gen.string(maxLength: 60, charset: .unicode),
        Gen.string(maxLength: 60, charset: .asciiPrintable).map { "{\"stops\":[\($0)" },
        Gen.record { d in String(try d.draw(RawColor.gen).json.dropLast(try d.draw(Gen.int(in: 0...3)))) },
    ])
    try checkProperty(gen) { cx, text in
        if let color = SpaceColor.decode(text) { try checkInvariants(color, cx) }
    }
}
