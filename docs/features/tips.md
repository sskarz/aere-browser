# Tips from Cue

Since 2026-12-22. After the setup most people never learn what else Aere can do. A tip comes at the moment it would help, says one thing, and offers to do it. The design was approved by the owner: [teaching](../design/teaching/README.md).

## The cards

| Tip | It shows when | Its button |
|---|---|---|
| Side by side | The same two tabs, twice each, within a minute | Opens both in a split |
| Sort the pile | Ten or more loose tabs in Today, and four of them looked at within 12 s or the list scrolled up and down | Group Tabs (only where on-device AI can run it) |
| Pictures, the easy way | A Mac screenshot while Aere is in front | Aere's own capture |
| Just having a look? | A link opened and left with Back within 20 s, twice from the same page | Opens that link over the page |
| Keep it close | A site opened on four different days of the last ten, and nothing pinned | Pins the tab |
| Closed it by accident? | What is typed in the Command Bar is the tab closed within the last minute | Brings it back |
| Hard to read? | Three steps larger in a row, on a page Reader can open | Opens Reader |

A card waits for a pause of one second and for a free screen, for 20 s at most. It never takes the keyboard. It leaves after 12 s (the pointer on it keeps it; 45 s with VoiceOver) or when the person goes on; neither is an answer. **Not Now**, × and Esc are a no. When the thing was done, with the card or without, Cue hops and the card says the one thing worth remembering.

**It stays away** in private windows and full screen, while another app is in front, over any other card, notice, search or picker, during a drag, while a video plays with sound, while a page uses the camera or the microphone or asks something, while an agent waits for an answer, and for an hour after the five quick moves (`isBusyForTips`).

**It stays rare** (`TipBook`): two cards a day in the first week, then one. Each card twice at most. Not Now is two weeks, a second one is for good, three in a row are a quiet month. A move that was ever used is never suggested, and having pins, folders or a split counts as knowing them.

## Key tags

Clicking a button that has a key for the third time shows the key beside it for 2 s ("⌘T does this too"), three times at most per key and never again once the key was pressed twice. `KeyTag.swift` lists the buttons; ⌘W only counts on the × of the tab in front.

## Hover tips

Nine buttons of the sidebar say what they do and their key after half a second, and grow the move's moving picture after another one and a half. They replace the plain tooltip there (`hasHoverTip`); VoiceOver has the same words as the button's help. Always on. To give a button one: `giveHoverTips()`.

## "How do I…"

A question that starts like one ("how do I", "how to", "where is"…) and is mostly about something Aere does shows up to three moves under the search row of the Command Bar (`AereMove.answers(to:)`). Choosing one puts Cue's card at the real thing, with **Do It Now** and **Close**. Not in private windows.

## Turning them off

Settings ▸ General ▸ Tips from Cue: On, Key tags only, Off; the same on right-clicking Cue or a card. **Show All Tips Again** starts over: also what was refused or already used. While tips are off, Cue sleeps in the setting's picture.

## What is kept

`aere.tips.book`: for each tip how often it was shown and refused and when, for each key how often its button was clicked; `aere.tips.mode`. No site, title or text. What is noticed (`TipMoments`) lives in memory for minutes. The days a site was opened are read from History when needed, not kept a second time, so clearing History clears them too.

To add a tip: a case in `AereTip`, its words in `AereTips.swift`, its moment in `TipMoments` with a unit test, and an `offer` in `BrowserWindowController+Tips.swift`.

## Tests

`TipBookUnitTests` (how rare), `TipMomentsUnitTests` (when), `TipWordsUnitTests` (questions, words, places), `TipsE2ETests` (each card in a real window, what keeps it away, key tags, hover tips, the Command Bar).
