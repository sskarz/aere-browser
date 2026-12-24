# Power of nine browsers (December 2026)

Two questions from the owner: how do all nine browsers compare on power, and why does Chrome not lose to Safari, which
is known for being easy on the battery? Aere, Chrome and Safari are measured; the other six are still to come.

## Results so far

Night of December 24, Mac mini (M5 Pro, macOS 27.3): Aere beta 48 (e790a313, a test copy), Safari 27.3, Chrome 159. Chip watts
above the browser's own idle, median of two runs and the range. All 18 runs counted.

| | Aere | Chrome | Safari |
|---|---|---|---|
| Idle itself | 0.13 (0.12 to 0.14) | 0.15 (0.12 to 0.16) | 0.16 (0.12 to 0.17) |
| Reading real sites | **0.56** (0.53 to 0.59) | 0.92 (0.91 to 0.93) | 0.83 (0.81 to 0.85) |
| YouTube, 1440p | 0.50 (0.48 to 0.51) | 0.60 (0.58 to 0.62) | 0.49 (0.46 to 0.52) |
| Local 1080p H.264 file | 0.49 (0.48 to 0.51) | **0.23** (0.21 to 0.25) | 0.48 (0.47 to 0.48) |
| Scrolling | 0.39 (0.36 to 0.42) | 0.39 (0.36 to 0.42) | 0.43 (0.42 to 0.44) |
| Two tab switches a second | 0.24 (0.24 to 0.25) | 0.20 (0.19 to 0.22) | 0.46 (0.45 to 0.48) |

- **Safari does beat Chrome where people spend their time**: 10 % less for reading, 18 % less for YouTube. Chrome wins the
  local file and nonstop tab switching, and the second was half of what the earlier comparison measured.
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
- **The local file** costs Aere and Safari twice what it costs Chrome, for the same CPU time (about 57 ms a second in the helpers)
  but 0.27 W of CPU power against 0.06. Both play it through WebKit. Cause not known; YouTube at 1440p, probably another codec, goes the
  other way.
- Some Aere and Safari runs started at 30 frames a second and others at 60, without Low Power Mode; Chrome never did. The reading mix
  and YouTube came out alike either way. Cause not known.

Raw data on the Mini: `~/aere-bench-stash/nine-browsers-20261224/`.

## What is measured

Chip power (`macmon`, CPU + GPU + Neural Engine; the screen isn't in it) of each phase above the same launch's own idle,
two rounds, the second in the opposite order. Page area 1160 x 850 for everyone, 45 s of rest after launch
(Safari 60 s more, before its window for the test is opened).

| Phase | What happens |
|---|---|
| idle | a long local page in view, before and after the rest |
| scroll | that page at 1000 px/s |
| switch | two local pages, two switches a second, above the same number of key presses that do nothing |
| clip | a local 1080p30 H.264 file: the same bytes for every browser |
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
| Firefox, Zen | fresh | their Standard setting: most trackers only in private windows; no ads |
| Helium, Ardia | fresh | yes, uBlock Origin built in |
| Dia | copy of the signed-in one | yes |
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
after any run and go on later. First `PARTS=trial BROWSERS="safari chrome firefox"` in its own `OUT`, to see that keys and
players work. The installed Aere may stay open: it isn't touched, and what it uses while a browser is measured
is in every record (`othersCpuMsPerS`). No agent may work in it meanwhile. Then:

```
tools/bench/chip_power.py $OUT/*-r[12]-* --label "Safari, normal window=safariwindow" --label "Safari, Cmd-1/2=safarikeys" \
  --label "Chrome, Ctrl-Tab=chromekeys" [--split scroll]
```

Frames of real sites stay on the Mac: they can show where it is.
