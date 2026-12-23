# Attribution

This folder is a copy of Ardia's browser-agent bench, vendored into Aere Browser for `tools/agent-bench`.

- **Source:** https://github.com/ardia-browser/plugins, folder `plugins/cli/bench`
- **Commit:** `bd99f13071b797561003d461d0278063314e2398` (committed 2026-12-14, "CLI: batched mouse actions, selective
  tab retention (--keep), snapshot auto-diff, and lazy-scroll form discovery (#309)")
- **Copied:** 2026-12-18
- **License:** Apache License 2.0. `LICENSE` here is the repository's own `LICENSE` file, copied unchanged. The
  repository has no `NOTICE` file. Aere Browser's own code is GPL v3; this folder keeps its Apache 2.0 terms.

Everything else in this folder is byte-for-byte as it is at that commit (including `README.md`, which describes Ardia's
own setup and paths), except the files below.

## Files we changed (Apache 2.0 §4(b))

Each carries a short "Modified by Aere Browser" comment at its top.

| File | Why |
| --- | --- |
| `harness/scheduler.py` | All `kind: aere` contenders share one lane group capped at one lane, as Aside's already did (`SINGLE_LANE_KINDS`): one bench copy of Aere runs at a time, because every copy keeps its data and agent socket in one folder per bundle id. |
| `harness/runner.py` | Plans can name `kind: aere` contenders: dispatch to `aere_side.run`, a preflight that stops a plan (or notes it in `--dry-run`) when the bench Aere is missing or can't run unattended, their overrides (`aere_overrides`, the app from the contender's `app` or the plan's `aere_app`), rate-limit detection for the `aere` side, its scratch folder in the cleanup roots, and quitting its instance when a plan ends. Aside runs start our `tools/agent-bench/aside_driver.py`; a `.py` driver is started with Python instead of node. |
| `harness/bench.py` | `run --side aere` for one run, and `stop` also quits the bench Aere. |

## Files we added

| File | What |
| --- | --- |
| `harness/aere_side.py` | The `aere` side: Claude Code or Codex reaching a bench copy of Aere through its MCP helper. |
| `harness/test_aere_side.py` | Offline tests for it (arguments, prompt, seeded defaults, the one-lane rule). |
| `ATTRIBUTION.md` | This file. |
| `LICENSE` | The upstream repository's licence, copied from its root (the bench folder itself has none). |
