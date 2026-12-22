# AI agent round: eight everyday web tasks, one try each

Graded by each task's own checker (`/api/check`). Time is the agent's whole run; "waiting" is time spent on a permission card nobody was there to answer.

| Task | Aere | Ardia | Aside |
|---|---|---|---|
| calendar | pass, 141 s (120 s waiting) | pass, 21 s | pass, 55 s |
| ledger | pass, 80 s | pass, 41 s | pass, 44 s |
| research | pass, 160 s (120 s waiting) | pass, 26 s | pass, 58 s |
| booking | pass, 42 s | pass, 32 s | pass, 45 s |
| shop | FAIL, 107 s | pass, 62 s | pass, 72 s |
| workspace | Aere crashed, 87 s | pass, 87 s | pass, 141 s |
| triage | FAIL, 183 s (120 s waiting) | pass, 51 s | pass, 89 s |
| multitab | pass, 175 s (120 s waiting) | pass, 77 s | pass, 102 s |
| **passed** | **5 of 8** | **8 of 8** | **8 of 8** |

## Notes

- Aere, shop: blocked by design: Aere never opens checkout or payment pages for an agent. The agent had the right dock and the best promo code in the cart.
- Aere, workspace: Aere crashed in both tries (segmentation fault; first try 87 s, second try 132 s, only the budget tab was finished, correctly). Both times the agent was in the Release Brief tab, a rich text editor, had damaged the text by accident and had just sent Undo (Meta+Z). The two crashes were in different repeating timers (AgentAttentionMarks.swift line 445, Workspace.swift line 2792) with the same system frames above them, so the timers are probably not the cause. The kanban cards were not moved either: Aere's agent tools have no drag. The task also needs a file upload, which Aere always asks the person about, so it could not have passed unattended.
- Aere, triage: the comment and the duplicate were right; the label and the assignee were not set, because the gear icons that open those menus were missing from what Aere shows the agent.
