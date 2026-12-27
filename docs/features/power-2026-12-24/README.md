# Power of nine browsers (December 2026)

Two questions from the owner: how do all nine browsers compare on power, and why does Chrome not lose to Safari, which
is known for being easy on the battery? Aere, Chrome and Safari were measured in the night of December 24, the other six on
December 26, with the first three once more that day as a check.

Mac mini (M5 Pro, macOS 27.3): Aere beta 48 (e790a313, a test copy), Safari 27.3, Chrome 159, Firefox 162.0.1, Zen 1.28b, Helium
0.23.4.1, Ardia 0.2.52, Dia 1.63.0, Aside 2.0.2651.161. Chip power only: the screen isn't in it, and this is not a MacBook.

## All nine

December 26. Chip watts above the browser's own idle. The lower six: median of two runs and the range. Aere, Chrome and Safari: one run.

| | Reading real sites | YouTube, 1440p | Scrolling | Two tab switches a second | Local 1080p H.264 file (c) | Idle itself |
|---|---|---|---|---|---|---|
| Aere | 0.60 (a) | 0.56 (a) | 0.31 | 0.21 | 0.48 (a) | 0.21 |
| Chrome | 0.85 | 0.52 | 0.30 | 0.26 | 0.12 | 0.24 |
| Safari | 0.83 (b) | 0.49 (b) | 0.34 | 0.40 | 0.48 (b) | 0.26 |
| Firefox | 1.08 (1.05 to 1.11) | 0.70 (0.66 to 0.73) | 0.43 (0.41 to 0.45) | 0.29 (0.25 to 0.33) | 0.27 (0.21 to 0.33) | 0.21 |
| Zen | 1.16 (1.16 to 1.16) | 0.95 (0.95 to 0.95) | 0.55 (0.53 to 0.58) | 0.32 (0.32 to 0.32) | 0.34 (0.32 to 0.37) | 0.22 |
| Helium | 0.56 (0.49 to 0.64) | 1.00 (0.83 to 1.16) | 0.72 (0.70 to 0.74) | 0.34 (0.34 to 0.34) | 0.41 (0.39 to 0.43) | 0.20 |
| Ardia | 0.62 (0.59 to 0.64) | 0.70 (0.68 to 0.72) | 0.52 (0.52 to 0.53) | 0.79 (0.78 to 0.81) | 0.30 (0.28 to 0.32) | 0.18 |
| Dia | 0.62 (0.54 to 0.69) | 0.72 (0.68 to 0.75) | 0.45 (0.40 to 0.50) | 0.57 (0.52 to 0.61) | 0.34 (0.28 to 0.40) | 0.19 |
| Aside | 0.96 (0.93 to 0.99) | 0.68 (0.65 to 0.71) | 0.44 (0.36 to 0.52) | 0.37 (0.34 to 0.39) | 0.26 (0.23 to 0.29) | 0.22 |

(a) Against the idle before the phases only. Another app was busy during the idle after them (0.33 W instead of 0.18), which would have
made Aere look better: 0.49, 0.49 and 0.40.
(b) From the first night: this part of Safari's repeat no longer fitted.
(c) **In doubt, to be measured again: don't quote the local file.** The test's own server sent it without a speed limit. In a later test on
the same Mac (PR 430, a bare WebKit view) WebKit then fetched 2.9 GB a minute and took 0.43 to 0.50 W in total, and 0.35 W at 20 Mbit/s. Chrome
fetched 66 MB and took 0.39 to 0.42 W without a limit; with one it wasn't measured. That explains a part of the gap here, not all of it.

- **Reading: two groups.** Helium, Aere, Ardia and Dia take 0.56 to 0.62 W; Safari, Chrome, Aside, Firefox and Zen 0.83 to 1.16. The Verge showed
  a moving ad in Chrome, Firefox, Zen and Aside that day and none in the low group, so ad blocking is probably a large part of it. Not separated.
- **YouTube:** Safari is lowest (b), with Aere and Chrome close behind; only Zen, Helium and Dia are clearly higher than those.
- **Scrolling and tab switches:** Aere, Chrome and, for scrolling, Safari are level. The medians of the other six are higher, clearly so for Zen,
  Helium and Ardia in scrolling and for Ardia, Dia and Aside in switching. Firefox is close to Chrome in both.
- **The local file** came out highest for Aere and Safari, four times Chrome's that day and twice on the first night. Part of that is the
  test's own doing (c); how much of a gap is left is open.
- **Ardia and Dia pay for tab switches in their own window**: 150 and 103 CPU ms a second above the keys alone, Chrome 39.

