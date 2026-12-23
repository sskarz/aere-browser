# Real-world benchmark summary

Every browser as shipped (its own blocking on). Safari runs in a private window (no extensions; memory-only caches and Advanced Fingerprinting Protection apply there). Loads count only with the recording clock checked (|syncLagMs| <= 100).

Idle Mac power: 1.389 W

## Ardia-comparable rows (median (min–max, n); lower is better)

Launch rows count every launch; new tab, switch and new window count each run's median; memory, idle and power one value per run. Power is the whole Mac above the session's idle baseline (macmon); energy is the browser's own processes (ri_energy). Rows marked x: are cross-checks. – is no measurement (the note says why).

| Row | Aere | Ardia | Chrome | Zen | Helium | Aside |
| --- | --- | --- | --- | --- | --- | --- |
| Cold launch → page painted (link opened from another app) (ms) | – | 2261.2 (2261.2–2261.2, n=1) | 740.3 (740.3–740.3, n=1) | 1285.6 (1285.6–1285.6, n=1) | 785.3 (785.3–785.3, n=1) | 2122 (2122–2122, n=1) |
| Cold launch → window on screen (ms) | – | 1347.75 (434.3–2261.2, n=2) | 598.7 (457.1–740.3, n=2) | 1285.6 (1285.6–1285.6, n=1) | 629.6 (473.9–785.3, n=2) | 2660.2 (2122–3198.4, n=2) |
| Cold launch → restored tab painted (ms) | – | 434.3 (434.3–434.3, n=1) | 457.1 (457.1–457.1, n=1) | – (the restored tab did not paint within 20 s) | 473.9 (473.9–473.9, n=1) | 3198.4 (3198.4–3198.4, n=1) |
| x: cold launch (link) → page's own FCP (ms) | – | 2244.7 (2244.7–2244.7, n=1) | 701.7 (701.7–701.7, n=1) | 1218.6 (1218.6–1218.6, n=1) | 777.7 (777.7–777.7, n=1) | 2087.7 (2087.7–2087.7, n=1) |
| x: cold launch (restore) → page's own FCP (ms) | – | 404.5 (404.5–404.5, n=1) | 419.9 (419.9–419.9, n=1) | – | 436.6 (436.6–436.6, n=1) | 3145.1 (3145.1–3145.1, n=1) |

## Runs not fully valid

- launch r1 aere : INVALID: error: RuntimeError("the link launch did not start: RuntimeError('aere-release-storage.sh wipe: error: the published Aere is running; quit it first')"); launch-link #0: RuntimeError('aere-release-storage.sh wipe: error: the published Aere is running; quit it first')
- launch r1 zen : PARTIAL: launch-window #1: window never seen
