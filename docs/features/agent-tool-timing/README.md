# Agent tool timing

How long each `aere` agent command takes, end to end, from the helper starting to its reply. Measured by the opt-in E2E test `AgentBridgeE2ETests/testAgentToolTiming` (`Aere BrowserE2ETests/Features/AgentBridge/AgentBridgeE2ETests+Timing.swift`) against local fixture pages, so no network time is included.

## Runs

| File | Machine | macOS | Xcode | Build | Runs per step |
|---|---|---|---|---|---|
| [2026-12-18-mac-mini.tsv](2026-12-18-mac-mini.tsv) | Mac mini, Apple M6, 16 GB | 27.2.1 (26B131) | 27.3 (27C47) | `9351c39` (Debug, E2E slot 3) | 15 |

Columns: `median_ms`, `p90_ms`, `min_ms` are wall time seen by the caller; `app_median_ms` is the time spent inside the app where the test can read it.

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
