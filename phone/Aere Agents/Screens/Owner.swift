//
//  Owner.swift
//  Aere Agents
//
//  Is it the phone's owner? Face ID or Touch ID, or the passcode. Before something is allowed that is asked unless the person turned it off.
//

import Foundation
import LocalAuthentication
import SwiftUI

enum Owner {
    enum Answer { case yes, no, noPasscode }

    static let key = "asksOwner"
    /// Before something is allowed. (A sign-in always asks.)
    static var isAsked: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// Before every visit to a Mac's screen or a terminal.
    static let macsKey = "macsAskOwner"
    static var guardsMacs: Bool { UserDefaults.standard.object(forKey: macsKey) as? Bool ?? true }

    static func confirm(_ reason: String) async -> Answer {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return problem?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .no
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .yes : .no
    }

    /// What this phone asks for.
    static var way: String {
        let context = LAContext()
        // (Which one it is it says only once it was asked whether it can.)
        let can = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID where can: "Face ID"
        case .touchID where can: "Touch ID"
        default: "the passcode"
        }
    }
}

/// Whether it is asked before something is allowed, or a Mac's screen or terminal opens. Whoever turns that off has to be the owner.
struct OwnerSwitch: View {
    @AppStorage private var isOn: Bool
    /// Screens and terminals.
    private let isForMacs: Bool
    @State private var isAsking = false
    @State private var lacksPasscode = false
    @State private var way = Owner.way
    @Environment(\.scenePhase) private var phase

    init(isForMacs: Bool = false) {
        self.isForMacs = isForMacs
        _isOn = AppStorage(wrappedValue: true, isForMacs ? Owner.macsKey : Owner.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isForMacs ? "Ask for \(way) to open a screen or terminal" : "Ask for \(way) to allow", isOn: Binding { isOn } set: { set($0) }).disabled(isAsking)
            if lacksPasscode { Text("This iPhone has no passcode. Set one in Settings first.").font(.subheadline) }
        }
        // Also after a look at iOS's Settings.
        .onChange(of: phase) { if phase == .active { (way, lacksPasscode) = (Owner.way, false) } }
    }

    private func set(_ on: Bool) {
        guard !on else { return isOn = true }
        isAsking = true
        Task {
            switch await Owner.confirm(isForMacs ? "Open screens and terminals without asking for \(way)" : "Allow without asking for \(way)") {
            case .yes: isOn = false
            case .no: break
            // (Anyone who holds it could turn it off.)
            case .noPasscode: lacksPasscode = true
            }
            isAsking = false
        }
    }
}
