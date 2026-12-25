# iPhone Duo: the page across the whole screen (a try)

Aere Browser, demo content, iOS Simulator. Not in the app: `whole-screen.diff` has the code.

Names: `<variant>-<pose>-<what>.jpg`, 600 px wide. The same names in `full/` are at full resolution.

| Variant | What it does |
|---|---|
| 0 | as it is today |
| 1 | clock hidden and strip off |
| 2 | only the clock hidden |
| 3 | only the strip off |
| 4 | as 1, and the clock comes back while the tabs are up or no page is open |

| Pose | |
|---|---|
| closed | closed, upright (466 x 678 points) |
| closedside | closed, on its side (678 x 466) |
| open | open, wide (951 x 669) |
| tall | open, upright (669 x 951) |
| half | half open (951 x 669, the bend at x 455 to 495) |

| What | |
|---|---|
| wiki, github, microsoft | the top of that page |
| wiki-down, github-down | read down a little |
| tabs | the Spaces and tabs |
| github-menu | after pressing the menu button in GitHub's header |
| microsoft-pressed | microsoft.com some seconds later. No button was pressed |
| pulldown-right, pulldown-left | after pulling down from the top edge, at the clock's side and at the other one |
| back-from-tabs | the page after going to the tabs and back |

`4-closed-change-frames.jpg`: to the tabs and back, 0.1 s between frames, still ones left out. It is from a film, which shows the camera as a black circle. The single pictures don't show it: closed, it is at x 399 to 436, y 29 to 66 points.
