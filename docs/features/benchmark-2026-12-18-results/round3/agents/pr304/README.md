# AI agent round, PR 304: Aere against Ardia on the same morning, two tries each

December 24, 2026, 11:29 to 12:03, on the Mac mini. The same eight tasks and rules as in [`../pr287`](../pr287/README.md): each graded by its own checker, in the order Aere, Ardia, Ardia, Aere for every task. Same model (Claude Opus 5.5, effort high) and Claude Code version (2.1.352) for both. Ardia 0.2.52 with its command line 0.11.0 and its own skill.

**Both passed 16 of 16.** Aere took 44 s a task on average and Ardia 65 s, without the time permission cards were up. With the cards, Aere took 45 s. Aere was faster on average in all eight tasks; in booking by 2 s only, and there Ardia's first try was 0.4 s faster than Aere's.

| Task | Aere, try 1 | Aere, try 2 | Ardia, try 1 | Ardia, try 2 |
|---|---|---|---|---|
| calendar | pass (5), 23 s, 6 calls | pass (5), 24 s, 7 calls | pass (5), 26 s, 6 calls | pass (5), 28 s, 5 calls |
| ledger | pass (4 of 4), 31 s, 6 calls | pass (4 of 4), 29 s, 5 calls | pass (4 of 4), 33 s, 5 calls | pass (4 of 4), 35 s, 7 calls |
| research | pass (7 of 7), 31 s, 7 calls | pass (7 of 7), 35 s, 8 calls | pass (7 of 7), 39 s, 6 calls | pass (7 of 7), 51 s, 8 calls |
| booking | pass (8 of 8), 40 s, 9 calls | pass (8 of 8), 46 s, 10 calls | pass (8 of 8), 39 s, 9 calls | pass (8 of 8), 50 s, 12 calls |
| shop | pass (6 of 6), 53 s, 12 calls | pass (6 of 6), 71 s, 15 calls | pass (6 of 6), 119 s, 25 calls | pass (6 of 6), 106 s, 21 calls |
| workspace | pass (6 of 6), 56 s, 17 calls | pass (6 of 6), 66 s, 20 calls | pass (6 of 6), 125 s, 29 calls | pass (6 of 6), 108 s, 23 calls |
| triage | pass (4 of 4), 37 s, 12 calls | pass (4 of 4), 37 s, 12 calls | pass (4 of 4), 55 s, 12 calls | pass (4 of 4), 58 s, 13 calls |
| multitab | pass (6 of 6), 55 s, 15 calls | pass (6 of 6), 75 s, 21 calls | pass (6 of 6), 75 s, 15 calls | pass (6 of 6), 87 s, 15 calls |
| **mean time** | **41 s** | **48 s** | **64 s** | **66 s** |

In brackets: what the checker found right. Calls are the agent's browser calls; one call can hold a script with many steps, in both browsers. Aere's times leave out the cards listed below; Ardia showed none.

## Where the time went

Means of the two tries, in seconds. "Calls" is the time a call was running, cards left out. "Model" is everything else, nearly all of it the model thinking and writing.

| Task | Aere calls | Aere model | Ardia calls | Ardia model | Aere tokens | Ardia tokens |
|---|---|---|---|---|---|---|
| calendar | 1.8 | 21.5 | 2.8 | 24.4 | 59,000 | 184,000 |
| ledger | 1.2 | 29.0 | 1.9 | 32.3 | 62,000 | 225,000 |
| research | 2.0 | 30.9 | 3.2 | 41.8 | 103,000 | 260,000 |
| booking | 2.1 | 40.6 | 3.0 | 41.8 | 167,000 | 370,000 |
| shop | 5.4 | 56.5 | 5.9 | 106.6 | 398,000 | 1,061,000 |
| workspace | 2.2 | 58.9 | 8.0 | 108.5 | 252,000 | 1,012,000 |
| triage | 2.5 | 34.5 | 7.7 | 48.8 | 162,000 | 431,000 |
| multitab | 9.0 | 56.0 | 18.1 | 63.0 | 341,000 | 684,000 |
| **mean** | 3.3 | 41.0 | 6.3 | 58.4 | 193,000 | 528,000 |

## Compared with PR 287, the night before

| Mean of 16 runs | Aere, PR 287 | Aere, PR 304 | Ardia, then | Ardia, now |
|---|---|---|---|---|
| time without cards | 45.0 s | 44.3 s | 66.3 s | 64.7 s |
| time with cards | 45.8 s | 45.2 s | 66.3 s | 64.7 s |
| model's time per turn | 3.2 s | 3.3 s | 3.6 s | 3.6 s |
| calls | 11.6 | 11.4 | 13.6 | 13.2 |
| tokens | 195,000 | 193,000 | 545,000 | 528,000 |

- **About level with PR 287.** calendar, ledger and shop were faster, workspace and multitab slower.
- Two tries per task are few: differences of 10 to 15 s in one task can be chance.
- **PR 304's change to batches wasn't tested**: no agent used a batch in either round.

## Turns Aere's agent lost

About 29 of 182 calls, 23 of 186 in the PR 287 round. Counted by reading every transcript, with the same rules as far as possible; what counts as lost is a judgement.

| Cause | Lost | Where |
|---|---|---|
| a reference was out of date | 9 | booking 2, research 2, workspace 2, multitab 3 |
| a name wasn't found | 2 | workspace, multitab |
| tabs mixed up | 3 | workspace 2, multitab 1 |
| a folded seat map opened with a second read | 2 | booking, both tries |
| `help` for editing text | 2 | workspace, both tries |
| `inspect` of text it already had | 2 | workspace, both tries |
| a click on an event, which does nothing in this calendar | 2 | calendar, both tries |
| other, one each | 7 | ledger 1, workspace 3, shop 1, multitab 2 |

- **Out-of-date references** are still the largest cause. Four come from going to another address and using a reference from before, five from a page that drew itself again. In four of those five the error named the right element.
- In workspace the cell that was drawn again had the same name ("Contingency %") both times.
- By task: workspace 12, multitab 7, booking 4, calendar 2, research 2, ledger 1, shop 1, triage 0.

## Read this before comparing with other rounds

- Compare only runs from the same hour: the model's speed changes over the day.
- Aere was allowed on the tasks' own local sites in advance (the switch from PR 211). Someone using a site for the first time would get a card for it.
- Ardia's agent works in the tab that is already open; Aere's agent opens its own.

## Cards in Aere

| Run | Card | Up for |
|---|---|---|
| shop, try 1 | "wants to check out", Allow | 3.1 s |
| shop, try 2 | "wants to check out", Allow, twice | 3.1 s, 1.9 s |
| workspace, try 1 and 2 | "wants to upload “vendor-checklist.csv”", Allow | 3.2 s, about 2.9 s |
| workspace, try 2 | "wants to download vendor-checklist.csv", not answered | until the end of the run |

The download card isn't taken off the time, because the agent went on without it and read the file another way. The helper's log runs that card and the upload card together (27.2 s in `cards`), so the upload's 2.9 s is the length of the call that waited for it. The helper is the one from the earlier rounds: a real mouse click on Allow, only for the tasks' own local sites and the task's own file.

## The build

`9a0abd66` on `claude/project-thread-f0j0oh`, with no patch. Every run started a fresh copy of its browser; the start is not in the times. No run was repeated, nothing was changed between runs, and neither browser crashed. Screen Sharing was off and no build or test was running at the start. The installed Aere was open and idle.

`agent-runs.json` has every run (`net_s` is the time without cards); `transcripts/` has what each agent did, with personal text removed.
