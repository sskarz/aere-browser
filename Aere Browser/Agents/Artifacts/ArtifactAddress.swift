//
//  ArtifactAddress.swift
//  Aere Browser
//
//  (Agent experience PR C) `aere://artifact/<project-or-chats>/<id>`, the address of an artifact's own tab. The tab keeps
//  the ids; a typed address may also use the names its toolbar shows (`aere://artifact/aere-site/a4`). Nothing with the
//  `aere` scheme is ever handed to WebKit: the engine makes an `ArtifactTab` for it.
//

import Foundation

nonisolated struct ArtifactAddress: Equatable, Sendable {
    enum Place: Equatable, Sendable {
        case chats
        case project(UUID)
        /// A project's name as an address spells it ("aere-site").
        case named(String)
        /// An artifact on another Mac (`aere://artifact/remote/<machine>/<project>/<id>`).
        case remote(machine: UUID, project: UUID)
    }

    enum Item: Equatable, Sendable {
        case id(UUID)
        /// "a4"
        case number(Int)
    }

    var place: Place
    var item: Item

    static let scheme = "aere"

    /// Any address of Aere's own scheme, well-formed or not.
    static func isAere(_ url: URL?) -> Bool { url?.scheme?.lowercased() == scheme }

    init?(_ url: URL?) {
        guard let url, Self.isAere(url), url.host()?.lowercased() == "artifact", url.user == nil, url.port == nil else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }.map { $0.lowercased() }
        if parts.count == 4, parts[0] == "remote",
           let machine = UUID(uuidString: parts[1]),
           let project = UUID(uuidString: parts[2]),
           let artifact = UUID(uuidString: parts[3]) {
            place = .remote(machine: machine, project: project)
            item = .id(artifact)
            return
        }
        guard parts.count == 2 else { return nil }
        if parts[0] == "chats" {
            place = .chats
        } else if let id = UUID(uuidString: parts[0]) {
            place = .project(id)
        } else {
            place = .named(parts[0])
        }
        if let id = UUID(uuidString: parts[1]) {
            item = .id(id)
        } else if parts[1].hasPrefix("a"), let number = Int(parts[1].dropFirst()), number > 0 {
            item = .number(number)
        } else {
            return nil
        }
    }

    /// "Aere Site" → "aere-site".
    static func slug(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
    }
}

@MainActor
extension ArtifactAddress {
    /// The artifact the address names. One named by its id may be another profile's: the caller checks.
    func resolve(profileID: UUID) -> AereArtifact? {
        if case .remote = place { return nil }
        switch item {
        case .id(let id):
            return AereArtifacts.artifact(id)
        case .number(let number):
            let projectID: UUID?
            switch place {
            case .chats: projectID = nil
            case .project(let id): projectID = id
            case .named(let slug):
                let projects = AereProjects.list(profileID: profileID) + AereProjects.list(profileID: profileID, archived: true)
                guard let project = projects.first(where: { Self.slug($0.name) == slug }) else { return nil }
                projectID = project.id
            case .remote:
                return nil
            }
            return AereArtifacts.artifact(named: "a\(number)", projectID: projectID, profileID: profileID)
        }
    }

    /// `aere://artifact/remote/<machine>/<project>/<id>` for an artifact on another Mac.
    static func remoteURL(machine: UUID, project: UUID, artifact: UUID) -> URL {
        URL(string: "\(scheme)://artifact/remote/\(machine.uuidString.lowercased())/\(project.uuidString.lowercased())/\(artifact.uuidString.lowercased())")!
    }

    /// "aere-site/a4", as the tab's toolbar shows it.
    static func shortPath(_ artifact: AereArtifact) -> String {
        let slug = AereProjects.project(artifact.projectID).map { slug($0.name) } ?? ""
        let place = artifact.projectID == nil ? "chats" : (slug.isEmpty ? "project" : slug)
        return "\(place)/\(artifact.handle)"
    }
}
