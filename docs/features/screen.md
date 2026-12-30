# The screen of another Mac (2026-12-29)

A Mac's screen on the person's other devices, over the line they have already: in Aere on another Mac, and in Aere Agents on iPhone. To look
at it is one yes, to use it another. Agents have no way to either.

## What the person sees

| Where | What |
|---|---|
| Another Mac's name in the sidebar | The screen button opens a page with its screen. Where that Mac offers terminals too, two tabs lead from one to the other |
| That page (`ScreenPanel`) | The whole screen, or closer (magnifier, pinch), another display, full screen |
| Aere Agents on iPhone, a Mac's Settings (`ScreenPage`) | Screen. Two fingers come closer; Face ID first |
| Using it, on that page | The hand button. Pointer, keys and shortcuts are that Mac's while the line round the picture is red (a press on the picture; ⌃⌘F and anything outside the picture stay here). ⌘C and ⌘V work over both clipboards |
| Using it, on iPhone | Control asks for it. The picture works like an iPhone (below), the pad under it like a Mac's trackpad, esc, tab, ⌃, ⌥, ⌘ and the arrows are in a row (`ScreenKeys`), the keyboard is a button at the top. A real keyboard's keys go there as they are |
| The Mac that is looked at | A red line round the display and a pill at its top, "Sam's iPhone · Stop", over every app and in every Space (`ScreenShareMarks`). They aren't in the picture |
| Settings ▸ Your Machines, on the Mac that is looked at | For each device: Screen Off, Look or Control |

Where there is nothing to see, the page says why and goes on by itself when that is over: the Mac is locked, no display is connected, macOS hasn't
allowed Aere to see the screen (macOS asks at that Mac, right after the person allowed the first device).

## Who may

The same rules as for [terminals](terminal.md#who-may), with a yes of its own: off until the person at that Mac allows it for this device, looked up again
at every message, Touch ID or Face ID on the device that looks. And:

1. **Nobody is watched without seeing it.** The line and the pill are there before the first picture leaves, they stay when Aere is hidden, and without
   them there is no camera (`ScreenShareMarks.shows`).
2. **Stop ends it at once**, macOS's own Stop too, and that device can't come back for 20 seconds (`MacScreen.quietAfterStop`), nor by itself after that.
   To keep it out for good is the setting.
3. **It ends when the page is left**, when the device that looks is locked, asleep or put away (`RemoteProjectView.closeUp`), and when the line drops. While
   that Mac's window can't be seen, nothing is on its way (`ScreenPanel.followWindow`).
4. **Two devices at a time** (`MacScreen.most`).
5. **Neither side can wear the other out**: a device's wishes are heeded a few times in a second, and it opens the screen five times in ten seconds at most; a page
   that can't draw as fast as pictures come throws them away and asks for a whole one.
6. **Control is a yes of its own** (`RemoteScreenGrant.control`), looked up at every word of the pointer and keys, and never part of a yes to look. macOS has
   to allow both, seeing and pressing; it asks at that Mac, right after the person said yes there. It asks once while Aere runs, so what is still missing stands in Settings ▸
   Your Machines, with the way to System Settings. A yes to pressing counts at once (`AXIsProcessTrusted`), one to seeing once Aere is reopened, which macOS
   offers. At the first look macOS also asks at that Mac whether Aere may go past its window picker; the picture runs meanwhile.
7. **Only on what is seen**: a press counts while pictures of that display come and the line and pill are there, on that display only (`MacScreen.use`).
8. **A device can't give itself, or another one, more.** Aere's own questions and settings about devices take no press while a device does something here, nor for
   two seconds after (`ScreenHands.isPersonHere`): the cards, Your Machines, the share guide; an "Always allow" for working on another Mac
   lets only that chat on (`AgentPanePermissionCard.pressed`). Taking away (Stop, Off) works for whoever presses, VoiceOver too. While one may use the screen, only this Mac's own mouse and keys
   answer them, not a press that a program makes. New places that let a device in ask the same. (Apart from that, a device with control is as good as sitting
   there: that is what the yes is for.)
   **The person at that Mac goes first**: for a second after they move the mouse nothing else does, so they always get to Stop (`ScreenHands.watchPerson`).
9. **Nothing stays held down** when the device leaves, may not any more, or the line drops (`RemoteHandsRule.letGo`), nor when Aere crashes: the next start lets go (`letGoOfLeftovers`). What it says is checked: no place beside
   the display, no key that isn't one, a limit for each text, and no more in a second than hands can do (`RemoteHandsBudget`).
10. **Clipboards** meet only when the person copies or pastes. That Mac's comes over only for a copy the device asked for, within four seconds, and never something a password
    manager marked; no Mac can write on a device's clipboard by itself (`RemoteScreenReader.onCopied`).
11. No picture is kept or written anywhere, on either side. Behind the log-in window nothing is shown.

## Fingers on an iPhone

| | On the picture | On the pad |
|---|---|---|
| Tap | A click there; two are a double click | A click where the pointer is |
| Drag | Scrolls what is under it, and rolls on. Close up it moves the picture | Moves the pointer, further the faster |
| Hold, then drag | Drags | Drags |
| Hold, or tap with two | The other button | The other button |
| Two fingers | Closer | Scrolls |

⌃, ⌥, ⌘ and ⇧ in the row are held for the next key or tap, and only for that. The pad is there where the picture leaves room for it (`ScreenPage.padHeight`).

**Half open like a laptop** an iPhone Duo is one. The picture has the whole upper half (`PhoneScreen.hasHalf`): from edge to edge, without a line, the clock or a row
of buttons, on black. It stands on the bend and goes into it only where its shape needs the height, so what it leaves free is a strip at the top; close up it fills that
too. The camera there is under the display, nothing is cut out. Below the bend are a Mac's whole keyboard (`MacKeyboard`, the terminal's too), the pad, and beside the pad the
way back and the menu, in the same place while the Mac is only seen.

