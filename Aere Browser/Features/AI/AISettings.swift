//
//  AISettings.swift
//  Aere Browser
//
//  (M16a) The AI preferences in `AereSettings` (the launch's defaults suite; isolated under tests):
//    `aere.ai.enabled`                master switch, OFF by default
//    `aere.ai.feature.<feature id>`   one per `AIFeature`; absent = the feature's default (user-started on,
//                                     automatic off). Kept while the master switch is off.
//

import Foundation

extension AereSettings {
    static let aiEnabledKey = "aere.ai.enabled"

    /// "Use on-device AI".
    var aiEnabled: Bool { defaults.bool(forKey: Self.aiEnabledKey) }

    func setAIEnabled(_ on: Bool) {
        guard on != aiEnabled else { return }
        defaults.set(on, forKey: Self.aiEnabledKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The feature's own switch, whatever the master switch says.
    func aiFeatureSwitch(_ feature: AIFeature) -> Bool {
        defaults.object(forKey: feature.defaultsKey) as? Bool ?? feature.defaultOn
    }

    func setAIFeature(_ feature: AIFeature, _ on: Bool) {
        guard on != aiFeatureSwitch(feature) else { return }
        defaults.set(on, forKey: feature.defaultsKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// AI is on AND this feature's switch is on.
    func aiFeatureEnabled(_ feature: AIFeature) -> Bool { aiEnabled && aiFeatureSwitch(feature) }
}
