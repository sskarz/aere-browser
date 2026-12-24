# Speed and power: what the 22 December benchmark showed, and what to measure

> Several numbers here were corrected the day after: see `../speed-and-power-2026-12-23/README.md`, "Corrections".

The clean run of 2026-12-22 (beta 44 against eight browsers; raw data on PR 195, `round3/`) left a few places where Aere
is behind Chrome. This is what the code and the recorded data say about each. "Measured" is from that run; "likely" has
not been tested.

| | Aere | Chrome | Safari |
|---|---|---|---|
| New tab, until its page shows | 153 ms | 90 | 181 |
| Switching tabs twice a second, whole Mac above idle | 1.74 W | 1.01 | 1.15 |
| Scrolling, whole Mac above idle | 0.79 W | 0.50 | 0.46 |
| Wakeups per second, 20 tabs, settled, tab sleep off | 101 | 46 (the six others: 36 to 53) | 284 |
| Speedometer 3.1 | 58.7 | 61.4 | 62.0 |

## Results, night of 22 to 23 December

New Mac mini, beta 45 (`db5c5831`) against the beta 46 code (`a74378de`), both built plain. Raw data and recordings are on
the Mini in `~/aere-bench-stash/speed46-20261223/`.

**New tabs and tab switching.** Four rounds each, order 45 46 46 45 45 46 46 45, 8 new tabs and 20 switches a round. Median
(lowest to highest single try), ms after the key press:

| | Beta 45 | Beta 46 | Difference |
|---|---|---|---|
| New tab, as the harness counts it | 152 (136 to 165) | 146 (132 to 167) | not clear, rounds overlap |
| Old page gone | 137 (118 to 158) | 121 (102 to 130) | not read by round |
| New page fully shown, fade over | 187 (169 to 206) | 158 (146 to 174) | about 29 ms sooner, rounds don't overlap |
| Tab switch | 110 (60 to 173) | 105 (55 to 169) | not clear |
| New window | 156 (138 to 166) | 155 (138 to 168) | not clear |

- The harness counts a page as shown partway through its fade, so it misses most of the gain. "Fully shown" was read from
  the 64 recordings, a measure added after they were made.
- The price: beta 46 shows the empty card for about 31 ms (14 to 51) before the page, in all 32 new tabs, and 4 of them
  had a nearly white frame in between. Beta 45 showed neither. Fixed after these runs: the old page covers the card until
  the new one has painted, 80 ms at most.
- The page reports its first paint at about 87 ms in both, and nothing in the window changes before about 120. The
  harness's clock flash, in a tab already open, also comes about 50 ms late, so much of that gap may be drawing and
  recording delay.

**Power.** Two rounds each (the third was dropped to free the Mini), ad blocking off, whole Mac in W:

| | As shipped | Fade off | Rounded corners off | Both off |
|---|---|---|---|---|
| Switching tabs twice a second | 2.45, 2.45 | 2.34, 2.56 | 2.43, 2.47 | 2.34, 2.38 |
| Scrolling | 1.83, 1.85 | 1.83, 1.90 | 1.75, 1.80 | 1.77, 1.78 |

- Idle is about 1.35 W. Fade and corners together cost about 0.09 W of the 1.10 W that switching adds; the corners about
  0.07 W of the 0.50 W that scrolling adds. So neither is likely to explain why Aere used more than Chrome (which
  did not run this night), and there is no reason in these numbers to give up the fade.
- One fade-off switching run (2.56) was probably disturbed. The fade does show in WindowServer: 88 ms of CPU a second, 48
  without it.
- `tccd`, `syspolicyd`, `loginwindow`, `trustd` and `launchservicesd` use about 150 ms of CPU a second while the harness
  switches tabs, and next to none at idle: probably the small program it starts for each key press. If so, the switching
  row is too high for every browser.
- Not comparable with the table above: no other browser ran, and ad blocking was off.

`freshskip` was not the old behaviour that night: it waited a fixed 80 ms before the fade, where beta 45 often began sooner.
It gave 180 ms for a new tab against 155, which overstates the gain. (It now fades in once painted, still not beta 45.) Compare with a build of the old code, as above.

The sections below were written before these runs.

