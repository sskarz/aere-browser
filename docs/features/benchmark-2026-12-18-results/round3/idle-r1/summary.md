# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.525 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Safari | Chrome | Firefox | Zen | Helium | Ardia | Dia | Aside |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Idle CPU, 1 tab (%) | 0.78 (0.78–0.78, n=1) | 1.01 (1.01–1.01, n=1) | 2.15 (2.15–2.15, n=1) | 8.14 (8.14–8.14, n=1) | 22.72 (22.72–22.72, n=1) | 2.55 (2.55–2.55, n=1) | 1.4 (1.4–1.4, n=1) | 1.77 (1.77–1.77, n=1) | 2.8 (2.8–2.8, n=1) |
| Idle CPU, 20 tabs (%) | 1.2 (1.2–1.2, n=1) | 2.11 (2.11–2.11, n=1) | 1.33 (1.33–1.33, n=1) | 2.16 (2.16–2.16, n=1) | 1.51 (1.51–1.51, n=1) | 1.77 (1.77–1.77, n=1) | 1.14 (1.14–1.14, n=1) | 1.75 (1.75–1.75, n=1) | 1.67 (1.67–1.67, n=1) |
| Idle wakeups, 1 tab (/s) | 60.5 (60.5–60.5, n=1) | 73.2 (73.2–73.2, n=1) | 47.3 (47.3–47.3, n=1) | 26.4 (26.4–26.4, n=1) | 129.4 (129.4–129.4, n=1) | 54.3 (54.3–54.3, n=1) | 40.9 (40.9–40.9, n=1) | 58.7 (58.7–58.7, n=1) | 55.4 (55.4–55.4, n=1) |
| Idle wakeups, 20 tabs (/s) | 119.8 (119.8–119.8, n=1) | 303.7 (303.7–303.7, n=1) | 58.5 (58.5–58.5, n=1) | 46.5 (46.5–46.5, n=1) | 46 (46–46, n=1) | 75.8 (75.8–75.8, n=1) | 40.2 (40.2–40.2, n=1) | 65.3 (65.3–65.3, n=1) | 66 (66–66, n=1) |
| Idle CPU, 1 tab, settled (2 min after load) (%) | 0.62 (0.62–0.62, n=1) | 0.81 (0.81–0.81, n=1) | 0.72 (0.72–0.72, n=1) | 0.63 (0.63–0.63, n=1) | 16.37 (16.37–16.37, n=1) | 0.75 (0.75–0.75, n=1) | 0.64 (0.64–0.64, n=1) | 1.05 (1.05–1.05, n=1) | 1.07 (1.07–1.07, n=1) |
| Idle CPU, 20 tabs, settled (2 min after the last load) (%) | 1.03 (1.03–1.03, n=1) | 1.87 (1.87–1.87, n=1) | 0.83 (0.83–0.83, n=1) | 0.77 (0.77–0.77, n=1) | 0.87 (0.87–0.87, n=1) | 1.07 (1.07–1.07, n=1) | 0.71 (0.71–0.71, n=1) | 1.19 (1.19–1.19, n=1) | 1.05 (1.05–1.05, n=1) |
| Idle wakeups, 1 tab, settled (/s) | 57.9 (57.9–57.9, n=1) | 70.4 (70.4–70.4, n=1) | 40.1 (40.1–40.1, n=1) | 18.4 (18.4–18.4, n=1) | 127.6 (127.6–127.6, n=1) | 39.9 (39.9–39.9, n=1) | 35.6 (35.6–35.6, n=1) | 51.5 (51.5–51.5, n=1) | 42.9 (42.9–42.9, n=1) |
| Idle wakeups, 20 tabs, settled (/s) | 101.3 (101.3–101.3, n=1) | 284 (284–284, n=1) | 45.5 (45.5–45.5, n=1) | 35.7 (35.7–35.7, n=1) | 40.6 (40.6–40.6, n=1) | 50.7 (50.7–50.7, n=1) | 36.3 (36.3–36.3, n=1) | 53.4 (53.4–53.4, n=1) | 45.8 (45.8–45.8, n=1) |

