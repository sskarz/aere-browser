# AI agent round, PR 287: Aere against Ardia on the same night, two tries each

December 24, 2026, 0:09 to 0:44, on the Mac mini. The same eight tasks and rules as in [`../pr282`](../pr282/README.md): each graded by its own checker, in the order Aere, Ardia, Ardia, Aere for every task. Same model (Claude Opus 5.5, effort high) and Claude Code version (2.1.352) for both. Ardia 0.2.52 with its command line 0.11.0 and its own skill.

**Both passed 16 of 16.** Aere took 45 s a task on average and Ardia 66 s, without the time permission cards were up. With the cards, Aere took 46 s. Aere was faster in all eight tasks; in booking by 2 s only.

| Task | Aere, try 1 | Aere, try 2 | Ardia, try 1 | Ardia, try 2 |
|---|---|---|---|---|
| calendar | pass (5), 47 s, 9 calls | pass (5), 30 s, 5 calls | pass (5), 39 s, 5 calls | pass (5), 50 s, 8 calls |
| ledger | pass (4 of 4), 46 s, 6 calls | pass (4 of 4), 31 s, 6 calls | pass (4 of 4), 38 s, 5 calls | pass (4 of 4), 59 s, 9 calls |
| research | pass (7 of 7), 34 s, 8 calls | pass (7 of 7), 30 s, 8 calls | pass (7 of 7), 39 s, 6 calls | pass (7 of 7), 35 s, 5 calls |
| booking | pass (8 of 8), 39 s, 10 calls | pass (8 of 8), 44 s, 12 calls | pass (8 of 8), 43 s, 10 calls | pass (8 of 8), 43 s, 10 calls |
| shop | pass (6 of 6), 56 s, 13 calls | pass (6 of 6), 83 s, 21 calls | pass (6 of 6), 100 s, 22 calls | pass (6 of 6), 90 s, 20 calls |
| workspace | pass (6 of 6), 48 s, 16 calls | pass (6 of 6), 57 s, 18 calls | pass (6 of 6), 142 s, 31 calls | pass (6 of 6), 96 s, 24 calls |
| triage | pass (4 of 4), 37 s, 13 calls | pass (4 of 4), 42 s, 14 calls | pass (4 of 4), 59 s, 15 calls | pass (4 of 4), 51 s, 15 calls |
| multitab | pass (6 of 6), 49 s, 14 calls | pass (6 of 6), 48 s, 13 calls | pass (6 of 6), 92 s, 14 calls | pass (6 of 6), 86 s, 19 calls |
| **mean time** | **44 s** | **46 s** | **69 s** | **64 s** |

In brackets: what the checker found right. Calls are the agent's browser calls; one call can hold a script with many steps, in both browsers. Aere's times leave out the cards listed below; Ardia showed none.

## Where the time went

Means of the two tries, in seconds. "Calls" is the time a call was running, cards left out. "Model" is everything else, nearly all of it the model thinking and writing.

| Task | Aere calls | Aere model | Ardia calls | Ardia model | Aere tokens | Ardia tokens |
|---|---|---|---|---|---|---|
| calendar | 1.9 | 36.4 | 3.0 | 41.3 | 59,000 | 210,000 |
| ledger | 1.2 | 37.2 | 1.5 | 46.9 | 66,000 | 253,000 |
| research | 2.6 | 29.1 | 2.2 | 35.0 | 119,000 | 210,000 |
| booking | 2.2 | 39.3 | 3.0 | 40.0 | 189,000 | 360,000 |
| shop | 5.6 | 63.5 | 5.8 | 89.0 | 505,000 | 992,000 |
| workspace | 1.8 | 50.6 | 5.9 | 113.1 | 215,000 | 1,139,000 |
| triage | 2.7 | 37.0 | 7.3 | 47.5 | 188,000 | 505,000 |
| multitab | 8.6 | 40.0 | 23.0 | 65.8 | 224,000 | 695,000 |
| **mean** | **3.3** | **41.7** | **6.5** | **59.8** | **195,000** | **545,000** |

## Compared with PR 282, the evening before

| Mean of 16 runs | Aere, PR 282 | Aere, PR 287 | Ardia, then | Ardia, now |
|---|---|---|---|---|
| time without cards | 46.8 s | 45.0 s | 62.5 s | 66.3 s |
| time with cards | 47.8 s | 45.8 s | 62.5 s | 66.3 s |
| model's time per turn | 3.0 s | 3.2 s | 3.3 s | 3.6 s |
| calls | 13.2 | 11.6 | 14.0 | 13.6 |
| tokens | 214,000 | 195,000 | 552,000 | 545,000 |

