# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside | Aere |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| New tab → first paint (ms) | 184.3 (184.3–184.3, n=1) | 89.6 (89.6–89.6, n=1) | – | – | 92 (92–92, n=1) | 152.8 (152.8–152.8, n=1) | – | 90.7 (90.7–90.7, n=1) | 159.9 (159.9–159.9, n=1) |
| Tab switch → shown (ms) | 102.3 (102.3–102.3, n=1) | 70.7 (70.7–70.7, n=1) | – | – | 73.4 (73.4–73.4, n=1) | 92.5 (92.5–92.5, n=1) | – | 75.6 (75.6–75.6, n=1) | 79.6 (79.6–79.6, n=1) |
| New window → first paint (ms) | 189.3 (189.3–189.3, n=1) | 88.7 (88.7–88.7, n=1) | – | – | 90.9 (90.9–90.9, n=1) | 170.2 (170.2–170.2, n=1) | – | 109.5 (109.5–109.5, n=1) | 159.7 (159.7–159.7, n=1) |
| x: new tab, Return → page's own FCP (ms) | 114.2 (114.2–114.2, n=1) | 72.1 (72.1–72.1, n=1) | – | – | 78.2 (78.2–78.2, n=1) | 66.5 (66.5–66.5, n=1) | – | 83.4 (83.4–83.4, n=1) | 88.3 (88.3–88.3, n=1) |
| x: ⌘T → new tab shown (ms) | 144.7 (144.7–144.7, n=1) | 90.5 (90.5–90.5, n=1) | – | – | 91.3 (91.3–91.3, n=1) | 86.3 (86.3–86.3, n=1) | – | 94.7 (94.7–94.7, n=1) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 91.9 (91.9–91.9, n=1) | 33.7 (33.7–33.7, n=1) | – | – | 38 (38–38, n=1) | 34.8 (34.8–34.8, n=1) | – | 35.5 (35.5–35.5, n=1) | 60 (60–60, n=1) |
| x: ⌘N → new window on screen (ms) | 189.4 (189.4–189.4, n=1) | 141.7 (141.7–141.7, n=1) | – | – | 119.3 (119.3–119.3, n=1) | 116.3 (116.3–116.3, n=1) | – | 129.7 (129.7–129.7, n=1) | 2411.6 (2411.6–2411.6, n=1) |

## Runs not fully valid

- tabops r1 firefox : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows firefox-84185-735154000-t2")
- tabops r1 zen : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows zen-84185-178969000-t2")
- tabops r1 helium : PARTIAL: switch #3: recording clock off by 101 ms
- tabops r1 dia : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows dia-84185-448586000-t1")
- tabops r1 aere : PARTIAL: newwindow #1: recording clock unchecked (no flash seen); newwindow-ui #1: recording clock unchecked (no flash seen); newwindow #2: recording clock unchecked (no flash seen); newwindow-ui #2: recording clock unchecked (no flash seen); newwindow #3: recording clock unchecked (no flash seen); newwindow
