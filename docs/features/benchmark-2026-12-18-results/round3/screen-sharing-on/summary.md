# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 526.45 (521.9–531, n=2) | 940.95 (937.6–944.3, n=2) | 638.45 (545.4–731.5, n=2) | 1070.05 (1016.7–1123.4, n=2) | 1206.05 (1157.6–1254.5, n=2) | 684.5 (599.7–769.3, n=2) | 1760 (1633.9–1886.1, n=2) | 1316.55 (1174.1–1459, n=2) | 10787 (10699.3–10874.7, n=2) |
| Cold launch → window on screen (ms) | 488.65 (451.9–531, n=4) | 940.95 (937.6–944.3, n=2) | 515 (470–731.5, n=4) | 999.5 (938.3–1123.4, n=4) | 1163.45 (1123.6–1203.3, n=2) | 552.45 (489.3–769.3, n=4) | 1098.7 (561–1886.1, n=4) | 1316.55 (1174.1–1459, n=2) | 6409.25 (2105.3–10858.5, n=4) |
| Cold launch → restored tab painted (ms) | 462.05 (455.4–468.7, n=2) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 477.3 (470–484.6, n=2) | 960.3 (938.3–982.3, n=2) | – (the restored tab did not paint within 20 s) | 497.25 (489.3–505.2, n=2) | 562.25 (561–563.5, n=2) | – (the restored tab did not paint within 20 s) | 2121.05 (2105.3–2136.8, n=2) |
| x: cold launch (link) → page's own FCP (ms) | 414.65 (411.3–418, n=2) | 861.6 (856.2–867, n=2) | 602.25 (515–689.5, n=2) | 1007.4 (969.1–1045.7, n=2) | 1099.15 (1058.1–1140.2, n=2) | 640 (560–720, n=2) | 1748.85 (1624.9–1872.8, n=2) | 1269.6 (1123.9–1415.3, n=2) | 10730.5 (10663.2–10797.7, n=2) |
| x: cold launch (restore) → page's own FCP (ms) | 385.6 (351.7–419.5, n=2) | – | 426.8 (415.4–438.2, n=2) | 906.8 (883.8–929.8, n=2) | – | 454.25 (444.5–464, n=2) | 554.2 (552.7–555.7, n=2) | – | 2080.3 (2053.6–2107, n=2) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
