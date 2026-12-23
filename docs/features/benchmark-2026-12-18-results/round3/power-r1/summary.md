# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.527 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside | Aere | Safari |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Power, idle, window in view (Mac above idle) (mW) | 82 (82–82, n=1) | -22 (-22–-22, n=1) | 1024 (1024–1024, n=1) | 74 (74–74, n=1) | -76 (-76–-76, n=1) | 554 (554–554, n=1) | 363 (363–363, n=1) | 64 (64–64, n=1) | – |
| Power, idle, window minimized (Mac above idle) (mW) | 138 (138–138, n=1) | -67 (-67–-67, n=1) | -145 (-145–-145, n=1) | 37 (37–37, n=1) | 62 (62–62, n=1) | 177 (177–177, n=1) | 168 (168–168, n=1) | 55 (55–55, n=1) | – |
| Power, scrolling (Mac above idle) (mW) | 501 (501–501, n=1) | 575 (575–575, n=1) | 2632 (2632–2632, n=1) | 915 (915–915, n=1) | 505 (505–505, n=1) | 1151 (1151–1151, n=1) | 1047 (1047–1047, n=1) | 789 (789–789, n=1) | – |
| Power, switching tabs (Mac above idle) (mW) | 1013 (1013–1013, n=1) | 1261 (1261–1261, n=1) | 1983 (1983–1983, n=1) | 1047 (1047–1047, n=1) | 1861 (1861–1861, n=1) | 1849 (1849–1849, n=1) | 1985 (1985–1985, n=1) | 1739 (1739–1739, n=1) | – |
| Browser energy, idle, window in view (ri_energy) (mW) | 9.5 (9.5–9.5, n=1) | 2.5 (2.5–2.5, n=1) | 76.7 (76.7–76.7, n=1) | 79.1 (79.1–79.1, n=1) | 3.1 (3.1–3.1, n=1) | 5.5 (5.5–5.5, n=1) | 13.8 (13.8–13.8, n=1) | 1.6 (1.6–1.6, n=1) | – |
| Browser energy, idle, window minimized (ri_energy) (mW) | 39.2 (39.2–39.2, n=1) | 12.6 (12.6–12.6, n=1) | 0.4 (0.4–0.4, n=1) | 0.2 (0.2–0.2, n=1) | 0.1 (0.1–0.1, n=1) | 1 (1–1, n=1) | 1.6 (1.6–1.6, n=1) | 0.3 (0.3–0.3, n=1) | – |
| Browser energy, scrolling (ri_energy) (mW) | 16.5 (16.5–16.5, n=1) | 42.4 (42.4–42.4, n=1) | 109.5 (109.5–109.5, n=1) | 20.4 (20.4–20.4, n=1) | 115.7 (115.7–115.7, n=1) | 19.2 (19.2–19.2, n=1) | 23.1 (23.1–23.1, n=1) | 19.1 (19.1–19.1, n=1) | – |
| Browser energy, switching tabs (ri_energy) (mW) | 29.7 (29.7–29.7, n=1) | 34.8 (34.8–34.8, n=1) | 80.7 (80.7–80.7, n=1) | 41.9 (41.9–41.9, n=1) | 63.7 (63.7–63.7, n=1) | 112.3 (112.3–112.3, n=1) | 73 (73–73, n=1) | 17.5 (17.5–17.5, n=1) | – |

## Runs not fully valid

- power r1 safari : INVALID: error: RuntimeError('input key: frontmost app is pid 802, not 35957: input stopped'); power switch: RuntimeError('input key: frontmost app is pid 802, not 35957: input stopped')
