//
//  PhoneAlerts.swift
//  AereAlertKit
//
//  (iPhone, 2026-12-23) Opening an alert that came through iCloud (docs/features/iphone-app.md, "Alerts"). In a part of its own
//  with the keychain: the notification extension is made of this alone, without the line to a Mac or its keys.
//

import AereAgentKit
import Foundation

/// An alert that was opened, as it stands on the notification.
public struct PhoneAlert: Codable, Equatable, Sendable {
    public var alert: RemoteAlert
    /// The name of the key that opened it. It says which Mac it is from: only that one has the key.
    public var key: String
    /// What it was carried under, to take it off the screen when the Mac takes it back.
    public var id: String

    public init(_ alert: RemoteAlert, key: String, id: String) {
        self.alert = alert
        self.key = key
        self.id = id
    }

    /// Nil: not for this phone, or not in order.
    public init?(_ sealed: Data, to key: String, id: String, keys: any PhoneKeys) {
        guard case .success(let secret?) = keys.secret(key), let alert = RemoteAlertKey(secret: secret).open(sealed, id: id) else { return nil }
        self.init(alert, key: key, id: id)
    }

    private static let infoKey = "aereAlert"

    public init?(in info: [AnyHashable: Any]) {
        guard let data = info[Self.infoKey] as? Data, let read = RemoteWire.read(PhoneAlert.self, from: data) else { return nil }
        self = read
    }

    public func noted(in info: [AnyHashable: Any]) -> [AnyHashable: Any] {
        var info = info
        info[Self.infoKey] = RemoteWire.line(self)
        return info
    }
}

public enum PhoneAlertKeys {
    /// The keys alerts open with are kept apart, where the app and its extension can both read them.
    public static let service = "com.sanskarthapa.Aere-Agents.alerts"
    /// Team, then the group in both targets' entitlements.
    public static let accessGroup = "UK7W47N4TX.com.sanskarthapa.Aere-Agents.alerts"
}
