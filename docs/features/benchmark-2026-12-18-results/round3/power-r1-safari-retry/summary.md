# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.478 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Safari |
| --- | --- |
| Power, idle, window in view (Mac above idle) (mW) | -94 (-94–-94, n=1) |
| Power, idle, window minimized (Mac above idle) (mW) | -70 (-70–-70, n=1) |
| Power, scrolling (Mac above idle) (mW) | 455 (455–455, n=1) |
| Power, switching tabs (Mac above idle) (mW) | 1151 (1151–1151, n=1) |
| Browser energy, idle, window in view (ri_energy) (mW) | 1.5 (1.5–1.5, n=1) |
| Browser energy, idle, window minimized (ri_energy) (mW) | 0.7 (0.7–0.7, n=1) |
| Browser energy, scrolling (ri_energy) (mW) | 18.1 (18.1–18.1, n=1) |
| Browser energy, switching tabs (ri_energy) (mW) | 79.6 (79.6–79.6, n=1) |

