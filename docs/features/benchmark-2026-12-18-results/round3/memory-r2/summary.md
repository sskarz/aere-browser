# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Helium | Ardia | Dia | Aside | Aere | Safari | Chrome | Firefox | Zen |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Memory, 1 tab (MB) | 440 (440–440, n=1) | 392 (392–392, n=1) | 541 (541–541, n=1) | 490 (490–490, n=1) | 375 (375–375, n=1) | 439 (439–439, n=1) | 315 (315–315, n=1) | 1233 (1233–1233, n=1) | 1309 (1309–1309, n=1) |
| Memory, 10 tabs (MB) | 837 (837–837, n=1) | 607 (607–607, n=1) | 1009 (1009–1009, n=1) | 932 (932–932, n=1) | 531 (531–531, n=1) | 796 (796–796, n=1) | 746 (746–746, n=1) | 1314 (1314–1314, n=1) | 1401 (1401–1401, n=1) |
| Memory, 20 tabs (MB) | 1067 (1067–1067, n=1) | 654 (654–654, n=1) | 1373 (1373–1373, n=1) | 1151 (1151–1151, n=1) | 700 (700–700, n=1) | 1255 (1255–1255, n=1) | 970 (970–970, n=1) | 1336 (1336–1336, n=1) | 1475 (1475–1475, n=1) |
| Memory, back to 1 tab after 20 (MB) | 477 (477–477, n=1) | 477 (477–477, n=1) | 622 (622–622, n=1) | 592 (592–592, n=1) | 375 (375–375, n=1) | 470 (470–470, n=1) | 452 (452–452, n=1) | 1205 (1205–1205, n=1) | 1360 (1360–1360, n=1) |

