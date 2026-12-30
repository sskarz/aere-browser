# Smooth transitions: nothing pops in or out (2026-12-24)

The owner: "Toggling the right sidebar doesn't have any animation. Look into all the different state transitions we have
throughout the browser and make sure they have smooth animations." Of two mockups he picked **Ink spring**, the feel
[Split View](split-spring.md) has. Before this the project page's right panel, and most of what is listed here, was instant.

## What moves

| Change | Motion |
|---|---|
| The right panel (⌥⌘P), an artifact beside the chat, the pages column | Slides in from the card's edge, about 5 % past its mark, and settles in half a second; out the same way. The chat's column glides to its new middle; lines that wrap anew cross-fade. |
| The panel fills the page (⤢) and goes back | Its left edge runs over the page and stops there (what is at its edges would leave the card past the mark); its buttons stay where they are. |
| Threads, Context and Artifacts; a thread opened in the panel and ‹ | The old list goes 36 pt one way and the new one comes from the other; the tab's underline is written again. |
| Rows that come, go or change places (threads, Resolved folded, a filter, the sidebar, Favorites, Spaces, projects) | The ones that stay glide, new ones come in, gone ones fade where they were. |
| The Library | Comes in at the window's edge and pushes the sidebar and the page aside ([more](library-push.md)). |
| Recent downloads | Open out of the shelf button, or the download's note grows into them ([more](downloads-menu.md)). |
| Tabs \| Agents | The switch's ink face slides, each word turning as it passes; the list goes along. Not when the Space changes: another Space simply is on its own side. |
| Now playing, the update card, developer bar, page tools | Rise in or sink out; the list between them makes room. |
| A web page, the start page, a chat, a Sketchbook or a note in the page card; another project's page | Cross-fade (0.13 s). |
| A chat's new message, step or card | Comes in from just below and pushes the rest up. Steps unfold and fold. |
| A new chat's first message | The box springs from the middle to its place, no further past it than the gap round it; the heading fades. |
| A permission card, the plan, queued messages, the chat's menus, the Ask card, a page's dialogs | Come in, go out, and what is round them makes room. |

Not moved, on purpose: text that streams in and a message box that grows with what is typed (both are being read), a window or
panel being resized, a Space switch (it has its own slide). Split View to a chat or a Sketchbook is still a cut.
Reduce Motion: things fade (at most 0.1 s), nothing moves.

## How

- **`InkSettle`** (`Design/InkSettle.swift`, tokens in `AereMotion.Timing.InkSettle`): note where things are
  (`place(of:)`), make the change and lay out, `glide` each view from its old place, `arrive` or `fadeIn` what is new (`grow` it out of a point), let an
  `InkGhostView` `leave` for what is gone, `start()`. Four feels: `.page` (0.98: no overshoot) for a panel that fills the page, `.far` (0.80) for the message box on its way down, `.panel` (damping 0.70, 20 rad/s, 0.55 s) for what is as tall as
  the page, `.quiet` (0.86, 24 rad/s, 0.34 s) for the rest.
- **The model never waits.** Frames, hidden flags and accessibility are final at once. Only layers move, on keyframes of a
  closed-form spring, so the render server plays them. A run cut short leaves the final picture.
- **Interruptions** go on from where a view is, at its speed.
- **Ghosts** are pictures (`InkPicture`), take no clicks and are hidden from accessibility. A web page can't be pictured: its
  live view fades over what comes next, as in the tab blend.
- **Past its mark** a panel stretches the few points to the card's edge, so no paper shows beside it.
- **Lists:** `InkRows` for table views, `InkPlaces` for a few views that a change makes anew, known by what they stand for,
  `MachineCurtain` for a block of rows that folds (the sidebar's machines).
- **Where it is wired:** `ProjectDeskView.settling`, `ProjectThreadsPanel.swapping`, `WebViewHostContainerView.fading`,
  `SidebarMotion.swift` and `AgentPaneMotion.swift` (both compare one layout with the last, so a new part moves without a call).
- **Gates:** `ToastMotion.plan(for:)`: none in the test host without `AereMotion.durationOverride`, nor in a window out of sight.

A new thing that opens, closes or switches uses `InkSettle` too, with the feel of its size.

**Cue** ([cue-mascot.md](cue-mascot.md)) has springs of his own for his poses, and takes the message box's when it carries him.

## While something is on its way (2026-12-24)

- **A sleeping tab wakes** (`BrowserShell/WakingPage.swift`). When an unused tab goes to sleep Aere keeps a picture of its page:
  in memory only, one pixel a point, JPEG (0.1-0.2 MB), the newest 24, none under memory pressure. Selected again, that picture
  is there at once and fades off the page when WebKit has painted it. It takes the clicks meanwhile, and stays 10 s at most.
  Without one (a relaunch, a tab unloaded for memory) the old page stays up to 0.5 s as before, then the card is plain and the
  page fades in. The pictures go with their tab, with Clear Browsing Data and Forget This Site, and when the page loads again
  (a tab left before its page was there keeps its picture until the page has been seen, if the address is still the same).
  Switched away from before the page is there, the picture leaves with it (the page under it is blank). It goes at once when the
  load is stopped or the page has something to say (an error, a prompt).
- **A saved chat clicked before the agents are known** (just after a launch): its page is up at once, with its name and an empty
  message box, and it opens when they are (`AgentPaneController.chatOnItsWay`). Anything picked meanwhile goes first.
- **A Space with a Sketchbook slides in** beside the page that leaves: the canvas and the push's pane clip what they draw (the
  board's paper covered the whole card from the first frame).
- **The sidebar slides on whole pixels**, like the card's push: text drawn in the middle of a slide kept a part of a pixel, and
  jumped by it at landing.

## Tests

- `InkSettleUnitTests`: every feel settles, hand-over without a jump, no paper at the card's edge.
- `AgentPaneE2ETests+Motion`: the panel in, out, interrupted, full page, resized in the middle, on the real clock; a chat's new
  rows and menus; the sidebar's sides. After each, no ghost and no animation is left.
