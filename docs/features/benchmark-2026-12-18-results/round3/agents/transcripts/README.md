# What the agents did, call by call

Tool calls and their text results from the AI agent round, for Aere and Ardia. One line per event: `t` is seconds since the
run's first message, `call` numbers the calls, `took_s` is how long the result took. Screenshots, the model's own text and
session details are left out; home paths, temporary paths and session markers are redacted. All pages, people and email
addresses in them belong to the bench's fake local sites.

- `clean/`: Screen Sharing off, the counted round.
- `clean/aere/*-page-allowed`: Aere's second set, with the "read your page" card allowed in advance (calls: calendar 13, ledger 20,
  research 21, booking 16, shop 33, workspace 45, triage 40, multitab 27).
- `screen-sharing-on/`: the earlier round, not counted. `workspace-rerun` is the second try after the first crash.

Tool calls per task:

| Task | Aere, clean | Ardia, clean | Aere, Screen Sharing on | Ardia, Screen Sharing on |
|---|---|---|---|---|
| calendar | 13 | 8 | 11 | 7 |
| ledger | 16 | 6 | 16 | 11 |
| research | 19 | 8 | 15 | 6 |
| booking | 17 | 11 | 19 | 11 |
| shop | 41 | 23 | 35 | 21 |
| workspace | 36 | 23 | 41 | 26 |
| workspace-rerun | – | – | 39 | – |
| triage | 46 | 15 | 34 | 24 |
| multitab | 27 | 11 | 24 | 20 |
