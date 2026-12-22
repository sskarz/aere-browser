# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 527.45 (525.2–529.7, n=2) | 954.55 (936.3–972.8, n=2) | 665.55 (564.6–766.5, n=2) | 1078.65 (1068.5–1088.8, n=2) | 1219.8 (1174.3–1265.3, n=2) | 771.9 (765.9–777.9, n=2) | 1903.55 (1894.3–1912.8, n=2) | 1360.35 (1349.5–1371.2, n=2) | 2388.1 (2385.4–2390.8, n=2) |
| Cold launch → window on screen (ms) | 487.05 (425.8–529.7, n=4) | 954.55 (936.3–972.8, n=2) | 526.45 (469.2–766.5, n=4) | 1078.65 (913.9–1133.9, n=4) | 1194.25 (1174.3–1214.2, n=2) | 638.35 (496.8–777.9, n=4) | 1221.75 (548.5–1912.8, n=4) | 1360.35 (1349.5–1371.2, n=2) | 2269.55 (2112.4–2390.8, n=4) |
| Cold launch → restored tab painted (ms) | 462.1 (442.3–481.9, n=2) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 478.75 (469.2–488.3, n=2) | 1023.9 (913.9–1133.9, n=2) | – (the restored tab did not paint within 20 s) | 503.8 (496.8–510.8, n=2) | 548.85 (548.5–549.2, n=2) | – (the restored tab did not paint within 20 s) | 2133.05 (2112.4–2153.7, n=2) |
| x: cold launch (link) → page's own FCP (ms) | 424.1 (423.6–424.6, n=2) | 867.3 (850.5–884.1, n=2) | 624.75 (529.3–720.2, n=2) | 1007.4 (995.4–1019.4, n=2) | 1135.45 (1115.6–1155.3, n=2) | 751 (732.2–769.8, n=2) | 1880.45 (1869.6–1891.3, n=2) | 1322.05 (1320.7–1323.4, n=2) | 2357.6 (2344.6–2370.6, n=2) |
| x: cold launch (restore) → page's own FCP (ms) | 402.6 (388.5–416.7, n=2) | – | 450.5 (445.5–455.5, n=2) | 970.1 (858.3–1081.9, n=2) | – | 451.8 (450.2–453.4, n=2) | 555.65 (554.9–556.4, n=2) | – | 2106.4 (2070.6–2142.2, n=2) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
