//
//  SystemServices+Sync.swift
//  Aere Browser
//
//  (Sync) Starts sync for this launch when this copy of Aere may use iCloud. Any other copy has no `SyncCenter`, and nothing
//  in it mentions sync.
//

import AppKit

extension SystemServices {
    static func syncWorkspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        guard let workspace = app.workspace, let store = app.store, SyncCenter.shared?.workspace !== workspace else { return }
        guard let transport = syncTransport(app.launchOptions, arguments) else {
            if SyncCenter.shared != nil { SyncCenter.setShared(nil) }
            return
        }
        let name = syncArgument("--sync-mac-name=", arguments)
        let center = SyncCenter(workspace: workspace, settings: .shared, store: store, transport: transport, macName: name ?? SyncCenter.thisMacName) { isOnlyWayBack in
            if case .success = await BackupCenter.shared.performBackup(keepFor: isOnlyWayBack ? BackupFiles.replacedKeepSeconds : nil) { true } else { false }
        }
        SyncCenter.setShared(center)
        Task { await center.open { SyncSetup.shared.show($0) } }
    }

    static func syncWillClose(_ app: AereAppController) {
        if SyncCenter.shared?.workspace === app.workspace { SyncCenter.setShared(nil) }
    }

    /// iCloud, or in a Dev build the pretend one of `--sync-practice-cloud=<folder>`. A test session never has the real one.
    private static func syncTransport(_ options: AereLaunchOptions, _ arguments: [String]) -> (any SyncTransport)? {
        if let folder = syncArgument("--sync-practice-cloud=", arguments) {
            let cloud = PracticeCloud(file: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("cloud.json"))
            return PracticeSyncTransport(cloud: cloud, interval: 1)
        }
        return !options.isUITesting && CloudKitSyncTransport.isAvailable ? CloudKitSyncTransport() : nil
    }

    /// The app people use ignores these, like every switch that points its data somewhere else (`AereLaunchOptions.parse`).
    private static func syncArgument(_ prefix: String, _ arguments: [String]) -> String? {
        guard AereBuildIdentity.current.isDev else { return nil }
        return arguments.last { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
