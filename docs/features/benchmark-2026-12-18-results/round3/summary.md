# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.525 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | 525.2 (525.1–529.7, n=3) | 956.4 (936.3–972.8, n=3) | 766.5 (564.6–782.9, n=3) | 1068.5 (1064.3–1088.8, n=3) | 1227.6 (1174.3–1265.3, n=3) | 777.9 (765.9–946.9, n=3) | 1894.3 (1873.8–1912.8, n=3) | 1356.9 (1349.5–1371.2, n=3) | 2390.8 (2385.4–2395.5, n=3) |
| Cold launch → window on screen (ms) | 487 (425.8–529.7, n=6) | 956.4 (936.3–972.8, n=3) | 526.45 (469.2–782.9, n=6) | 1078.65 (913.9–1133.9, n=6) | 1214.2 (1174.3–1227.6, n=3) | 638.35 (496.8–946.9, n=6) | 1212.2 (548.5–1912.8, n=6) | 1356.9 (1349.5–1371.2, n=3) | 2269.55 (2111–2395.5, n=6) |
| Cold launch → restored tab painted (ms) | 456.7 (442.3–481.9, n=3) | – (Safari runs on the owner's own profile and restores its last session only with Settings > ) | 475.6 (469.2–488.3, n=3) | 1089.2 (913.9–1133.9, n=3) | – (the restored tab did not paint within 20 s) | 502.7 (496.8–510.8, n=3) | 549.2 (548.5–550.6, n=3) | – (the restored tab did not paint within 20 s) | 2112.4 (2111–2153.7, n=3) |
| New tab → first paint (ms) | 156.2 (152.5–159.9, n=2) | 180.65 (177–184.3, n=2) | 90.4 (89.6–91.2, n=2) | 106.5 (106.5–106.5, n=1) | 128 (128–128, n=1) | 90.75 (89.5–92, n=2) | 164.2 (152.8–175.6, n=2) | 117.5 (117.5–117.5, n=1) | 96.05 (90.7–101.4, n=2) |
| Tab switch → shown (ms) | 94 (79.6–108.4, n=2) | 99.35 (96.4–102.3, n=2) | 69 (67.3–70.7, n=2) | 96.4 (96.4–96.4, n=1) | 100.8 (100.8–100.8, n=1) | 73.55 (73.4–73.7, n=2) | 96.35 (92.5–100.2, n=2) | 95.7 (95.7–95.7, n=1) | 74.8 (74–75.6, n=2) |
| New window → first paint (ms) | 154.05 (148.4–159.7, n=2) | 189.55 (189.3–189.8, n=2) | 89.15 (88.7–89.6, n=2) | 114 (114–114, n=1) | 114.7 (114.7–114.7, n=1) | 88.15 (85.4–90.9, n=2) | 158.25 (146.3–170.2, n=2) | 138.4 (138.4–138.4, n=1) | 108.3 (107.1–109.5, n=2) |
| Memory, 1 tab (MB) | 375.5 (375–376, n=2) | 442 (439–445, n=2) | 315.5 (315–316, n=2) | 1247 (1233–1261, n=2) | 1314.5 (1309–1320, n=2) | 436 (432–440, n=2) | 391.5 (391–392, n=2) | 539 (537–541, n=2) | 491.5 (490–493, n=2) |
| Memory, 10 tabs (MB) | 522 (513–531, n=2) | 797.5 (796–799, n=2) | 749 (746–752, n=2) | 1319.5 (1314–1325, n=2) | 1417 (1401–1433, n=2) | 837 (837–837, n=2) | 606 (605–607, n=2) | 1009 (1009–1009, n=2) | 931.5 (931–932, n=2) |
| Memory, 20 tabs (MB) | 691.5 (683–700, n=2) | 1278.5 (1255–1302, n=2) | 976.5 (970–983, n=2) | 1345.5 (1336–1355, n=2) | 1457 (1439–1475, n=2) | 1066 (1065–1067, n=2) | 653 (652–654, n=2) | 1368.5 (1364–1373, n=2) | 1150 (1149–1151, n=2) |
| Memory, back to 1 tab after 20 (MB) | 366 (357–375, n=2) | 470.5 (470–471, n=2) | 455.5 (452–459, n=2) | 1212.5 (1205–1220, n=2) | 1352 (1344–1360, n=2) | 475 (473–477, n=2) | 475.5 (474–477, n=2) | 618.5 (615–622, n=2) | 590 (588–592, n=2) |
| Idle CPU, 1 tab (%) | 0.78 (0.78–0.78, n=1) | 1.01 (1.01–1.01, n=1) | 2.15 (2.15–2.15, n=1) | 8.14 (8.14–8.14, n=1) | 22.72 (22.72–22.72, n=1) | 2.55 (2.55–2.55, n=1) | 1.4 (1.4–1.4, n=1) | 1.77 (1.77–1.77, n=1) | 2.8 (2.8–2.8, n=1) |
| Idle CPU, 20 tabs (%) | 1.2 (1.2–1.2, n=1) | 2.11 (2.11–2.11, n=1) | 1.33 (1.33–1.33, n=1) | 2.16 (2.16–2.16, n=1) | 1.51 (1.51–1.51, n=1) | 1.77 (1.77–1.77, n=1) | 1.14 (1.14–1.14, n=1) | 1.75 (1.75–1.75, n=1) | 1.67 (1.67–1.67, n=1) |
| Idle wakeups, 1 tab (/s) | 60.5 (60.5–60.5, n=1) | 73.2 (73.2–73.2, n=1) | 47.3 (47.3–47.3, n=1) | 26.4 (26.4–26.4, n=1) | 129.4 (129.4–129.4, n=1) | 54.3 (54.3–54.3, n=1) | 40.9 (40.9–40.9, n=1) | 58.7 (58.7–58.7, n=1) | 55.4 (55.4–55.4, n=1) |
| Idle wakeups, 20 tabs (/s) | 119.8 (119.8–119.8, n=1) | 303.7 (303.7–303.7, n=1) | 58.5 (58.5–58.5, n=1) | 46.5 (46.5–46.5, n=1) | 46 (46–46, n=1) | 75.8 (75.8–75.8, n=1) | 40.2 (40.2–40.2, n=1) | 65.3 (65.3–65.3, n=1) | 66 (66–66, n=1) |
| Idle CPU, 1 tab, settled (2 min after load) (%) | 0.62 (0.62–0.62, n=1) | 0.81 (0.81–0.81, n=1) | 0.72 (0.72–0.72, n=1) | 0.63 (0.63–0.63, n=1) | 16.37 (16.37–16.37, n=1) | 0.75 (0.75–0.75, n=1) | 0.64 (0.64–0.64, n=1) | 1.05 (1.05–1.05, n=1) | 1.07 (1.07–1.07, n=1) |
| Idle CPU, 20 tabs, settled (2 min after the last load) (%) | 1.03 (1.03–1.03, n=1) | 1.87 (1.87–1.87, n=1) | 0.83 (0.83–0.83, n=1) | 0.77 (0.77–0.77, n=1) | 0.87 (0.87–0.87, n=1) | 1.07 (1.07–1.07, n=1) | 0.71 (0.71–0.71, n=1) | 1.19 (1.19–1.19, n=1) | 1.05 (1.05–1.05, n=1) |
| Idle wakeups, 1 tab, settled (/s) | 57.9 (57.9–57.9, n=1) | 70.4 (70.4–70.4, n=1) | 40.1 (40.1–40.1, n=1) | 18.4 (18.4–18.4, n=1) | 127.6 (127.6–127.6, n=1) | 39.9 (39.9–39.9, n=1) | 35.6 (35.6–35.6, n=1) | 51.5 (51.5–51.5, n=1) | 42.9 (42.9–42.9, n=1) |
| Idle wakeups, 20 tabs, settled (/s) | 101.3 (101.3–101.3, n=1) | 284 (284–284, n=1) | 45.5 (45.5–45.5, n=1) | 35.7 (35.7–35.7, n=1) | 40.6 (40.6–40.6, n=1) | 50.7 (50.7–50.7, n=1) | 36.3 (36.3–36.3, n=1) | 53.4 (53.4–53.4, n=1) | 45.8 (45.8–45.8, n=1) |
| Power, idle, window in view (Mac above idle) (mW) | 64 (64–64, n=1) | – | 82 (82–82, n=1) | -22 (-22–-22, n=1) | 1024 (1024–1024, n=1) | 74 (74–74, n=1) | -76 (-76–-76, n=1) | 554 (554–554, n=1) | 363 (363–363, n=1) |
| Power, idle, window minimized (Mac above idle) (mW) | 55 (55–55, n=1) | – | 138 (138–138, n=1) | -67 (-67–-67, n=1) | -145 (-145–-145, n=1) | 37 (37–37, n=1) | 62 (62–62, n=1) | 177 (177–177, n=1) | 168 (168–168, n=1) |
| Power, scrolling (Mac above idle) (mW) | 789 (789–789, n=1) | – | 501 (501–501, n=1) | 575 (575–575, n=1) | 2632 (2632–2632, n=1) | 915 (915–915, n=1) | 505 (505–505, n=1) | 1151 (1151–1151, n=1) | 1047 (1047–1047, n=1) |
| Power, switching tabs (Mac above idle) (mW) | 1739 (1739–1739, n=1) | – | 1013 (1013–1013, n=1) | 1261 (1261–1261, n=1) | 1983 (1983–1983, n=1) | 1047 (1047–1047, n=1) | 1861 (1861–1861, n=1) | 1849 (1849–1849, n=1) | 1985 (1985–1985, n=1) |
| Browser energy, idle, window in view (ri_energy) (mW) | 1.6 (1.6–1.6, n=1) | – | 9.5 (9.5–9.5, n=1) | 2.5 (2.5–2.5, n=1) | 76.7 (76.7–76.7, n=1) | 79.1 (79.1–79.1, n=1) | 3.1 (3.1–3.1, n=1) | 5.5 (5.5–5.5, n=1) | 13.8 (13.8–13.8, n=1) |
| Browser energy, idle, window minimized (ri_energy) (mW) | 0.3 (0.3–0.3, n=1) | – | 39.2 (39.2–39.2, n=1) | 12.6 (12.6–12.6, n=1) | 0.4 (0.4–0.4, n=1) | 0.2 (0.2–0.2, n=1) | 0.1 (0.1–0.1, n=1) | 1 (1–1, n=1) | 1.6 (1.6–1.6, n=1) |
| Browser energy, scrolling (ri_energy) (mW) | 19.1 (19.1–19.1, n=1) | – | 16.5 (16.5–16.5, n=1) | 42.4 (42.4–42.4, n=1) | 109.5 (109.5–109.5, n=1) | 20.4 (20.4–20.4, n=1) | 115.7 (115.7–115.7, n=1) | 19.2 (19.2–19.2, n=1) | 23.1 (23.1–23.1, n=1) |
| Browser energy, switching tabs (ri_energy) (mW) | 17.5 (17.5–17.5, n=1) | – | 29.7 (29.7–29.7, n=1) | 34.8 (34.8–34.8, n=1) | 80.7 (80.7–80.7, n=1) | 41.9 (41.9–41.9, n=1) | 63.7 (63.7–63.7, n=1) | 112.3 (112.3–112.3, n=1) | 73 (73–73, n=1) |
| x: cold launch (link) → page's own FCP (ms) | 423.6 (414.2–424.6, n=3) | 868.4 (850.5–884.1, n=3) | 715.2 (529.3–720.2, n=3) | 1006.6 (995.4–1019.4, n=3) | 1131.9 (1115.6–1155.3, n=3) | 769.8 (732.2–926.1, n=3) | 1869.6 (1863.3–1891.3, n=3) | 1320.7 (1316.7–1323.4, n=3) | 2347.3 (2344.6–2370.6, n=3) |
| x: cold launch (restore) → page's own FCP (ms) | 402.8 (388.5–416.7, n=3) | – | 445.5 (432.4–455.5, n=3) | 1039.3 (858.3–1081.9, n=3) | – | 453.4 (450.2–458.7, n=3) | 554.9 (530.1–556.4, n=3) | – | 2084.3 (2070.6–2142.2, n=3) |
| x: new tab, Return → page's own FCP (ms) | 87.65 (87–88.3, n=2) | 112.55 (110.9–114.2, n=2) | 72 (71.9–72.1, n=2) | 45.8 (45.8–45.8, n=1) | 60.6 (60.6–60.6, n=1) | 78.35 (78.2–78.5, n=2) | 66.85 (66.5–67.2, n=2) | 104.1 (104.1–104.1, n=1) | 83.2 (83–83.4, n=2) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) | 154.45 (144.7–164.2, n=2) | 90.4 (90.3–90.5, n=2) | 128.6 (128.6–128.6, n=1) | – (never left the screen) | 86.15 (81–91.3, n=2) | 88.45 (86.3–90.6, n=2) | 164.3 (164.3–164.3, n=1) | 97.4 (94.7–100.1, n=2) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 65.5 (60–71, n=2) | 77.15 (62.4–91.9, n=2) | 32.9 (32.1–33.7, n=2) | 65.2 (65.2–65.2, n=1) | 46 (46–46, n=1) | 37.2 (36.4–38, n=2) | 34.4 (34–34.8, n=2) | 46.6 (46.6–46.6, n=1) | 35.2 (34.9–35.5, n=2) |
| x: ⌘N → new window on screen (ms) | 1267.25 (122.9–2411.6, n=2) | 193.9 (189.4–198.4, n=2) | 138.9 (136.1–141.7, n=2) | 192.5 (192.5–192.5, n=1) | 212.2 (212.2–212.2, n=1) | 123.5 (119.3–127.7, n=2) | 113.25 (110.2–116.3, n=2) | 224.2 (224.2–224.2, n=1) | 125.75 (121.8–129.7, n=2) |

## Runs not fully valid

- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 dia : PARTIAL: launch-window #1: window never seen
- launch r1 zen : PARTIAL: launch-window #1: window never seen
- power r1 safari : INVALID: error: RuntimeError('input key: frontmost app is pid 802, not 35957: input stopped'); power switch: RuntimeError('input key: frontmost app is pid 802, not 35957: input stopped')
- tabops r1 firefox : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows firefox-84185-735154000-t2")
- tabops r1 zen : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows zen-84185-178969000-t2")
- tabops r1 helium : PARTIAL: switch #3: recording clock off by 101 ms
- tabops r1 dia : INVALID: error: RuntimeError("no key of ('cmd+1', 'cmd+2', 'cmd+3', 'cmd+4') shows dia-84185-448586000-t1")
- tabops r1 aere : PARTIAL: newwindow #1: recording clock unchecked (no flash seen); newwindow-ui #1: recording clock unchecked (no flash seen); newwindow #2: recording clock unchecked (no flash seen); newwindow-ui #2: recording clock unchecked (no flash seen); newwindow #3: recording clock unchecked (no flash seen); newwindow
- tabops r1 zen : PARTIAL: newwindow #1: recording clock off by -5126 ms; newwindow-ui #1: recording clock off by -5126 ms; newwindow #2: recording clock off by -10397 ms; newwindow-ui #2: recording clock off by -10397 ms; newwindow #3: recording clock off by -11173 ms; newwindow-ui #3: recording clock off by -11173 ms; newwi
- tabops r1 safari : PARTIAL: switch #6: recording clock off by 103 ms
