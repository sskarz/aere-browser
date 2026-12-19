# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.375 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Ardia | Chrome | Zen | Helium | Aside |
| --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 513.1 (513.1–513.1, n=1) | 489.5 (489.5–489.5, n=1) | 773.2 (773.2–773.2, n=1) | 1307.3 (1307.3–1307.3, n=1) | 749.3 (749.3–749.3, n=1) | 790.1 (790.1–790.1, n=1) |
| Cold launch → window on screen (ms) | 475.55 (438–513.1, n=2) | 476.3 (463.1–489.5, n=2) | 629.4 (485.6–773.2, n=2) | 1307.3 (1307.3–1307.3, n=1) | 613.85 (478.4–749.3, n=2) | 1426.1 (790.1–2062.1, n=2) |
| Cold launch → restored tab painted (ms) | 454.7 (454.7–454.7, n=1) | 463.1 (463.1–463.1, n=1) | 485.6 (485.6–485.6, n=1) | – (the restored tab did not paint within 20 s) | 478.4 (478.4–478.4, n=1) | 2062.1 (2062.1–2062.1, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 407.7 (407.7–407.7, n=1) | 472.2 (472.2–472.2, n=1) | 719.4 (719.4–719.4, n=1) | 1190.8 (1190.8–1190.8, n=1) | 704 (704–704, n=1) | 767.3 (767.3–767.3, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | 399.7 (399.7–399.7, n=1) | 428.3 (428.3–428.3, n=1) | 427.4 (427.4–427.4, n=1) | – | 438.6 (438.6–438.6, n=1) | 2014 (2014–2014, n=1) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
