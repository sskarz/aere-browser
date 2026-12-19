# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.376 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Chrome | Zen | Helium | Aside | Aere | Ardia |
| --- | --- | --- | --- | --- | --- | --- |
| Memory, 1 tab (MB) | 254 (254–254, n=1) | 1163 (1163–1163, n=1) | 419 (419–419, n=1) | 387 (387–387, n=1) | 315 (315–315, n=1) | 339 (339–339, n=1) |
| Memory, 10 tabs (MB) | 632 (632–632, n=1) | 1219 (1219–1219, n=1) | 773 (773–773, n=1) | 818 (818–818, n=1) | 473 (473–473, n=1) | 763 (763–763, n=1) |
| Memory, 20 tabs (MB) | 861 (861–861, n=1) | 1287 (1287–1287, n=1) | 992 (992–992, n=1) | 1024 (1024–1024, n=1) | 491 (491–491, n=1) | 994 (994–994, n=1) |
| Memory, back to 1 tab after 20 (MB) | 395 (395–395, n=1) | 1166 (1166–1166, n=1) | 457 (457–457, n=1) | 525 (525–525, n=1) | 325 (325–325, n=1) | 411 (411–411, n=1) |

