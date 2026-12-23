# Not counted: Screen Sharing was on

Everything measured on 21–22 Dec 2026 before 04:24 PT. A Screen Sharing session was connected to the Mac, which costs
CPU and GPU time while the screen changes, so the owner asked for a restart from the beginning. Kept for the record; none
of it is in the final numbers.

## What is here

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