## How it works

- **The camera** (`ScreenCamera`): ScreenCaptureKit gives a picture when something changed, `RemoteScreenEncoder` makes H.264 of it with VideoToolbox, for
  little delay. The size is what fits the other device's page. A screen that stands still costs nothing; its last picture gets better a few times.
- **A picture is made only when the line has room for it** (`RemoteScreenPace`): it learns from the answers how long the way takes and how much the line
  carries. A slow line gets fewer and plainer pictures, not late ones. H.264 pictures build on each other, so none is dropped once it is made; if one is lost all the same, a whole one follows.
- **What travels** (`RemoteScreen.swift`): pictures on a stream of the kind `.screen` ([the stream](terminal.md#how-it-works)), and words beside them: the
  displays, why there is nothing to see, a size or display that is wanted, a whole picture please.
- **The device's side** (`RemoteScreenSight`): what state it is in, without a screen, so it is tested on Linux. `RemoteScreenCanvas` draws the pictures.
  A lost line is opened again by itself; after Stop only the person does.
- **The pointer and keys** (`RemoteHands.swift`): words on the same stream. `RemoteHands` on the device sends at most three at a time and makes one of the moves
  that wait, so on a slow line the pointer jumps and nothing comes late. `RemoteHandsRule` on that Mac says what is done, `ScreenHands` does it as events of
  macOS. A key goes by its place on the keyboard, a letter (`.letter`) by what that Mac's keyboard writes, a text as text. The pill makes way for the pointer.
- **On iPhone**: `PhoneFingers` is what fingers and keys mean, `ScreenFingers.swift` sees them. `PhoneScreen`, and `PhoneGate` for what stands in the way, as for terminals. The pretend Mac has a drawn screen (`DemoScreen`).

Tests: `RemoteScreenUnitTests`, `RemoteHandsUnitTests` (also on Linux), `PhoneScreenTests`, `PhoneFingersTests` (`phone/Kit`).
