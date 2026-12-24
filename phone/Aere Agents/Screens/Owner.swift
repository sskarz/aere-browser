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

    static func confirm(_ reason: String) async -> Answer {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return problem?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .no
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .yes : .no
    }
}
