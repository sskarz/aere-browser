| Benchmark (higher is better) | Aere | Safari | Chrome | Ardia | Dia |
|---|---|---|---|---|---|
| Speedometer 3.1 | 69.8 (69.7–69.9) [n=3] ±5.7 | 67.7 (67.4–67.7) [n=3] ±7.3 | 46.9 (17.2–76.6) [n=2] ±4.5 (1 invalid) | 77.2 (76.8–77.5) [n=3] ±8.1 | 72.9 (72.5–73.2) [n=3] ±8.1 |
| MotionMark 1.3.2 (60 fps) | n/a (7 valid) | n/a (7 valid) | n/a (6 valid) | n/a (7 valid) | n/a (7 valid) |
| JetStream 3.0 | 557.19 [n=1] | 558.65 [n=1] | 556.24 [n=1] | 553.62 [n=1] | 545.54 [n=1] |
| Page requestAnimationFrame rate (Hz, all runs) | 60/61 | 60/61 | 59/60 | 59/60 | 59/60 |
| Window | main | private | main | main | main |

| MotionMark 1.3.2 (60 fps) | 8-test mean (all 8 valid) | Like-for-like mean over 6 tests valid in every browser | Valid tests per run | Runs valid / partial / invalid |
|---|---|---|---|---|
| Aere | n/a (7 valid) | 23794.28 | 7 | 0 / 1 / 0 |
| Safari | n/a (7 valid) | 23710.00 | 7 | 0 / 1 / 0 |
| Chrome | n/a (6 valid) | 20298.76 | 6 | 0 / 1 / 0 |
| Ardia | n/a (7 valid) | 19126.34 | 7 | 0 / 1 / 0 |
| Dia | n/a (7 valid) | 20359.53 | 7 | 0 / 1 / 0 |

Like-for-like tests: Canvas Arcs, Leaves, Paths, Canvas Lines, Images, Suits.

| MotionMark 1.3.2 (60 fps) detail | Aere | Safari | Chrome | Ardia | Dia |
|---|---|---|---|---|---|
| Multiply | 8325.00 failed: saturated/degenerate (Multiply raw complexity 1461.75 is 82 % away from the score (> 50 %): at the tile cap, Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling)) | 8325.00 failed: saturated/degenerate (Multiply raw complexity 1687.19 is 80 % away from the score (> 50 %): at the tile cap, Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling)) | 3574.00 failed: saturated/degenerate (CI 3149.00-8206.71 is 142 % of the score (> 100 %)) | 8325.00 failed: saturated/degenerate (Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling)) | 8325.00 failed: saturated/degenerate (Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling)) |
| Canvas Arcs | 67362.97 | 68472.55 | 57979.87 | 58052.45 | 57074.79 |
| Leaves | 8718.79 | 9310.27 | 7782.55 | 8054.93 | 7809.40 |
| Paths | 91734.81 | 88415.52 | 138358.67 | 138491.54 | 138458.44 |
| Canvas Lines | 195124.16 | 193671.98 | 117558.79 | 114301.60 | 113154.45 |
| Images | 1633.21 | 1575.76 | 1246.84 | 837.65 | 1267.41 |
| Design | 1253.18 | 1468.66 | 34.00 failed: saturated/degenerate (CI lower bound 1.00 <= 1, CI 1.00-1400.00 is 4115 % of the score (> 100 %)) | 1424.34 | 1394.58 |
| Suits | 10569.90 | 10328.21 | 7644.45 | 7895.33 | 8047.05 |

Run validity (anything but a clean valid run):
- round 3 Chrome Speedometer 3.1: INVALID: error: RuntimeError("Speedometer score not read consistently: [{'first': None}, {'first': None}, {'first': None}, {'first': None}]")
- round 1 Aere MotionMark 1.3.2 (60 fps): PARTIAL: Multiply failed: saturated/degenerate (Multiply raw complexity 1461.75 is 82 % away from the score (> 50 %): at the tile cap, Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling))
- round 1 Safari MotionMark 1.3.2 (60 fps): PARTIAL: Multiply failed: saturated/degenerate (Multiply raw complexity 1687.19 is 80 % away from the score (> 50 %): at the tile cap, Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling))
- round 1 Chrome MotionMark 1.3.2 (60 fps): PARTIAL: Multiply failed: saturated/degenerate (CI 3149.00-8206.71 is 142 % of the score (> 100 %)); Design failed: saturated/degenerate (CI lower bound 1.00 <= 1, CI 1.00-1400.00 is 4115 % of the score (> 100 %))
- round 1 Ardia MotionMark 1.3.2 (60 fps): PARTIAL: Multiply failed: saturated/degenerate (Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling))
- round 1 Dia MotionMark 1.3.2 (60 fps): PARTIAL: Multiply failed: saturated/degenerate (Multiply score 8325.00 >= 8000: at MotionMark's tile cap (ceiling))
