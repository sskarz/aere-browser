# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.377 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Zen | Helium | Aside | Aere | Ardia | Chrome |
| --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 1286 (1286–1286, n=1) | 716.3 (716.3–716.3, n=1) | 791.9 (791.9–791.9, n=1) | 490.7 (490.7–490.7, n=1) | 702.9 (702.9–702.9, n=1) | 779.4 (779.4–779.4, n=1) |
| Cold launch → window on screen (ms) | 1235 (1235–1235, n=1) | 599.8 (483.3–716.3, n=2) | 1438.3 (791.9–2084.7, n=2) | 469 (447.3–490.7, n=2) | 583.65 (464.4–702.9, n=2) | 634.4 (489.4–779.4, n=2) |
| Cold launch → restored tab painted (ms) | – (the restored tab did not paint within 20 s) | 483.3 (483.3–483.3, n=1) | 2084.7 (2084.7–2084.7, n=1) | 464.1 (464.1–464.1, n=1) | 464.4 (464.4–464.4, n=1) | 489.4 (489.4–489.4, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 1180.8 (1180.8–1180.8, n=1) | 721.1 (721.1–721.1, n=1) | 782.2 (782.2–782.2, n=1) | 374.9 (374.9–374.9, n=1) | 680.6 (680.6–680.6, n=1) | 745.8 (745.8–745.8, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | – | 441.3 (441.3–441.3, n=1) | 2024.1 (2024.1–2024.1, n=1) | 398.3 (398.3–398.3, n=1) | 416.6 (416.6–416.6, n=1) | 450 (450–450, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
