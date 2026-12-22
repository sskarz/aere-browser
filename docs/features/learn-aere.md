# Learn Aere and the five quick moves

Since 2026-12-21. Two ways to learn what Aere can do: a walk of five moves done for real, and a page of all 42 that is there any time. The design and the rules for what comes next are in [teaching](../design/teaching/README.md).

## Where a person finds it

- The setup's last page: Cue's card "Five quick moves?" with **Show Me** and **Maybe Later**. Return still starts browsing.
- Help ▸ Learn Aere, Help ▸ Five Quick Moves.
- The Command Bar: "Learn Aere", "Five Quick Moves", and words such as "tutorial" and "tips".
- After the walk a line at the bottom of the window says "Learn Aere is always in Help", with **Open**.

It never opens by itself, and people who already use Aere see nothing new until they ask.

## Learn Aere

A tab of the window (`LearnWindowState`, `BrowserWindowController+Learn.swift`) with a row in the sidebar. It is no item of the Space: it isn't saved, synced or archived, and ⌘W, the row's × or a right-click closes it. A private window has none; asking there opens it in another window.

- `AereMoves.swift` holds the 42 moves in eight groups: name, caption, keys (read live, so a changed shortcut shows), steps, and the words the search knows them by.
- A move's picture is its `SettingsTutorial` where Settings has one, and one of `LearnPictures.swift` otherwise. They play only under the pointer, with the keyboard on them, or large.
- **Show Me in My Tabs** leaves the page and puts Cue's card at the real thing in the person's own window. **Do It for Me** runs the command where that is safe; where only the person can do it the button is **Got It**. Nothing is ever closed, moved or deleted by it.

## What is kept

`aere.learn.firstUsed`: which moves were used and when first, nothing else, on this Mac only. A move is noted where it really happens (`noteMove(_:)`, `AereMoveLog.note(_:in:)`), so its stamp says the same however it was done. Private windows note nothing. A private window that locks isn't noted either, as the date would say that one was open: that stamp comes from its Show Me. To add a move: a case in `AereMove`, its words, a picture, a target and an action in `BrowserWindowController+Learn.swift`, and one `noteMove` where it happens.

## Cue's card

`CueCard.swift`. `CueCardLayer` lies over the window and lets every click through except those on the card. It never takes the keyboard. The card stays in the window and off the thing it is about (`CueInk.place`), and follows it when the sidebar scrolls or the window changes. If the thing isn't in sight the card stands over the page without a line. If it goes while the card is up, or the move is done, the card stays where it is and its line lets go.

## The five quick moves

`PracticeWalk.swift`: Go anywhere (⌘T), Side by side, Sort the pile, Take a picture, Just the page. Each is over when its move was used, however it was done; nothing goes on by itself. A tab that a step needs comes back if it was closed. On-device AI starts switched off; sorting is shown all the same, and its card says where to turn it on. Only where Group Tabs can never run (the Mac can't, or the person switched it off) there are four.

They happen in a practice window (`openPracticeWindow(over:)`, `Workspace.practice`): a throwaway Space in memory, never stored, with made-up pages (`PracticePages.swift`) whose addresses end in `.example` and whose HTML is in the app, so nothing is asked from the network, their icons included. A page that is brought back (⇧⌘T, after a crash or a nap) is written again. Group Tabs there gives a written answer in place of the model's. Links from other apps never open in it, it is never restored, and closing it in any way ends the walk.

## Tests

`LearnUnitTests` (words, search, what is kept, where the card and the line go, the steps, the practice pages), `LearnE2ETests` (the tab, Show Me, private windows, the whole walk, what stays behind), `OnboardingE2ETests.testTheLastPageOffersTheFiveQuickMovesOnce`.