**How far to trust it.** Rounds of one browser differ by up to 0.16 W, Helium's YouTube by 0.33 (1.16, then 0.83; one of macOS's jobs ran a little
during the first). Gaps below about 0.15 W say little. Watts above idle from the two days don't belong in one table: Chrome came out 0.07 to 0.11 W
lower on the 26th in every phase but switching, because its idle was higher (0.24 instead of 0.15). With idle included, Chrome's two days
agree within 0.07 W, except for switching (0.49 against 0.36); Aere's YouTube and reading were 0.12 and 0.14 W higher on the 26th, the
run with the busy app. Read (b) with that in mind.

With idle included:

| | Reading | YouTube | Scrolling | Switching | Local file (c) |
|---|---|---|---|---|---|
| Aere | 0.90 | 0.74 | 0.47 | 0.43 | 0.66 |
| Chrome | 1.22 | 0.76 | 0.54 | 0.49 | 0.36 |
| Safari | 1.07 (b) | 0.65 (b) | 0.59 | 0.62 | 0.64 (b) |
| Firefox | 1.36 | 0.89 | 0.64 | 0.49 | 0.46 |
| Zen | 1.45 | 1.14 | 0.81 | 0.52 | 0.54 |
| Helium | 0.88 | 1.19 | 0.92 | 0.53 | 0.60 |
| Ardia | 0.90 | 0.89 | 0.68 | 0.98 | 0.49 |
| Dia | 0.88 | 0.89 | 0.65 | 0.74 | 0.51 |
| Aside | 1.40 | 0.92 | 0.66 | 0.60 | 0.49 |

Thirteen runs of the 26th don't count and were repeated: a question from macOS on screen, a busy Mac before the backdrop (below), a
sheet over the page, a zoomed page, a restart of the browser, or one of macOS's background jobs in the middle. Aside's second power run
waited 4 minutes before measuring instead of 45 seconds, because starting Aside
sets off macOS's Shortcuts indexing.

## First night: Aere, Chrome and Safari

Median of two runs and the range. All 18 runs counted.

| | Aere | Chrome | Safari |
|---|---|---|---|
| Idle itself | 0.13 (0.12 to 0.14) | 0.15 (0.12 to 0.16) | 0.16 (0.12 to 0.17) |
| Reading real sites | **0.56** (0.53 to 0.59) | 0.92 (0.91 to 0.93) | 0.83 (0.81 to 0.85) |
| YouTube, 1440p | 0.50 (0.48 to 0.51) | 0.60 (0.58 to 0.62) | 0.49 (0.46 to 0.52) |
| Local 1080p H.264 file (c) | 0.49 (0.48 to 0.51) | **0.23** (0.21 to 0.25) | 0.48 (0.47 to 0.48) |
| Scrolling | 0.39 (0.36 to 0.42) | 0.39 (0.36 to 0.42) | 0.43 (0.42 to 0.44) |
| Two tab switches a second | 0.24 (0.24 to 0.25) | 0.20 (0.19 to 0.22) | 0.46 (0.45 to 0.48) |

- **Safari does beat Chrome where people spend their time**: 10 % less for reading, 18 % less for YouTube. Chrome came out lower for the
  local file (c) and nonstop tab switching, and the second was half of what the earlier comparison measured. On the 26th Chrome's YouTube
  came closer to this Safari figure (0.52), but not with idle included (0.76 against 0.65).
- **Aere is lowest for reading.** The Verge showed a video ad in Chrome and Safari and none in Aere, so ad blocking is
  probably a good part of it. Not separated.
- **Safari's extra while switching is its own window.** CPU ms a second above the keys alone:

  | | window | pages | helpers | WindowServer |
  |---|---|---|---|---|
  | Aere | 35 | 9 | 19 | 78 |
  | Chrome | 35 | 12 | 27 | 52 |
  | Safari | 86 | 9 | 19 | 61 |
  | Safari, normal window | 193 | 35 | 22 | 76 |

  Pages and helpers cost what they cost in Aere, which uses the same WebKit, so it isn't the engine. What the window does in
  that time is not known (redrawing its toolbar and tabs, or a picture of the page, are guesses).
- **The test wasn't hard on Safari.** With ⌘1 and ⌘2 it took 0.43 W; a normal window took 1.00 W, more than the private one.
  Scrolling was the same in all three.
- **The local file** came out at twice Chrome's for Aere and Safari, for the same CPU time (about 57 ms a second in the helpers)
  but 0.27 W of CPU power against 0.06. Both play it through WebKit. Part of the cause is the test (c), the
  rest isn't known. YouTube at 1440p, probably another codec, goes the other way.
