# Play-test: agent commands, as in each terminal (PR 2, 2026-12-17)

These ran on a separate play-test build (its own bundle id and data) on the Mac mini, against the real agents: Claude Code
(claude-agent-acp), Codex 0.178 (app-server), OpenCode 2.6.1 (ACP) and Antigravity (ACP). The test project lived in
`/tmp/aere-pr2-play`: a git repo with a typo in its README, push disabled, and one skill per skills folder.

| Where | Agent | What was checked | Result |
|---|---|---|---|
| Chat | Claude Code | The "/" menu (85 rows: the agent's own, then "In Aere"), a project skill, /copy, /status, /cost → the usage menu, /resume → earlier chats, /permissions plan, /rename, a skill added mid-chat (ran in the same chat), /clear | Pass |
| Chat | Codex | The "/" menu (32 rows: compact, review, mcp, status, goal, fork, skills, the skills, Aere's), a skill, /status, /mcp, /goal set / show / clear, /review with instructions, /compact ("Summarized the conversation"), /fork | Pass after two fixes (below) |
| Chat | OpenCode | The "/" menu (43 rows), /models deepseek, /status, /rename, /variants, /sessions, a skill added mid-chat | Pass |
| Chat | OpenCode | A skill and /review: the account's free models were at their usage limit, so the run failed. The chat now shows OpenCode's own words for that, and no "ran" line | Pass after a fix (below). The answer of a successful run is covered by the unit test against the recorded store |
| Chat | Antigravity | The "/" menu (26 rows), a skill, /effort → options, /usage → quota, /rename, /copy, /resume, /status, a skill added mid-chat (shown as "In a new chat"; the model found and ran it in the same chat) | Pass after a fix (below) |
| Coordinator | Claude Code | The menu, /status (its scratch folder), /resume → "This project's chats are in its Threads list.", /clear → the New thread card | Pass |
| Thread | Codex | The menu ("In Aere" heading), /status, /mcp, /clear → "A project's new chat is a thread", /copy | Pass |
| Thread | Antigravity | The menu, an Aere command while it works, a permission card from the thread | Pass |

## Fixed from the play-test

- **Codex /fork**: the copy wouldn't open ("thread … already has an active writer"). The forking process keeps the copy
  loaded, and `thread/unsubscribe` doesn't release it. Now the chat rests once the turn ends, and the copy opens after
  its process has ended (`codex-fork-opened.png`).
- **Codex /goal**: Codex starts turns of its own for an active goal. Their text used to run into the previous answer
  ("Goal cleared.The requested change…"). They now show as the agent working outside a prompt, each with a reply of its
  own.
- **OpenCode**: a failed run now says OpenCode's own reason ("Free usage limit reached. …"), not "couldn't finish the
  command (failed)", and drops the "OpenCode ran /review." line (`opencode-review-limit-error.png`).
- **Antigravity / Copilot**: /status is Aere's. Their terminals have no /status, and sent, it reached the model as a
  message (`antigravity-status.png`).
- **The skill watch** never covers the home folder or "/". The first test project was under ~/Documents: agents
  started there wait on macOS's privacy prompt and the chat times out. Test projects now live in /tmp.

## Not checked

- Real keys (E): Screen Sharing was on all evening, so the copy was driven only in the background (accessibility
  actions, no pointer or keyboard). The E2E test `testTheTerminalsOwnCommandsRunAsAeresControls` covers the keys.

## After the second review (PR 187)

Same test build, rebuilt with the fixes; all in /tmp/aere-pr2-play (a git project).

- `review2-claude-new-skill-git-project.png`: Claude Code chat; `.claude/skills/pt-review2` made mid-chat shows in "/" (the watch streams only the skill folders; a README edit in the project read nothing).
- `review2-opencode-skill-folder-made-mid-chat.png`: OpenCode chat; `.opencode/skill/` didn't exist when the chat started, was made mid-chat with a skill in it, and the skill showed (the vnode wait on `.opencode`).
- `review2-codex-review.png`: Codex `/review the README wording` answers.
- `review2-codex-compact-stopped.png`: Stop pressed 0.3 s after `/compact`: "Stopped." within a second, and the chat answers the next message.
- `codex-goal-and-review.png` (retaken): "Goal set: …" and the goal's own turn ("I'll inspect the README…") are separate rows.
