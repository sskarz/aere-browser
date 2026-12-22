# A project's own skills

(2026-12-22, part 2 of 3, after [a project's own tools](project-tools.md).) A project can have skills of its own: folders with a SKILL.md that teach agents a task, like writing a release post the usual way. Only that project's chats load them, whichever agent runs the chat. Chats of other projects, and of none, are never told about them.

## For the person

The project's **Context tab ▸ Skills ▸ + Add** opens a file panel: pick the folder that holds the SKILL.md (hidden folders show, because agents keep theirs in places like `~/.claude/skills`). Aere copies it. What was picked stays as it is.

Each row shows the skill's name and description. A click opens its SKILL.md in the person's editor. The `···` menu or right-click has **Open**, **Show in Finder**, **Turn Off** and **Remove from Project** (it goes to the Trash, with Undo).

- **Changing a skill:** edit the files Show in Finder leads to. New chats read them as they are then. A chat that is open keeps what it started with until its agent starts again.
- **"Claude Code has it in every chat anyway":** a skill with that folder name is also among that agent's own skills. Adding it to a project doesn't take it out there: that is done in Settings ▸ AI Agents ▸ Tools & skills.
- **A SKILL.md without a name or a description** can't be added, and one that loses them later says so on its row and isn't given to agents: they choose a skill by those two lines.

## How a skill reaches an agent

Nothing is written to an agent's settings or skills folders, or to the project's own folders.

`ProjectSkills.copy(for:in:)` runs before the agent starts (a new chat, a reopened one, one that wakes). It returns a folder with the skills that are on, laid out as that agent expects:

| Agent | Layout | How it is told |
|---|---|---|
| Claude Code | `<copy>/.claude/skills/<skill>` | `<copy>` in ACP `additionalDirectories` |
| Antigravity | `<copy>/.agents/skills/<skill>` | `<copy>` in ACP `additionalDirectories` |
| Codex | `<copy>/.agents/skills/<skill>` | `skills/extraRoots/set` with the skills folder, before `thread/start` or `thread/resume`. It counts for that app-server only, which runs one chat |
| OpenCode | `<copy>/.agents/skills/<skill>` | the skills folder in `OPENCODE_CONFIG_CONTENT`'s `skills`, added to whatever the variable holds (`AgentOpenCodeEnvironment.addingSkills`). OpenCode adds it to the folders in the person's own files |

Checked with Claude Code's adapter 0.119.2, Codex 0.179.0, OpenCode 2.6.1 and Antigravity 1.5.32.

**Copilot** isn't given any (not tried). A chat with it says so once, as does one with an agent too old to take them. Codex through the `codex-acp` adapter isn't told either, nor is OpenCode when the person's own `OPENCODE_CONFIG_CONTENT` isn't plain JSON; those two say nothing.

### The copy

`~/.aere/skills/<project>/<fingerprint>-<layout>/` (`~/.aere-dev` for Dev builds). An agent never gets the path of the project's own files, so it can't change what the project's other chats are taught.

- It is read-only, and named after its contents. Chats with the same skills share one, and a reopened chat finds the path its saved context names.
- It is compared with its name before every use. One that an agent changed, or put something beside (Claude Code would read settings there), is made again.
- It isn't in Application Support, because skills run their scripts by path and not all of them can take the space in that name.
- A copy that no chat started with for 7 days goes at launch, and is made again when it is needed. Deleting the project deletes them all.

A skill that can't be copied never stops a chat: it says why and goes on without them.

## Where things are

| What | Where |
|---|---|
| The skills | `<storage folder>/Project Kits/<project>/skills/<name>/` |
| Which are off | `skills.json` beside it |

## Rules

- Only the person adds, turns off or removes a skill. No agent can: no MCP tool or command reaches `ProjectSkills`.
- A folder's `.git` and `.DS_Store` stay behind. One with a link to something outside it is refused: the copy would lead agents there.
- Aere's own names (`aere`, `aere-…`) are refused.
- 20 skills in a project, 500 files and 20 MB in a skill.

A skill can hold scripts, and an agent may run them as it runs any command: under the chat's own permission mode.

## Tests

`ProjectSkillsUnitTests` (what may be added, off, removed and back, the copies: layouts, read-only, made again, tidied, gone with the project; OpenCode's variable), `AgentPaneUnitTests.testCodexIsGivenAProjectsSkills`, and `AgentPaneE2ETests+ProjectSkills` (who is given them, the Context tab).
