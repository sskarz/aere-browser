# Agent experience PR A: play-test screenshots

Taken on the Mac mini with `tools/playtest/pt` (the throwaway Dev copy, real Antigravity agent, keys only).

| Shot | Compare with |
|---|---|
| `01-new-project-sheet-dark` | mockup 07: name, icon, optional folders |
| `02-empty-project-light` / `-dark` | mockups 03 and 16: stamp, name, "Coordinator · Antigravity", composer, "Change in Context" |
| `04-search-light` / `-dark` | mockup 05: ⌥⌘F, "Threads · 1 match", the match underlined |
| `06-thread-path-light` / `-dark` | mockup 04: "Aere Site › t1 · …" opened with Return from search; Esc goes back |
| `07-narrow-light` / `-dark` | mockup 08: under 1,100 pt the panel lies over the chat; the empty page centres in what shows |

Fixed during the play-test: the path cut the project name ("Aere S…"); a thinking thread's row said "Starting…"
(now "Working…"); rows showed raw Markdown ("Created [README.md](file:///…)"); Return in the search field did
nothing (now opens the first match and gives the composer the focus); the empty page's stamp and composer were half
under the narrow window's panel.

Not covered by real input: anything that needs a click (a stuck macOS notification covered the screen, so the
pointer was refused) and the folder picker (an NSOpenPanel). The thread was started from the Command Bar
("@antigravity …") rather than +; + and Add folder are covered by the E2E tests.
