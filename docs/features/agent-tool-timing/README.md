# Agent tool timing

How long each `aere` agent command takes, end to end, from the helper starting to its reply. Measured by the opt-in E2E test `AgentBridgeE2ETests/testAgentToolTiming` (`Aere BrowserE2ETests/Features/AgentBridge/AgentBridgeE2ETests+Timing.swift`) against local fixture pages, so no network time is included.

## Runs

| File | Machine | macOS | Xcode | Build | Runs per step |
|---|---|---|---|---|---|
| [2026-12-18-mac-mini.tsv](2026-12-18-mac-mini.tsv) | Mac mini, Apple M6, 16 GB | 27.2.1 (26B131) | 27.3 (27C47) | `9351c39` (Debug, E2E slot 3) | 15 |
| [2026-12-22-quick-settle-main.tsv](2026-12-22-quick-settle-main.tsv) | Mac mini, Apple M5 Pro, 24 GB | 27.3 (26C62) | 27.3 (27C47) | `6c9b8db` (main, before the quick settle; Debug, E2E slot 42) | 15 |
| [2026-12-22-quick-settle.tsv](2026-12-22-quick-settle.tsv) | the same, run right after it | 27.3 (26C62) | 27.3 (27C47) | `b94eca4` (PR 217, quick settle; Debug, E2E slot 41) | 15 |

Columns: `median_ms`, `p90_ms`, `min_ms` are wall time seen by the caller; `app_median_ms` is the time spent inside the app where the test can read it.

Quick settle, before → after (median ms): click 98.8 → 45.0, type 102.5 → 48.1, fill 111.3 → 58.0, select 98.2 → 36.6, click + wait 397.5 → 344.5, 7-command task 532.0 → 309.6, batch 274.6 → 277.8 (batch steps didn't change), script 483.9 → 262.7. The test has no key or scroll step. Another build started on the machine in the last seconds of the second run.

### Helper start outside the test (2026-12-18, same build)

`Aere Browser Dev.app/Contents/Helpers/aere --version`, 20 runs after one warm-up, timed with `time.perf_counter` around `subprocess.run`: median 4.0 ms, p90 4.1 ms, min 3.8 ms, max 4.5 ms. About 8 MB peak RSS. The helper links AereAgentKit, Foundation, AppKit, CoreFoundation, JavaScriptCore and the Swift runtime (`otool -L`).

## Rerun

Run it alone on the machine (nothing else building or testing):

```bash
AERE_E2E_DD=/tmp/aere-timing-dd tools/e2e.sh --slot 3 --build-only
TEST_RUNNER_AERE_AGENT_TIMING=1 TEST_RUNNER_AERE_AGENT_TIMING_RUNS=15 \
  TEST_RUNNER_AERE_AGENT_TIMING_OUT="$PWD/agent-timing.tsv" \
  AERE_E2E_DD=/tmp/aere-timing-dd tools/e2e.sh --slot 3 --no-build --wait \
  -only-testing:"Aere BrowserE2ETests/AgentBridgeE2ETests/testAgentToolTiming"
```

The table also prints to the test log as `AGENT-TIMING` lines. Save the TSV here as `YYYY-MM-DD-<machine>.tsv` and add a row above.
