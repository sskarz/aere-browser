//
//  PhoneAppearance.swift
//  AerePhoneKit
//
//  Appearance preference for Aere Agents on iPhone (System, Light, Dark).
//

import Foundation

public enum PhoneAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public static let storageKey = "appearance"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Loads the saved appearance preference, defaulting to `.system` when absent or unrecognized.
    public static func load(from defaults: UserDefaults = .standard) -> PhoneAppearance {
        guard let raw = defaults.string(forKey: storageKey),
              let parsed = PhoneAppearance(rawValue: raw) else {
            return .system
        }
        return parsed
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}
