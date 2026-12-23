# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.96 W

## Page loads, first visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | 1075 |
| cnn | n/a |
| theverge | 330 |
| google | n/a |
| amazon | n/a |
| reddit | 591 |
| youtube | 1190 |
| maps | 1144 |
| github | 940 |
| airbnb | 1760 |
| all sites | 1075 (330–1760) |

## Page loads, repeat visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere |
| --- | --- |
| wikipedia | n/a |
| cnn | n/a |
| theverge | n/a |
| google | 210 |
| amazon | 1435 |
| reddit | 488 |
| youtube | 544 |
| maps | 1081 |
| github | 235 |
| airbnb | 1112 |
| all sites | 544 (210–1435) |

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere |
| --- | --- |
| New tab → first paint (ms) | 162.8 (162.8–162.8, n=1) |
| x: new tab, Return → page's own FCP (ms) | 98 (98–98, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2908.1 (2908.1–2908.1, n=1) |

## Runs not fully valid

- loads r1 aere : PARTIAL: wikipedia repeat: recording clock off by 114 ms; cnn first: recording clock off by 107 ms; cnn repeat: recording clock off by 102 ms; theverge repeat: recording clock off by 106 ms; google first: recording clock off by 103 ms; amazon first: recording clock off by 113 ms
- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
