# Start here

Read this page first, then only what the map names for your change.

Aere is a native macOS 26+ browser in Swift on the system's WebKit (AppKit shell, some SwiftUI): Spaces, a vertical sidebar, a Command Bar, and coding agents that can use the browser.

| Folder | What |
|---|---|
| `Aere Browser/` | The app: `BrowserShell/`, `Engine/` (WebKit), `Features/<feature>/`, `Agents/`, `Persistence/`, `Design/` |
| `Aere AgentKit/`, `aere/` | Agent protocols; the `aere` helper (MCP, command line) |
| `phone/` | The iPhone apps: for the agents, and the browser |
| `Aere BrowserUnitTests/`, `Aere BrowserE2ETests/` | Tests without a window; tests in the real app |
| `tools/`, `docs/` | Scripts (each explains itself at its top); documentation |

## Rules

1. **Test each change:** `tools/unit.sh --quick` after every change, `tools/e2e.sh --premerge` before every merge, the full suite too when it reaches shared plumbing. New or changed E2E tests: `tools/e2e.sh --no-build --verify`. Before a release: the full suite and `tools/e2e.sh --release-checks`.
2. **Unit test first.** An E2E test only for a real window, WebKit or real input, in the feature's own class. No fixed sleeps.
3. **Never take over the desktop.** E2E tests run only through `tools/e2e.sh`. Never add XCUITest. Real clicks: only [`tools/playtest`](playtest/real-input.md), on the Mac mini.
4. **Done means run for real,** with small everyday inputs too. Say what ran for real and what only on fakes. An empty result is not a success.
5. **Whatever can be made can be found, opened, renamed, closed and removed,** with Undo. Add it to `ManagedItems`; go through the [checklist](design/managing-things.md#checklist-for-every-new-feature).
6. **Ask the owner first** for a new private API name (`tools/private-api.txt`) or any script in the page's own world. The app's own AI stays on the device (`tools/ai-guard.sh`).
7. **Database:** migrations are only appended in `AereStore.swift`, never edited. No SQL on the main actor.
8. **Look:** `AereTheme` colours and `AereMotion.Timing` durations, never literals. Every control has an `aere.*` accessibility identifier.
9. **Docs with the change:** the feature's page, and a numbered lesson for a real bug's cause. Commits are signed off (`git commit -s`).
10. **Clean up:** your worktree, branch, `/tmp/aere-dd-slotN` and other `/tmp/aere-*` files.

## If you touch X, read Y

Paths are in `docs/features/` unless linked. "Arch N" is section N of `architecture.md`.

| X | Y |
|---|---|
| Build, slots, parallel runs | `build-flavors-and-parallel-testing.md`; `development.md` "Build & Test Commands" |
| Xcode project file | `development.md` "Xcode Project Format" |
| Writing tests | `unit-tier.md`; `development.md` "Non-Intrusive E2E Testing Conventions" |
| Window, tabs, engine | `browser-shell.md`; Arch 3, 6 |
| Store, profiles, Spaces | `persistence-profiles-spaces.md`, `separate-profiles.md`; Arch 7 |
| Sidebar, collapse | `ui-fixes-sidebar-layout.md`; pinned tabs, mute: `pinned-tabs-and-mute.md` |
| Swipes, switching Spaces | `zen-space-swipe.md` (Spaces), `history-swipe.md` (back / forward) |
| Look, motion | `logo-and-design-system.md`, `faster-motion.md` |
| Light and dark, Aere and pages | `page-look.md` |
| Command Bar, shortcuts | `m13b-shortcuts-search-pip.md` |
| Keys, mouse buttons, right-click menu, opening files | `browser-basics.md` |
| Split View, Peek, Little Arc | `split-peek-littlearc-chrome-media.md`, `m15a-split-dnd-colour-littlearc.md` |
| Zoom (⌘+, ⌘−, ⌘0) of pages, chats, Sketchbooks | `zoom.md` |
| Video, miniplayer | `miniplayer.md` |
| Ad blocking | `fixround-2026-12-08-adblock.md` |
| Extensions | `m15b-extensions-easels-atc.md`, `fixround-2026-12-08-extensions.md` |
| Sketchbooks ("Easel" in code), Notes, Library | `easel-canvas.md`, `m14-notes.md`, `library-drawer-2026-12-14.md`, `library-push.md` |
| Downloads | `downloads-menu.md`, `download-notice-2026-12-11.md`, `download-pause-retry-2026-12-13.md` |
| History, printing, translation, notifications | `history.md`, `printing.md`, `translation.md`, `notifications.md` |
| Passwords, addresses | `passwords.md`, `addresses.md`, `security-2026-12-10.md` |
| Privacy; web apps | `privacy-2026-12-10.md`; `apps-2026-12-10.md` |
| Settings | `settings-tabs.md` |
| How much text the UI shows | `less-text.md` |
| On-device AI | `m16-ai-foundation.md`; Arch 31 |
| Agents using pages | `m18-agent-driver.md`, `agent-reach.md`; permissions: `m18-agent-safety.md` |
| MCP, `aere` command | `m18-agent-bridge.md`, `agent-script.md` |
| Agent chats, projects | `m18-agent-pane.md`, `agents-redesign.md`, `chat-media.md`, `context-budget.md` |
| Other Macs, iPhone, sync | `your-machines.md`, `terminal.md`, `screen.md`, `iphone-app.md`, `iphone-browser.md`, `iphone-first-run.md`, `sync-design.md` |
| Speed, memory | `many-tab-idle.md`, `speed-and-power-2026-12-23/README.md`, `video-power.md` |
| Releases | `updates-and-releases.md` |

Anything else: [the index](README.md) names every feature page. Settled decisions and open items: [`current-state.md`](current-state.md).

## The big files

Never read `bugs-and-lessons.md`, `development.md` or `architecture.md` whole. Search, then read only those lines. `#1603` in a comment is a lesson number.

```bash
# Lessons of an area; one lesson by number (nothing found: grep -rn '#1603' docs; some are only in a feature page)
grep -nE '^(###|- [*]*#).*[Mm]iniplayer' docs/bugs-and-lessons.md | cut -c1-150
grep -nE '^(### |- [*]*#)1603\b' docs/bugs-and-lessons.md
# Where a type is explained
grep -n 'BackgroundTabBudget' docs/development.md | cut -c1-200
# Sections, then read one
grep -n '^## ' docs/architecture.md
```
