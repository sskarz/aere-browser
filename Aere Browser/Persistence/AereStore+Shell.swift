//
//  AereStore+Shell.swift
//  Aere Browser
//
//  (2026-12-10) Store methods of the shell area that SpaceRecord does not carry: a Space's icon (schema v21
//  `spaces.icon`). The column lives on the Space's row, so deleting a Space drops its icon and moving it to another
//  profile keeps it.
//

import Foundation

extension AereStore {
    /// Saves a Space's icon (nil = the coloured dot). The value must already be cleaned (`SpaceIcon.clean`).
    func setSpaceIcon(spaceID: UUID, icon: String?) {
        write("setSpaceIcon") { db in
            try db.run("UPDATE spaces SET icon = ? WHERE id = ?", [.optionalText(icon), .uuid(spaceID)])
        }
    }

    /// Every stored Space icon (rows without one are left out).
    func spaceIcons() async -> [UUID: String] {
        await read([:]) { db in
            var result: [UUID: String] = [:]
            try db.query("SELECT id, icon FROM spaces WHERE icon IS NOT NULL") { row in
                if let id = row.uuid(0), let icon = row.string(1) { result[id] = icon }
            }
            return result
        }
    }

    /// (Project Spaces, step 2, schema v30) Saves a Space's project folder (nil = an ordinary Space again).
    func setSpaceProjectFolder(spaceID: UUID, path: String?) {
        write("setSpaceProjectFolder") { db in
            try db.run("UPDATE spaces SET project_folder = ? WHERE id = ?", [.optionalText(path), .uuid(spaceID)])
        }
    }

    /// Every stored project folder (Spaces without one are left out).
    func spaceProjectFolders() async -> [UUID: String] {
        await read([:]) { db in
            var result: [UUID: String] = [:]
            try db.query("SELECT id, project_folder FROM spaces WHERE project_folder IS NOT NULL") { row in
                if let id = row.uuid(0), let path = row.string(1) { result[id] = path }
            }
            return result
        }
    }
}
