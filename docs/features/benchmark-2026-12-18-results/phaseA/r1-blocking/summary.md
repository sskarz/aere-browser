# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.377 W

## Page loads, first visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 1044 |
| cnn | 1694 |
| theverge | 466 |
| google | 559 |
| amazon | 2872 |
| reddit | 1924 |
| youtube | 1106 |
| maps | 1265 |
| github | 765 |
| airbnb | 1476 |
| all sites | 1185.5 (466–2872) |

## Page loads, repeat visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 955 |
| cnn | 1346 |
| theverge | 1285 |
| google | 779 |
| amazon | 1416 |
| reddit | 1345 |
| youtube | 541 |
| maps | 1047 |
| github | 202 |
| airbnb | 969 |
| all sites | 1008 (202–1416) |

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere |
| --- | --- |
| New tab → first paint (ms) | 152 (152–152, n=1) |
| x: new tab, Return → page's own FCP (ms) | 95 (95–95, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2921 (2921–2921, n=1) |

## Runs not fully valid

- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
