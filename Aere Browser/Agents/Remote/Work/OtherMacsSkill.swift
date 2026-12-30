//
//  OtherMacsSkill.swift
//  Aere Browser
//
//  (Agents on other machines, 2026-12-30) What `AgentMachineWork.line` says, for the one agent that shows its model neither a server's
//  instructions nor its tools, only what skills there are: Antigravity. Without it one looked for the other Mac on the network and in the
//  person's own `ssh` files. It is there while a Mac lets agents in, as `~/.aere/ssh` is, and gone with the last one. The names aren't in it:
//  they change, and `~/.aere/ssh` says them.
//

import AereAgentKit
import Foundation

nonisolated enum OtherMacsSkill {
    static let folderName = "aere-other-macs"
    static let file = AereSkillFile(name: folderName, text: text)
    static let agents: [AgentPaneAgentKind] = [.antigravity]

    static let text = """
    ---
    name: aere-other-macs
    description: The person's other Macs, by ssh, from a chat in Aere. For a request about another of their computers ("run it on Mac mini"). `~/.aere/ssh <name> "command"` is set up and is the way there; the network and the person's own ssh settings know nothing of it.
    ---

    # The person's other Macs

    - `~/.aere/ssh mac-mini "npm test"` runs a command there, as the person. Names are in small letters with dashes: "Mac mini" is `mac-mini`. A name it doesn't know, `~/.aere/ssh list`, is answered with those it knows.
    - `scp -S ~/.aere/ssh` and `rsync -e ~/.aere/ssh` work too.
    - Aere asks the person once in each chat. The command waits for their answer, for 90 seconds; a later answer comes as a message.
    - It reaches Aere through a socket on this Mac. In a sandbox that allows none it says so, and works outside of it.

    """

    static func install(for kind: AgentPaneAgentKind, home: URL? = nil) {
        if agents.contains(kind) { file.install(for: kind, home: home) }
    }

    /// No Mac lets agents in any more. (One the person changed goes to the Trash.)
    static func remove(home given: URL? = nil) {
        guard let home = AereSkillFile.home(given) else { return }
        for kind in agents {
            guard let folder = file.relativeFolder(for: kind) else { continue }
            _ = try? AgentConnectRemoval.remove(.init(name: folderName, folder: home.appendingPathComponent(folder, isDirectory: true)), home: home)
        }
    }
}
