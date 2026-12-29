# A project's own skills

(2026-12-22, part 2 of 5, after [a project's own tools](project-tools.md); part 3 is [its instructions](project-instructions.md), part 4 [the marketplace](project-marketplace.md).) A project can have skills of its own: folders with a SKILL.md that teach agents a task, like writing a release post the usual way. Only that project's chats load them, whichever agent runs the chat. Chats of other projects, and of none, are never told about them.

## For the person

**Skill Folder…**, in the [marketplace](project-marketplace.md) and under **+** in the project's Context tab, opens a file panel: pick the folder that holds the SKILL.md (hidden folders show, because agents keep theirs in places like `~/.claude/skills`). Aere copies it. What was picked stays as it is.

Each row shows the skill's name and description. A click opens its SKILL.md in the person's editor. The `···` menu or right-click has **Open**, **Show in Finder**, **Turn Off** and **Remove from Project** (it goes to the Trash, with Undo).

- **Changing a skill:** edit the files Show in Finder leads to. New chats read them as they are then. A chat that is open keeps what it started with until its agent starts again.
- **"Claude Code has it in every chat anyway":** a skill with that folder name is also among that agent's own skills. Adding it to a project doesn't take it out there: that is done in Settings ▸ Plugins & Skills, or for one project under "From your agents".
- **A SKILL.md without a name or a description** can't be added, and one that loses them later says so on its row and isn't given to agents: they choose a skill by those two lines.

## How a skill reaches an agent

Nothing is written to an agent's settings or skills folders, or to the project's own folders.

`ProjectSkills.copy(for:in:)` runs before the agent starts (a new chat, a reopened one, one that wakes). It returns a folder with the skills that are on, laid out as that agent expects:

| Agent | Layout | How it is told |
|---|---|---|
| Claude Code | `<copy>/.claude/skills/<skill>` | `<copy>` in ACP `additionalDirectories` |
| Antigravity | `<copy>/.agents/skills/<skill>` | `<copy>` in ACP `additionalDirectories` |
| Codex | `<copy>/.agents/skills/<skill>` | `skills/extraRoots/set` with the skills folder, before `thread/start` or `thread/resume`. It counts for that app-server only, which runs one chat |
| OpenCode | `<copy>/.agents/skills/<skill>` | the skills folder in `OPENCODE_CONFIG_CONTENT`'s `skills`, added to whatever the variable holds (`AgentOpenCodeEnvironment.adding`). OpenCode adds it to the folders in the person's own files |

Checked with Claude Code's adapter 0.119.2, Codex 0.179.0, OpenCode 2.6.1 and Antigravity 1.5.32.

Not given any, and the chat says so once (`projectKitProblem`): **Copilot** (not tried), Codex through the `codex-acp` adapter, an agent too old to take them, and OpenCode before version 2, which has `skills` in another shape and doesn't start with a setting it can't read. OpenCode gets none, and says nothing, when the person's own `OPENCODE_CONFIG_CONTENT` isn't plain JSON or has a `skills` that isn't a list.

### The copy

`~/.aere/skills/<project>/<fingerprint>-<layout>/` (`~/.aere-dev` for Dev builds). An agent isn't given the project's own files, only this.

- It is read-only, and named after its contents. Chats with the same skills share one, and a reopened chat finds the path its saved context names.
- It is compared with its name each time a chat starts, so none starts with a changed one: a copy that an agent changed, or put something beside (Claude Code would read settings there), is made again.
- It isn't in Application Support, because skills run their scripts by path and not all of them can take the space in that name.
- A copy that no chat started with for 7 days goes at launch, and is made again when it is needed. Deleting the project deletes them all.

A skill that can't be copied (someone put 1,000 files in its folder, say) never stops a chat, nor the other skills: it is left out, and its row and the chat say why.

What this doesn't do: being read-only stops a slip, not an agent that sets out to change the copy with the person's permission to run any command. Until the next chat starts, chats that share the copy would read what it wrote.

## Where things are

| What | Where |
|---|---|
| The skills | `<storage folder>/Project Kits/<project>/skills/<name>/` |
| Which are off | `skills.json` beside it |

## Rules

- Only the person turns off or removes a skill. An agent can write a new one (2026-12-29, [agents set up their own project](project-changes.md)): the person reads all of it and says yes, or lets agents of that project do it by themselves.
- A folder's `.git` and `.DS_Store` stay behind. One with a link to something outside it is refused: the copy would lead agents there.
- Aere's own names (`aere`, `aere-…`) are refused.
- 20 skills in a project, 500 files and 20 MB in a skill.

A skill can hold scripts, and an agent may run them as it runs any command: under the chat's own permission mode.

## Tests

`ProjectSkillsUnitTests` (what may be added, off, removed and back, the copies: layouts, read-only, made again, tidied, gone with the project; OpenCode's variable), `AgentPaneUnitTests.testCodexIsGivenAProjectsSkills`, and `AgentPaneE2ETests+ProjectSkills` (who is given them, the project's settings).
