# AI agent round: eight everyday web tasks, one try each

Graded by each task's own checker (`/api/check`). Time is the agent's whole run; "waiting" is time spent on a permission card nobody was there to answer.

| Task | Aere | Ardia |
|---|---|---|
| calendar | pass, 147 s (120 s waiting) | pass, 20 s |
| ledger | pass, 191 s (120 s waiting) | pass, 29 s |
| research | pass, 161 s (120 s waiting) | pass, 37 s |
| booking | pass, 41 s | pass, 38 s |
| shop | FAIL, 116 s | pass, 69 s |
| workspace | FAIL, 105 s | pass, 78 s |
| triage | FAIL, 241 s (120 s waiting) | pass, 45 s |
| multitab | pass, 306 s (241 s waiting) | pass, 53 s |
| **passed** | **5 of 8** | **8 of 8** |

## Notes

- Aere, shop: blocked by design: Aere never opens checkout or payment pages for an agent. The agent had the right dock and the best promo code in the cart.
- Aere, workspace: no crash this time (it had crashed in both earlier tries, see screen-sharing-on/agents). Nothing was changed. Aere's agent tools have no drag for the kanban cards. The agent found no way to edit the budget cells this time, though it had managed that in one earlier try. The CSV download waits for the person's OK, and nobody was there. It left the brief alone because the brief depends on the budget total.
- Aere, triage: the comment and the duplicate were right; the label and the assignee were not set, because the gear buttons that open those menus are missing from what Aere shows the agent (same as in the earlier round).

## Total and working time (s)

Working time = the whole run minus the time spent on an unanswered permission card.

| Task | Aere | Ardia |
|---|---|---|
| calendar | 147 → **27** | 20 |
| ledger | 191 → **71** | 29 |
| research | 161 → **40** | 37 |
| booking | 41 | 38 |
| shop | 116 (not passed) | 69 |
| workspace | 105 (not passed) | 78 |
| triage | 241 → **121** (not passed) | 45 |
| multitab | 306 → **65** | 53 |

## What each browser was allowed in advance

- **Aere:** the agent itself (as if the person had chosen "Always" for it) and reading and acting on the task's own local sites, in the agent's own tabs. Not allowed in advance: reading the tab the person already has open. That is a separate card in Aere, and nobody answered it, so each time it cost 120 s.
- **Aere, both sets:** checkout and payment pages, password, card and code fields stay blocked, and every download and upload still needs the person.
- **Ardia:** its agent works directly in the prepared tab through Ardia's command line. The bench sets no site permissions, and no permission wait shows up in its logs.
- **Aside:** its own agent on its owner's signed-in profile. The bench pre-allows nothing and answers nothing; a confirmation request would stop the run.

