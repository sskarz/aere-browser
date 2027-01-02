---
name: playtest
description: Play-test Aere like a real user on the Mac mini with real clicks, keys, drags and screenshots (tools/playtest/pt), no screen-access prompt. Use before merging any user-facing change.
---

# Play-test Aere with real input

Full guide: `docs/playtest/real-input.md`. Mac mini only (it moves the real pointer); never on the MacBook Pro.

1. Work in your own /tmp worktree. `tools/playtest/pt perm` must show accessibility, postEvents and screenCapture true.
2. `tools/playtest/pt build`, then `tools/playtest/pt start` (add `--wait` if another thread is play-testing).
   To leave the real screen free, use a virtual Mac instead: `tools/playtest/space start --wait`, then `space` in place of
   `pt` below, and `space stop` at the end (what it can't do: `docs/playtest/real-input.md`).
   With real agents: `tools/playtest/space start --agents --wait` (one lasting virtual Mac where they are signed in).
3. Drive the feature end to end the way a person would: `pt click "<name>"`, `pt key cmd+t`, `pt type "…"`,
   `pt drag x1 y1 x2 y2`, `pt scroll 0 -600 --at x y`, `pt wait "<name>"`. Use `pt tree --depth 8` and
   `pt find <query>` to see what is on screen and where.
4. `pt shot <name>` after each meaningful step and READ every PNG: judge it as a person would (layout, clipping,
   wrong state). Try the edge cases too (empty, long text, quick repeats, Escape, undo, relaunch with `pt restart`).
5. For every new or changed thing a person or an agent can make (`docs/design/managing-things.md`): make it, rename it,
   remove it from right-click, from the keyboard and with the visible control, press Undo each time, remove it once more,
   then `pt restart` and check it is still gone.
6. Report what you did and saw, with the screenshots that show it. Anything that needs a trackpad gesture, camera,
   mic, Touch ID or a system permission dialog goes on the owner's daily hand-test list instead.
7. `tools/playtest/pt stop` when done; `tools/playtest/pt clean --dd` when the thread is finished.
