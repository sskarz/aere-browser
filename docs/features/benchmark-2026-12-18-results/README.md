# Benchmark results, night of 2026-12-18 (Mac mini, macOS 27.2.1)

Plan and runbook: [../benchmark-2026-12-18-plan.md](../benchmark-2026-12-18-plan.md).

- `browserbench/` — Speedometer 3.1 ×3, JetStream 3.0 ×1, MotionMark 1.3.2 ×1 (60 fps), 02:39–03:40 PT.
  `summary.md` is the harness's table; **read `notes/speedometer-checked-by-eye.md` with it**: two Chrome Speedometer
  runs were misread by OCR (r1 17.2 → really 77.2; r3 no score → really 77.1). `speedometer-scores-montage.png` shows
  all 15 result screens. Result screenshots / frames / videos stay on the Mac mini under /tmp/aere-bench/2026-12-18.
- `realworld/` — 03:40–06:26 PT, plan coldstart:2,loads:1,workflows:1,video:1,tabs:1 (video 360 s). Cold starts,
  loads and the 20 workflow runs are the results; **its video and tabs tables are superseded** by the two re-runs below.
  - Loads: rows marked PARTIAL are single loads whose recording clock was 101–112 ms off (the rule is ≤ 100 ms);
    those cells are n/a, the rest count.
  - Workflows: all 20 VALID. `realworld/frames/` has every workflow's end frame (JPEG copies, 1600 px). Checked by eye:
    reading, news and maps reached the same state in all 5 browsers (maps: the Times Square place panel; Aere and
    Safari also show Google's "Use Google Maps in Chrome" card, the Chromium browsers don't). **Shopping: Dia got
    Amazon's "Sorry! Something went wrong on our end" 503 page** (`r1-dia-shopping.jpg`), so Dia's shopping row (4.7 CPU s,
    576 MB) measured an error page and should be excluded; Aere, Safari, Chrome and Ardia show real "coffee maker"
    results. No captcha or sign-in wall in any frame.
  - Video (original): all 5 runs measured YouTube's "Video player configuration error / Error 153" page, not playback
    (`realworld/frames/*-video-end-error153.jpg`): the embed URL opened as a top-level page has no embedding origin.
  - Tabs (original): only Safari VALID. Aere, Chrome, Ardia and Dia each raised macOS's "Allow … to find devices on
    local networks?" alert while opening the 30 tabs; it took the front and the harness stopped input.
- `realworld-tabs-retry/` — 06:32–07:14 PT, tabs:1 for Aere, Chrome, Ardia, Dia after I answered **Don't Allow** on
  the four alerts (06:35, `notes/actions.txt`). All 4 VALID. Safari's tabs row stays in `realworld/`. Its idle
  baseline read 1.777 W (main run 1.375 W; I ran a self-test during it), so compare CPU s / energy / memory across the
  two folders, not "power above idle".
- `realworld-video-retry/` — 07:15–07:43 PT, video:1 for all 5 at **240 s** (not 360: the morning deadline), with
  realworld.py playing the same embed inside a local page (`/video`, commit f38e1c7). All 5 VALID; every end frame
  shows the video playing at the same point (`realworld-video-retry/frames/`). Idle baseline 1.638 W.
- `notes/` — versions and sources (`versions.md`), what was quit / changed on the Mac, the skipped nightly test run,
  Time Machine / screen sharing / power notes (`session-notes.md`), the preflight checks, the night script and its log.

Browsers: Aere 1.0.0 beta 37 (971, published), Safari 27.2 (private window), Chrome 159.0.8154.113, Ardia 0.2.51,
Dia 1.62.2 (signed-in template profile). **Zen was not run**: Zen.app still carries the quarantine flag from its
Homebrew install, so its first launch raised macOS's "downloaded from the Internet — open it?" prompt, which only the
owner may answer. Harness at the measured run: commit 04abd8d (its Speedometer "outvote" rule was reverted in e276c4d
after it accepted the r1 Chrome misread).

JetStream runs with `?startDelay=2000` (the harness's choice; the page labels the run "non-standard parameters").
MotionMark's Multiply is at its tile cap (8325) in four browsers, so every run is "partial" and the 8-test mean is n/a;
the like-for-like mean over the 6 tests valid everywhere is in the summary.