- Some Aere and Safari runs started at 30 frames a second and others at 60, without Low Power Mode; Chrome never did. The reading mix
  and YouTube came out alike either way. Cause not known.

Raw data on the Mini: `~/aere-bench-stash/nine-browsers-20261224/` and `nine-browsers-20261226/`.

## What is measured

Chip power (`macmon`, CPU + GPU + Neural Engine; the screen isn't in it) of each phase above the same launch's own idle,
two rounds, the second in the opposite order. Page area 1160 x 850 for everyone, 45 s of rest after launch
(Safari 60 s more, before its window for the test is opened).

On December 26 a plain window (`backdrop.swift`) stood behind the browser and covered every other app: other windows, most likely an
open Aere and a spinner, kept WindowServer busy.

| Phase | What happens |
|---|---|
| idle | a long local page in view, before and after the rest |
| scroll | that page at 1000 px/s |
| switch | two local pages, two switches a second, above the same number of key presses that do nothing |
| clip | a local 1080p30 H.264 file, sent without a speed limit (c) |
| YouTube | one embedded video, muted; YouTube picks the codec |
| mix | 150 s of reading Wikipedia, The Verge and GitHub in two tabs, 300 px every 3 s |

`chip_power.py <folders>` prints the table. `--split scroll` (or `switch`, `mix`, `video-clip`, `video-youtube`) says where the
work was done: the browser's own window, its pages, its helpers (GPU, network), WindowServer, which draws every window, or
the rest of the Mac. macOS gives watts for the whole chip only, so the split is in CPU time, next to the chip's CPU and GPU watts.

Work done is checked too, so that doing less can't look like using less. A phase is left out of the table when the pages saw
fewer than 90 % of the switches, moved less than half the distance asked for, or a video didn't play through. The table
also prints the distance, the clip's dropped frames and the frame rate at launch. The mix has no such check: look at its last
frames (`frames/*mix*.png`).

## How each browser is set

Everything as it ships, tab sleeping included (no default touches two tabs within a few minutes).

| Browser | Profile | Blocks ads and trackers |
|---|---|---|
| Aere | fresh | yes, its default lists |
| Safari | this Mac's own, private window | known trackers (private windows); no ads |
| Chrome | fresh | no |
| Firefox, Zen | fresh (Zen without its toolbar for pages served from this Mac) | their Standard setting: most trackers only in private windows; no ads |
| Helium, Ardia | fresh | yes, uBlock Origin built in |
| Dia | copy of the signed-in one; its question to become the default browser is answered with Not now | yes |
| Aside | fresh, signed out | no setting found |

Blocking matters in the mix, where The Verge has ads. It is part of what a person gets, so it stays on; idle, scroll, switch
and clip use local pages with nothing to block.

## Is the test hard on Safari?

What could be, and the run that checks it:

- **The private window.** The owner chose it so that extensions and pinned tabs stay out. `safariwindow` repeats the power
  phases in a new normal window. Real sites stay private, so nothing lands in the owner's history but this Mac's own test pages.
- **Its tab keys.** Safari was sent ⌃⇥ and ⌃⇧⇥, the others ⌘1 and ⌘2. `safarikeys` gives Safari ⌘1 and ⌘2, `chromekeys` gives
  Chrome ⌃⇥ and ⌃⇧⇥.
- **What was asked of it.** So far only scrolling without a pause and two tab switches a second, on local text. Nobody browses like
  that, and it has no video. That is what the clip, YouTube and the mix are for.

## Running it

`nine-browsers.sh <harness> <bench app>` on the Mac mini, alone: `PARTS=safari` about 2 h 15 min, `PARTS=rest` about 3 h 15 min. It can stop
after any run and go on later. `PARTS=again` runs Aere, Chrome and Safari once more, for when the others are measured on another day.

- First `PARTS=trial BROWSERS="safari chrome firefox"` in its own `OUT`, to see that keys and players work.
- Start `backdrop.swift` before and stop it after.
- macOS asks before the first start of a downloaded browser, and some browsers ask for the local network: a question on screen stops the
  runs until it is answered.
- macOS's own background jobs are not caught: look at each run's idle (0.10 to 0.30 W is normal).
- The installed Aere may stay open: it isn't touched, and what it uses while a browser is measured is in every record
  (`othersCpuMsPerS`). No agent may work in it meanwhile.

Then (add `$OUT/*-r3-*` on its own for the check runs):

```
tools/bench/chip_power.py $OUT/*-r[12]-* --label "Safari, normal window=safariwindow" --label "Safari, Cmd-1/2=safarikeys" \
  --label "Chrome, Ctrl-Tab=chromekeys" [--split scroll]
```

Frames of real sites stay on the Mac: they can show where it is.
