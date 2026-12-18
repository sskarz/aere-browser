# Agent bench: Aere against Ardia and Aside on everyday web tasks

Coding agents (Claude Code, Codex) doing everyday web jobs in a browser: book flights, fill a calendar, reconcile a
ledger, file a procurement request. Each task is a small local web app with its own checker, so every contender gets the
same app, the same prompt and the same grading. This folder runs **Ardia's own open-source bench**, unchanged except for
one more contender: **Aere**, reached by Claude Code or Codex through Aere's MCP helper (`aere mcp`), next to
Ardia + Claude Code and Aside's built-in agent, so our numbers sit on the same scale as Ardia's published ones.

```
run.sh                       the wrapper (BENCH_HOME, the bench Aere, the QUIET lock)
plans/*.json                 smoke, round-small, round-full, round-full-codex
vendor/ardia-bench/          Ardia's bench (Apache 2.0), plus harness/aere_side.py; ATTRIBUTION.md lists every change
```

## Attribution

`vendor/ardia-bench/` is Ardia's browser-agent bench from https://github.com/ardia-browser/plugins (`plugins/cli/bench`,
commit `bd99f13071b797561003d461d0278063314e2398`), under the Apache License 2.0 (`vendor/ardia-bench/LICENSE`). We added
`harness/aere_side.py` and its test and changed three harness files a little (`scheduler.py`, `runner.py`, `bench.py`);
`vendor/ardia-bench/ATTRIBUTION.md` says what and why, and each changed file says so at its top. The tasks, checkers,
grading and the other sides are theirs, untouched. `vendor/ardia-bench/README.md` is their README (their paths, their
two-Mac daily split); this file is ours.

## Tasks: Ardia's published eight, mapped to this copy

