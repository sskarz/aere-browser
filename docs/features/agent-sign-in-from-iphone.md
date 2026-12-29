# Signing an agent in again from the iPhone (2026-12-26)

An agent's sign-in on a Mac ends, and nobody is at that Mac. Sanskar, 2026-12-25: "if one of my oauth for my agents expires, would it be possible
to login through the mobile app … in case i can't access my remote machine?" [Aere Agents](iphone-app.md) does it. The agent on the Mac signs in,
as with the [sheet there](agent-sign-in-sheet-2026-12-16.md); the phone opens the agent's own page and carries a code. The sign-in itself stays on the Mac, with the agent. Aere never
reads, copies or keeps it, and neither does the phone.

## What the person sees

- **A card**, the same one wherever the agent is needed: in its chat, over the message box of a new chat, in Usage, and under "Needs you" (`SignInCard`).
  "Signed out" with Sign In; when a sign-in ends within three days, the day with Renew, only under "Needs you".
- **Sign In** asks for Face ID or the passcode, then the agent's page opens in the system's browser, over the app and with Safari's sign-ins (`ASWebAuthenticationSession`; iOS asks once whether the app may).
  - Claude Code and Antigravity: the page gives a code. The person closes it and presses Paste.
  - Codex: the card shows a code, and one press copies it and opens the page. ChatGPT takes it only with "Device code authorization" on, in its settings under Security; the card says so when
    the person comes back and that Mac still waits.
  - OpenCode: which account, then a code as with Codex. Only its accounts that work that way (ChatGPT, GitHub Copilot).
- **What was written waits** and says so. It goes out by itself once the agent is signed in, from the phone or on the Mac. A message from here that the agent answered only with "isn't signed in" waits in the same way. Pressing and holding it has Send Now, Edit and Remove.

## What a phone may do here

It may start a sign-in, not choose it. The Mac holds it to this (`RemoteHostSignIns`):

- Only an agent that was signed in on this Mac before. Not one the person signed out in Aere's Settings (`signedOutHere`). One that was signed out in Terminal looks as if its sign-in had ended.
- Only on pages in a fixed list (`RemoteSignInPages`), checked on the Mac and again on the phone. An address with a name, a password or a port in it, or without https, never opens.
- **The same account as before.** Claude Code (`claude auth status`) and Codex (`account/read`) say whose it is. Another one is signed out again at once and the card says so. Of the account before, Aere keeps
  only a salted hash and a shortened form ("sa…@example.com"). A sign-in the phone left halfway is compared all the same, also after Aere was started again (`isUnchecked`).
  If the agent doesn't say whose it is now, the sign-in counts as failed and is looked at again when the phone comes back. The first look is when a phone connects, or the agent answers with a phone allowed: before that nothing is known to compare with.
  Antigravity and OpenCode don't say whose it is.
- One sign-in for each agent, which belongs to the phone that began it. Eight tries in ten minutes, a minute to name the page, a quarter of an hour in all. Removing the phone on the Mac ends it, and so does signing in there.
- Never: picking another way, the sign-ins of a project's tools. A key of the person's own is something else, in Settings ([more](own-api-keys.md)).
- Neither the address nor a code is logged or kept.

Face ID is asked by the app. The Mac gets no proof of it, as with "Allow Once".

## How it works

| Agent | On the Mac | Way |
|---|---|---|
| Claude Code | `--cli auth login --claudeai` of its adapter (`claude-ai-login`) | address out, code in |
| Antigravity | `agy login --no-browser` | address out, code in |
| Codex | app-server `account/login/start` `{type: "chatgptDeviceCode"}` (`CodexAccount.signInWithCode`) | address and code out |
| OpenCode | its local sign-in service, the "headless" or "device code" way | address and code out |

- **The line:** `RemoteRequest.signIn(id, run, ask)` (start, pick, code, stop) is a press like any other, answered at once. How far it is comes as `RemoteEvent.signIn` (`RemoteSignIn.Step`), also again
  when the phone comes back. `RemoteProjects.signIns` lists who can be signed in; nil is an older Aere, or a Linux machine, and the app says "Sign in on your Mac" as before.
- **When a sign-in ends:** when a phone connects, at most once an hour, Claude Code is asked for `loginExpiresAt` (from 2.1.318). It is the latest date; it can end before.
- **Waiting messages** are `PhoneLink.Outgoing.waits`, kept with the app closed.
- **A refused message** (`Outgoing.refused`) becomes one, because the Mac forgets it when Aere starts again. The chat's page leaves out the refused one. The Mac says who is signed out before the chat's line about it (`remember`), so the message never stands there as failed in between. Before it goes, the phone looks into the chat (`PhoneLink.turn`):
  where the same was answered meanwhile it goes away, and where something else was said, the person decides. Only messages from this phone, or in the chat where Sign In was pressed: two phones would send it twice.
  One written right after it waits on the Mac and goes along with it.
- **Codex, Antigravity and OpenCode** say so before the chat starts: that Mac keeps the message and sends it once they are signed in (`RemoteHostActions.sendWhatWaited`).
- **After Aere was started again** the Mac still knows who was signed out (`Known.isOut`, `recall`), so the card stays and Try Again works.
- **The localhost ways** (the usual ChatGPT page, OpenCode's newer one) come back to an address on the machine that opened them, so they can't end on a phone and aren't offered.

## Limits

- The Mac must be on, awake, reachable, and past its login screen with Aere running.
- That Claude Code's sign-in ended is only known from the first message it refuses, not before.
- A refused message with files isn't sent again by itself. Nor is one whose refusal came with the phone app ended.
- A message from the phone behind a refused one that was typed on the Mac waits there for the next message, as any held one.
- What the Mac itself keeps (a second message, one for Codex, Antigravity or OpenCode) is gone when Aere there starts again. For a day it keeps Aere from restarting by itself for an update.
- An agent that was signed in again in Terminal, and not in Aere, counts as signed out until it answers a message.
- Copilot is signed in on the Mac.

## Looking at it without a Mac

In a Debug build: `-signedOut claude,codex,antigravity,opencode` and `-signsOut claude` (ends in two days) on the practice Mac. Pasting "wrong" says no, "other" is another account, anything else is right.

## Tests

`RemoteHostSignInsUnitTests` (against `AgentSignInFakeAgent.py`), `PhoneSignInTests`, `RemoteWireUnitTests.testOnlyTheAgentsOwnSignInPagesOpen`.
