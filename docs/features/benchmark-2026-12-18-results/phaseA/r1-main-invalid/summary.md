# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 4.364 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere |
| --- | --- |
| New tab → first paint (ms) | 177.6 (177.6–177.6, n=1) |
| x: new tab, Return → page's own FCP (ms) | 112.1 (112.1–112.1, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 2892.6 (2892.6–2892.6, n=1) |

## Runs not fully valid

- loads r1 aere : INVALID: error: lost the start page after wikipedia: RuntimeError('input key: frontmost app is pid 519, not 44605: input stopped')
- tabops r1 aere : PARTIAL: switch #0: orange never seen; switch #1: green already on screen before the action; switch #2: orange already on screen before the action; switch #3: green already on screen before the action; switch #4: orange already on screen before the action; switch #5: green already on screen before the action
