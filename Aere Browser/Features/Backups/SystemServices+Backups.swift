//
//  SystemServices+Backups.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) Local backup hooks and the three calls Settings ▸ General uses: `backUpNow()`,
//  `showRestoreBackups()` and `backupStatusText`. The logic lives in `BackupCenter` / `BackupFiles`.
//

import AppKit

extension SystemServices {
    /// Before the database opens: a restore the user chose is swapped in (current data moved aside, never deleted).
    static func backupsStoreWillOpen(storageRoot: URL, arguments: [String]) {
        BackupCenter.applyPendingRestore(storageRoot: storageRoot, arguments: arguments)
    }

    static func backupsWorkspaceDidOpen(_ app: AereAppController, arguments: [String]) {
        BackupCenter.shared.sessionDidOpen(app: app, arguments: arguments)
    }

    static func backupsWillClose(_ app: AereAppController) {
        BackupCenter.shared.sessionWillClose()
    }

    /// Settings ▸ General "Back Up Now".
    static func backUpNow() {
        Task { await BackupCenter.shared.performBackup() }
    }

    /// Settings ▸ General "Restore…": the list of backups in the front window.
    static func showRestoreBackups() {
        AereAppController.shared.showFromSettings { controller in
            Task { await BackupCenter.shared.presentRestoreCard(in: controller) }
        }
    }

    /// "Last backup: …" / "Backing up…" / "No backups yet".
    static var backupStatusText: String { BackupCenter.shared.statusText }
}
