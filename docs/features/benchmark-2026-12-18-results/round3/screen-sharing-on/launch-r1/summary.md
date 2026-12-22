# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 531 (531–531, n=1) | 937.6 (937.6–937.6, n=1) | 545.4 (545.4–545.4, n=1) | 1016.7 (1016.7–1016.7, n=1) | 1157.6 (1157.6–1157.6, n=1) | 599.7 (599.7–599.7, n=1) | 1633.9 (1633.9–1633.9, n=1) | 1174.1 (1174.1–1174.1, n=1) | 10699.3 (10699.3–10699.3, n=1) |
| Cold launch → window on screen (ms) | 491.45 (451.9–531, n=2) | 937.6 (937.6–937.6, n=1) | 515 (484.6–545.4, n=2) | 999.5 (982.3–1016.7, n=2) | 1123.6 (1123.6–1123.6, n=1) | 552.45 (505.2–599.7, n=2) | 1097.45 (561–1633.9, n=2) | 1174.1 (1174.1–1174.1, n=1) | 6409.25 (2136.8–10681.7, n=2) |
| Cold launch → restored tab painted (ms) | 468.7 (468.7–468.7, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 484.6 (484.6–484.6, n=1) | 982.3 (982.3–982.3, n=1) | – (the restored tab did not paint within 20 s) | 505.2 (505.2–505.2, n=1) | 561 (561–561, n=1) | – (the restored tab did not paint within 20 s) | 2136.8 (2136.8–2136.8, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 418 (418–418, n=1) | 856.2 (856.2–856.2, n=1) | 515 (515–515, n=1) | 969.1 (969.1–969.1, n=1) | 1058.1 (1058.1–1058.1, n=1) | 560 (560–560, n=1) | 1624.9 (1624.9–1624.9, n=1) | 1123.9 (1123.9–1123.9, n=1) | 10663.2 (10663.2–10663.2, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 419.5 (419.5–419.5, n=1) | – | 438.2 (438.2–438.2, n=1) | 929.8 (929.8–929.8, n=1) | – | 464 (464–464, n=1) | 552.7 (552.7–552.7, n=1) | – | 2107 (2107–2107, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
