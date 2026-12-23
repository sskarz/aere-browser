//
//  PhoneAlerts.swift
//  AereAlertKit
//
//  (iPhone, 2026-12-23) Opening an alert that came through iCloud (docs/features/iphone-app.md, "Alerts"). In a part of its own
//  with the keychain: the notification extension is made of this alone, without the line to a Mac or its keys.
//

import AereAgentKit
import Foundation

public enum PhoneAlerts {
    /// The keys alerts open with are kept apart, where the app and its extension can both read them.
    public static let service = "com.sanskarthapa.Aere-Agents.alerts"
    /// Team, then the group in both targets' entitlements.
    public static let accessGroup = "UK7W47N4TX.com.sanskarthapa.Aere-Agents.alerts"

    /// Nil: not for this phone, not in order, or not from the Mac whose key it is.
    public static func open(_ data: Data, id: String, keys: any PhoneKeys) -> RemoteAlert? {
        guard let sealed = RemoteSealedAlert(data) else { return nil }
        for (name, copy) in sealed.copies {
            guard case .success(let secret?) = keys.secret(name) else { continue }
            if let alert = RemoteAlertKey(secret: secret).open(copy, id: id) { return alert }
        }
        return nil
    }

    // MARK: On the notification

    static let key = "aereAlert", idKey = "aereAlertID"
    /// `id`: what it was carried under, to take it off the screen when the Mac takes it back.
    public static func note(_ alert: RemoteAlert, id: String, in info: [AnyHashable: Any]) -> [AnyHashable: Any] {
        var info = info
        info[key] = RemoteWire.line(alert)
        info[idKey] = id
        return info
    }
    public static func id(in info: [AnyHashable: Any]) -> String? { info[idKey] as? String }
    public static func alert(in info: [AnyHashable: Any]) -> RemoteAlert? {
        (info[key] as? Data).flatMap { RemoteWire.read(RemoteAlert.self, from: $0) }
    }
}
