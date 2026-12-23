# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.359 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Chrome |
| --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 4257 (4257–4257, n=1) |
| Cold launch → window on screen (ms) | 2369.15 (481.3–4257, n=2) |
| Cold launch → restored tab painted (ms) | 481.3 (481.3–481.3, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 4241.1 (4241.1–4241.1, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 422.4 (422.4–422.4, n=1) |

