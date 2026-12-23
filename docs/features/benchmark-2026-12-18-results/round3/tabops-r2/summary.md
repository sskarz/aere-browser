# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Zen | Helium | Ardia | Dia | Aside | Aere | Safari | Chrome | Firefox |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| New tab → first paint (ms) | 128 (128–128, n=1) | 89.5 (89.5–89.5, n=1) | 175.6 (175.6–175.6, n=1) | 117.5 (117.5–117.5, n=1) | 101.4 (101.4–101.4, n=1) | 152.5 (152.5–152.5, n=1) | 177 (177–177, n=1) | 91.2 (91.2–91.2, n=1) | 106.5 (106.5–106.5, n=1) |
| Tab switch → shown (ms) | 100.8 (100.8–100.8, n=1) | 73.7 (73.7–73.7, n=1) | 100.2 (100.2–100.2, n=1) | 95.7 (95.7–95.7, n=1) | 74 (74–74, n=1) | 108.4 (108.4–108.4, n=1) | 96.4 (96.4–96.4, n=1) | 67.3 (67.3–67.3, n=1) | 96.4 (96.4–96.4, n=1) |
| New window → first paint (ms) | 114.7 (114.7–114.7, n=1) | 85.4 (85.4–85.4, n=1) | 146.3 (146.3–146.3, n=1) | 138.4 (138.4–138.4, n=1) | 107.1 (107.1–107.1, n=1) | 148.4 (148.4–148.4, n=1) | 189.8 (189.8–189.8, n=1) | 89.6 (89.6–89.6, n=1) | 114 (114–114, n=1) |
| x: new tab, Return → page's own FCP (ms) | 60.6 (60.6–60.6, n=1) | 78.5 (78.5–78.5, n=1) | 67.2 (67.2–67.2, n=1) | 104.1 (104.1–104.1, n=1) | 83 (83–83, n=1) | 87 (87–87, n=1) | 110.9 (110.9–110.9, n=1) | 71.9 (71.9–71.9, n=1) | 45.8 (45.8–45.8, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) | 81 (81–81, n=1) | 90.6 (90.6–90.6, n=1) | 164.3 (164.3–164.3, n=1) | 100.1 (100.1–100.1, n=1) | – (never left the screen) | 164.2 (164.2–164.2, n=1) | 90.3 (90.3–90.3, n=1) | 128.6 (128.6–128.6, n=1) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 46 (46–46, n=1) | 36.4 (36.4–36.4, n=1) | 34 (34–34, n=1) | 46.6 (46.6–46.6, n=1) | 34.9 (34.9–34.9, n=1) | 71 (71–71, n=1) | 62.4 (62.4–62.4, n=1) | 32.1 (32.1–32.1, n=1) | 65.2 (65.2–65.2, n=1) |
| x: ⌘N → new window on screen (ms) | 212.2 (212.2–212.2, n=1) | 127.7 (127.7–127.7, n=1) | 110.2 (110.2–110.2, n=1) | 224.2 (224.2–224.2, n=1) | 121.8 (121.8–121.8, n=1) | 122.9 (122.9–122.9, n=1) | 198.4 (198.4–198.4, n=1) | 136.1 (136.1–136.1, n=1) | 192.5 (192.5–192.5, n=1) |

## Runs not fully valid

- tabops r1 zen : PARTIAL: newwindow #1: recording clock off by -5126 ms; newwindow-ui #1: recording clock off by -5126 ms; newwindow #2: recording clock off by -10397 ms; newwindow-ui #2: recording clock off by -10397 ms; newwindow #3: recording clock off by -11173 ms; newwindow-ui #3: recording clock off by -11173 ms; newwi
- tabops r1 safari : PARTIAL: switch #6: recording clock off by 103 ms
