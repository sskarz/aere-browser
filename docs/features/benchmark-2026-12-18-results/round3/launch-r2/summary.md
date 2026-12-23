# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Firefox | Zen | Helium | Ardia | Dia | Aside | Aere | Safari | Chrome |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 1088.8 (1088.8–1088.8, n=1) | 1174.3 (1174.3–1174.3, n=1) | 777.9 (777.9–777.9, n=1) | 1912.8 (1912.8–1912.8, n=1) | 1371.2 (1371.2–1371.2, n=1) | 2385.4 (2385.4–2385.4, n=1) | 525.2 (525.2–525.2, n=1) | 972.8 (972.8–972.8, n=1) | 766.5 (766.5–766.5, n=1) |
| Cold launch → window on screen (ms) | 1001.35 (913.9–1088.8, n=2) | 1174.3 (1174.3–1174.3, n=1) | 644.35 (510.8–777.9, n=2) | 1231 (549.2–1912.8, n=2) | 1371.2 (1371.2–1371.2, n=1) | 2269.55 (2153.7–2385.4, n=2) | 475.5 (425.8–525.2, n=2) | 972.8 (972.8–972.8, n=1) | 617.85 (469.2–766.5, n=2) |
| Cold launch → restored tab painted (ms) | 913.9 (913.9–913.9, n=1) | – (the restored tab did not paint within 20 s) | 510.8 (510.8–510.8, n=1) | 549.2 (549.2–549.2, n=1) | – (the restored tab did not paint within 20 s) | 2153.7 (2153.7–2153.7, n=1) | 442.3 (442.3–442.3, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 469.2 (469.2–469.2, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 1019.4 (1019.4–1019.4, n=1) | 1115.6 (1115.6–1115.6, n=1) | 769.8 (769.8–769.8, n=1) | 1891.3 (1891.3–1891.3, n=1) | 1320.7 (1320.7–1320.7, n=1) | 2344.6 (2344.6–2344.6, n=1) | 423.6 (423.6–423.6, n=1) | 884.1 (884.1–884.1, n=1) | 720.2 (720.2–720.2, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 858.3 (858.3–858.3, n=1) | – | 450.2 (450.2–450.2, n=1) | 554.9 (554.9–554.9, n=1) | – | 2142.2 (2142.2–2142.2, n=1) | 388.5 (388.5–388.5, n=1) | – | 455.5 (455.5–455.5, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
