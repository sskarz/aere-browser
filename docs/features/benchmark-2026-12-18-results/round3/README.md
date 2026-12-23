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

## Final run (from 22 Dec 2026, 04:26 PT)

Started again from the beginning because Screen Sharing had been connected during the first try; those results are in
[`screen-sharing-on/`](screen-sharing-on/README.md) and are not counted.

- Screen Sharing is checked before every chunk and every 5 s during it; a chunk that saw a connection is run again.
- The permission prompt that was on screen earlier is gone.
- Aside's background helper is ended after each throwaway launch: left over from a deleted profile, it probably held up
  the next cold launch (10.7 s against 2.2 s).
- `summary.md` (launch, tabs, memory, idle, power), `speedometer.md`, `rows.json`; one folder per finished chunk.
- [`agents/agent-round.md`](agents/agent-round.md): the AI agent round. Aere there is a Dev-flavor copy of beta 44
  (5e09dfb) with PR 211 (e9445bc) merged, whose switch allows the task's own site in advance; Ardia is a copy of 0.2.52.
  Both are driven by Claude Code with the same model and effort. Aside (2.0.2651.161) runs its own agent and default
  model, so that column compares whole products. One try per task.
- Rounds counted: launch, tabs, memory and Speedometer 3 each; idle and power 1 each. Round 2 of idle and power was
  skipped on 22 Dec to free the Mac, so treat small differences in those rows as noise.
- Idle round 2 was stopped after Zen and Helium (both valid, not in the tables). Zen used 15 % CPU with one tab two minutes after loading,
  against 16 % in round 1, so that is repeatable; with 20 tabs it stays under 1 %. The cause is not known.
- Speedometer, Aside: 2 valid runs of 3. Its third froze at test 8 of 580 and was not repeated.
- Power, Safari: the first run stopped when Universal Control (another Mac's pointer) came to the front. Run again at 13:01 (VALID);
  that run is the one counted. Universal Control was logged from 09:45 on and did not come to the front again during a test.
- Tabs, Zen's new window: only 1 of 5 tries per round had a valid recording clock, so do not rank Zen on it.
- `as-shipped.md`: memory once more with every browser's own tab sleeping, one round. Not the matched rows.
- Tabs, round 1: tab switch and new window are missing for Firefox, Zen and Dia, and Aere's new window has no clock check.
  Firefox and Zen ignored a key sent right after the switch before it; Dia's ⌘1–⌘4 open its built-in favourites (⌘5 and up
  are used now). Fixed before round 2.
- Aere beta 44: after a second window closes, the first window's page area stays blank until the tab is switched. The
  harness now switches to another tab and back between tries (not timed).
