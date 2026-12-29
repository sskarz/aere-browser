# The Library pushes in (2026-12-27)

Sanskar: the page turn felt clunky; the Library should push the sidebar aside and stand beside it, snappier, with every change
animated. Picked from a mockup. What the Library lists is in [library-drawer-2026-12-14.md](library-drawer-2026-12-14.md).

## What happens

- The Library stands at the window's edge, on the sidebar's side, as tall as the window. As it comes in, the sidebar and the page go
  aside with it. It covers nothing and has no edge of its own.
- **The page keeps its size** and runs off the window's far edge: no website lays itself out again. Notices, toasts and their Undo
  stand in the part of the page that is in sight.
- The window's three buttons stay in their corner; the others of that row go with the sidebar. With a hidden sidebar the three come
  in with the Library.
- The sidebar beside it works on. Picking something for the page there (a tab, a chat, a project, a new Sketchbook, the reader)
  puts the Library away. A click on the page, Esc, ⇧⌘L, the back arrow and the shelf button close it.
- What opens at the page's far edge (⌘F, an answer about the page, the agent pane) puts the Library away first.
- In a small window the Library is narrower, down to 340 pt. Then:
  - A create button (New Note, New Sketchbook, New Capture) whose words don't fit beside the title is only its plus sign; the words
    stay in its tooltip and for VoiceOver. With room again they fade back in.
  - The title is always whole, and its red line ends with it.
  - History's three filters have smaller words and share the room evenly, so the words never run into each other.
- Hidden sidebar: the Library alone pushes the page. Slid in: it stays as long as the Library does. ⌘S while the Library is open
  folds the sidebar away beside it. On the right, all of it is mirrored; changing the side closes it.

## How

- `BrowserShell/LibraryPush.swift`: one number, `place`, from 0 (away) to 1 (in), on one spring. `BrowserRootView.layout()` adds
  `libraryPushOffset` to the sidebar's, header's and page's frames, on whole pixels, and the overlay's `drawerOffset` puts the drawer
  right behind them. Real frames, so a click lands on what is seen.
- The rail stands between the window's frame and the pane, so its longest names don't touch the frame.
- **The feel** (`AereMotion.Timing.LibraryDrawer`): in at damping 0.84 and 25 rad/s (about 3 points past its mark), out at 0.96 and
  28; 0.45 s at most. Closed or asked for again halfway, it goes on from there at its speed (`SplitSpringMath.Edge`).
- `Design/SpringClock.swift` is the display link, shared with the [downloads menu](downloads-menu.md). It steps 1/30 s at most, so
  a late first frame doesn't skip the start, and ends by itself in a window that draws no frames.
- The red loop and the title's wave draw as it comes. Another section: the old list fades, the new one comes up into its place, the
  loop glides (`InkSettle`).
- **Reduce Motion:** all is pushed aside at once and the Library fades. Without motion (a covered window, the test host) all of it is
  at once.

## Tests

`LibraryE2ETests+Push`: sidebar and page move by the same amount, the page's size and the window's buttons stay, turning round
halfway, the sidebar's clicks, ⌘S, hidden, on the right, Reduce Motion. `LibraryE2ETests+Smoke` and `+Drawer`: every way in and out.
`LibraryE2ETests+QA`: the smallest window.