## New tabs

Measured: the page's own first paint comes at 87 ms (Chrome 72), but it is on screen at 152. The rest is the tab-switch
blend: up to 80 ms of paint grace, then a 100 ms fade. A brand-new tab now skips the blend (from PR 229); a tab seen
before, one loaded in the background, a restored tab and a sleeping tab keep it. Likely result: 100 to 110 ms.

Look for: a flash of the empty card before the first paint, above all a white page under dark mode and the reverse.

## Power while switching tabs, and while scrolling

Measured, in one round only: Aere's own processes used the least energy of all the browsers during this test (17.5 mW;
Chrome 29.7, Safari 79.6), while the whole Mac's CPU and GPU power were higher. So the extra is spent outside Aere.
Likely WindowServer drawing the blend: two live pages, group opacity, and the card's rounded clip. The test switches
twice a second, so a fade is running for a good part of it; ordinary use has far fewer.

Scrolling shows the same pattern (own processes 19.1 mW, Chrome 16.5) with no fade running, which points at the rounded
clip. Both rows are one round, and idle readings of the nine browsers in the same run spread over about 0.2 W around
zero, so repeat them before acting.

The fade is a design choice (`state-blending-transitions.md`). It is not removed for tabs already seen without the
owner's say, with these numbers.

## Wakeups in the background

Measured: idle energy is 1.6 mW, level with Safari (1.5) and below every other browser, so little battery is at stake. With one tab
Aere has 58 wakeups a second and Safari 70. WebKit's display link runs on for 20 frames after each page update
(`DisplayLink.cpp`, `maxFireCountWithoutObservers`), so a page that updates once a second causes about 20 of them. Each
further hidden tab adds about 2 a second. The run had tab sleep off; as shipped, at most 10 background tabs stay loaded.
The one lever left is `WKPreferences.inactiveSchedulingPolicy`, which could break sites that must stay live in the
background.

## Page loads and Speedometer

- **Fixed here.** After every launch the blocking plan comes from a cache, and the cache did not say which sites each
  site-specific hiding shard is for. So every page got every site's hiding rules until all lists had been converted
  again. The cache now keeps those sites (`PlanCache.siteHidingDomains`, cache format 5).
- **Fixed here, from PR 229.** Procedural hiding rules run at most once per frame and not in hidden tabs, and embedded
  frames without a consent banner are only probed four times.
- **The benchmark may be too harsh.** It wiped Aere's data before every launch, so the lists were downloaded, converted
  and compiled during the measured minutes. Run it again with `--aere-keep-storage`.
- Page scripts are rebuilt on every navigation: median 2 ms, 90th percentile 9 ms, on the main thread. Worth caching per
  site only if `rebuild` below shows a gain.

## What to run

Mac mini only, quiet Mac, order A B B A, three rounds or more. The harness (`realworld.py`, `browserbench.py`,
`new-mini-run.sh`) is in `tools/bench`. Build one throwaway app with `probe-switches.patch` applied; it adds
`--perf-off=…` and is never merged.

The first two questions are scripted: `ab-night.sh` runs them (about two hours, new tabs first) and `ab-table.py` prints
the medians. They need `realworld-system-cpu.patch` on the harness, which adds the CPU time of every process on the Mac to
each power phase. The power runs all have ad blocking off, because its lists would be compiled during the measured minutes.

| Question | Compare | Read |
|---|---|---|
| Does the new-tab change work? | builds of the old and the new code (`freshskip` overstates it) | `tabops`: new tab shown, and the recordings |
| What costs power while switching and scrolling? | nothing off, `blend`, `clip`, `blend,clip` | `power`: switch and scroll phases, and `tools/bench/system_cpu.py` over the same span |
| Was the benchmark too harsh? | `--aere-keep-storage` on and off | Speedometer |
| What slows pages? | nothing off, `blocking`, `cookies`, `extcss`, `rebuild` | Speedometer, `loads` |
| Do hidden pages wake the Mac? | nothing off, `hiddenrun` | `idle`: wakeups by process |

The probe writes the default `inactiveSchedulingPolicy` and each navigation's script time to
`/tmp/aere-bench/aereperf.log`.