- **Aere needs fewer steps**: 186 calls in the 16 runs, 211 then. workspace (26 to 17 a try) and multitab (18 to 13.5) account for all of it; shop went up (14.5 to 17).
- The model was about a tenth slower tonight, for both browsers, so the steps saved show only partly in the seconds. Aere took 32% less time than Ardia, 25% then.
- calendar took longer than in the last round (38 s, 28 s then). Most of that is try 1, where the model was slow and the agent looked at the week twice.
- Two tries per task are few: single runs of one task differed by up to 17 s in Aere and 45 s in Ardia.

## Turns Aere's agent lost

About 23 of 186 calls, 37 of 211 in the PR 282 round. Counted the same way, by reading every transcript; what counts as lost is a judgement.

| Cause | PR 282 | PR 287 |
|---|---|---|
| a long field was cut | 6 | 0 |
| a name wasn't found | 8 | 1 |
| the wrong tab, or `tabs new` that did nothing | 4 | 0 |
| a reference was out of date | 8 | 8 |
| everything else | 11 | 14 |

- **Long fields:** both workspace tries got the whole brief from one read.
- **Names:** `Board prep` without its time worked in calendar try 2. The one miss is in multitab try 1: `button "Kontor integration kickoff"` for a button that also has the time in its name. That is meant, since a button's time can say what it acts on.
- **Tabs:** in both workspace tries the last script went to the right tab without naming it, after a CSV had been opened in a second one.
- **Out-of-date references are the largest single cause now.** Half come from going to another address and back in the same script (ledger, research, multitab twice), half from a page that drew itself again (booking twice, workspace, triage). The error named the right element for the second half, and the agent went on from there, but it costs a call each time.

| Task | Lost | What happened |
|---|---|---|
| calendar | try 1: 2, try 2: 0 | A second read for the rest of the week ("23 items, showing 8"); a click on an event, which does nothing in this calendar. |
| ledger | try 1: 1, try 2: 1 | Try 1: a reference from before a `navigate`. Try 2: `fetch` in a script (not available). |
| research | try 1: 1, try 2: 0 | A reference from before a `navigate`. |
| booking | try 1: 2, try 2: 2 | A second look for the free seats; in try 2 `aere.rows()` of the seat map gave only the letters and crosses in the cells, not the seats' names. The passenger choices were drawn again in the middle of a script. |
| shop | try 1: 1, try 2: 4 | Try 1 cut the order summary out of its own output. Try 2: a mistake in its own script, `help`, a help address that doesn't exist, and a list of the tabs. It also read the shop's news page and tried an expired code from it, which isn't counted. |
| workspace | try 1: 2, try 2: 3 | `help` for dragging, both times. Try 1: a table drawn again. Try 2: an `inspect` of text it already had, and an empty script. |
| triage | try 1: 0, try 2: 1 | The comment field was drawn again. |
| multitab | try 1: 2, try 2: 1 | References from before a `navigate`; the button's name above. |

`aere.rows()` was used in the ledger (5 times) and once in booking. `aere.read()` appears 113 times in the scripts.

## Read this before comparing with other rounds

- Compare only runs from the same hour: the model's speed changes over the day.
- Aere was allowed on the tasks' own local sites in advance (the switch from PR 211). Someone using a site for the first time would get a card for it.
- Ardia's agent works in the tab that is already open; Aere's agent opens its own.

## Cards in Aere

| Run | Card | Up for |
|---|---|---|
| shop, try 1 and 2 | "wants to check out", Allow | 3.1 s, 3.1 s |
| workspace, try 1 and 2 | "wants to upload “vendor-checklist.csv”", Allow | 3.2 s, 3.2 s |

No other card came up. The helper is the one from the earlier rounds: a real mouse click on Allow, only for the tasks' own local sites and the task's own file.

## The build

`0a88612b` on `claude/project-thread-ina27q`, with no patch. Every run started a fresh copy of its browser; the start is not in the times. No run was repeated, nothing was changed between runs, and neither browser crashed. Screen Sharing was off and no build or test was running. The installed Aere was open and idle, which it wasn't in the PR 282 round.

`agent-runs.json` has every run (`net_s` is the time without cards); `transcripts/` has what each agent did, with personal text removed.
