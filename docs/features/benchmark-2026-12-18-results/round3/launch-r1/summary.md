# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 529.7 (529.7–529.7, n=1) | 936.3 (936.3–936.3, n=1) | 564.6 (564.6–564.6, n=1) | 1068.5 (1068.5–1068.5, n=1) | 1265.3 (1265.3–1265.3, n=1) | 765.9 (765.9–765.9, n=1) | 1894.3 (1894.3–1894.3, n=1) | 1349.5 (1349.5–1349.5, n=1) | 2390.8 (2390.8–2390.8, n=1) |
| Cold launch → window on screen (ms) | 489.3 (448.9–529.7, n=2) | 936.3 (936.3–936.3, n=1) | 526.45 (488.3–564.6, n=2) | 1101.2 (1068.5–1133.9, n=2) | 1214.2 (1214.2–1214.2, n=1) | 631.35 (496.8–765.9, n=2) | 1221.4 (548.5–1894.3, n=2) | 1349.5 (1349.5–1349.5, n=1) | 2251.6 (2112.4–2390.8, n=2) |
| Cold launch → restored tab painted (ms) | 481.9 (481.9–481.9, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 488.3 (488.3–488.3, n=1) | 1133.9 (1133.9–1133.9, n=1) | – (the restored tab did not paint within 20 s) | 496.8 (496.8–496.8, n=1) | 548.5 (548.5–548.5, n=1) | – (the restored tab did not paint within 20 s) | 2112.4 (2112.4–2112.4, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 424.6 (424.6–424.6, n=1) | 850.5 (850.5–850.5, n=1) | 529.3 (529.3–529.3, n=1) | 995.4 (995.4–995.4, n=1) | 1155.3 (1155.3–1155.3, n=1) | 732.2 (732.2–732.2, n=1) | 1869.6 (1869.6–1869.6, n=1) | 1323.4 (1323.4–1323.4, n=1) | 2370.6 (2370.6–2370.6, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 416.7 (416.7–416.7, n=1) | – | 445.5 (445.5–445.5, n=1) | 1081.9 (1081.9–1081.9, n=1) | – | 453.4 (453.4–453.4, n=1) | 556.4 (556.4–556.4, n=1) | – | 2070.6 (2070.6–2070.6, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
