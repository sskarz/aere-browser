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
