# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.639 W

## Page loads, first visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 1075 |
| cnn | 2025 |
| theverge | 334 |
| google | 499 |
| amazon | 1661 |
| reddit | 593 |
| youtube | 1091 |
| maps | 1151 |
| github | 1226 |
| airbnb | 1380 |
| all sites | 1121 (334–2025) |

## Page loads, repeat visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 840 |
| cnn | 1607 |
| theverge | 216 |
| google | n/a |
| amazon | 1523 |
| reddit | 507 |
| youtube | n/a |
| maps | 1115 |
| github | n/a |
| airbnb | n/a |
| all sites | 977.5 (216–1607) |

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere |
| --- | --- |
| New tab → first paint (ms) | 159.1 (159.1–159.1, n=1) |
| x: new tab, Return → page's own FCP (ms) | 101.4 (101.4–101.4, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2915.8 (2915.8–2915.8, n=1) |

## Runs not fully valid

- loads r1 aere : PARTIAL: google repeat: recording clock off by 108 ms; youtube repeat: recording clock off by 102 ms; github repeat: recording clock off by 107 ms; airbnb repeat: recording clock off by 114 ms
- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
