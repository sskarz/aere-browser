# iPhone apps with the last fixes: tried on the simulator

Mac mini, 2026-12-24, iOS 27.3, simulated iPhone Duo and iPhone 17 Pro. Signed ad hoc, Debug. Code: 83fbdbb8, with a small remote control
for the test that is not committed. `f2-*` and `q-new-*` also have the title fix (0.53) that is now 3fed5fc0. Both apps were
also built on a clean 3fed5fc0 afterwards; the pictures are from the build before it, with the same phone code. `up` is upright, `side` is on its side.

## First run on the closed Duo

| Pictures | What they show |
| --- | --- |
| `f-br-first-closed-up`, `f-ag-first-closed-up` | Before 0.53: the name breaks in two in both apps, and in Aere Agents the text touches the button |
| `f2-br-first-closed-up`, `f2-ag-first-closed-up` | With 0.53: one line in both, the cursor right behind the name, nothing covered |
| `f-*-first-closed-side`, `-open-wide`, `-open-tall` | The other poses, before 0.53. Only Aere Browser's name breaks in two in `-open-wide`, as on main; nothing is covered in any of them |

## Icons and pages on the Duo

| Pictures | What they show |
| --- | --- |
| `f-fav-before` | Fresh install, no Favorite opened yet: YouTube and X are sharp |
| `f-fav-after`, `f-fav-after-x` | After opening YouTube (it goes on to m.youtube.com), then X: still sharp. example.com has no icon and keeps its letter |
| `f2-page-*`, `f2-ag-chat-*` | A GitHub page and an Agents chat, closed and open: right, title and Stop are there |

## iPhone 17 Pro against main

`q-old-*` is main at 169dc654, not the newest main. `q-new-*` is this branch. Compared by eye.
Aere Browser first run, page, tabs and search, and Aere Agents first run, list and chat, each upright and on its side: the same but for the icons.
The black shape in `q-new-tabs-side` is the simulator's camera cutout.

## Tests on 3fed5fc0

Mac app: `tools/unit.sh --quick` 1116 of 1116. `tools/e2e.sh --premerge` (3 workers, no preflight) 1457 of 1457 unit tests and 111 of 111 E2E tests, 0 flaky,
the two icon tests among them. The script says this change reaches the whole app and asks for the full suite before the merge; that was not run.
BrowserKit: `swift test`, 128 of 128.

## Not tried

A tab whose guess found no icon getting one when its page opens (no real site did this). Half open, large text, no network, right-to-left, a real Duo.

## Again on 33be5cfb, after the merge with main (#326)

Both iPhone apps build. BrowserKit `swift test` 129 of 129. Mac app `tools/unit.sh --quick` 1118 of 1118.
`g-*`, closed Duo, upright. First runs: the clean build. `g-del*`: the same code plus the uncommitted remote control, used only to make the Favorite, open pages and switch screens; the entries
were deleted by hand in History.

| Pictures | What they show |
| --- | --- |
| `g-br-first-closed-up`, `g-ag-first-closed-up` | The name on one line, the cursor right behind it, nothing covered |
| `g-ag-wait-1`, `-2` | "Open Aere on your Mac", which waits for the Mac: the cursor is off, then on |
| `g-del-*` | www.youtube.com Favorite, opened (it goes on to m.youtube.com), one m.youtube.com entry deleted: the tile keeps its icon |
| `g-del2-*` | The Favorite never opened, m.youtube.com visited in a tab that was closed, one of its two entries deleted: the tile keeps its icon, also after a restart. The Wikipedia entry, with no tab left, was deleted too, and its icon file went |
