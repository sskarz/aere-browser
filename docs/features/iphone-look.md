# How the two iPhone apps look and move (2026-12-25)

Aere Browser and Aere Agents are drawn with the same pen (`phone/Shared/Ink.swift`). Sanskar picked this design from a
[playable mockup](https://claude.ai/artifact/Vk9Z2mnMjPYGiCeJCA2fPB). It replaces the bare first version.

## Rules

- **No text that explains.** A word stays only if the person has to read it: what a command does, what is lost, what can't be undone. The rest is shown by motion, or left out because it is plain to see.
- **Everything comes from somewhere.** What opens grows out of what was pressed and goes back into it. Nothing pops in.
- **Whatever waits, moves.** iOS's grey wheel is used nowhere.

| Mark | For |
|---|---|
| `LoopMark` | a moment: a page of a chat, a press on its way |
| `InkLine`, `WorkingLine` | as long as something works: an agent, a web page that loads, a first run that looks for a Mac |
| the cord (`UntangledLine`, `HomeMac`) | the phone and the Mac |

- **Five springs** (`Feel`), those of the Mac's InkSettle ([smooth transitions](smooth-transitions.md)). Under a finger nothing is animated, and what follows goes on at the finger's speed (`followFinger`).
- **Reduce Motion**: things are where they belong at once and only fade. Marks that say "working" fade slowly, they never stand still.
- Cards lie on the paper with an ink outline and a shadow of small squares (`InkSurface`). Icons are one pen's (`PenIcon`, 24 by 24).

## Aere Browser

One stage (`BrowserStage`) has everything on it, and one number says how far the page is lifted. So a finger can stop anywhere between the page and the tabs.

- **The Space's color fills the screen.** The page is a card on it that takes the height the tabs leave, and grows to the whole screen when it is opened. It is drawn at full size and only scaled: WebKit lays nothing out while it moves.
- **One bar** (`StageBar`) is the address, the row of Spaces, the search and the menu, one after the other. Pulled up, it brings the tabs. A drawn `Grip` on the bar and on the lifted page's lower edge says that they can be pulled, and moves a little until it was done once.
- **Every Space is a tile in its own color**, the one the person is in has an outline and its name. No button stands for "the next one" without saying so.
- **Favorites are a tray** of one row above the thumb, not a grid.
- What stands on the Space's color is dark or light with the Space (`SpaceInk`), the page's own boxes with the phone (`phoneScheme`).
- **iPhone Duo.** The page has the whole screen, without a clock ([the rules](iphone-browser.md)). Open, the tabs stand beside the page until the bar's first button puts them away.
  The page is as wide as its card in every frame of that: WebKit gets the new width once, at the start, a picture of the old page covers it until it is drawn, and both are scaled with the card (`WebRoom.keepPicture`, `AsWideAs`).

## Aere Agents

- **The first page** (`HomeScreen`) says how things stand in its title, "Two things need you" to "All quiet". Beside it Cue looks over a drawn Mac: up while something needs the person, down when nothing does, eyes shut when the Mac is away. Loops run along the cord only while an agent works.
- **Short questions are answered on their card.** Two or three choices with nothing more to say about them are buttons right there (`NeedCard.choices`). A press draws the tick once that Mac has it, then the card goes and the project's row starts its line. `NeedDeck` keeps the card until then, whatever the Mac says meanwhile.
- **Anything to allow is looked at first.** Look at It opens the question out of its card (`AskStage`), over whatever page is on screen. The rules of [what a phone may do](iphone-app.md#what-a-phone-may-do) are as before: the exact command, all of it on screen once, Face ID.
- **A project opens out of its row** (iOS's zoom transition, `Zooms`), on an open iPhone Duo beside the list.
- **The bar at the bottom** (`Composer`) grows to write to any project. What is written stays when it is closed.

## First runs

See [their own page](iphone-first-run.md). A tangle becomes the app's mark, and a small drawn Mac shows what to press there (`MacFilm`: no video file, all of it is worked out from the time, so it stays sharp and follows the page). Afterwards `Coach` has the person try a few moves in the real app: one line, a finger that shows how, a tick. What nobody tries goes by itself after 45 seconds.
