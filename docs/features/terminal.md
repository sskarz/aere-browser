# Terminals of this Mac and another one (2026-12-29)

The person's own shell inside Aere: under a project's or a chat's page, in its folder, and on another Mac they connected, without `ssh`
or an open port. Agents have no way to these terminals.

## What the person sees

| Where | What |
|---|---|
| A project's page, a chat that fills the page | The terminal button in its header opens the terminals of that chat or project under it (`TerminalDrawer`). The line at the top is dragged for more or less |
| A project or chat of another Mac | The same, with that Mac's terminals |
| Another Mac's name in the sidebar | The terminal button opens a page with all its terminals (`RemoteProjectView.Shown.isMachine`) |
| The tabs | Named after the program that runs, or else the folder. **+** opens one more, **×** or ⌘W ends one, with a question while something runs in it |
| Aere Agents on iPhone (`TerminalPage`) | The terminal button of a project, or of a chat with a folder, and one in each Mac's Settings. It fills the screen, or stands beside its chat where there is room for two pages. A press on its name leads to the other terminals, a new one and Close; esc, tab, ctrl, / and -, and the arrows are in a row over the keyboard (`TerminalKeys`). Half open like a laptop an iPhone Duo has a Mac's keyboard on its lower half (`MacKeyboard`) |
| Settings ▸ Your Machines, on the Mac that is opened | For each device: Terminal Off or On. Both this and the switch for Touch ID below are there |

Esc and the control keys belong to the shell while it has the keyboard; only ⌃⇥ stays Aere's (`BrowserWindow.sendEvent`). A dark page in both looks, 16 colours of Aere's own (`TerminalInk`).

A terminal goes on when its page is closed, when the line drops and when a phone leaves; it ends when it is closed, when its shell ends,
when its chat or project is deleted for good, and when Aere quits. When another agent goes on with a chat, its terminals come along. In a project
nobody has written in yet a terminal is the project's own and starts in its first folder. Several devices can look at the same one: lines are as long as on the device that was used last.

## Who may

1. **Off until the person at that Mac says yes.** Connecting two machines never includes it. The first press on the button asks there
   (`RemoteGrantCardView`), in the window in front, Settings too; after a no, only the person asks again.
2. **The Mac that is opened decides**, for each message (`RemoteHostGrants`, `RemoteBytesDesk.mayUse`). The yes is signed with that Mac's own
   key. Switched off, everything that device opened ends at once; removing the device, or allowing it anew, does the same.
   After each change all of them are signed anew: a copy of the list from before gives nothing back. The card says in Aere's words what is
   asked for, and what a device was called when it was let in, where it has another name now.
3. **Touch ID or the password on the device that opens it**, on unless switched off there, which asks for the same (`RemoteUnlock`), and again
   after the page was left, that Mac was locked or asleep, or its window was put away (`RemoteProjectView.closeUp`).
   On an iPhone Face ID, on every visit and again after the app was left or the phone was locked. The switch is in Settings and asks for
   Face ID itself (`OwnerSwitch`). An iPhone without a passcode opens no terminal while it is on.
4. It runs over the encrypted line the two machines have already ([your-machines.md](your-machines.md)): no new port, server or password.
5. Nothing that is typed or shown is written to a file or a log. The Mac keeps the last part of what a terminal wrote in memory, for a device that
   comes back.

**What a program in a terminal can't do**: put something on the clipboard or read it (OSC 52), open anything but a web page through a link,
show pictures (`takeNoPictures`: a few bytes could fill the memory), or have its questions answered twice or late: one device answers, and never for output from before it came
(`RemoteTerminalReader.answer`). A paste can't end itself and run something (`TerminalInk.paste`).

## How it works

- **A stream between machines** (`RemoteBytes.swift`): several at once on one line; the sender waits when the other side is slow (`took`);
  each direction ends by itself; `RemoteBytesKind` has a permission of its own for each device.
- **The shells** (`TerminalRoom`, `TerminalShell`, `MacTerminals`): the person's login shell as Terminal starts it, through the helper `aere`,
  which makes the terminal its own before it becomes the shell. The environment is Terminal's, with nothing of Aere's in it.
- **This Mac's own** go through the same stream within the app (`LocalDesk`), so the page is the same for both (`TerminalSource`).
- **On iPhone**: `PhoneTerminals` is the list, the choice and what stands in the way, without a screen (it builds and is tested on Linux);
  `TerminalScreen` draws one. Locked, or away from the page, it lets go of its streams; the shells go on. The pretend Mac has a small shell
  of its own (`PhoneDemoTerminals`), nothing is run.
- **On screen**: SwiftTerm's view (MIT), a copy without its package's extras (`vendor/SwiftTerm/README.md`).

Tests: `RemoteBytesUnitTests`, `TerminalRoomUnitTests` (real shells; also on Linux), `TerminalPanelUnitTests`, `PhoneTerminalTests` (`phone/Kit`).
