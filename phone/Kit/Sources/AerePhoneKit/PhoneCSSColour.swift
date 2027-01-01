//
//  PhoneCSSColour.swift
//  AerePhoneKit
//
//  (iPhone, 2027-01-01) A colour from a design's dial, parsed defensively: malformed text is ignored, never trapped.
//

import Foundation

/// Parsed hex (`#rgb`, `#rrggbb`, optional alpha digits) and `rgb(...)`/`rgba(...)` values.
public nonisolated struct PhoneCSSColour: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    public init?(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("#") {
            let digits = String(text.dropFirst())
            let padded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : digits
            guard padded.count >= 6, let number = UInt32(padded.prefix(6), radix: 16) else { return nil }
            self.init(red: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255, blue: Double(number & 255) / 255)
        } else {
            guard text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), let close = text.firstIndex(of: ")"), open < close else { return nil }
            let inside = text[text.index(after: open)..<close]
            let parts = inside.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.filter(\.isFinite)
            guard parts.count >= 3 else { return nil }
            self.init(red: min(1, max(0, parts[0] / 255)), green: min(1, max(0, parts[1] / 255)), blue: min(1, max(0, parts[2] / 255)))
        }
    }
}
