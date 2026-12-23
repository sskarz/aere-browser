# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.745 W

## Page loads, first visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 1029 |
| cnn | 1744 |
| theverge | 368 |
| google | 521 |
| amazon | 1641 |
| reddit | 524 |
| youtube | 1091 |
| maps | 1411 |
| github | 834 |
| airbnb | 1261 |
| all sites | 1060 (368–1744) |

## Page loads, repeat visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 940 |
| cnn | 1692 |
| theverge | 210 |
| google | 229 |
| amazon | 1438 |
| reddit | 486 |
| youtube | 609 |
| maps | 1013 |
| github | 235 |
| airbnb | 1118 |
| all sites | 774.5 (210–1692) |

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere |
| --- | --- |
| New tab → first paint (ms) | 151.2 (151.2–151.2, n=1) |
| x: new tab, Return → page's own FCP (ms) | 96.9 (96.9–96.9, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2900.1 (2900.1–2900.1, n=1) |

## Runs not fully valid

- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
