# Updating a Mac from the iPhone

Aere Agents can say when the newer Aere that a Mac has found goes in, and update that Mac's Codex and OpenCode (2026-12-26). For a Mac
nobody sits at. Aere updates itself there too, when nobody would notice: [updates-and-releases.md](updates-and-releases.md#a-mac-that-stays-reachable).

## What the person sees

On that Mac's card in "Your Macs":

- "Connected · Beta 53": which Aere runs there. A build doesn't know what people call it, so it is there only for a version that came as an
  update (`AereUpdateCenter.runningName`).
- "Beta 54 is ready", with **Update**. While agents work or wait for an answer: **Update when 2 agents are done**, or **Update now**,
  which first shows what that stops, each with its chat.
- "Waits for 2 agents", and an agent that asks something comes first, with a button to its question. Cancel calls it off.
- "Updating" with a bar, then "✓ Beta 54". While Aere is away for it, in a chat the line "Mac mini is updating" stands in the place of "Can't reach Mac mini", and a
  message sent meanwhile says "Waits" and goes there once Aere is back.
- After five minutes without a word: "Not back yet. Someone has to open it on Mac mini."
- An agent with a newer version has a row of its own: its version, **Update**, then the new version.

## What a phone may do

Say when, never what. It names the build it was shown (`RemoteUpdateAsk`), and any other is refused. Sparkle downloads it from Aere's own
feed and checks the signature, as after a press at the Mac. Only a phone that was let in may, no other Mac and no agent's tool
(`RemoteHostActions`). An Aere that can't update itself (a Dev build) says nothing about updates, and the card shows none.

For an agent it names only which one. That agent's own updater runs, with nothing added (`AgentUpdates`, the same as Update at the Mac).
Its open chats go on with the new version by themselves; one that doesn't start is said in the row, and they keep the one before.

## How it works

- **The Mac says what there is** (`RemoteHostUpdates.now`, `RemoteEvent.update`): what runs, what waits, how far it is, whose work it would
  stop, and what else (`RemoteUpdate.Other`: something typed in a page or for an agent, a download, a window that doesn't come back, …).
  It is said when a phone connects and when something changed. An older phone skips it. A phone asks nothing of a Mac that never said it.
- **Once nothing is in the way** is `QuietUpdate` with looser rules (`obstacle(_:asked:)`): the agents done for 20 seconds, nobody at the Mac
  for two minutes or the screen locked, no question open, nothing that would get lost. It needn't be night, and other devices may be in use.
  It looks every five seconds. A page that holds it up is asked again after a minute. The wish lives in memory only, and goes with the phone
  that had it: removed, or sharing or agents switched off (`RemoteHostUpdates.forget`). "Now" goes the same way until Sparkle is told.
  Another phone that wants the same update still gets it, once nothing is in the way.
- **Now** is held to what the person was shown. An agent that began meanwhile, or a page with something typed in it, and nothing happens
  but that the phone shows the new list. After a download the pages are asked again. A sheet has to be closed at the Mac. A page's own
  "Leave this page?" never stands there unanswered: it gets Leave if the person was told of it, else Stay.
- **The answer comes first**, the restart half a second later. What any device asks for from then on is held
  (`RemoteHostUpdates.holds`): done in the last second, its answer could get lost, and the phone would send it to the new Aere, which knows
  nothing of it. When Aere stays open after all, or a page there asks somebody whether it may go, the held requests are carried out.
- **The phone knows it went well** when that Mac says it runs the build it was asked for (`PhoneLink.take`, `PhoneUpdates.swift`). Until then it
  tries again every three seconds at most, keeps presses longer than the usual two minutes and says nothing of trouble. A message
  that hasn't left waits even with the app put away. After longer than five minutes there, that Mac gets twenty more seconds.
- **Agents** (`RemoteHostAgentUpdates`): the person's own Codex and OpenCode. The others keep themselves up to date, and the copies Aere
  installed move with Aere. The newest version comes from npm (Codex) or GitHub's releases (OpenCode), asked once an hour at most, only
  while a phone looks at the card, and not with automatic checks off. It decides only whether Update is offered. When the updater ends
  and the version is the same (Homebrew may have it days later), the row says so and that version isn't offered again.

## Not possible

A Mac that is off, asleep, logged out or waiting for its password after a restart can't be updated from anywhere. A new Aere that doesn't
start needs somebody at the Mac: the old one isn't put back, for it couldn't read a newer database.

## Tests

`PhoneUpdateTests` (kit, against `FakeMac` and the pretend Mac), `RemoteHostUpdatesUnitTests`, `QuietUpdateUnitTests`, and
`testAPhoneSaysWhenThisAereIsUpdated` (E2E, from the phone's press to Sparkle's block). Pictures: `-demo YES -page macs -update YES`.
No test restarts a real Aere: that takes a signed build and a feed, by hand.
