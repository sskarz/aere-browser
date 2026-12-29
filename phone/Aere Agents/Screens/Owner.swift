//
//  Owner.swift
//  Aere Agents
//
//  Is it the phone's owner? Face ID or Touch ID, or the passcode.
//

import Foundation
import LocalAuthentication

enum Owner {
    enum Answer { case yes, no, noPasscode }

    /// Asked before every visit to a terminal, unless the owner switched it off (`TerminalGuard`).
    static let terminalKey = "terminalsAskOwner"
    static var guardsTerminals: Bool { UserDefaults.standard.object(forKey: terminalKey) as? Bool ?? true }

    /// What this iPhone asks for.
    static var wayIn: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        default: "Passcode"
        }
    }

    static func confirm(_ reason: String) async -> Answer {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return problem?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .no
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .yes : .no
    }
}
