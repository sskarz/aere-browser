# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Ardia | Dia | Aside | Aere | Safari | Chrome | Firefox | Zen | Helium |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 1873.8 (1873.8–1873.8, n=1) | 1356.9 (1356.9–1356.9, n=1) | 2395.5 (2395.5–2395.5, n=1) | 525.1 (525.1–525.1, n=1) | 956.4 (956.4–956.4, n=1) | 782.9 (782.9–782.9, n=1) | 1064.3 (1064.3–1064.3, n=1) | 1227.6 (1227.6–1227.6, n=1) | 946.9 (946.9–946.9, n=1) |
| Cold launch → window on screen (ms) | 1212.2 (550.6–1873.8, n=2) | 1356.9 (1356.9–1356.9, n=1) | 2253.25 (2111–2395.5, n=2) | 482.45 (439.8–525.1, n=2) | 956.4 (956.4–956.4, n=1) | 629.25 (475.6–782.9, n=2) | 1076.75 (1064.3–1089.2, n=2) | 1227.6 (1227.6–1227.6, n=1) | 724.8 (502.7–946.9, n=2) |
| Cold launch → restored tab painted (ms) | 550.6 (550.6–550.6, n=1) | – (the restored tab did not paint within 20 s) | 2111 (2111–2111, n=1) | 456.7 (456.7–456.7, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 475.6 (475.6–475.6, n=1) | 1089.2 (1089.2–1089.2, n=1) | – (the restored tab did not paint within 20 s) | 502.7 (502.7–502.7, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 1863.3 (1863.3–1863.3, n=1) | 1316.7 (1316.7–1316.7, n=1) | 2347.3 (2347.3–2347.3, n=1) | 414.2 (414.2–414.2, n=1) | 868.4 (868.4–868.4, n=1) | 715.2 (715.2–715.2, n=1) | 1006.6 (1006.6–1006.6, n=1) | 1131.9 (1131.9–1131.9, n=1) | 926.1 (926.1–926.1, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 530.1 (530.1–530.1, n=1) | – | 2084.3 (2084.3–2084.3, n=1) | 402.8 (402.8–402.8, n=1) | – | 432.4 (432.4–432.4, n=1) | 1039.3 (1039.3–1039.3, n=1) | – | 458.7 (458.7–458.7, n=1) |

## Runs not fully valid

- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
