# AI agent round: eight everyday web tasks, one try each

Graded by each task's own checker (`/api/check`). Time is the agent's whole run; "waiting" is time spent on a permission card nobody was there to answer.

| Task | Aere | Ardia |
|---|---|---|
| calendar | pass, 141 s (120 s waiting) | pass, 21 s |
| ledger | pass, 80 s | pass, 41 s |
| research | pass, 160 s (120 s waiting) | pass, 26 s |
| booking | pass, 42 s | pass, 32 s |
| shop | FAIL, 107 s | pass, 62 s |
| workspace | Aere crashed, 87 s | pass, 87 s |
| triage | FAIL, 183 s (120 s waiting) | pass, 51 s |
| multitab | pass, 175 s (120 s waiting) | pass, 77 s |
| **passed** | **5 of 8** | **8 of 8** |

## Notes

- Aere, shop: blocked by design: Aere never opens checkout or payment pages for an agent. The agent had the right dock and the best promo code in the cart.
- Aere, workspace: Aere crashed (segmentation fault) 77 s after it was launched for this task. At that moment the agent was in the Release Brief tab, a rich text editor: it had just replaced the brief's text by accident and was sending Undo (Meta+Z). The crash itself was in a repeating timer in AgentAttentionMarks.swift (about line 445), so the keystroke may not be the cause. Before that it had finished the budget tab but could not move the kanban cards (Aere's agent tools have no drag). The task also needs a file upload, which Aere always asks the person about, so it could not have passed unattended.
- Aere, triage: the comment and the duplicate were right; the label and the assignee were not set, because the gear icons that open those menus were missing from what Aere shows the agent.
