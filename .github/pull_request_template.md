## What changes

<!-- What a person sees or can do now, and why. -->

## Tests

<!-- Commands and real results: unit (`tools/unit.sh`), E2E (`tools/e2e.sh --premerge`). -->

## Play-test

<!-- What was done with real input (`.claude/skills/playtest/SKILL.md`) and what was seen. "No user-facing change" if so. -->

## Managing things

For anything new or changed that a person or an agent can make ([the rule](../blob/main/docs/design/managing-things.md)).
Nothing of the kind: say so and delete the list.

- [ ] Every new thing a person (or an agent) can make is in `ManagedItems`.
- [ ] It can be found, opened, renamed (if named), closed (if it opens) and removed from right-click, keyboard and a visible control.
- [ ] Removing has the 8 s Undo, or a confirm that says what goes when Undo is impossible.
- [ ] Agent work is also deleted from the agent's own history when the agent supports it.
- [ ] Nothing is left in the store, on disk, in the Keychain or in website data after removing it.
- [ ] Play-tested: made, renamed, removed and undone with real input.
