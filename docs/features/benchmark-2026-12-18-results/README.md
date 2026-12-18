# Benchmark results, night of 2026-12-18 (Mac mini, macOS 27.2.1)

Plan and runbook: [../benchmark-2026-12-18-plan.md](../benchmark-2026-12-18-plan.md).

- `browserbench/` — Speedometer 3.1 ×3, JetStream 3.0 ×1, MotionMark 1.3.2 ×1 (60 fps), 02:39–03:40 PT.
  `summary.md` is the harness's table; **read `notes/speedometer-checked-by-eye.md` with it**: two Chrome Speedometer
  runs were misread by OCR (r1 17.2 → really 77.2; r3 no score → really 77.1). `speedometer-scores-montage.png` shows
  all 15 result screens. Result screenshots / frames / videos stay on the Mac mini under /tmp/aere-bench/2026-12-18.
- `realworld/` — 03:40–06:26 PT, plan coldstart:2,loads:1,workflows:1,video:1,tabs:1 (video 360 s). Read with these
  caveats:
  - **Video: all 5 runs measured an error page, not playback.** The YouTube embed URL opened as a top-level page now
    shows "Video player configuration error / Error 153" in every browser (no embedding origin), so the video table
    (near-zero energy, negative power above idle) is not a playback measurement. realworld.py now plays the embed
    inside a page of ours (`/video`); the suite was re-run as `realworld-video-retry/` (see below).
  - **Tabs: only Safari is valid.** Aere, Chrome, Ardia and Dia each raised macOS's "Allow … to find devices on local
    networks?" alert while opening the 30 tabs; it took the front and the harness stopped input (INVALID). I answered
    Don't Allow on all four at 06:35 (`notes/actions.txt`) and re-ran those four as `realworld-tabs-retry/`.
  - Workflows: Dia's shopping run got Amazon's "Sorry! Something went wrong" (503) page, so Dia's shopping row is an
    error page (4.7 CPU s vs 22–32 for the others); every other workflow end frame shows the real page.
  - Loads: rows marked PARTIAL are single loads whose recording clock was 101–112 ms off (the rule is ≤ 100 ms);
    those cells are n/a, the rest count.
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
