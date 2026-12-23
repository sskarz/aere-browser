# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside | Aere | Safari |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Memory, 1 tab (MB) | 316 (316–316, n=1) | 1261 (1261–1261, n=1) | 1320 (1320–1320, n=1) | 432 (432–432, n=1) | 391 (391–391, n=1) | 537 (537–537, n=1) | 493 (493–493, n=1) | 376 (376–376, n=1) | 445 (445–445, n=1) |
| Memory, 10 tabs (MB) | 752 (752–752, n=1) | 1325 (1325–1325, n=1) | 1433 (1433–1433, n=1) | 837 (837–837, n=1) | 605 (605–605, n=1) | 1009 (1009–1009, n=1) | 931 (931–931, n=1) | 513 (513–513, n=1) | 799 (799–799, n=1) |
| Memory, 20 tabs (MB) | 983 (983–983, n=1) | 1355 (1355–1355, n=1) | 1439 (1439–1439, n=1) | 1065 (1065–1065, n=1) | 652 (652–652, n=1) | 1364 (1364–1364, n=1) | 1149 (1149–1149, n=1) | 683 (683–683, n=1) | 1302 (1302–1302, n=1) |
| Memory, back to 1 tab after 20 (MB) | 459 (459–459, n=1) | 1220 (1220–1220, n=1) | 1344 (1344–1344, n=1) | 473 (473–473, n=1) | 474 (474–474, n=1) | 615 (615–615, n=1) | 588 (588–588, n=1) | 357 (357–357, n=1) | 471 (471–471, n=1) |

