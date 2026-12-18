# MCP servers & skills PR: pictures (2026-12-17)

From the play-test on the Mac mini: real agents (Claude Code 2.1.345, Codex 0.178.0, Antigravity 1.5.29, OpenCode
2.6.1), an isolated copy of Aere driven in the background, every test folder under /tmp, throwaway names only
("aere-pr3-probe"), each added and removed again. The Claude Code sheet itself isn't pictured: it lists the owner's own
claude.ai connectors.

- `017-codex-sheet-after-fixes`: Settings ▸ AI Agents ▸ Codex ▸ Tools & skills: its one server read from `codex mcp list --json` (Aere's own: no Remove, it goes with Disconnect),
  and the skills folders it reads (Aere's own skill, which three agents share).
- `007-agy-add-preview`: adding a server to Antigravity shows what it runs and the agent's own command first:
  "Antigravity adds it with: agy mcp add aere-pr3-probe -- /bin/echo aere-pr3-probe".
- `009-agy-remove-ask`: removing asks first (it lives in the agent's settings: no Undo); after Remove,
  ~/.gemini/config/mcp_config.json was `{"mcpServers": {}}` again.
- `010-codex-added`: the probe added through `codex mcp add`; removed again, ~/.codex/config.toml matched its backup
  byte for byte.
- `011-mcp-approval-card`: a Claude Code chat in a folder whose .mcp.json has a server nobody answered for: the chat
  asks before Claude Code starts. "Use this server" wrote `enabledMcpjsonServers` into the folder's
  .claude/settings.local.json, and the chat started.
- `013-opencode-add-project`: "/mcp" in an OpenCode chat (OpenCode doesn't list one) opens Tools & skills on the
  chat's folder; adding there goes to the project's opencode.json ("This project only", OpenCode's own default).
- `016-skill-undo`: a skill moved to the Trash, with Undo (pressed: it came back).

Found and fixed in the play-test: the sheet's commands ran in the home folder (now the agent's own config folder);
Claude Code then says "Not checked" for user servers outside a trusted folder (now "Checked when a chat starts");
Aere's own "aere" server offered Remove (it goes with Disconnect, like Aere's skills); a skill's folder line was cut in
the middle; the agent's own servers now come before claude.ai connectors and plugins' servers.

Not in the play-test: "Add a skill…" and "Choose a project…" open the system's folder panel, which can't be driven in
the background (`AgentSettingsE2ETests.testToolsAndSkillsListAddAndRemoveFromAnAgentsRow` covers adding a skill);
"Sign in" was not pressed for a real server (it opens the browser); Claude Code lists its own /mcp, so there /mcp goes
to Claude Code as in its terminal.
