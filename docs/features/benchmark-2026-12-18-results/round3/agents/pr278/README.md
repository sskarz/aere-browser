# AI agent round, PR 278: Aere against Ardia on the same morning, two tries each

December 23, 2026, 9:37 to 10:26, on the Mac mini. Eight everyday web tasks, each graded by its own checker. For every task the runs went Aere, Ardia, Ardia, Aere, so both browsers got the same part of the morning. Same model (Claude Opus 5.5, effort high) and Claude Code version (2.1.352) for both. Ardia 0.2.52 with its command line 0.11.0 and its own skill, as in the clean round.

**Both passed 16 of 16.** Without the time permission cards were up, Aere took 59 s a task on average and Ardia 88 s. With the cards, Aere took 75 s.

| Task | Aere, try 1 | Aere, try 2 | Ardia, try 1 | Ardia, try 2 |
|---|---|---|---|---|
| calendar | pass (5), 36 s, 9 calls | pass (5), 25 s, 5 calls | pass (5), 39 s, 6 calls | pass (5), 36 s, 7 calls |
| ledger | pass (4 of 4), 37 s, 5 calls | pass (4 of 4), 40 s, 7 calls | pass (4 of 4), 46 s, 7 calls | pass (4 of 4), 73 s, 12 calls |
| research | pass (7 of 7), 39 s, 9 calls | pass (7 of 7), 45 s, 9 calls | pass (7 of 7), 46 s, 6 calls | pass (7 of 7), 51 s, 7 calls |
| booking | pass (8 of 8), 57 s, 11 calls | pass (8 of 8), 53 s, 12 calls | pass (8 of 8), 53 s, 10 calls | pass (8 of 8), 60 s, 10 calls |
| shop | pass (6 of 6), 78 s, 12 calls | pass (6 of 6), 82 s, 13 calls | pass (6 of 6), 96 s, 19 calls | pass (6 of 6), 124 s, 26 calls |
| workspace | pass (6 of 6), 77 s, 27 calls | pass (6 of 6), 99 s, 28 calls | pass (6 of 6), 170 s, 25 calls | pass (6 of 6), 141 s, 24 calls |
| triage | pass (4 of 4), 58 s, 12 calls | pass (4 of 4), 42 s, 11 calls | pass (4 of 4), 98 s, 16 calls | pass (4 of 4), 118 s, 17 calls |
| multitab | pass (6 of 6), 86 s, 18 calls | pass (6 of 6), 90 s, 18 calls | pass (6 of 6), 143 s, 20 calls | pass (6 of 6), 105 s, 16 calls |
| **mean time** | **58 s** | **59 s** | **86 s** | **89 s** |

In brackets: what the checker found right. Calls are the agent's browser calls; one call can hold a script with many steps, in both browsers. Aere's times leave out the cards listed below; Ardia showed none.

## Where the time went

Means of the two tries, in seconds. "Calls" is the time a call was running, cards left out. "Model" is everything else, nearly all of it the model thinking and writing.

| Task | Aere calls | Aere model | Ardia calls | Ardia model | Aere tokens | Ardia tokens |
|---|---|---|---|---|---|---|
| calendar | 1.9 | 28.3 | 4.7 | 32.3 | 60,000 | 272,000 |
| ledger | 1.1 | 37.3 | 2.8 | 56.5 | 74,000 | 310,000 |
| research | 2.1 | 39.9 | 3.0 | 45.5 | 117,000 | 237,000 |
| booking | 2.2 | 53.0 | 4.5 | 52.3 | 208,000 | 356,000 |
| shop | 4.8 | 75.2 | 7.4 | 102.8 | 341,000 | 1,074,000 |
| workspace | 1.8 | 85.9 | 13.4 | 142.4 | 324,000 | 998,000 |
| triage | 2.7 | 47.0 | 24.8 | 83.3 | 170,000 | 557,000 |
| multitab | 10.6 | 77.5 | 17.9 | 106.2 | 354,000 | 843,000 |
| **mean** | **3.4** | **55.5** | **9.8** | **77.7** | **206,000** | **581,000** |

Aere lost no task on average once cards are left out. The closest was **booking** (1.6 s apart): in try 1 Aere was 3.7 s slower, all of it the model. In both tries the page redrew its passenger choices in the middle of a script, so a reference was out of date and the agent needed another step.

**research is a clear loss with the card counted:** 162 s against Ardia's 49 s. Aere's agent began with `page` (the person's own tab), which asks. Nobody answered, and it waited 120 s before opening the address itself. PR 278's first read without a question covers `read`, which began the other 14 runs, but not `page`.

## Read this before comparing with other rounds

- **The model answered more slowly this morning.** Ardia took 46 s a task in the clean round (December 22, about 6 a.m.) and 88 s now. Its calls per task were about the same (12 then, 14 now), but the model's time per turn went from 2.6 to 4.4 s. So compare only runs from the same morning. This round doesn't show how the two compare when the model is fast.
- Two tries per task are few: single runs of one task differed by up to 38 s.
- Aere was allowed on the tasks' own local sites in advance (the switch from PR 211). Someone using a site for the first time would get a card for it.
- Ardia's agent works in the tab that is already open; Aere's agent opens its own.

## Cards in Aere

| Run | Card | Up for |
|---|---|---|
| research, try 1 and 2 | "wants to read your page", not answered on purpose | 119.9 s, 120.9 s |
| shop, try 1 and 2 | "wants to check out", Allow | 3.1 s, 3.1 s |
| workspace, try 1 and 2 | "wants to upload “vendor-checklist.csv”", Allow | 3.2 s, 3.1 s |

A small helper looked for a card once a second and pressed Allow with a real mouse click, only for the tasks' own local sites and the task's own file. It first moved the window aside, because an unanswered macOS question lay over that part of the screen. workspace failed in every earlier Aere run because of its upload.

## The build

`dfe7d07a` on `claude/project-thread-ina27q`, with no patch. Later commits of the PR are not in these runs. Every run started a fresh copy of its browser; the start is not in the times. No run was repeated, nothing was changed between runs, and neither browser crashed.

`agent-runs.json` has every run (`net_s` is the time without cards); `transcripts/` has what each agent did, with personal text removed.
