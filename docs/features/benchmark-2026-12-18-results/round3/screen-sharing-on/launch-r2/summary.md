# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Firefox | Zen | Helium | Ardia | Dia | Aside | Aere | Safari | Chrome |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 1123.4 (1123.4–1123.4, n=1) | 1254.5 (1254.5–1254.5, n=1) | 769.3 (769.3–769.3, n=1) | 1886.1 (1886.1–1886.1, n=1) | 1459 (1459–1459, n=1) | 10874.7 (10874.7–10874.7, n=1) | 521.9 (521.9–521.9, n=1) | 944.3 (944.3–944.3, n=1) | 731.5 (731.5–731.5, n=1) |
| Cold launch → window on screen (ms) | 1030.85 (938.3–1123.4, n=2) | 1203.3 (1203.3–1203.3, n=1) | 629.3 (489.3–769.3, n=2) | 1224.8 (563.5–1886.1, n=2) | 1459 (1459–1459, n=1) | 6481.9 (2105.3–10858.5, n=2) | 488.65 (455.4–521.9, n=2) | 944.3 (944.3–944.3, n=1) | 600.75 (470–731.5, n=2) |
| Cold launch → restored tab painted (ms) | 938.3 (938.3–938.3, n=1) | – (the restored tab did not paint within 20 s) | 489.3 (489.3–489.3, n=1) | 563.5 (563.5–563.5, n=1) | – (the restored tab did not paint within 20 s) | 2105.3 (2105.3–2105.3, n=1) | 455.4 (455.4–455.4, n=1) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 470 (470–470, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 1045.7 (1045.7–1045.7, n=1) | 1140.2 (1140.2–1140.2, n=1) | 720 (720–720, n=1) | 1872.8 (1872.8–1872.8, n=1) | 1415.3 (1415.3–1415.3, n=1) | 10797.7 (10797.7–10797.7, n=1) | 411.3 (411.3–411.3, n=1) | 867 (867–867, n=1) | 689.5 (689.5–689.5, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 883.8 (883.8–883.8, n=1) | – | 444.5 (444.5–444.5, n=1) | 555.7 (555.7–555.7, n=1) | – | 2053.6 (2053.6–2053.6, n=1) | 351.7 (351.7–351.7, n=1) | – | 415.4 (415.4–415.4, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
