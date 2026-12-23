# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aside | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Memory, 1 tab (MB) | 453 (453–453, n=1) | 368 (368–368, n=1) | 441 (441–441, n=1) | 312 (312–312, n=1) | 1253 (1253–1253, n=1) | 1384 (1384–1384, n=1) | 430 (430–430, n=1) | 387 (387–387, n=1) | 585 (585–585, n=1) |
| Memory, 10 tabs (MB) | 926 (926–926, n=1) | 522 (522–522, n=1) | 842 (842–842, n=1) | 718 (718–718, n=1) | 1330 (1330–1330, n=1) | 1435 (1435–1435, n=1) | 837 (837–837, n=1) | 601 (601–601, n=1) | 1017 (1017–1017, n=1) |
| Memory, 20 tabs (MB) | 1149 (1149–1149, n=1) | 693 (693–693, n=1) | 1296 (1296–1296, n=1) | 933 (933–933, n=1) | 1367 (1367–1367, n=1) | 1462 (1462–1462, n=1) | 1068 (1068–1068, n=1) | 646 (646–646, n=1) | 1383 (1383–1383, n=1) |
| Memory, back to 1 tab after 20 (MB) | 586 (586–586, n=1) | 369 (369–369, n=1) | 461 (461–461, n=1) | 424 (424–424, n=1) | 1233 (1233–1233, n=1) | 1340 (1340–1340, n=1) | 477 (477–477, n=1) | 471 (471–471, n=1) | 630 (630–630, n=1) |

