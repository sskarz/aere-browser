# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.389 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Ardia | Chrome | Zen | Helium | Aside |
| --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 501.9 (490.7–513.1, n=2) | 702.9 (489.5–2261.2, n=3) | 773.2 (740.3–779.4, n=3) | 1286 (1285.6–1307.3, n=3) | 749.3 (716.3–785.3, n=3) | 791.9 (790.1–2122, n=3) |
| Cold launch → window on screen (ms) | 469 (438–513.1, n=4) | 476.95 (434.3–2261.2, n=6) | 614.85 (457.1–779.4, n=6) | 1285.6 (1235–1307.3, n=3) | 599.8 (473.9–785.3, n=6) | 2073.4 (790.1–3198.4, n=6) |
| Cold launch → restored tab painted (ms) | 459.4 (454.7–464.1, n=2) | 463.1 (434.3–464.4, n=3) | 485.6 (457.1–489.4, n=3) | – (the restored tab did not paint within 20 s) | 478.4 (473.9–483.3, n=3) | 2084.7 (2062.1–3198.4, n=3) |
| New tab → first paint (ms) | 158.2 (158.2–158.2, n=1) | 183.5 (183.5–183.5, n=1) | 91.2 (91.2–91.2, n=1) | 130.7 (130.7–130.7, n=1) | 99.1 (99.1–99.1, n=1) | 112.3 (112.3–112.3, n=1) |
| Tab switch → shown (ms) | – | – | 72.4 (72.4–72.4, n=1) | – | 75.3 (75.3–75.3, n=1) | 74.2 (74.2–74.2, n=1) |
| New window → first paint (ms) | – | – | 99.2 (99.2–99.2, n=1) | – | 101.1 (101.1–101.1, n=1) | 114.8 (114.8–114.8, n=1) |
| Memory, 1 tab (MB) | 315 (315–315, n=1) | 339 (339–339, n=1) | 254 (254–254, n=1) | 1163 (1163–1163, n=1) | 419 (419–419, n=1) | 387 (387–387, n=1) |
| Memory, 10 tabs (MB) | 473 (473–473, n=1) | 763 (763–763, n=1) | 632 (632–632, n=1) | 1219 (1219–1219, n=1) | 773 (773–773, n=1) | 818 (818–818, n=1) |
| Memory, 20 tabs (MB) | 491 (491–491, n=1) | 994 (994–994, n=1) | 861 (861–861, n=1) | 1287 (1287–1287, n=1) | 992 (992–992, n=1) | 1024 (1024–1024, n=1) |
| Memory, back to 1 tab after 20 (MB) | 325 (325–325, n=1) | 411 (411–411, n=1) | 395 (395–395, n=1) | 1166 (1166–1166, n=1) | 457 (457–457, n=1) | 525 (525–525, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 391.3 (374.9–407.7, n=2) | 680.6 (472.2–2244.7, n=3) | 719.4 (701.7–745.8, n=3) | 1190.8 (1180.8–1218.6, n=3) | 721.1 (704–777.7, n=3) | 782.2 (767.3–2087.7, n=3) |
| x: cold launch (restore) → page's own FCP (ms) | 399 (398.3–399.7, n=2) | 416.6 (404.5–428.3, n=3) | 427.4 (419.9–450, n=3) | – | 438.6 (436.6–441.3, n=3) | 2024.1 (2014–3145.1, n=3) |
| x: new tab, Return → page's own FCP (ms) | 95.8 (95.8–95.8, n=1) | 82 (82–82, n=1) | 80.3 (80.3–80.3, n=1) | 67.3 (67.3–67.3, n=1) | 89.4 (89.4–89.4, n=1) | 95.9 (95.9–95.9, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) | 87.8 (87.8–87.8, n=1) | 93.5 (93.5–93.5, n=1) | – (never left the screen) | 89.2 (89.2–89.2, n=1) | 123.7 (123.7–123.7, n=1) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2904.8 (2904.8–2904.8, n=1) | 2896.1 (2896.1–2896.1, n=1) | 30.6 (30.6–30.6, n=1) | 2909.6 (2909.6–2909.6, n=1) | 35.3 (35.3–35.3, n=1) | 33.9 (33.9–33.9, n=1) |
| x: ⌘N → new window on screen (ms) | – | – (never seen) | 155.9 (155.9–155.9, n=1) | – | 132 (132–132, n=1) | 125.3 (125.3–125.3, n=1) |

## Runs not fully valid

- launch r1 aere : INVALID: error: RuntimeError("the link launch did not start: RuntimeError('aere-release-storage.sh wipe: error: the published Aere is running; quit it first')"); launch-link #0: RuntimeError('aere-release-storage.sh wipe: error: the published Aere is running; quit it first')
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- tabops r1 ardia : PARTIAL: switch #0: orange never seen; switch #1: green never seen; switch #2: orange already on screen before the action; switch #3: green never seen; switch #4: orange already on screen before the action; switch #5: green never seen; switch #6: orange already on screen before the action; switch #7: green n
- tabops r1 zen : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
