# AI agent round, beta 46: eight everyday web tasks, two tries each

December 23, 2026, on the Mac mini. Same tasks, model, effort and Claude Code version as the beta 44 and Ardia runs one folder up. Graded by each task's own checker. Those earlier columns are one try each, so small time differences mean little.

| Task | Beta 46, try 1 | Beta 46, try 2 | Beta 44 | Ardia |
|---|---|---|---|---|
| calendar | pass, 32 s, 10 calls | pass, 33 s, 10 calls | pass, 22 s, 13 calls | pass, 20 s, 5 calls |
| ledger | pass, 52 s, 10 calls | pass, 49 s, 9 calls | pass, 79 s, 20 calls | pass, 29 s, 5 calls |
| research | pass, 32 s, 7 calls | pass, 53 s, 12 calls | pass, 50 s, 21 calls | pass, 37 s, 7 calls |
| booking | pass, 66 s, 18 calls | pass, 78 s, 16 calls | pass, 38 s, 16 calls | pass, 38 s, 10 calls |
| shop | pass, 82 s, 19 calls | pass, 64 s, 14 calls | FAIL, 100 s, 33 calls | pass, 69 s, 22 calls |
| workspace | FAIL (5 of 6), 75 s, 25 calls | FAIL (5 of 6), 79 s, 26 calls | FAIL (2 of 6, crashed), 127 s, 45 calls | pass, 78 s, 22 calls |
| triage | pass, 74 s, 16 calls | pass, 50 s, 17 calls | FAIL (2 of 4), 94 s, 40 calls | pass, 45 s, 14 calls |
| multitab | pass, 157 s, 31 calls | pass, 69 s, 24 calls | pass, 64 s, 27 calls | pass, 53 s, 10 calls |
| **passed** | **7 of 8** | **7 of 8** | **5 of 8** | **8 of 8** |

Calls are the agent's browser calls. One call can hold a script with many steps, in both browsers. Beta 44 is the set with the page card allowed in advance. No crash in any beta 46 run.

## Notes

- **shop:** passes now that Aere asks about a checkout instead of refusing it. The times include 3.7 s per try with the checkout card up, answered by an automated real mouse click.
- **shop was run again.** In the first two tries the checkout card timed out unanswered after 120 s, so the order was never allowed. That was the test's fault: in try 1 the watcher did not see the card, in try 2 the click landed on the window in front of it. Those runs are in `card-unanswered/` and are not counted.
- **workspace:** the board, budget and brief were right both times, and the Undo crash did not come back. Only the file upload is missing: Aere lets an agent upload only from a folder the person has shared, and none was shared.
- **multitab, try 1:** about 80 s went on waiting. The agent wrote `aere.wait("time", 500)`, meaning milliseconds; Aere reads seconds and silently caps it at 30.
- **booking and calendar** were slower than on beta 44. Aere's own calls took 2 to 10 s of each booking run and 2 s of calendar try 1; the rest was the model answering.
- **The checkout card can be hidden.** It opens in the agent's window, which was behind the person's window. The agent monitor does say "Needs you", and its Expand button brings the card forward.

## The build

`a74378de` plus `test-copy.patch`: a test-only switch that allows reading and acting on the tasks' own local sites in advance (PR 211, not in main) and reading the open tab there. No switch covers checkout, downloads, uploads, or password, card and code fields. Two of PR 211's tests were changed because main now asks about a checkout instead of always refusing it, and one test was added for that. 24 unit tests and 11 on-screen safety tests passed before the runs.

A small helper read the screen once a second for the checkout card during all runs. Screen Sharing was off throughout.

`agent-runs.json` has every counted run; `transcripts/` has what the agent did, with personal text removed.
