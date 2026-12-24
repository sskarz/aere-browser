# AI agent round, PR 282: Aere against Ardia on the same evening, two tries each

December 23, 2026, 18:11 to 18:45, on the Mac mini. The same eight tasks and rules as in [`../pr278`](../pr278/README.md): each graded by its own checker, in the order Aere, Ardia, Ardia, Aere for every task. Same model (Claude Opus 5.5, effort high) and Claude Code version (2.1.352) for both. Ardia 0.2.52 with its command line 0.11.0 and its own skill.

**Both passed 16 of 16.** Aere took 47 s a task on average and Ardia 63 s, without the time permission cards were up. With the cards, Aere took 48 s. Aere was faster in seven tasks; Ardia was faster in the ledger (32 s against 36 s).

| Task | Aere, try 1 | Aere, try 2 | Ardia, try 1 | Ardia, try 2 |
|---|---|---|---|---|
| calendar | pass (5), 29 s, 8 calls | pass (5), 28 s, 7 calls | pass (5), 34 s, 7 calls | pass (5), 34 s, 7 calls |
| ledger | pass (4 of 4), 35 s, 8 calls | pass (4 of 4), 37 s, 7 calls | pass (4 of 4), 33 s, 5 calls | pass (4 of 4), 31 s, 6 calls |
| research | pass (7 of 7), 32 s, 8 calls | pass (7 of 7), 29 s, 6 calls | pass (7 of 7), 31 s, 5 calls | pass (7 of 7), 42 s, 7 calls |
| booking | pass (8 of 8), 46 s, 12 calls | pass (8 of 8), 41 s, 10 calls | pass (8 of 8), 39 s, 9 calls | pass (8 of 8), 54 s, 13 calls |
| shop | pass (6 of 6), 66 s, 15 calls | pass (6 of 6), 65 s, 14 calls | pass (6 of 6), 87 s, 22 calls | pass (6 of 6), 104 s, 27 calls |
| workspace | pass (6 of 6), 65 s, 26 calls | pass (6 of 6), 68 s, 26 calls | pass (6 of 6), 101 s, 23 calls | pass (6 of 6), 110 s, 25 calls |
| triage | pass (4 of 4), 45 s, 16 calls | pass (4 of 4), 34 s, 12 calls | pass (4 of 4), 56 s, 17 calls | pass (4 of 4), 70 s, 19 calls |
| multitab | pass (6 of 6), 73 s, 21 calls | pass (6 of 6), 57 s, 15 calls | pass (6 of 6), 98 s, 19 calls | pass (6 of 6), 77 s, 13 calls |
| **mean time** | **49 s** | **45 s** | **60 s** | **65 s** |

In brackets: what the checker found right. Calls are the agent's browser calls; one call can hold a script with many steps, in both browsers. Aere's times leave out the cards listed below; Ardia showed none.

## Where the time went

Means of the two tries, in seconds. "Calls" is the time a call was running, cards left out. "Model" is everything else, nearly all of it the model thinking and writing.

| Task | Aere calls | Aere model | Ardia calls | Ardia model | Aere tokens | Ardia tokens |
|---|---|---|---|---|---|---|
| calendar | 1.9 | 26.6 | 3.1 | 30.9 | 65,000 | 223,000 |
| ledger | 1.2 | 35.0 | 1.5 | 30.8 | 79,000 | 198,000 |
| research | 2.3 | 28.0 | 2.3 | 34.0 | 98,000 | 223,000 |
| booking | 2.3 | 40.9 | 4.3 | 42.2 | 186,000 | 385,000 |
| shop | 5.8 | 59.6 | 8.5 | 86.7 | 390,000 | 1,132,000 |
| workspace | 1.8 | 64.8 | 5.7 | 99.5 | 304,000 | 1,009,000 |
| triage | 2.6 | 36.6 | 7.8 | 55.2 | 206,000 | 580,000 |
| multitab | 8.5 | 56.4 | 19.7 | 67.6 | 386,000 | 665,000 |
| **mean** | **3.3** | **43.5** | **6.6** | **55.9** | **214,000** | **552,000** |

## Compared with PR 278, the same morning

| Mean of 16 runs | Aere, PR 278 | Aere, PR 282 | Ardia, then | Ardia, now |
|---|---|---|---|---|
| time without cards | 58.9 s | 46.8 s | 87.5 s | 62.5 s |
| time with cards | 74.8 s | 47.8 s | 87.5 s | 62.5 s |
| model's time per turn | 3.9 s | 3.0 s | 4.4 s | 3.3 s |
| calls | 12.9 | 13.2 | 14.3 | 14.0 |
| tokens | 206,000 | 214,000 | 581,000 | 552,000 |

