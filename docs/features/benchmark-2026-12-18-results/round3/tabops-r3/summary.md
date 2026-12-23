# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Dia | Aside | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| New tab → first paint (ms) | 127.7 (127.7–127.7, n=1) | 99.1 (99.1–99.1, n=1) | 151.1 (151.1–151.1, n=1) | 180.5 (180.5–180.5, n=1) | 79.2 (79.2–79.2, n=1) | 105.6 (105.6–105.6, n=1) | 124.1 (124.1–124.1, n=1) | 91.7 (91.7–91.7, n=1) | 151.8 (151.8–151.8, n=1) |
| Tab switch → shown (ms) | 99.4 (99.4–99.4, n=1) | 65.8 (65.8–65.8, n=1) | 87 (87–87, n=1) | 102.8 (102.8–102.8, n=1) | 73.8 (73.8–73.8, n=1) | 96.4 (96.4–96.4, n=1) | 103.4 (103.4–103.4, n=1) | 72.4 (72.4–72.4, n=1) | 103.5 (103.5–103.5, n=1) |
| New window → first paint (ms) | 128.2 (128.2–128.2, n=1) | 110.2 (110.2–110.2, n=1) | 153.5 (153.5–153.5, n=1) | 178.3 (178.3–178.3, n=1) | 79.4 (79.4–79.4, n=1) | 104.6 (104.6–104.6, n=1) | 130.2 (130.2–130.2, n=1) | 81.8 (81.8–81.8, n=1) | 147.7 (147.7–147.7, n=1) |
| x: new tab, Return → page's own FCP (ms) | 105.7 (105.7–105.7, n=1) | 81.9 (81.9–81.9, n=1) | 85.9 (85.9–85.9, n=1) | 110.5 (110.5–110.5, n=1) | 68.6 (68.6–68.6, n=1) | 47.1 (47.1–47.1, n=1) | 54.4 (54.4–54.4, n=1) | 72.6 (72.6–72.6, n=1) | 66.8 (66.8–66.8, n=1) |
| x: ⌘T → new tab shown (ms) | 175.4 (175.4–175.4, n=1) | 111.4 (111.4–111.4, n=1) | – (never left the screen) | 167 (167–167, n=1) | 85.6 (85.6–85.6, n=1) | 127.7 (127.7–127.7, n=1) | – (never left the screen) | 96.8 (96.8–96.8, n=1) | 79.2 (79.2–79.2, n=1) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 42.5 (42.5–42.5, n=1) | 32.2 (32.2–32.2, n=1) | 60.8 (60.8–60.8, n=1) | 76.3 (76.3–76.3, n=1) | 33.3 (33.3–33.3, n=1) | 67.1 (67.1–67.1, n=1) | 45.6 (45.6–45.6, n=1) | 33 (33–33, n=1) | 32 (32–32, n=1) |
| x: ⌘N → new window on screen (ms) | 232.7 (232.7–232.7, n=1) | 123.9 (123.9–123.9, n=1) | 129.4 (129.4–129.4, n=1) | 188.6 (188.6–188.6, n=1) | 139.8 (139.8–139.8, n=1) | 179.9 (179.9–179.9, n=1) | 211 (211–211, n=1) | 109.9 (109.9–109.9, n=1) | 114.8 (114.8–114.8, n=1) |

## Runs not fully valid

- tabops r1 zen : PARTIAL: newwindow #1: recording clock off by -5132 ms; newwindow-ui #1: recording clock off by -5132 ms; newwindow #2: recording clock off by -10448 ms; newwindow-ui #2: recording clock off by -10448 ms; newwindow #3: recording clock off by -11168 ms; newwindow-ui #3: recording clock off by -11168 ms; newwi
- tabops r1 helium : PARTIAL: switch #1: recording clock off by 101 ms
