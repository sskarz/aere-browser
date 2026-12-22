# Browser settings on the new Mac mini, read 21 Dec 2026 (nothing launched or changed)

"Bench" is what the harness runs. Every browser but Safari and Dia starts from a fresh profile on each launch, so the
owner's own settings there do not reach the results. Dia starts from a copy of the owner's signed-in profile.

| Browser | Version | Profile in the bench | Built-in blocking (kept as shipped) | Extensions | Tab sleeping as shipped | In the bench | Local Network answer |
|---|---|---|---|---|---|---|---|
| Aere | 1.0.0 beta 44 (1009, commit 5e09dfb) | fresh, owner's data stashed | on | none | after 30 min; at most 10 background tabs loaded | off (its own setting, Never) | n/a |
| Safari | 27.3 | the owner's own, private window | not readable | not readable (off in private windows unless allowed there) | no setting | cannot be matched | none recorded |
| Chrome | 159.0.8154.113 | fresh | no general ad blocker | none | not readable; default expected | default | not answered |
| Firefox | 162.0.1 | fresh | standard | none | on low memory only | off | not answered |
| Zen | 1.27.1b | fresh | standard | none | on low memory only | off | not answered |
| Helium | 0.23.4.1 | fresh | uBlock Origin built in | none added | nothing set | default | not answered |
| Ardia | 0.2.52 | fresh | uBlock Origin built in | none added | on, balanced, after 4 h | off | not answered |
| Dia | 1.62.2 | copy of the owner's | on | none added | nothing set | default | off (switched off by the owner, 21 Dec) |
| Aside | 2.0.2651.161 | fresh, signed out | no blocking setting found | none added | nothing set | default | not answered |

All eight installed browsers have valid signatures; the seven that are not Apple's are notarized. First-run screens,
default-browser prompts and sync are switched off by launch arguments or fresh-profile preferences where the harness has
them. Hardware acceleration and zoom: no changed value was found in the readable profiles (Zen, Helium, Ardia, Dia, Aside).
macOS refuses access to the profile folders of Safari, Chrome and Firefox; that was not worked around.

## Audit notes

- Round 2's blank tab-switch rows: Aere and Zen put a new tab on top, so Cmd-1 / Cmd-2 were swapped; Ardia appears to
  keep a start tab first, so its keys are one further along. The harness now probes the keys before timing. Only the
  offline self-tests cover this so far; no browser has been launched with it.
- Aere keeps at most 10 background tabs loaded by default. Its round 2 memory was 473 MB at 10 tabs and 491 MB at 20,
  so the 20-tab value was probably not like for like.
- System audio is muted for every browser, the video power row included; the script checks it before each chunk.
- A macOS permission prompt (Local Network, for a test build of Aere) was on screen when the run was due to start. Input
  now stops while one is up, so no key can answer it. Launch and Speedometer send no keys, so they may run with it on
  screen, for every browser alike; `with-prompt.txt` in the results lists those chunks. The other rows wait.
- Not matched: Safari (no tab-sleep setting, no restore row), and each browser's own blocking (kept on purpose).

## Plan (`tools/bench/new-mini-run.sh`)

Preflight, then 3 rounds of launch, tabs, memory and Speedometer 3, then 2 of idle and power, all with tab sleeping off
wherever there is a setting. Last, if time allows, memory again "as shipped", in its own summary. The settings live in
throwaway profiles or launch arguments, so there is nothing to put back in the owner's profiles.

## Results so far (22 Dec 2026)

`summary.md` (launch), `speedometer.md`, `rows.json`; one folder per finished chunk; `run.log`.

- **Screen Sharing connected** during everything so far (launch round 1, Speedometer round 1), and the Local Network
  prompt was on screen. Encoding the screen costs some CPU and GPU time, for every browser alike. `conditions.log` has
  both, once a minute; it starts at 23:03, but the connection was already there when launch round 1 started.
- The run stopped at 00:07 when the session driving it paused. Launch round 1 and all nine Speedometer runs of round 1
  were finished by then. The script had also started MotionMark by mistake (a missing option, fixed); those partial rows
  are left out.
- Zen and Dia have no restore launch in round 1: the restored window or tab was never seen.

AI agent round: [`agents/agent-round.md`](agents/agent-round.md). Aere there is a Dev-flavor copy of beta 44 (5e09dfb) with
PR 211 (e9445bc) merged, whose switch allows the task's own site in advance; Ardia is a copy of 0.2.52. Both were driven
by Claude Code with the same model and effort. One try per task, so single results can be luck.

Aside is 2.0.2651.161, driven through its own command line (`aside exec`) with its own agent and default model, so that
column compares whole products, not browsers on one model. Aere's workspace task was run a second time after the crash;
the table shows the first try and the note covers both.
