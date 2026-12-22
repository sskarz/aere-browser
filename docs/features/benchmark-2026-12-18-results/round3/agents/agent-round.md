# AI agent round: eight everyday web tasks, one try each

Graded by each task's own checker (`/api/check`). Time is the agent's whole run; "waiting" is time spent on a permission card nobody was there to answer.

| Task | Aere |
|---|---|
| calendar | pass, 147 s (120 s waiting) |
| ledger | pass, 191 s (120 s waiting) |
| research | pass, 161 s (120 s waiting) |
| booking | pass, 41 s |
| shop | FAIL, 116 s |
| workspace | FAIL, 105 s |
| triage | FAIL, 241 s (120 s waiting) |
| multitab | pass, 306 s (241 s waiting) |
| **passed** | **5 of 8** |

## Notes

- Aere, shop: blocked by design: Aere never opens checkout or payment pages for an agent. The agent had the right dock and the best promo code in the cart.
- Aere, workspace: no crash this time (it had crashed in both earlier tries, see screen-sharing-on/agents). Nothing was changed. Aere's agent tools have no drag for the kanban cards. The agent found no way to edit the budget cells this time, though it had managed that in one earlier try. The CSV download waits for the person's OK, and nobody was there. It left the brief alone because the brief depends on the budget total.
- Aere, triage: the comment and the duplicate were right; the label and the assignee were not set, because the gear buttons that open those menus are missing from what Aere shows the agent (same as in the earlier round).
