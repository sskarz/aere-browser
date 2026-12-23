# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.346 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Helium |
| --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 2714.5 (2714.5–2714.5, n=1) |
| Cold launch → window on screen (ms) | 1600.7 (486.9–2714.5, n=2) |
| Cold launch → restored tab painted (ms) | 486.9 (486.9–486.9, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 2696.7 (2696.7–2696.7, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 445.8 (445.8–445.8, n=1) |

