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

    public enum Found: Equatable, Sendable {
        case opened(PhoneAlert)
        /// iCloud rings every iPhone of the person, and this one is for others of them, or from a Mac that was taken off this one.
        case forAnother
        /// It may be for this one: the keychain can't be read yet, or it isn't in order.
        case unreadable
    }

    /// What a record that came under the name `id` holds for this phone.
    public static func find(in record: Data, id: String, keys: any PhoneKeys) -> Found {
        guard let post = RemoteWire.read(RemoteAlertPost.self, from: record) else { return .unreadable }
        var found = Found.forAnother
        for (key, sealed) in post.sealed {
            switch keys.secret(key) {
            case .success(nil): continue
            case .success(let secret?):
                if let alert = RemoteAlertKey(secret: secret).open(sealed, id: id) { return .opened(PhoneAlert(alert, key: key, id: id)) }
                found = .unreadable
            case .failure: found = .unreadable
            }
        }
        return found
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
