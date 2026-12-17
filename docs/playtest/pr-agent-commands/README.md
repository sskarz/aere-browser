# Agent commands PR: pictures (2026-12-17)

From the E2E tests (fake agent), light and dark:

- `agent-pane-commands-keyed-*`: the "/" menu with all 45 test commands, ↓ moved to the last one (highlighted, scrolled into view).
- `agent-pane-command-ran-light`: a `/compact` that showed nothing says "Claude Code ran /compact. Context: 12k of 200k tokens."
- `agent-pane-start-failed-*`: a chat that couldn't be picked up again: the message is back in the box, with Try again.
- `agent-pane-full-window-*`: New Chat with the window full (the test sets the limit to 2): what to do, and the link that closes the oldest idle chat.

From the play-test on the Mac mini (real agents, an isolated copy of Aere):

- `playtest-opencode-compact-light`: OpenCode answers `/compact` with only a compaction event: "OpenCode ran /compact."
- `playtest-antigravity-compact-dark`: Antigravity reports only its context size: "Antigravity ran /compact. Context: 13k → 16k of 1.05M tokens." (Its `/compact` grew the context of this short chat.)
- `playtest-antigravity-card-light`: Antigravity asks before an Aere MCP tool with no arguments: title and buttons, no "{}".
- `playtest-thread-compact-light`: `/compact` in a Claude Code thread of an OpenCode-coordinated project; the coordinator got no update about it.
- `playtest-coordinator-person-started-dark`: the OpenCode coordinator, asked who started t1: "You started thread t1; the Aere thread update message stated '(The person started this thread, not you.)'"

After the code review (PR 179), on the Mac mini (real agents, an isolated copy of Aere, driven in the background):

- `playtest-review-claude-wake-failed-light`: a resting Claude Code chat whose agent can't start (its adapter hidden for the test): the words are back in the box, with Try again under the one unsent line.
- `playtest-review-claude-try-again-resumed-light`: Try again with the adapter back reopens the same conversation: its replay first, then the message, answered "Heron" (the word from before the failure). The same check passed for OpenCode ("Otter", its model kept) and Codex ("BADGER"), each with its agent program ended as it woke.
- `playtest-review-opencode-wake-failed-light`: the OpenCode chat after its wake failed ("the agent closed").
- `playtest-review-thread-command-reaches-coordinator-light`: in a project with a Claude Code coordinator, `/engineering:documentation …` with words after it in Claude Code thread t2 reached the coordinator ("t2 finished another turn…"); `/compact` in OpenCode thread t1 did not, nor did OpenCode's `/review …`, which showed nothing ("OpenCode ran /review.").

Found and fixed in that play-test: a retried chat that rested until written drew its replay into the retried message's bubble ("What word…?Remember the word…"); it now starts at once and the words go after the replay (`retryFailedChat`, `deliver`).

After the second review (PR 179), same set-up:

- `playtest-review2-plan-wake-failed-light`: a Claude Code chat switched to Plan (Settings' default is Auto), resting, whose wake failed: the words are in the box once.
- `playtest-review2-plan-kept-after-try-again-light`: Try again reopens it still in Plan, and it answers "Crane" from before. A wake that fails inside the send can't be caused in a real build (it needs a chat with no session or no launcher); `testAWakeThatFailsInsideTheSendKeepsTheWords` covers it.
