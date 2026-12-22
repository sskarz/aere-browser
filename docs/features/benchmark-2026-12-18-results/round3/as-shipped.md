# As shipped: tab sleeping at each browser's own default (not the matched rows)

# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.486 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Memory, 1 tab (MB) | 376 (376–376, n=1) | 446 (446–446, n=1) | 315 (315–315, n=1) | 1277 (1277–1277, n=1) | 1297 (1297–1297, n=1) | 427 (427–427, n=1) | 405 (405–405, n=1) | 536 (536–536, n=1) | 488 (488–488, n=1) |
| Memory, 10 tabs (MB) | 567 (567–567, n=1) | 938 (938–938, n=1) | 748 (748–748, n=1) | 1328 (1328–1328, n=1) | 1359 (1359–1359, n=1) | 835 (835–835, n=1) | 608 (608–608, n=1) | 1010 (1010–1010, n=1) | 905 (905–905, n=1) |
| Memory, 20 tabs (MB) | 576 (576–576, n=1) | 1345 (1345–1345, n=1) | 941 (941–941, n=1) | 1364 (1364–1364, n=1) | 1449 (1449–1449, n=1) | 1062 (1062–1062, n=1) | 655 (655–655, n=1) | 1372 (1372–1372, n=1) | 1150 (1150–1150, n=1) |
| Memory, back to 1 tab after 20 (MB) | 379 (379–379, n=1) | 468 (468–468, n=1) | 420 (420–420, n=1) | 1231 (1231–1231, n=1) | 1330 (1330–1330, n=1) | 473 (473–473, n=1) | 477 (477–477, n=1) | 620 (620–620, n=1) | 589 (589–589, n=1) |