Ardia's site (`apps/site/src/data/computerUse.json` in ardia-browser/ardia, generated 2026-11-08, 3 repeats) publishes
eight tasks. Three of them were retired upstream afterwards (plugins commit `e47e751`: "retire expenses, grid, bulk and
kanban"), so this copy doesn't have them. The plans use the closest task that exists here, by title and prompt:

| Ardia's published task | Here | Why |
| --- | --- | --- |
| `calendar` Calendar: five events | `calendar` | same task |
| `expenses` Expense report from receipts | `ledger` | the expense task now: reconcile Q3 Infrastructure expenses in a 240-row infinite-scroll ledger and submit the totals |
| `research` Docs research: vendor integration review | `research` | same task |
| `booking` Flight booking: two seats together | `booking` | same task |
| `shop` Shop: cheapest qualifying docks with a promo code | `shop` | same task |
| `grid` Inventory grid: reorder levels and a new row | `workspace` | its Budget tab is a formula grid (it also has a kanban, a rich-text brief and a CSV round trip) |
| `kanban` Sprint board: moves, labels, archive | `triage` (**loose match**) | not a board task: `workspace` is already taken; `triage` is the board-like job left: filter a milestone, label, assign, comment, close a duplicate |
| `multitab` Schedule a kickoff across inbox, directory and calendar | `multitab` | same task |

Left out on purpose: `portal` (billing portal with a card form) and `vault` (password sign-in and 2FA); also not in the
eight: `news`, `compare`, `floorplan`, `dispatch`. (Ardia's own replacement set after `e47e751` was `news`, `triage` and
`compare` in place of the three retired ones; swap the `tasks` list of a plan to run that set instead.)

## Contenders and models

| id | what | model |
| --- | --- | --- |
| `aere-claude` | Claude Code driving Aere through `aere mcp` | `claude-opus-5-5`, effort `high` |
| `aere-codex` | Codex driving Aere through `aere mcp` | `gpt-6.2-sol`, effort `high` |
| `ardia-claude` | Claude Code driving Ardia through `ardia browse` (Ardia's side) | `claude-opus-5-5`, `high` |
| `ardia-codex` | Codex driving Ardia (Ardia's side) | `gpt-6.2-sol`, `high` |
| `aside-opus` | Aside's built-in agent (Ardia's side, needs a driver: see Open items) | Opus 5.5, High |

The model keys are those of Ardia's daily plans (`plans/daily*.json` in the vendored copy).

| plan | tasks | repeats | contenders | runs |
| --- | --- | --- | --- | --- |
| `smoke` | `calendar` | 1 | `aere-claude` | 1 |
| `round-small` | the eight | 1 | `aere-claude`, `ardia-claude` | 16 |
| `round-full` | the eight | 3 | same | 48 |
| `round-full-codex` | the eight | 3 | + `aere-codex`, `ardia-codex` | 96 |

Aside (`aside-opus`) is out of every plan until our own Aside driver exists (Open items); add it back to a plan's
`contenders` then.

Plans with several sides run up to 3 lanes at once (Ardia's harness admits a lane only under its memory limits, with
`normal_pressure_only`); Aere and Aside each get one lane (see below).

## Building the bench Aere

The bench never runs `/Applications/Aere Browser.app` or a person's own Aere. It runs a separate **bench copy**:

```sh
tools/bench/build-bench-app.sh ~/aere-agent-bench/app      # → ~/aere-agent-bench/app/Aere Browser Dev.app
```

That is the Release configuration of the Dev flavor with bundle id `com.sanskarthapa.Aere-Browser.dev.bench` and its own
storage (`~/Library/Application Support/Aere Browser Dev bench`, the speed benchmarks' copy). `aere_side.py` refuses any
other bundle id and anything under `/Applications`. Build on the Mac mini.

## Setting up the other sides

- **Ardia:** copy a Release `Ardia.app` to `$BENCH_HOME/app/Ardia.app` (Ardia's harness refuses to run an installed app
  in place) and install the `ardia` command (`~/.local/bin/ardia`, Ardia's `install.sh`). The plans use
  `"cli": "installed"`; to use a frozen dev CLI instead, check out ardia-browser/plugins and run
  `tools/agent-bench/run.sh bench freeze-cli --src <checkout>/plugins/cli`, then drop `"cli"` from the plan.
- **Aside:** an installed Aside, signed in, with the plan's model available (Opus 5.5 High), **and** a driver script:
  Ardia's runner starts `node aside_run.mjs …` (from `BENCH_ASIDE_DRIVER`, or `~/ardia-scratch/…/aside_run.mjs`), and
  that script is not public. Until we have our own (Open items), drop `aside-opus` from a plan or every Aside run
  records a harness error.
- **Claude Code / Codex:** signed in as usual. Codex runs with `--ignore-user-config` and a throwaway `HOME` holding only
  links to its sign-in files (Ardia's `codex_env`); Claude Code runs with `--setting-sources project
  --strict-mcp-config --no-session-persistence`. To route Claude Code through a proxy as Ardia does, set
  `BENCH_CLAUDE_BASE_URL` / `BENCH_CLAUDE_AUTH_TOKEN` (or `claude_base_url` / `claude_auth_token` in a plan).

## Running

```sh
tools/agent-bench/run.sh smoke --dry-run           # the simulated schedule and port plan; launches nothing
tools/agent-bench/run.sh smoke                     # one aere-claude run on calendar
tools/agent-bench/run.sh round-small
tools/agent-bench/run.sh round-full
tools/agent-bench/run.sh round-full-codex
tools/agent-bench/run.sh bench stop                # quit everything the harness started (servers, Ardia, Aere)
tools/agent-bench/run.sh bench summarize ~/aere-agent-bench/results/round-full
tools/agent-bench/run.sh bench run calendar claude try-1 --side aere    # one ad-hoc run
```

- `BENCH_HOME` defaults to `~/aere-agent-bench` (never Ardia's `~/ardia-scratch`): results in
  `$BENCH_HOME/results/<plan>` (`runs/<task>--<contender>--r<n>.json` with events and stderr, `summary.json`,
  `progress.jsonl`, `memory.jsonl`), scratch in `work-aere`, `work`, `state`.
- `AERE_BENCH_APP` points at the bench Aere (default `$BENCH_HOME/app/Aere Browser Dev.app`).
- A run resumes: runs already recorded without a harness error are skipped. Pass `--results DIR` for a fresh folder.
- A real run takes `/tmp/aere-bench/QUIET` the way `tools/bench/realworld.py` does (created exclusively with the
  wrapper's pid, waited on every 30 s while someone else holds it, removed only by its owner), so it never overlaps the
  speed benchmarks. `--dry-run` takes no lock.
- Offline tests: from `vendor/ardia-bench`, `python3 -I harness/test_scheduler.py`, `python3 -I harness/test_grading.py`,
  `python3 -I harness/test_aere_side.py`.

## How the Aere side runs a task

Modeled on Ardia's side in its MCP mode (`ardia_side.py`), with the same model keys, `claude -p` / `codex exec` flags,
deadlines, grading (`grading.py`) and token and time accounting (`parse_claude` / `parse_codex`: input, cached, output
and total tokens, `wall_s` around the agent process only, `time_to_correct_s` from the checker's `completed_at_ms`).

1. Start the task's servers on the lane's port offset and reset the task (`POST /api/reset`; the baseline must fail).
2. **Fresh profile:** quit any bench Aere this harness started, run `tools/bench/cleanup-bench-app.sh` (removes the bench
   copy's Application Support folder, WebKit data, caches, saved state and its defaults domain; it refuses while a bench
   copy runs), then `defaults import com.sanskarthapa.Aere-Browser.dev.bench` with:
   - `aere.agents.enabled = YES`: Settings ▸ Agents ▸ "Let coding agents use Aere" on, so the bridge listens at launch
     (`AgentBridgeFeature.install`) and the hidden Agent profile is made at the first session;
   - `aere.agents.bridge.clientTokens = {agent:<sha256 of key>: {name, target, via: mcp}}`: a fresh Connect key, made
     the way Settings ▸ Agents ▸ Connect makes one (`aere_` + base64url of 32 random bytes, `AgentClientTokens`), so the
     helper's client is *verified*;
   - `aere.agents.bridge.allowedClients = {agent:<sha256>: name}`: that client answered "Always", so the
     "<Agent> wants to use Aere" card never appears (`AgentBridgeConsent.request` returns `.always` at once).
   Only the key's hash is written; the key itself lives in the run's MCP config (mode 0600, deleted after the run) and
   is redacted from the run record.
3. **Launch:** `open -n -g -a "<bench copy>" <start_url> --args --skip-onboarding --external-links-as-tabs` (the
   speed benchmarks' launch), so `start_url` is the one tab of a fresh window; wait for the process and for the agent
   socket (`<helper> --socket-path`: `~/Library/Application Support/Aere Browser Dev bench/Agents/aere.sock`).
4. **Agent:** Claude Code gets `--mcp-config` with one server, `aere`: `<bench copy>/Contents/Helpers/aere mcp` with
   `AERE_CLIENT_TOKEN=<key>`, `AERE_SOCKET=<that socket>`, `AERE_HELPER_NO_LAUNCH=1`, plus `--tools Read,Write` and
   `ENABLE_TOOL_SEARCH=false` as in Ardia's MCP mode; Codex gets the same server through `-c mcp_servers.aere.*`. The
   agent's own environment loses any inherited `AERE_*` variable and points `AERE_SOCKET` at the bench copy, so a stray
   `aere` command reaches the bench copy (whose peer check refuses any other helper), never a person's Aere.
5. **Prompt:** the task's prompt verbatim (with Ardia's "Today is …" line), then one neutral last line, the counterpart
   of Ardia's "Use the `ardia` command with `--port 9371` to reach this Ardia instance.":
   `Use the `aere` MCP server to reach this Aere instance.` Nothing else: what the tools are and that the person's tab
   can be looked up comes from Aere's own MCP instructions and tool list, as it would for any user.
6. After the agent exits (or its deadline), read the checker, quit Aere. The next run starts from step 1 again.

**Lanes: one Aere at a time.** Every bench copy keeps its data, its defaults domain and its agent socket in one place per
bundle id, so two instances can't run side by side. The patched scheduler puts every `aere` contender (Claude Code and
Codex) in one lane group capped at one lane; other sides still run next to it. (A `--ui-testing-storage-id` launch would
give each instance its own folder and socket, but it also switches the app into test mode, so the bench doesn't use it.)

## Open items

1. **No way to pre-grant the task's sites (blocks unattended Aere runs).** Aere asks the person before an agent opens or
   acts on a site: grants come only from the Aere-drawn card or from the person typing an address in an agent tab
   (`docs/features/m18-agent-safety.md` "Grants"; stored "Always" grants live in the `agent_grants` table of the
   profile, which a fresh profile doesn't have and the bench must not write by hand). Every task origin
   (`http://127.0.0.1:<port>`, 1–3 per task, at the lane's port offset) would wait on a card nobody answers, then fail
   after 120 s. So `aere_side.py` refuses to start a run unless:
   - the app has a launch switch **`--agent-grant-origins=<origin>,<origin>,…`** (detected by looking for that string in
     the bench copy's executable; nothing is launched to check), and then passes it with exactly the task's origins; or
   - the contender says `"attended": true`: a person answers the cards (the record says `"attended": true`,
     `"site_grants": "cards"`; times then include the person, so such runs are for smoke tests only).

   **What's missing in the app:** `--agent-grant-origins=` honoured only in Dev builds (`AereBuildIdentity.isDev`, like
   the other test and benchmark switches in `AereLaunchOptions.parse`): each listed origin (exact `scheme://host:port`,
   `AgentOrigin` rules) gets read + act for every agent session of that launch, as if the person had answered "Allow"
   for the session; never over a hard block, never stored, audited like a card answer (`allowed:launch switch`).
2. **`shop` can't pass on Aere by design.** The store's checkout is `/checkout`, and Aere's hard blocks refuse
   checkout and payment pages to agents whatever the grants ("payment and checkout pages are never opened by agents",
   `AgentHardBlocks.swift`). Ardia and Aside have no such rule. Results report `shop` as **blocked by design** (decided 2026-12-18), not as a failure. The
   hard block stays: no switch lifts it.
3. **`workspace` needs a download and an upload.** Its Files tab downloads `vendor-checklist.csv` and uploads an edited
   copy. Aere asks the person for every agent download (no scope) and only lets an agent upload from folders the person
   granted in the UI for that session. Unattended, the task fails at that step; results report `workspace` as **blocked by design** (decided 2026-12-18). Downloads and uploads
   keep asking the person; no switch lifts that.
4. **Aside driver.** Ardia's runner drives Aside through `aside_run.mjs`, which is not public. We need our own driver
   that keeps the same contract so `runner.run_aside` / `normalize_aside` work unchanged:
   `node <driver> <run_id> --task <id> --registry <resolved tasks.json> --out <dir> --model <name> --visibility covered
   [--effort <level>]` writes `<dir>/aside-<run_id>.json` with `status` (`ok` / `timeout` / `error` /
   `memory_contaminated`), `started_at`, `sent_at`, `duration_s`, `final_message`, `steps`, `tokens.totalTokens` (+ the
   rest), `model_used`, `effort_used`, `check` (the task's `/api/check` after the run), `time_to_correct_s`; and
   `node <driver> --restore-memory` puts Aside's agent memory back after a plan. What it has to do: start the installed,
   signed-in Aside with `start_url` as the only tab, open its agent, pick the model and effort, send the prompt, wait for
   the agent to finish or the deadline, record timings and the token count Aside reports, then read the checker. It
   depends on Aside's UI (accessibility tree or a debugging port), so it isn't small: not written yet. Until then leave
   `aside-opus` out of the plans you run.
5. **The person's tab vs the agent's tab.** Ardia's agent drives the prepared `start_url` tab itself. An Aere agent never
   drives the person's tabs: it can read the front tab's address with the `browser` tool and opens its own tab in the
   hidden Agent profile. So the prompt's "open in this tab" costs an Aere agent one extra call, and its first visit to
   `start_url` is a fresh load in the Agent profile. Check on the first smoke run that `--external-links-as-tabs` with a
   fresh profile leaves exactly one tab (no extra new-tab page).
6. **Not yet run end to end.** Only offline tests and dry runs so far: the first real `smoke` (attended, or after item 1
   lands) should confirm the launch, the socket wait, the seeded "Always" (no consent card) and the token accounting.
7. **Dry-run timelines with a busy Mac.** `--dry-run` models memory from the machine's current use; when it starts high
   (another job running), the simulated five-contender plan can stall at the harness's 75 % hold line. Real runs gate on
   real memory and stop after 15 minutes without progress ("resume later"); run with the Mac otherwise quiet.
