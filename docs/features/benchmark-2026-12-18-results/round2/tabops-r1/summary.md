# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.448 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Ardia | Chrome | Zen | Helium | Aside | Aere |
| --- | --- | --- | --- | --- | --- | --- |
| New tab → first paint (ms) | 183.5 (183.5–183.5, n=1) | 91.2 (91.2–91.2, n=1) | 130.7 (130.7–130.7, n=1) | 99.1 (99.1–99.1, n=1) | 112.3 (112.3–112.3, n=1) | 158.2 (158.2–158.2, n=1) |
| Tab switch → shown (ms) | – | 72.4 (72.4–72.4, n=1) | – | 75.3 (75.3–75.3, n=1) | 74.2 (74.2–74.2, n=1) | – |
| New window → first paint (ms) | – | 99.2 (99.2–99.2, n=1) | – | 101.1 (101.1–101.1, n=1) | 114.8 (114.8–114.8, n=1) | – |
| x: new tab, Return → page's own FCP (ms) | 82 (82–82, n=1) | 80.3 (80.3–80.3, n=1) | 67.3 (67.3–67.3, n=1) | 89.4 (89.4–89.4, n=1) | 95.9 (95.9–95.9, n=1) | 95.8 (95.8–95.8, n=1) |
| x: ⌘T → new tab shown (ms) | 87.8 (87.8–87.8, n=1) | 93.5 (93.5–93.5, n=1) | – (never left the screen) | 89.2 (89.2–89.2, n=1) | 123.7 (123.7–123.7, n=1) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2896.1 (2896.1–2896.1, n=1) | 30.6 (30.6–30.6, n=1) | 2909.6 (2909.6–2909.6, n=1) | 35.3 (35.3–35.3, n=1) | 33.9 (33.9–33.9, n=1) | 2904.8 (2904.8–2904.8, n=1) |
| x: ⌘N → new window on screen (ms) | – (never seen) | 155.9 (155.9–155.9, n=1) | – | 132 (132–132, n=1) | 125.3 (125.3–125.3, n=1) | – |

## Runs not fully valid

- tabops r1 ardia : PARTIAL: switch #0: orange never seen; switch #1: green never seen; switch #2: orange already on screen before the action; switch #3: green never seen; switch #4: orange already on screen before the action; switch #5: green never seen; switch #6: orange already on screen before the action; switch #7: green n
- tabops r1 zen : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
