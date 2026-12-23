# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.375 W

## Cold start (ms, median and range; lower is better)

| Browser | Cold start |
| --- | --- |
| Aere | 403.5 (388–419) |
| Safari | 932.5 (902–963) |
| Chrome | 550.5 (462–639) |
| Ardia | 496 (355–637) |
| Dia | 844 (786–902) |

## Page loads, first visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere | Safari | Chrome | Ardia | Dia |
| --- | --- | --- | --- | --- | --- |
| wikipedia | 1177 | 1250 | 1227 | 1076 | n/a |
| cnn | n/a | 3299 | n/a | 1195 | 1306 |
| theverge | 387 | 518 | 389 | 500 | n/a |
| google | 517 | 529 | 387 | 504 | 389 |
| amazon | 2019 | 3474 | 2618 | 2116 | 1388 |
| reddit | n/a | 520 | 557 | 515 | 560 |
| youtube | 1059 | 1125 | n/a | 1075 | n/a |
| maps | n/a | 1468 | 1175 | 1190 | 1088 |
| github | 830 | 961 | 909 | 1409 | 794 |
| airbnb | 1334 | 1603 | 937 | 1296 | n/a |
| all sites | 1059 (387–2019) | 1187.5 (518–3474) | 923 (387–2618) | 1133 (500–2116) | 941 (389–1388) |

## Page loads, repeat visit: Speed Index (ms, median over sites and rounds; lower is better)

| Site | Aere | Safari | Chrome | Ardia | Dia |
| --- | --- | --- | --- | --- | --- |
| wikipedia | n/a | 972 | 881 | 1047 | n/a |
| cnn | 1562 | 2370 | 1160 | 1137 | 1038 |
| theverge | 216 | 399 | 218 | 235 | 154 |
| google | 261 | 229 | n/a | 741 | 737 |
| amazon | 1519 | 2993 | 1346 | 1593 | 1278 |
| reddit | 362 | n/a | 362 | 474 | 484 |
| youtube | 505 | n/a | 587 | 571 | 370 |
| maps | 1042 | 1099 | 1044 | 1070 | 997 |
| github | 224 | 249 | 178 | 276 | n/a |
| airbnb | 1000 | 1336 | 1005 | 1084 | 875 |
| all sites | 505 (216–1562) | 1035.5 (229–2993) | 881 (178–1346) | 894 (235–1593) | 806 (154–1278) |

## Workflows (median and range)

| What | Browser | CPU s | Energy J | Power above idle W | Peak memory MB | Wakeups/s |
| --- | --- | --- | --- | --- | --- | --- |
| maps | Aere | 31.25 | 43.79 | 1.52 | 1366 | 270.4 |
| maps | Safari | 42.06 | 124.55 | 3.2 | 1652 | 258.4 |
| maps | Chrome | 32.12 | 30.6 | 1.25 | 1361 | 290.4 |
| maps | Ardia | 35.96 | 40.95 | 1.75 | 1871 | 279.4 |
| maps | Dia | 33.76 | 29.95 | 1.45 | 1442 | 285.1 |
| news | Aere | 12.44 | 20.12 | 0.4 | 821 | 238.8 |
| news | Safari | 35.33 | 56.4 | 1.31 | 1903 | 420.8 |
| news | Chrome | 47.33 | 53.95 | 1.44 | 1710 | 501.7 |
| news | Ardia | 18.47 | 25.47 | 0.74 | 1146 | 236.3 |
| news | Dia | 14.99 | 19.23 | 0.45 | 1251 | 238.7 |
| reading | Aere | 7.01 | 5.93 | 0.09 | 546 | 159.4 |
| reading | Safari | 8.3 | 8.15 | 0.15 | 694 | 181.6 |
| reading | Chrome | 12.78 | 8.81 | 0.18 | 642 | 245.9 |
| reading | Ardia | 12.55 | 14.24 | 0.37 | 1071 | 235.8 |
| reading | Dia | 12.57 | 13.22 | 0.26 | 794 | 260.6 |
| shopping | Aere | 27.4 | 34.48 | 0.9 | 957 | 417.1 |
| shopping | Safari | 28.51 | 42.59 | 1.06 | 1037 | 376.2 |
| shopping | Chrome | 32.36 | 29.8 | 0.83 | 1206 | 428.2 |
| shopping | Ardia | 22.59 | 27.73 | 0.82 | 1188 | 271.8 |
| shopping | Dia | 4.71 | 6.25 | 0.12 | 576 | 94.1 |

## Video playback (median and range)

| What | Browser | CPU s | Energy J | Power above idle W | Peak memory MB | Wakeups/s |
| --- | --- | --- | --- | --- | --- | --- |
| video | Aere | 0.52 | 0.04 | -0.29 | 418 | 32.4 |
| video | Safari | 1.31 | 0.09 | -0.29 | 504 | 55.8 |
| video | Chrome | 2.3 | 3.06 | -0.27 | 389 | 96.8 |
| video | Ardia | 1.33 | 0.16 | -0.29 | 440 | 93.8 |
| video | Dia | 3.51 | 2.58 | -0.26 | 610 | 109.2 |

## 30 tabs, idle (median and range)

| What | Browser | CPU s | Energy J | Power above idle W | Peak memory MB | Wakeups/s |
| --- | --- | --- | --- | --- | --- | --- |
| tabs | Safari | 48.36 | 4.64 | 0 | 9746 | 352 |

## Runs not fully valid

- loads r1 aere : PARTIAL: wikipedia repeat: recording clock off by 106 ms; cnn first: recording clock off by 101 ms; reddit first: recording clock off by 106 ms; maps first: recording clock off by 103 ms
- loads r1 safari : PARTIAL: reddit repeat: recording clock off by 102 ms; youtube repeat: recording clock off by 104 ms
- loads r1 chrome : PARTIAL: cnn first: recording clock off by 108 ms; google repeat: recording clock off by 112 ms; youtube first: recording clock off by 111 ms
- loads r1 dia : PARTIAL: wikipedia first: recording clock off by 101 ms; wikipedia repeat: recording clock off by 105 ms; theverge first: recording clock off by 101 ms; youtube first: recording clock off by 103 ms; github repeat: recording clock off by 102 ms; airbnb first: recording clock off by 103 ms
- tabs r1 aere : INVALID: error: RuntimeError('input key: frontmost app is pid 2556, not 19146: input stopped')
- tabs r1 chrome : INVALID: error: RuntimeError('input key: frontmost app is pid 2556, not 19771: input stopped')
- tabs r1 ardia : INVALID: error: RuntimeError('input key: frontmost app is pid 2556, not 19934: input stopped')
- tabs r1 dia : INVALID: error: RuntimeError('input key: frontmost app is pid 2556, not 20019: input stopped')
