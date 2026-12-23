# AI agent round, PR 273: eight everyday web tasks, two tries each

December 23, 2026, on the Mac mini. Same tasks, model (Claude Opus 5.5, effort high) and Claude Code version (2.1.352) as the beta 46 runs one folder up. Graded by each task's own checker. The Ardia column is one try each, from the earlier round. With so few tries, small time differences mean little.

Times leave out the time a permission card was up; the notes list it.

| Task | PR 273, try 1 | PR 273, try 2 | Beta 46, try 1 | Beta 46, try 2 | Ardia |
|---|---|---|---|---|---|
| calendar | pass, 29 s, 9 calls | pass, 24 s, 7 calls | pass, 32 s, 10 calls | pass, 33 s, 10 calls | pass, 20 s, 5 calls |
| ledger | pass, 36 s, 7 calls | pass, 48 s, 10 calls | pass, 52 s, 10 calls | pass, 49 s, 9 calls | pass, 29 s, 5 calls |
| research | pass, 40 s, 10 calls | pass, 47 s, 13 calls | pass, 32 s, 7 calls | pass, 53 s, 12 calls | pass, 37 s, 7 calls |
| booking | pass, 49 s, 13 calls | pass, 47 s, 13 calls | pass, 66 s, 18 calls | pass, 78 s, 16 calls | pass, 38 s, 10 calls |
| shop | pass, 72 s, 15 calls | pass, 60 s, 14 calls | pass, 78 s, 19 calls | pass, 60 s, 14 calls | pass, 69 s, 22 calls |
| workspace | FAIL (5 of 6), 57 s, 24 calls | FAIL (5 of 6), 58 s, 22 calls | FAIL (5 of 6), 75 s, 25 calls | FAIL (5 of 6), 79 s, 26 calls | pass, 78 s, 22 calls |
| triage | pass, 45 s, 14 calls | pass, 39 s, 15 calls | pass, 74 s, 16 calls | pass, 50 s, 17 calls | pass, 45 s, 14 calls |
| multitab | pass, 98 s, 25 calls | pass, 93 s, 26 calls | pass, 157 s, 31 calls | pass, 69 s, 24 calls | pass, 53 s, 10 calls |
| **passed** | **7 of 8** | **7 of 8** | **7 of 8** | **7 of 8** | **8 of 8** |
| **mean time** | **53 s** | **52 s** | **71 s** | **59 s** | **46 s** |

Calls are the agent's browser calls. One call can hold a script with many steps, in both browsers. No crash in any run.

## Notes

- **Over all 16 runs:** 840 s against 1,038 s on beta 46 (19 % less), 237 calls against 264. About 80 s of beta 46's total was one run's wait that was read as seconds instead of milliseconds.
- **workspace:** only the file upload is missing, as before. Aere lets an agent upload only from a folder the person has shared, and none was shared.
- **shop, card times:** in try 1 the checkout card was up for 91 s, then 1.8 s; in try 2, 3.1 s. All three were answered by an automated real mouse click. The 91 s was the test's fault: the clicker refused the benchmark copy at first, then found an unanswered macOS question lying over the button, so the window was moved aside. That time comes from the agent's own log, the others from the once-a-second watcher. The second card in try 1 came up because the agent left the checkout and went back to it.
- **multitab, card times:** in both tries the agent asked to read the tab the person had open. Nobody answered that card, so it was refused after 120.5 s, and the agent opened the page itself. The whole runs took 218 s and 214 s. This is a difference in the test, not in the PR: beta 46's test copy allowed that reading in advance, and the switch now in main covers only pages in the agent's own profile. Neither beta 46 try asked.
- **multitab without the card** was still slower than beta 46's better try (69 s). About 10 s of that was Aere's own calls, the rest the model answering.

## The build

`963285c1` on `claude/project-thread-ina27q`, with no patch: the switch that allows the tasks' own local sites in advance is in main now (PR 211). It never covers checkout, downloads, uploads, or password, card and code fields. Commits added to the PR after `963285c1` are not in these runs.

A small helper read the screen once a second for a permission card during all runs. It was restarted twice during shop, try 1. No Screen Sharing session was running when the runs were started.

`agent-runs.json` has every run; `transcripts/` has what the agent did, with personal text removed.
