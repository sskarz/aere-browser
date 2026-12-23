# Phase A (attribution), stopped early on 19 Dec 2026

The question: which of five suspects slows Aere's page loads and its new tab? It used one Dev build of origin/main
(d293485d, beta 43) with a throwaway launch switch `--perf-off=<name>` (`patches/perf-probe-switches.patch`):

| Variant | What is switched off |
|---|---|
| main | nothing |
| extcss | the extended-CSS (ad-hiding) user script |
| cookies | the cookie-banner user script |
| clip | the card's rounded-corner clip (`masksToBounds`) |
| rebuild | the user-script rebuild on every navigation (scripts stay installed) |
| blocking | content blocking (filter lists and rule lists) |

Each chunk runs `realworld.py --browsers aere --plan loads:1,tabops:1`: the 10 real sites, first and repeat visits,
plus Ardia's new-tab row. The plan was 3 rounds (forward, reversed, forward), then a Speedometer 3.1 A/B of main vs
cookies. **Sanskar stopped it at 10:48 PT after round 1**, because the Mac mini is being replaced today.

## What came back (round 1 only, n = 1 load per site and visit; 5 new tabs per variant)

See `partial-table.md`. The main and clip page loads were cut short after the first site: another app (Finder, then
Universal Control) took focus, and the harness stops typing when that happens. **There is no valid main baseline for
page loads**, so no load number here can yet be credited to a suspect. The new-tab row ran for all six variants:

- new tab → paint: main 178 ms; with any suspect off, 151–163 ms. The page's own FCP is 95–112 ms.
- The gap between the page's FCP and the paint on screen is about 55–65 ms in every variant. The suspects do not
  explain it.
- The likely cause, from reading the code: the tab-switch blend in `WebViewHostContainerView.show(tab:)`. It keeps
  the incoming page at opacity 0 until `pageIsPainted` (not loading, or `estimatedProgress >= 0.5`), or for up to
  `tabPaintGrace` (80 ms), then fades it in over `tabSwitch` (100 ms). The probe patch has a `blend` switch for this,
  but it was never built or measured.
- The recording-clock check (`syncLagMs`, the black flash's paint as the page reports it vs as recorded) reads
  74–94 ms for Aere. Many loads sit near or above the harness's 100 ms validity limit, so the summaries mark them
  PARTIAL. That is the same page-painted-to-on-screen delay.
- `aereperf.log`: per-navigation `applyBlocking` costs ~0.05 ms; the user-script rebuild costs 0.2–12 ms.

## Next time

Rerun the full plan from `run.sh` on the new Mac mini, after rebuilding the probe with
`patches/perf-probe-switches.patch` on main. Add a `blend` variant. Keep the pointer off the machine while it runs.
