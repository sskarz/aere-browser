# What an agent does, in one line

Asked for by Sanskar (2026-12-27): "a one liner that updates showing what tools are happening instead of listing". Picked from a [mockup](https://claude.ai/artifact/EVpU6DAS15Fh6yM5k1kiwK) that plays twenty situations.

While an agent works, the end of its chat is one line: the pen, a sentence ("Searching the web for “ink trails”") and, from three seconds on, how long that step takes. No list grows above it. A press opens the steps above the line, another one folds them. When the turn is over, or the agent writes something, the steps stand there as one folded line ("Searched the web, read 3 files · 0:42").

## Where it is

- **The words**: `AgentStepWords` (`Aere AgentKit`), shared by the Mac app, Aere Agents and the Linux host through links in `phone/Kit` and `linux`. It reads anything that is an `AgentStepSaid`: `AgentChatToolCall` on a host, `RemoteTool` on another device. The Mac knows more names (a project's tools, Aere's own): `AgentPaneToolText`, an extension of it, and `RemoteTool.said` carries those words to other devices.
- **A shell line**: `AgentStepShell`, read as a shell does (quotes, comments, texts after `<<`, `bash -c`, `$(…)`, `find -exec`), so that what deletes is found and nothing else is said to. Aere Agents' Rust app has the same reading and the same rows of tests (`crates/aere-steps`): change both. What a permission card shows isn't read by it, but by `shellCommand`, which takes off only a plain shell around one quoted command.
- **The rules**: `AgentStepLine`, no drawing. `look(at:_:holding:playful:)` says which sentence stands there at a moment and when to look again, so nothing has to tick in between.
- **The drawing**: `AgentPaneWorkingView` on the Mac, `WorkLine` in Aere Agents.
- **The list behind it**: the chat's last row of steps (`AgentPaneTranscriptView.liveRow`, `PhoneChatRow.isLive`). It has no line of its own while the line at the end speaks for it.

## The rules

- A sentence stays for at least 0.8 s, the playful words too. A step that comes and goes meanwhile is never named; it is in the list.
- The last step's sentence stays 1.3 s after its end, in the same words. Then come the playful ones, with the turn's time. No flicker between two steps.
- Several of a kind at once are counted ("Reading 4 files"), and the count doesn't fall while they end one by one. Different ones: the one that has run longest, "and 2 more steps". The one that is named stays named until it ends.
- A step without a name yet (OpenCode's code comes a moment after "Execute") isn't said for 1.3 s.
- Waiting for the person, for memory, or for a second Esc is said at once, and the pen rests. There is nothing to open then: the question has its own card, and folded steps don't say it a second time. A question that the agent asks beside its work (`holdsTurn` false) stops nothing: the line goes on above its card.
- Text between two steps folds the steps above it. One that still runs goes on in the line, until something newer runs.
- A step that the end of the turn cut off reads "Stopped …" and is no failure. So does one that says it failed after Stop was pressed: Claude Code, OpenCode and Antigravity report it so (`wasCutOff`), Codex doesn't. One the person didn't allow reads "Didn't …".
- A helper is "A helper is …", its own steps stand under it in the list (Claude Code says whose they are: `_meta.claudeCode.parentToolUseId`).
- A raw command and the query of an address are never on the line, they are in the list. A command is named by the agent's own words for it, else by its first part. One that deletes, commits or pushes says so wherever that stands ("Listing files and deleting build", `git add -A && git commit` is "Saving a commit"), also when the agent's words don't.
- Little room (beside a page, a phone): the pen is shorter, "the web for" goes, a long name is cut at its end; how many more go on ("and 2 more" there) and the seconds never are.
- Reduce Motion: words fade in their place, the pen stands still on the Mac and fades slowly on the iPhone. VoiceOver hears the step, not the playful words nor the seconds.
- Another machine's steps carry its own times (`RemoteTool.startedAt`). They are put on this device's clock by when the turn began on both. An older Aere sends none: then there are no seconds.

## Tests

`AgentStepLineUnitTests` (also in the phone's Kit, so they run on Linux), `AgentPaneToolTextUnitTests`, `ProjectNoteLineUnitTests`, `PhoneChatRowsTests`, `testPaneSaysTheStepsInOneLineAndOpensThemOnAPress`.
