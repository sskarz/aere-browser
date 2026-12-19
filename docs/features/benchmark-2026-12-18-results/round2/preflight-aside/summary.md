# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.363 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aside |
| --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 4872 (4872–4872, n=1) |
| Cold launch → window on screen (ms) | 3465.65 (2059.3–4872, n=2) |
| Cold launch → restored tab painted (ms) | 2059.3 (2059.3–2059.3, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 4825 (4825–4825, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 2030.1 (2030.1–2030.1, n=1) |

