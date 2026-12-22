# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.775 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 1071.2 (1071.2–1071.2, n=1) | 1168.6 (1168.6–1168.6, n=1) | 646.1 (646.1–646.1, n=1) | 1245.9 (1245.9–1245.9, n=1) | 1322.1 (1322.1–1322.1, n=1) | – | 2000.2 (2000.2–2000.2, n=1) | 1232.8 (1232.8–1232.8, n=1) | 2249.9 (2249.9–2249.9, n=1) |
| Cold launch → window on screen (ms) | 758.45 (445.7–1071.2, n=2) | 1168.6 (1168.6–1168.6, n=1) | 560.55 (475–646.1, n=2) | 1078.7 (911.5–1245.9, n=2) | 1322.1 (1322.1–1322.1, n=1) | 499.2 (499.2–499.2, n=1) | 1351 (701.8–2000.2, n=2) | 1232.8 (1232.8–1232.8, n=1) | 2208.25 (2166.6–2249.9, n=2) |
| Cold launch → restored tab painted (ms) | 477.9 (477.9–477.9, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 475 (475–475, n=1) | 911.5 (911.5–911.5, n=1) | – (the restored tab did not paint within 20 s) | 499.2 (499.2–499.2, n=1) | 701.8 (701.8–701.8, n=1) | – (the restored tab did not paint within 20 s) | 2166.6 (2166.6–2166.6, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 955.5 (955.5–955.5, n=1) | 1098.5 (1098.5–1098.5, n=1) | 605.6 (605.6–605.6, n=1) | 1121.8 (1121.8–1121.8, n=1) | 1112.5 (1112.5–1112.5, n=1) | 1028.1 (1028.1–1028.1, n=1) | 1975.8 (1975.8–1975.8, n=1) | 1188.5 (1188.5–1188.5, n=1) | 2197.7 (2197.7–2197.7, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 414.6 (414.6–414.6, n=1) | – | 434.3 (434.3–434.3, n=1) | 836.5 (836.5–836.5, n=1) | – | 459 (459–459, n=1) | 697.4 (697.4–697.4, n=1) | – | 2118.9 (2118.9–2118.9, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 helium : PARTIAL: launch-link #0: recording clock unchecked (no flash seen); launch-window #0: recording clock unchecked (no flash seen)
- launch r1 dia : PARTIAL: launch-window #1: window never seen
