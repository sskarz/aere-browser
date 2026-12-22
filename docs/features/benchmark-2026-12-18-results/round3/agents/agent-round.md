# AI agent round: eight everyday web tasks, one try each

Graded by each task's own checker (`/api/check`). Time is the agent's whole run; "waiting" is time spent on a permission card nobody was there to answer.

| Task | Aere | Ardia | Aside |
|---|---|---|---|
| calendar | pass, 147 s (120 s waiting) | pass, 20 s | pass, 61 s |
| ledger | pass, 191 s (120 s waiting) | pass, 29 s | pass, 47 s |
| research | pass, 161 s (120 s waiting) | pass, 37 s | pass, 49 s |
| booking | pass, 41 s | pass, 38 s | pass, 52 s |
| shop | FAIL, 116 s | pass, 69 s | pass, 81 s |
| workspace | FAIL, 105 s | pass, 78 s | pass, 130 s |
| triage | FAIL, 241 s (120 s waiting) | pass, 45 s | pass, 91 s |
| multitab | pass, 306 s (241 s waiting) | pass, 53 s | not run |
| **passed** | **5 of 8** | **8 of 8** | **7 of 7** |

## Notes

- Aere, shop: blocked by design: Aere never opens checkout or payment pages for an agent. The agent had the right dock and the best promo code in the cart.
- Aere, workspace: no crash this time (it had crashed in both earlier tries, see screen-sharing-on/agents). Nothing was changed. Aere's agent tools have no drag for the kanban cards. The agent found no way to edit the budget cells this time, though it had managed that in one earlier try. The CSV download waits for the person's OK, and nobody was there. It left the brief alone because the brief depends on the budget total.
- Aere, triage: the comment and the duplicate were right; the label and the assignee were not set, because the gear buttons that open those menus are missing from what Aere shows the agent (same as in the earlier round).
- Aside, multitab: not run: Aside's free weekly credits were used up after seven tasks. In the earlier round (Screen Sharing on, not counted) it passed this task in 102 s.

## Total and working time (s)

Working time = the whole run minus the time spent on an unanswered permission card.

| Task | Aere | Aere, page card pre-allowed | Ardia | Aside |
|---|---|---|---|---|
| calendar | 147 → **27** | 22 | 20 | 61 |
| ledger | 191 → **71** | 79 | 29 | 47 |
| research | 161 → **40** | 50 | 37 | 49 |
| booking | 41 | 38 | 38 | 52 |
| shop | 116 (not passed) | 100 (not passed) | 69 | 81 |
| workspace | 105 (not passed) | 127 (not passed) | 78 | 130 |
| triage | 241 → **121** (not passed) | 94 (not passed) | 45 | 91 |
| multitab | 306 → **65** | 64 | 53 | not run |

Aere with the page card pre-allowed, notes: 5 of 8 again, the same five. No card was waited on. shop: blocked at checkout by design, right dock and promo code in the cart. triage: again no label and no assignee (the gear buttons are missing from what Aere shows the agent). workspace: **Aere crashed**, the third time in four tries of this task (both rounds together); each time the agent had just sent Undo (Meta+Z) in the rich text editor. The budget tab was finished by then, correctly.

## What each browser was allowed in advance

- **Aere:** the agent itself (as if the person had chosen "Always" for it) and reading and acting on the task's own local sites, in the agent's own tabs. Not allowed in advance: reading the tab the person already has open. That is a separate card in Aere, and nobody answered it, so each time it cost 120 s.
- **Aere, page card pre-allowed:** the same, plus reading (not acting on) the person's open tab on those same local sites, as "Always allow" on that card gives. Test copy only, see `aere-page-grant.patch`. A separate set; the pass counts above stay those of the first set.
- **Aere, both sets:** checkout and payment pages, password, card and code fields stay blocked, and every download and upload still needs the person.
- **Ardia:** its agent works directly in the prepared tab through Ardia's command line. The bench sets no site permissions, and no permission wait shows up in its logs.
- **Aside:** its own agent on its owner's signed-in profile. The bench pre-allows nothing and answers nothing; a confirmation request would stop the run.

