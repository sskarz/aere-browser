# Project models (2026-12-22)

Each project has a model for its coordinator and one for its threads: the project's settings ▸ General ▸ **Models**
(`ProjectModelsView`, `aere.context.models.coordinator` / `.thread`). Both start on **Automatic**.

## Automatic

The agent's biggest model coordinates and a smaller one runs the threads. `AgentModelPairing` (Aere AgentKit) works it out
from the model list the agent sends each time a chat starts:

1. Rows that aren't one model (Default, Auto, an orchestrator) and old generations ("Legacy", "Previous generation") don't count.
2. Only the newest version of each family counts.
3. Astra and Fable are never picked by Aere (owner's rule). A person can pick them.
4. The coordinator gets the first model that isn't a small one. Threads get the first small one, else the next one down.

"Small" is read from the model's own line ("Most efficient for simpler tasks"). Antigravity sends no lines, so a short list of
family names (`smallNames`, no versions) says it there.

What the real agents gave on 2026-12-22:

| Agent | Coordinator | Threads |
|---|---|---|
| Claude Code (adapter in use that day) | Opus 5.6 | Sonnet 5.6 |
| Codex 0.179.0 | GPT-6.2 Sol | GPT-6.1 Terra |
| Antigravity 1.6.2, API key | Gemini 4 Neon | Gemini 4 Hydrogen (Helium isn't listed with a key) |
| OpenCode 1.19.6, Copilot | the agent's own | the agent's own |

OpenCode and Copilot list many makers' models, so Aere can't tell which is biggest; Copilot's list wasn't checked.

**New models:** a newer version, or a new family at the top of the list, is used the next time a chat starts or wakes. Nothing
in Aere has to change.

## Picks

- Kept per project, role and agent (`aere.projects.models`), since threads can use any agent. The Threads menu has a submenu
  for each other agent set up on this Mac.
- A pick stays when newer models come out. If the agent stops offering it, Automatic takes over and the row says so.
- The coordinator takes a change at once. Threads take the project's model when they start or wake.
- The coordinator's own model chip changes the same setting. A thread's chip changes only that thread
  (`ProjectChatRecord.pickedModel`); its menu's "Same as the project's threads" goes back.
- Neither changes the model remembered for chats outside projects.

## Tests

`AgentModelPairingUnitTests` (the real lists), `ProjectModelsUnitTests`, `AgentPaneE2ETests+ProjectModels`.
