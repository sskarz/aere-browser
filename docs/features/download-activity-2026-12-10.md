# Download activity on the Downloads button + tooltips that follow relabels (2026-12-10)

Owner's report: "when I download something, there is no indication that the download is happening or progress", and a finished download's folder button said **Cancel Download** on hover.

## 1. The Downloads button shows what downloads are doing

`DownloadsActivityButton` (`Features/PageTools/DownloadActivity.swift`) replaces the plain `ScribbleIconButton` at `SidebarView.downloadsButton` (same id `aere.downloadsButton`, same place in the footer, same click → Downloads card). It draws the arrow and tray itself and one of three states, chosen by `DownloadActivity.summarize(_:seenIDs:)` over the downloads **this window lists** (`BrowserWindowController.listsDownload`: the profile in front; an incognito window only its own):

| State | Drawn | Accessibility value / tooltip |
|---|---|---|
| `idle` | the plain glyph (`ScribbleIconButton.draw`) | `idle` / "Downloads" |
| `downloading(count, progress)` | a faint hand-drawn ring around the arrow; red accent ink fills it clockwise from 12 o'clock with the **mean progress of the running downloads whose size is known** (a plain mean: each download counts the same, whatever its size); while none knows its size a 0.28-turn red stroke chases round (1.3 s a turn); the arrow keeps dropping into its tray (0.9 s a drop, fades in at the top, out at the tray); the ring boils at 8 drawings a second | `downloading` / "Downloading — 42 %", "Downloading 3 files…" |
| `unseen(count)` | the glyph plus a small red dot at the top right | `unseen` / "Downloads — 1 new file" |

When the last running download stops and at least one download finished during that run, the button **lands** once (0.6 s): the ring closes in red and five ink ticks fly out and fade (`landingRequests` counts landings for tests). Finished downloads count as seen once a Downloads card lists them (all listed finished items, also those past the card's 8 rows; per window, so another window keeps its dot) (`DownloadsCard.onSeen` → `BrowserWindowController.markDownloadsSeen`, also while the card stays open), which clears the dot.

Wiring: `BrowserWindowController.downloadActivityBinding` is an `ObservationLoop` over `refreshDownloadActivity()`, which reads every item's `status` and `progress`, so it re-runs as they change; `refreshSelection()` also calls it (the listed profile follows the Space in front); `windowWillClose` cancels it. `seenDownloadIDs` is per window and memory only, like the Downloads list itself.

Motion rules (as the rest of Scribble): a 30 fps `Timer` runs only while something moves **and** the button is in a window that is visible (`occlusionState`), not hidden; it stops by itself after a landing. Reduce Motion and the XCTest host draw the same states as stills (arrow resting, no chase, boil or burst; no landing burst at all); `DownloadsActivityButton.ticksUnderTests` lets a test opt in. `isClockRunning` and `tickCount` are for tests.

The Downloads card's row also gained a faint hand-drawn track under its red progress line, so a download whose size is unknown ("Downloading…") still shows a line.

Not done: with the sidebar collapsed the button is hidden with the sidebar, so a download started then shows nothing until the sidebar is revealed (a floating indicator was left out on purpose; candidate follow-up).

## 2. "Cancel Download" on a finished download (#1413)

`ScribbleIconButton.init` set `toolTip = label` once. `DownloadRowView.update()` relabels its action button through `ScribbleLabels.identify(…, label: "Show in Finder")` when the download finishes, which changes the accessibility label only, so the hover tooltip kept "Cancel Download".

Fix at the source: `ScribbleIconButton` and `ScribbleToggle` override `setAccessibilityLabel(_:)` and move the tooltip along **when the tooltip was mirroring the old label** (or was nil). A tooltip set on purpose to something else ("Reader (⇧⌘R)", "New Space or Profile", "Reload (⌘R)") stays.

Audit of every `toolTip` / relabel in the app: the same stale tooltip was also on the sidebar mini-player's Play / Pause and Mute / Unmute (`MediaControlsView`), the miniplayer HUD's Play / Pause and Mute / Unmute (`MiniplayerPanel`), and the update card's Close / Cancel (`UpdateCardView`) — all fixed by the same override, no call-site change. Places that already set both (tab row mute, reload / stop, translate, Listen to Page's play / pause) are unchanged. Text buttons (`ScribbleNSButton`) have no tooltip, so their relabels are fine.

## Tests

`BrowserShellE2ETests+DownloadActivity.swift`:
- `testDownloadsButtonShowsActivityAndFinishedRowSaysShowInFinder`: a real slow download → `downloading` with a "%" tooltip and no clock under the host; a small one finishes while the slow one runs (still `downloading`); cancelling the slow one → one landing (the small one finished in that run), `unseen`, "Downloads — 1 new file"; opening the card → `idle`; the finished row's `aere.downloadRevealButton.<name>` tooltip and label are "Show in Finder". Then a second run that only ends in a cancel goes back to `idle` with no landing.
- `testIconButtonTooltipFollowsRelabelButKeepsACustomTooltip`: relabels through `setAccessibilityLabel` and `ScribbleLabels.identify` move the tooltip; a custom tooltip stays; `ScribbleToggle` too.

Built with `build-for-testing`; the tests were not run in this change (owner: review first). Untested: the on-screen animation itself (the clock never runs under the test host), real occlusion.

## Lessons

- **#1413** A tooltip copied from the label at init goes stale on the first relabel; keep them in one setter (`setAccessibilityLabel`) instead of setting both at each call site.
- **#1414** An activity indicator that lands must not leave a landing pending when there is no motion: without a running clock nothing would clear it and the idle button would keep drawing the custom face. `beginLanding()` sets `landingStart` only when the clock may run. Review follow-up: a landing cut short (window hidden or occluded, sidebar folded away within the 0.6 s) used to keep `landingStart` with no clock, holding the landing face in `.idle`; `updateClock()` now drops a landing whenever the clock may not run, and `draw` reads `isLanding`, not `landingStart`. A landing also needs something to have finished in the run (`BrowserWindowController.refreshDownloadActivity`: `runningDownloadIDs` + `downloadRunFinishedSomething`): a cancel, a failure or a switch to another profile's Space ends the run without a burst.
