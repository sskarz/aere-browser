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
| New tab → first paint (ms) | 159.9 (159.9–159.9, n=1) | 184.3 (184.3–184.3, n=1) | 89.6 (89.6–89.6, n=1) | – | – | 92 (92–92, n=1) | 152.8 (152.8–152.8, n=1) | – | 90.7 (90.7–90.7, n=1) |
| Tab switch → shown (ms) | 79.6 (79.6–79.6, n=1) | 102.3 (102.3–102.3, n=1) | 70.7 (70.7–70.7, n=1) | – | – | 73.4 (73.4–73.4, n=1) | 92.5 (92.5–92.5, n=1) | – | 75.6 (75.6–75.6, n=1) |
| New window → first paint (ms) | 159.7 (159.7–159.7, n=1) | 189.3 (189.3–189.3, n=1) | 88.7 (88.7–88.7, n=1) | – | – | 90.9 (90.9–90.9, n=1) | 170.2 (170.2–170.2, n=1) | – | 109.5 (109.5–109.5, n=1) |
| Memory, 1 tab (MB) | 376 (376–376, n=1) | 445 (445–445, n=1) | 316 (316–316, n=1) | 1261 (1261–1261, n=1) | 1320 (1320–1320, n=1) | 432 (432–432, n=1) | 391 (391–391, n=1) | 537 (537–537, n=1) | 493 (493–493, n=1) |
| Memory, 10 tabs (MB) | 513 (513–513, n=1) | 799 (799–799, n=1) | 752 (752–752, n=1) | 1325 (1325–1325, n=1) | 1433 (1433–1433, n=1) | 837 (837–837, n=1) | 605 (605–605, n=1) | 1009 (1009–1009, n=1) | 931 (931–931, n=1) |
| Memory, 20 tabs (MB) | 683 (683–683, n=1) | 1302 (1302–1302, n=1) | 983 (983–983, n=1) | 1355 (1355–1355, n=1) | 1439 (1439–1439, n=1) | 1065 (1065–1065, n=1) | 652 (652–652, n=1) | 1364 (1364–1364, n=1) | 1149 (1149–1149, n=1) |
| Memory, back to 1 tab after 20 (MB) | 357 (357–357, n=1) | 471 (471–471, n=1) | 459 (459–459, n=1) | 1220 (1220–1220, n=1) | 1344 (1344–1344, n=1) | 473 (473–473, n=1) | 474 (474–474, n=1) | 615 (615–615, n=1) | 588 (588–588, n=1) |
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
| x: new tab, Return → page's own FCP (ms) | 88.3 (88.3–88.3, n=1) | 114.2 (114.2–114.2, n=1) | 72.1 (72.1–72.1, n=1) | – | – | 78.2 (78.2–78.2, n=1) | 66.5 (66.5–66.5, n=1) | – | 83.4 (83.4–83.4, n=1) |
| x: ⌘T → new tab shown (ms) | – (never left the screen) | 144.7 (144.7–144.7, n=1) | 90.5 (90.5–90.5, n=1) | – | – | 91.3 (91.3–91.3, n=1) | 86.3 (86.3–86.3, n=1) | – | 94.7 (94.7–94.7, n=1) |
| x: tab switch → visibilitychange + 2 rAF (page clock) (ms) | 60 (60–60, n=1) | 91.9 (91.9–91.9, n=1) | 33.7 (33.7–33.7, n=1) | – | – | 38 (38–38, n=1) | 34.8 (34.8–34.8, n=1) | – | 35.5 (35.5–35.5, n=1) |
| x: ⌘N → new window on screen (ms) | 2411.6 (2411.6–2411.6, n=1) | 189.4 (189.4–189.4, n=1) | 141.7 (141.7–141.7, n=1) | – | – | 119.3 (119.3–119.3, n=1) | 116.3 (116.3–116.3, n=1) | – | 129.7 (129.7–129.7, n=1) |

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
