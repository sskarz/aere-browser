# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 525.2 (525.1–529.7, n=3) | 956.4 (936.3–972.8, n=3) | 766.5 (564.6–782.9, n=3) | 1068.5 (1064.3–1088.8, n=3) | 1227.6 (1174.3–1265.3, n=3) | 777.9 (765.9–946.9, n=3) | 1894.3 (1873.8–1912.8, n=3) | 1356.9 (1349.5–1371.2, n=3) | 2390.8 (2385.4–2395.5, n=3) |
| Cold launch → window on screen (ms) | 487 (425.8–529.7, n=6) | 956.4 (936.3–972.8, n=3) | 526.45 (469.2–782.9, n=6) | 1078.65 (913.9–1133.9, n=6) | 1214.2 (1174.3–1227.6, n=3) | 638.35 (496.8–946.9, n=6) | 1212.2 (548.5–1912.8, n=6) | 1356.9 (1349.5–1371.2, n=3) | 2269.55 (2111–2395.5, n=6) |
| Cold launch → restored tab painted (ms) | 456.7 (442.3–481.9, n=3) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 475.6 (469.2–488.3, n=3) | 1089.2 (913.9–1133.9, n=3) | – (the restored tab did not paint within 20 s) | 502.7 (496.8–510.8, n=3) | 549.2 (548.5–550.6, n=3) | – (the restored tab did not paint within 20 s) | 2112.4 (2111–2153.7, n=3) |
| x: cold launch (link) → page's own FCP (ms) | 423.6 (414.2–424.6, n=3) | 868.4 (850.5–884.1, n=3) | 715.2 (529.3–720.2, n=3) | 1006.6 (995.4–1019.4, n=3) | 1131.9 (1115.6–1155.3, n=3) | 769.8 (732.2–926.1, n=3) | 1869.6 (1863.3–1891.3, n=3) | 1320.7 (1316.7–1323.4, n=3) | 2347.3 (2344.6–2370.6, n=3) |
| x: cold launch (restore) → page's own FCP (ms) | 402.8 (388.5–416.7, n=3) | – | 445.5 (432.4–455.5, n=3) | 1039.3 (858.3–1081.9, n=3) | – | 453.4 (450.2–458.7, n=3) | 554.9 (530.1–556.4, n=3) | – | 2084.3 (2070.6–2142.2, n=3) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