- **What PR 282 gained is the card in research.** That task took 162 s with its unanswered card in the last round and 30 s now. One of the two tries began with `page` again: the address opened in the agent's own tab at once, without a card.
- **Everything else that got faster is the model.** It answered about a quarter faster than in the morning, for both browsers. Aere's calls and tokens per task didn't go down, so these eight tasks don't show that whole reads or `aere.rows()` save steps.
- **Aere's lead without cards is smaller than in the morning:** 25% less time than Ardia, 33% then. With cards it is larger: 24% now, 15% then.
- Two tries per task are few: single runs of one task differed by up to 21 s.

## Were the new reads used?

- **`aere.rows()`: in the ledger only**, in both tries (7 uses), on the CSV export and once on the page's own table. Both totals were right. No other task had a table to add up.
- **Whole reads: yes.** `aere.read()` appears 106 times in the scripts of the 16 runs, and several of them searched the text for what they needed: seats still free, one product's details, the order summary.
- A whole read that is only printed comes out in the short form. That is meant, but it cost both booking tries a second read for the seat map ("31 items, showing 8").

## Turns Aere's agent lost

About 37 of 211 calls, by reading every transcript; what counts as lost is a judgement. The number after a try is its lost calls.

| Task | Lost | What happened |
|---|---|---|
| calendar | try 1: 2, try 2: 1 | Clicked `Board prep`; the event is called "Board prep · 09:00". The error's nearest match was the checkbox "Board". Try 1 then needed `find`. |
| ledger | try 1: 2, try 2: 1 | Try 1: `fetch` in a script (not available), then a reference from before a `navigate`. Try 2: `button /Load more/` isn't a name Aere knows, the script swallowed the error, and one more look was needed. |
| research | try 1: 1, try 2: 1 | A reference from the first read, used after going away and back. |
| booking | try 1: 2, try 2: 2 | The second read for the seat map. The page redrew its passenger choices in the middle of a script, so a reference was out of date. |
| shop | try 1: 2, try 2: 1 | Guessed a help address that doesn't exist. Try 1 also cut the order summary out of its own output. |
| workspace | try 1: 6, try 2: 6 | The brief's text field is cut at about 120 characters, also with `read full` (about 200 with `inspect`; only the whole page with `read text` shows it all): 3 calls each. At the end a script without a tab ran in the CSV tab in front, where there is no tab "Kanban": 1 each. The rest: `help` twice, a wrong `key` and one read that wasn't needed. |
| triage | try 1: 2, try 2: 0 | `button "Close" in dialog` isn't a name Aere knows. |
| multitab | try 1: 5, try 2: 3 | References out of date after a `navigate` or a redraw (one each try, one more in try 1). Guest options clicked by half their name, or in a script with a mistake of its own. `tabs new <address>` only lists the tabs and doesn't say that it ignored the rest. |

What would save the most, in this order: the full text of an editable field when it is read by itself or with `full`; references that survive a redraw or a return to the same page when there is one clear match; a name that matches by its beginning when only one thing fits; an error that says which tab a script ran in.

The PR 278 round lost its "Kanban" step for the same reason: the script ran in the CSV tab.

## Read this before comparing with other rounds

- Compare only runs from the same hour: the model's speed changes over the day. Ardia took 46 s a task in the clean round (December 22, about 6 a.m.), 88 s in the morning of December 23 and 63 s that evening, with 12, 14 and 14 calls.
- Aere was allowed on the tasks' own local sites in advance (the switch from PR 211). Someone using a site for the first time would get a card for it.
- Ardia's agent works in the tab that is already open; Aere's agent opens its own.

## Cards in Aere

| Run | Card | Up for |
|---|---|---|
| shop, try 1 | "wants to check out", Allow, twice | 3.2 s, 1.9 s |
| shop, try 2 | "wants to check out", Allow, twice | 3.1 s, 1.9 s |
| workspace, try 1 and 2 | "wants to upload “vendor-checklist.csv”", Allow | 3.2 s, 3.3 s |

shop asked twice because the agent left the checkout to look at another page and came back. No other card came up. The helper is the one from the last round: a real mouse click on Allow, only for the tasks' own local sites and the task's own file.

## The build

`86d46634` on `claude/project-thread-ina27q`, with no patch. Every run started a fresh copy of its browser; the start is not in the times. No run was repeated, nothing was changed between runs, and neither browser crashed. Screen Sharing was off and no build or test was running when the round started.

`agent-runs.json` has every run (`net_s` is the time without cards); `transcripts/` has what each agent did, with personal text removed.
