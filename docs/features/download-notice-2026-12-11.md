# Download notice: the slip flies into the Downloads button (2026-12-11)

Owner's report: "whenever something is downloaded, it's not apparent that the download button has the download at the bottom left, i'd like either a stronger attention animation that shows the download started happening, in progress, etc. and that it's accessible from that button on the bottom left. make it motion graphic designed in the Aere design language (scribbly, whimsical, etc.)."

The ring on the Downloads button (`download-activity-2026-12-10.md`) stays. Two pieces were added on top of it in `Features/PageTools/DownloadNotice.swift`:

## 1. The flight (`DownloadFlightView`, `aere.downloadFlight`)

When a download starts, the file pops out of the middle of the page as a dog-eared paper slip (about 37 × 48 pt at the start) (ink outline, checker shadow, its extension inked on it: `DownloadSlipPainter`; the extension fades as the done tick is drawn over it), hops with an overshoot and a puff of ink, then is thrown along a hand-drawn **dotted ink arc** into the Downloads button, spinning and shrinking; the trail is wiped up behind it. The button **gulps** it (`DownloadsActivityButton.gulp()`: a damped squash and stretch, 0.45 s).

| Time | What moves |
|---|---|
| 0 – 0.22 s | pop: scale 0 → 1.15 → 1, 9 pt hop, ink puff |
| 0.22 – 0.96 s | throw: S-curve along a quadratic arc that rises over the page, scale 1 → 0.52, a turn and a wobble; the dotted trail follows (the last half of the way stays visible) |
| 0.96 – 1.1 s | landing: the slip dives into the button and fades; the trail is wiped up; the button gulps and the tag springs out |

The view covers only the arc's bounds and is removed when the flight ends. It draws at the display's rate up to 60 fps for its 1.1 s (a slip crossing the window at 30 fps read as jumps); everything else in the notice stays at ≤ 30 fps.

## 2. The tag (`DownloadTagView`, `aere.downloadTag`, value `hidden` / `running` / `done`)

A compact Scribble card that **springs out of the button** (scale 0.35 → 1.08 → 1 about the tail's tip, with a small tilt that settles, 0.36 s) with a speech tail touching the button: the file's slip, "Downloading" (or "Downloading 3 files"), the name, a percentage and a red ink line that fills with the mean progress (a short red stroke chases along while the size is unknown). Its outline boils at 8 drawings a second while it is out. After 3.5 s it **folds back into the button** (0.2 s), not while the pointer is on it (1.2 s after the pointer leaves).

When the run lands (the last download stops and one of them finished in it, the same rule as the ring's landing) the tag springs out again, hops, a red **tick is drawn over the slip** and six red ink ticks burst; it says **Saved to Downloads** and the file's name (or "3 files"), and folds after 4.5 s, leaving the ring's red dot.

(Play-test 2026-12-13) The title names the folder the files went to: **Saved to Downloads** for the Downloads folder, **Saved to <folder>** when "Ask where to save" put them somewhere else ("Saved" when they went to several folders). A download that was running and **fails** (the server hangs up, the disk is full) springs the tag out as `failed`: **Download failed** and the file's name, no tick, no ink line, folding after 4.5 s; a file finishing in the same run still wins and stamps `done`. A failed download's cut-off file is removed (only a regular file, never a folder), as a cancel's always was, so nothing incomplete is left under the real name. Tests: `PrintSaveE2ETests.testAFailedDownloadLeavesNoPartialFileAndSaysSo`, `testTheDownloadTagNamesTheFolderTheFileWentTo`.

(2026-12-13) The tag also carries a button for one download: Pause while it runs, Resume once paused ("Paused"), Try Again after a failure; see `download-pause-retry-2026-12-13.md`.

(2026-12-27) Clicking the tag (or VoiceOver's press) opens the [recent downloads](downloads-menu.md), and the tag grows into them.

With the sidebar collapsed and not slid in, the tag waits at the page card's **bottom corner on the sidebar's side** with its tail pointing at the window edge the sidebar comes from, and the slip flies there.

## Rules

- **Who announces:** only the browser window in front (`AereAppController.currentBrowser`), and not while a card is laid over the window. Another window listing the same download keeps just the ring.
- **What is new:** `BrowserWindowController.announcedDownloadIDs` holds every download the window has looked at. Downloads already there when the window opened are not announced (first refresh primes it), nor those of another profile when a Space switch lists them.
- A file so small it finished before a refresh saw it running now counts as finished in the run (it lands; it used to land nothing). `downloadRunFinishedSomething` became `downloadRunFinishedIDs` so the done tag can name the files.
- **Motion gates** (`DownloadNoticeMotion`): Reduce Motion and the test hosts have no flight (it lands at once), no spring, boil, stamp or fold motion; the tag just appears and goes. A window not on screen (occluded, hidden) is treated the same. `timeOverride` on both views pins a frame for tests and recordings.
- Placement: `BrowserRootView.layoutDownloadTag` runs in every layout pass with that pass's sidebar and card rects, so the tag follows the collapse animation and a sidebar resize. The button's place is read from the sidebar's last layout as a distance from its right / bottom edges (it is anchored there), so the footer's layout code was not touched.

## Tests

`BrowserShellE2ETests+DownloadActivity.swift`:
- `testDownloadStartFliesIntoButtonAndTagFollowsItToDone`: a real slow download → one flight, one gulp, the tag `running` over the button with the file and `BIN`, its tail at the button; progress follows; a small file finishes and the slow one is cancelled → `done`, "Saved to Downloads", `aere-sample.txt`; pressing the tag opens the recent downloads in its place.
- `testDownloadTagSitsAtCardCornerWithSidebarCollapsedAndFoldsAfterHold`: collapsed sidebar → tail `.leading`, the tag inside the page card's bottom-left; it folds by itself after the hold.
- `testDownloadNoticeMotionCurves`: flight / spring / fold / gulp curves start and end at rest, the spring overshoots, badges.

The on-screen motion itself is not covered by the E2E tests (no clock under the host); it was checked by hand in the Dev build.
