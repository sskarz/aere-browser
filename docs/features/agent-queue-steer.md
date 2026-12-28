# Writing while an agent works: queue, steer, interrupt (2026-12-17)

Sanskar: "i can't queue messages like harnesses allow me to, or interrupt a response with a prompt like harnesses do …
the UX needs to be the exact same as harnesses across all harness options and be tested for."

While a turn runs, the chat box stays open. What is written either joins the running turn (steering) or waits in a
queue above the box, with the keys and rules of that agent's own terminal. Esc stops the turn, and the queue goes on
(or comes back into the box) exactly as that harness does it. Edge-case list for Sanskar: the Claude Doc
"Queueing, steering and interrupt in agent chats".

## Each harness

| Harness | Return while working | Other way | Take back | Esc | After the turn |
| --- | --- | --- | --- | --- | --- |
| Claude Code | queues; handed over at the next step (after running tool calls), else next message | ⌃Return: send the queue now (stops the turn) | ↑ on the first line: all | stops; queue goes at once | all together |
| Codex | steers (`turn/steer`) | Tab queues | ⌥↑: the last | stops; queued + unread steers back into the box, unsent | one per turn |
| OpenCode | steers (`_session/steering`) | ⌃X then Return queues | ⌃U: the last | stops; queue goes next | one per turn |
| Antigravity | its "Queued Messages" setting: queue (default) or send now | ⌥M the other way | ↑: all | stops; queue goes at once | all together |
| Copilot | steers once it advertises steering; queues until then | ⌃Return / ⌃Q queue | ↑: all | Esc twice within 0.5 s | one per turn |

Sources: code.claude.com interactive-mode docs; codex-rs `tui/src/chatwidget` (input_queue, input_restore);
opencode.ai docs (tui, keybinds); Antigravity CLI changelog; GitHub Copilot CLI steering docs; claude-agent-acp 0.117.1
source (`_session/steering`, `idleBehavior: "promptRequired"`).

Aere reads Antigravity's own setting (`~/.gemini/antigravity-cli/settings.json`, `queuedMessages`), never its
credentials, and changes nothing in any harness.

## How each agent takes a message mid-turn (probed live 2026-12-17, `tools/agent-probes/queue-probe.mjs`)

- Claude Code (claude-agent-acp 0.117.1): advertises `_meta.steering.supported` in `initialize`; `_session/steering`
  answered `injected` and the answer used it in the same turn. A plain second `session/prompt` mid-turn merges badly.
- Codex 0.178.0: `turn/steer {threadId, expectedTurnId, input}` joins the turn; a `userMessage` item follows at once
  (Aere's `.steerRead`). `turn/interrupt` is immediate.
- OpenCode 2.6.1: advertises steering; `_session/steering` injected. A second `session/prompt` is refused.
- Antigravity 1.5.29: no `_session/steering` (-32601). A second `session/prompt` mid-turn joins it: the first answers
  `end_turn` at once, the second's answer ends the merged turn (`AgentChatSteering.promptDuringTurn`). A prompt right
  after `session/cancel` is refused until the cancel finishes, so Aere sends only after the stopped turn answered.
- No harness sent `user_message_chunk` for a steered message, so Aere draws it itself once read.

## Code

- `Aere AgentKit/AgentChatContracts.swift`: `AgentChatSteering`, `AgentChatSteerOutcome`, `AgentChatClient.steer`
  (default refused), event `.steerRead`.
- `ACPClient.steer` (steering request or a follow-up prompt that `prompt` awaits in order), `CodexAppServerClient.steer`.
- `Aere Browser/Agents/Pane/UI/AgentPaneQueue.swift`: `AgentPaneQueueStyle.of(kind)` (each harness's keys and rules),
  `AgentPaneQueueSettings`, `AgentPaneMessageQueue`, `AgentPaneQueueView` (rows `aere.agentPane.queue.N.{text,sendNow,edit,remove}`).
- `AgentPaneChat` "The person's queue": `queue`, `handOverQueued`, `sendQueuedNow`, `settleQueueAfterTurn`,
  `returnQueueToBox`, `sendFromPerson`. Person's queue goes before the coordinator's notes.
- `AgentPaneComposerTextView.onQueueKey` (keys, only while working) and `AgentPaneController.queueKeyPressed`,
  `sendFromComposer(_ key:)`, `refreshQueue`; Send shows beside Stop when the box has a draft.

## Edge cases

A question of the agent's is on screen: the message is the answer to it, not one more in the queue (`coordinator-inbox.md`, Cards).
Starting / waking / waiting for a slot: queued, first message once ready. Slash commands: always after the turn.
Files and a page selection travel with the queued message (back into the box on Edit, deleted on ×). Steer refused:
becomes "Queued" for after the turn. Turn ended before the steer was read: next message. Failed turn: the queue waits
for the next message (sent first) or Send now. Agent exits: everything back into the box with a note. Deleted chat
(Undo showing): nothing queued or sent. At most 20 queued (beep). Not kept across a relaunch, as in every terminal.

## Tests

- Unit: `AgentPaneQueueUnitTests` (every harness's keys and keys hint, Antigravity's setting file, queue ops, Codex and Claude
  Code steering, refused / late steers, together vs one per turn, Esc per harness, Send now, failure, exit, delete).
- E2E with real keys: `AgentPaneE2ETests.testQueueWhileClaudeCodeWorksWithItsOwnKeys`,
  `testCodexSteersWithReturnAndQueuesWithTab` (fake clients).
- Real harnesses: play-tested on the Mac mini with Claude Code, Codex, OpenCode and Antigravity (see the PR).
  Copilot: fakes only (not installed, no account).

## Known differences

- Claude Code's ⌃Return can background running work in the terminal; Aere stops the turn and sends (no background view).
- Copilot's steering isn't advertised over ACP yet, so Return queues for after the turn until it is.
