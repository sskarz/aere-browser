# Benchmark results, night of 2026-12-18 (Mac mini, macOS 27.2.1)

Plan and runbook: [../benchmark-2026-12-18-plan.md](../benchmark-2026-12-18-plan.md).

- `browserbench/` — Speedometer 3.1 ×3, JetStream 3.0 ×1, MotionMark 1.3.2 ×1 (60 fps), 02:39–03:40 PT.
  `summary.md` is the harness's table; **read `notes/speedometer-checked-by-eye.md` with it**: two Chrome Speedometer
  runs were misread by OCR (r1 17.2 → really 77.2; r3 no score → really 77.1). `speedometer-scores-montage.png` shows
  all 15 result screens. Result screenshots / frames / videos stay on the Mac mini under /tmp/aere-bench/2026-12-18.
- `realworld/` — added when that run finishes (started 03:40 PT, plan coldstart:2,loads:1,workflows:1,video:1,tabs:1).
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
