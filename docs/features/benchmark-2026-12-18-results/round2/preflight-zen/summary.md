# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.389 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Zen |
| --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 2292.1 (2292.1–2292.1, n=1) |
| Cold launch → window on screen (ms) | 2076.7 (2076.7–2076.7, n=1) |
| Cold launch → restored tab painted (ms) | – (the restored tab did not paint within 20 s) |
| x: cold launch (link) → page's own FCP (ms) | 1538.2 (1538.2–1538.2, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
