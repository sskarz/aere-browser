# A project's instructions

(2026-12-22, part 3 of 5, after [a project's own tools](project-tools.md) and [skills](project-skills.md).) The person can write what every chat in a project should know: how to talk, what to check before posting, what never to touch. Each chat of that project gets it when its agent starts, whichever agent runs it. Chats of other projects, and of none, never do.

## For the person

The project's **Context tab ▸ Instructions**, at the top, opens the project's settings, where they are one box, up to 4,000 characters, with **Save**. Agents get exactly these words, and Aere adds nothing to them. The first lines show in the tab. Closing the settings with something unsaved asks once; **Delete Instructions** is in the right-click menu (with Undo).

A new chat starts with them as they are then. A chat that is already open may keep the old words: its agent has them in the conversation it saved. The card says so.

## The rule it is an exception to

Aere is only the UI: it adds no prompts to an agent. There are two exceptions, both chosen by the owner:

1. A Codex project chat gets a short fixed role note (2026-12-17, `ProjectMCPTools.roleNote`). A coordinator's has one more sentence while the person has "Answer your other projects" on (2026-12-24, [project-to-project.md](project-to-project.md)).
2. These instructions (2026-12-22): **only** words the person typed in this card, or read and said yes to when an agent proposed them (2026-12-29, [agents set up their own project](project-changes.md)), sent as they are. No heading, no "the user says", nothing trimmed. Anything else Aere would like to tell an agent still belongs in a skill or in its MCP tools.

## How they reach an agent

`AgentPaneChat.projectKit()` reads them just before the agent starts (a new chat, a reopened one, one that wakes).

| Agent | How |
|---|---|
| Claude Code | ACP `systemPrompt` `{mode: "append", content: […]}` in `session/new` and `session/load`, beside its own system prompt. Only when it says it takes one (`sessionCapabilities.systemPrompt`) |
| Antigravity | `_meta.antigravity.systemPrompt.append`. Only when it says so (`agentCapabilities._meta.antigravity.systemPrompt.append`) |
| Codex | the thread's `developerInstructions`: Aere's role note, these, then the person's own `developer_instructions` from config.toml, which a thread's would otherwise replace. When Codex's settings can't be read, none are sent and the chat says so |
| OpenCode | a file named in `OPENCODE_CONFIG_CONTENT`'s `instructions`, added to whatever the variable holds (`AgentOpenCodeEnvironment.adding`). A read-only copy in `~/.aere/skills/<project>/<fingerprint>-instructions/`, tidied like the copies of skills |

Checked with Claude Code's adapter 0.119.2, Codex 0.179.0, OpenCode 2.6.1 and Antigravity 1.5.32. Not given any, and the chat says so once: Copilot, Codex through `codex-acp`, OpenCode before version 2, and an agent too old to take them.

They are instructions, not a lock: an agent may still do something else, and its permission mode is what decides what it may do.

## Where they are

`<storage folder>/Project Kits/<project>/instructions.md` (0600), plain text. Deleting the project deletes it. An agent can ask to change it ([how](project-changes.md)), and the person sees the lines that go and come; it does so unasked only in a project where the person lets agents do it by themselves. An agent that should remember something uses the project's memory.

## Tests

`ProjectInstructionsUnitTests` (kept word for word, the limit, OpenCode's file), `AgentPaneUnitTests` (`testACPAgentsAreGivenAProjectsInstructionsTheirOwnWay`, `testCodexIsGivenAProjectsInstructionsAndTheServersItGoesWithout`), and `AgentPaneE2ETests+ProjectInstructions` (who gets them, the card, delete and Undo).
