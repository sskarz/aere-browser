# Aere play-test sweep: feature inventory and expected outcomes

Written 2026-12-13 from `origin/main` @ 19ed673 (AppCommand list, Settings ▸ Shortcuts table, `docs/features/*.md`).
Each row: **what to do as a person** → **what should happen**. "Edge" rows are the tricky cases to try on purpose.
Play-testers mark each row PASS / FAIL / BLOCKED in `results/<area>.md` with a screenshot path for every FAIL.

Rules for every tester
- Real input only (computer use: real clicks, keys, trackpad-style scrolls). No test hooks, no defaults writes to fake state.
- Test the beta 25 Release build (or a Dev build of main if beta 25 isn't installed). Never Sanskar's checkout, never the MacBook Pro.
- Read the area's `docs/features/*.md` before starting: if the doc and the app disagree, that's a finding too.
- Light AND Dark appearance for anything visual. Plain-language check: every label, error and empty state should read like it's for a normal person.
- Note anything slow (> 1 s with no feedback), janky, ugly, confusing, or that leaves something behind.

---

## A. Tabs, sidebar, Spaces, folders, profiles, windows

| # | Do | Expect |
|---|---|---|
| A1 | ⌘T, type a URL, Return | New tab opens in Today, page loads, title + favicon in the row |
| A2 | ⌘W, then ⇧⌘T three times | Tab closes; reopen brings tabs back in reverse order, same URL and back history |
| A3 | ⌃Tab / ⌃⇧Tab, ⌘1…⌘9 | ⌃Tab goes in most-recently-used order (decided 2026-12-13); ⌘1–⌘8 by sidebar place, ⌘9 = last tab |
| A4 | Drag a tab into Pinned, then into Favorites, then back to Today | Moves each time; Pinned tab keeps its home URL; "Back to Pinned URL" returns there after navigating away |
| A5 | Right-click a tab row: Duplicate, Mute, Close, Copy URL | Each does what it says; duplicate keeps back history |
| A6 | Create a folder in Pinned, drag tabs in, rename, collapse, delete folder | Tabs move with the folder; delete asks what to do with tabs (see folder-delete.md) |
| A7 | New Space, pick a colour and icon, switch Spaces with ⌃1/⌃2/⌃9 (also View ▸ Switch to Space) and a two-finger swipe on the sidebar | Same slide as clicking a Space dot, colour applies to window, ⌃9 = last Space, a number past the last Space does nothing (no beep), swipe wraps around. Edge: with Mission Control's "Switch to Desktop N" on, macOS takes ⌃1–9 and Settings ▸ Shortcuts says so next to each Space shortcut |
| A8 | Rename and delete a Space with tabs in it | Confirms; tabs go where the doc says; no orphan tabs |
| A9 | New Profile, assign a Space to it, sign in to a site in one profile | Other profile is signed out (separate cookies) |
| A10 | ⌘N new window, ⇧⌘N private window (File ▸ New Private Window; Command Bar "private window" or "incognito") | Private window looks different ("Private" in the sidebar footer and start page), leaves no history after closing; nothing says "Incognito" |
| A11 | Toggle sidebar (⌘S), move it to the right, drag its width, Reset Sidebar Width | All work; width persists across relaunch |
| A12 | Quit and relaunch | Windows, Spaces, tabs, split views restored |
| A13 | Today auto-archive: Settings ▸ Tabs & Spaces ▸ "Archive Today tabs after" (12 hours, 1 day, 1 week, 1 month, Never) | Old Today tabs archive after the chosen time; pinned tabs and Favorites never; Never never; making it shorter archives nothing at once (open tabs get the new time from the change); archived tabs findable in Library/History |
| A14 | Peek: in a Pinned tab or Favorite, plain-click a link to another site; then a same-site link, ⌘-click, ⇧-click, a target=_blank link | Another site opens in a Peek card and the pinned tab stays; expand turns it into a Today tab; same-site links stay in the tab; ⌘-click / target=_blank still open tabs; ⇧-click is Peek as before; Today tabs follow links as before. A "Sign in with …" link from a pinned tab: when the provider sends you back to the pinned site, the Peek closes and the pinned tab is signed in |
| A15 | ⇧⌘C / link from another app | ⇧⌘C copies the page address (decided 2026-12-13); a link from another app opens as a tab in the front window |
| A16 | Split View: side by side, stacked, grid; drag a tab onto the page edge | Panes resize, focus moves, remove pane (shortcut) works |
| A17 | Share Space / Open Shared Space | Exported file reopens as the same tabs |
| Edge | 200 tabs in one Space | Sidebar scrolls smoothly; memory stays sane (background tabs sleep) |
| Edge | Close the last tab in a window; close a window with a split view | No crash, sensible empty state |
| Edge | Very long title, RTL title, emoji-only title, no-favicon site | Row truncates cleanly, no overlap |
| Edge | Drag a tab to another window, then to the Dock / desktop | Moves; dropping outside makes a new window or is refused cleanly |
| Edge | Delete the Space you're in; delete the only Space | Refused or handled gracefully |
| Edge | Rapid ⌘W spam while a page is loading | No crash, no ghost rows |

## B. Address bar and Command Bar

| # | Do | Expect |
|---|---|---|
| B1 | ⌘L, type `wikipedia` | Top site first, engine suggestions before History, no duplicates, no redirect pages |
| B2 | Type a search with spaces, Return | Searches with the default engine |
| B3 | Type `example.com`, `localhost:3000`, `192.168.1.1`, `file:///` path | Navigates (or a clear error), never searches for them |
| B4 | ⌘T and type a command name ("new note", "split grid", "privacy report", every command in AppCommand) | Each command is found by its name and its aliases and runs |
| B5 | Site search keyword (e.g. `yt cats`) | First row "Search YouTube for cats"; Return searches that site (no Tab). `yt` alone still offers Press Tab |
| B6 | Command Bar answers about your tabs / History (AI on) | Lists matching tabs/history, never invents |
| B7 | ⇧⌘C copy URL; ⌘L then Escape | Copies; Escape restores the old URL |
| B8 | Search suggestions setting off/on; type `@claude fix the auth bug` | On by default (decided 2026-12-13); off sends nothing; on shows engine suggestions; an `@` agent task is never sent to the engine |
| Edge | `javascript:alert(1)`, `data:` URL, `about:blank`, `chrome://`, 5,000-char paste, only spaces, Unicode IDN (`xn--`), `http://` site | Safe: no JS runs from the bar; long input doesn't freeze |
| Edge | Type fast then Return before suggestions arrive | Goes where you typed, not a stale suggestion |
| Edge | `node.js`, `readme.md`, `setup.py`, `foo.unknownword`; then `example.com`, `x.ai`, `localhost:3000`, `www.readme.md`, `readme.md/` | The first four search, with "Open https://…" one ↓ away; the rest open. A visited `readme.md` opens first. An intranet name (`jira.acme`) searches until opened once, then opens first (not in private windows; forgotten by Clear Browsing Data / Forget This Site) |
| Edge | `@claude …` outside a project and inside one | "New chat" vs "New thread", starts the right agent |

## C. Pages: navigation, find, zoom, Reader, page tools

| # | Do | Expect |
|---|---|---|
| C1 | Back/forward with ⌘[ ⌘], buttons, and the trackpad swipe (Ink Nudge) | Swipe shows the Ink Nudge animation; Reduce Motion gives the calm version; page restores scroll |
| C2 | Reload ⌘R, stop ⌘., Reload Ignoring Cache ⌥⌘R | Works; stop halts a slow page |
| C3 | Find ⌘F, ⌘G, ⇧⌘G, Ask in find bar (AI) | Highlights matches, counts right, Escape closes |
| C4 | Zoom ⌘+ ⌘- ⌘0 | Per-site zoom remembered |
| C5 | Reader | Clean article; toggling back keeps scroll |
| C6 | Print, Export as PDF, Save Page As | Dialogs appear, files are correct |
| C7 | Translate Page (non-English site) | Translates on-device; revert works |
| C8 | Touch Up This Site (Boosts), Developer Mode, Dark Appearance for This Site | Applies to that site only; persists; off reverts |
| C9 | Web Inspector toggle | Opens/closes |
| C10 | Listen to Page | Player card, follows tab switch, pauses with mute |
| C11 | Highlights: select text, Highlight Selection, add note, Show Highlights | Highlight survives reload; Library lists it |
| C12 | Add to Reading List, go offline, open it | Offline copy shown |
| C13 | Link preview (⇧-hover) | Preview card; Escape closes |
| C14 | ⌘T and type Reader, Find on Page, Zoom In, Zoom Out, Actual Size, Web Inspector | Each runs like its key; none is offered on the start page, a Sketchbook or a note; Reader only on an article |
| Edge | Pages with pop-ups (block & notify), downloads triggered by JS, `beforeunload` prompt, auth dialog (HTTP basic), self-signed cert, 404, DNS failure, offline | Each shows a clear Aere notice, no hang |
| C14 | Site asking for a login (HTTP Basic, e.g. a router page): wrong password, right password with "Remember in Passwords", Cancel; come back later | Sheet on the tab names the host (warning on http); "That didn't work" after a wrong one, stops after 3; Cancel shows the site's 401 page; the saved login is typed in next time; a wrong password answered with 403 is never saved, and a page's background request's sheet has no Remember |
| C15 | Type in a form on a page that warns before leaving, then ⌘W / ⌘R / type another address / close the window / quit; also ⌘Q while the question from ⌘W / ⌘R is showing | "Leave this page?" on that tab; Stay keeps everything, Leave goes on; an untouched page never asks; ⌘Q during a question brings it forward: Leave quits (other pages still asked), Stay cancels the quit |
| C16 | Self-signed or expired https site: Show details, Visit anyway (not safe); quit and come back | Details say the problem in plain words, the issuer and the expiry; the page opens with "Not secure" in the address bar, until quit, for that host and port only. A site that sent HSTS (or under .app / .dev / .page …) shows the problem but no Visit anyway, with a line saying why |
| C17 | Wi-Fi off, then a server that drops the connection | "You're offline" vs "The connection was lost", both with Try Again |
| C18 | Other browsers' keys: ⇧⌘] ⇧⌘[ ⌥⌘→ ⌥⌘← for tabs, ⌘← ⌘→ for back and forward, a mouse's side buttons; ⌘← in a text field | Each works; in a field only the cursor moves |
| C19 | Right-click selected words, a picture, a link, inside a frame too | "Search with …" opens the person's engine in Aere; Copy Image Address; "New Tab", never "New Window" |
| C20 | ⌘O a page, a PDF and a picture; drop each on a plain page and on an upload box | A tab each, the page stays; the upload box takes it |
| C21 | A site asks for the location (macOS 26 and 27): Allow, Deny | Aere's card, then macOS's own question once; Deny is told to the site |
| C22 | A misspelled word in a text box | Underlined; right-click offers the right one |
| C23 | ⌘Q in the middle of a big download, then open Aere again | It quits by itself; the download waits as paused, no cut-off file in the folder; Resume finishes it |
| C24 | An open PDF: ⇧⌘S, its own Save, ⌘F a word that is there and one that isn't | A real PDF each time; "Found", "No matches" |
| C25 | Right-click a link and a picture ▸ Open … in New Tab, on a site that is Block for pop-ups | A tab, no "Pop-up blocked" |
| C26 | Esc on a page that loads; right-click Back; ⌘Return and ⌥Return in the address bar; ⇧⌥⌘V in a rich text box; drag a link to the sidebar; close the window, ⇧⌘T | Stops; the list; a new tab; plain text; a tab; the window is back |
| C27 | A mistyped address over a page, ⌘L; quit with that tab in front and start again; ⌘Q there; open a .zip's address in a new tab | The typo stands in the bar; the card is back; Aere quits; the file comes, no empty tab |
| Edge | Swipe back on a page with no history; swipe mid-load; swipe in split view | No blank page, no crash |

## D. Media and miniplayer

| # | Do | Expect |
|---|---|---|
| D1 | Play a YouTube video, switch tab | Miniplayer appears; controls play/pause/skip work; click returns to tab |
| D2 | PiP button, auto PiP on window hide/minimise | Video pops out |
| D3 | Miniplayer: drag, corner resize, Minimize; pinch over it | Smooth; stays on screen; a pinch does nothing |
| D4 | Mute tab from sidebar speaker icon | Mutes only that tab |
| D5 | Now Playing (media keys / Control Center) | Shows the video, keys control it |
| D6 | Media card / miniplayer / Control Center: skip ±10 s, drag the timeline, previous / next on YouTube or Spotify | Moves 10 s; seeks; times follow; track buttons only where the page has tracks; a live stream shows "Live" |
| D7 | Media card's PiP button with the miniplayer showing the video | The button closes the miniplayer and the video goes back into its page, still playing; without the miniplayer it opens Aere's panel, not Apple's window; audio has no PiP button |
| D8 | Miniplayer: drag an edge (not a corner), or a corner from a little inside it | Resizes; buttons near the edge still click |
| Edge | Two videos playing in two tabs; close the tab while miniplayer shows; audio-only page (podcast) | One miniplayer, no orphan panel |

## E. Downloads

| # | Do | Expect |
|---|---|---|
| E1 | Download a file | Download notice/activity shows progress, finishes, "Show in Finder" works |
| E2 | Cancel, retry, pause/resume a big download (tag button, Downloads card, Library ▸ Downloads); quit while paused and relaunch | Each works; paused shows "Paused — N %", Downloads stays in the footer while paused, and nothing half-written under the real name; Resume after a relaunch carries on; Try Again on a cut-off download finishes it in the same folder |
| E3 | Tidy Downloads (AI) + Keep Original Name | Renames sensibly or keeps name |
| E4 | Library ▸ Downloads | Lists it; delete/open |
| E5 | An open PDF ▸ Save in its own bar, twice, also in a private window | A download each time, unique names |
| Edge | Same filename twice, file with no extension, 0-byte file, download from private window, server that lies about size | Unique names, no crash, private downloads not in history |

## F. Capture (screenshots)

| # | Do | Expect |
|---|---|---|
| F1 | ⇧⌘2 Capture Region, snap to element | Element snapping is forgiving; saves to Library |
| F2 | Capture Whole Page | Full scroll height image, no repeated sticky headers glitch beyond what doc allows; a very long page's notice counts screens, never "pt" |
| F3 | Capture to Clipboard / to Sketchbook | Lands in clipboard / a Sketchbook |
| F4 | Capture any part of the window (sidebar included) | Works per PR 50 |
| Edge | Escape mid-capture; capture on a blank tab; capture with no key window; ultrawide screen | Cancels cleanly; no stuck overlay |

## G. Sketchbooks (Easels), Notes, Library, Feed Folders

| # | Do | Expect |
|---|---|---|
| G1 | New Sketchbook, draw, type text, add image, clip from page, zoom/pan, rename, undo/redo, relaunch | All kept |
| G2 | ⌃⌘N New Note, type, close, find it in Library | Saved |
| G3 | ⇧⌘L Library: every section (Downloads, Captures, Sketchbooks, Notes, Highlights, Reading List) | Opens, search works, delete works |
| G4 | New Feed Folder (RSS URL), from GitHub, from this page; refresh; mark all read; a feed over 5 MB | Items appear; unread counts update; a huge feed shows its 25 newest and the folder's status says only the newest were read |
| Edge | Bad feed URL, feed with 5,000 items, huge image in Sketchbook, undo after relaunch | Clear error / stays responsive |

## H. AI on device, Ask, agents, Project Spaces

| # | Do | Expect |
|---|---|---|
| H1 | Settings ▸ On-device AI on; Summarise Page ⌥⌘S | Summary appears or plain "not available on this Mac" |
| H2 | Group Today Tabs ⌃⌘T, Shorten Tab Titles | Groups/renames, undoable |
| H3 | Select text → Ask button → each provider (ChatGPT, Claude, Gemini, Mistral, Perplexity) | Opens provider with the prompt in the box and sent (ask-providers.md) |
| H4 | ⇧⌘A Agent pane: pick each installed agent (Claude Code, Codex, Antigravity, Copilot) | Starts; models/modes read live; chat works; permission card appears and answers |
| H5 | Several chats at once; switch in the sidebar's Chats or Recent; header names the chat, folder line under it opens Finder; end a chat; 8-chat cap | Recent states right (Working, Needs you, Resting…) |
| H6 | Work in: own copy (git worktree) vs In this folder vs No folder | Correct folder line; worktree created/kept per doc |
| H7 | Agent monitor while agent drives a tab: Stop in the header; point at the page: Pause, Take over; press the page: its tab opens; Resume, Give back, Open | Each works; red dot until you look |
| H8 | Session history: reopen an old chat | Reopens without "Resource not found" |
| H9 | Project Spaces: Make This a Project…, threads, Needs you, @claude, Add a Lead, Hand to | As project-spaces.md / project-lead.md; the Needs you pill shows only while something waits (none on a new project), Mute in the Space menu |
| H10 | Settings ▸ AI Agents: detect agents, set up a missing one (auto-install, no sudo), permission mode default | Plain language; auto-install works |
| H11 | Settings ▸ AI Agents ▸ "Your agents" next to the ⇧⌘A chooser | Same agents (Claude Code, Codex, Antigravity, GitHub Copilot, OpenCode; Cursor removed in the Agents redesign PR 1), same order, names, logos and states; Settings says how each signs in ("✓ Ready · your Claude plan") and offers Set it up for one that isn't here |
| H11b | Settings ▸ AI Agents ▸ "Your own keys" | + Add a service: a fake key is refused and not saved (the card says why); Ollama shows "found on this Mac" when it runs; a row's ⋯ ▸ Remove asks first; More folds and stays folded after a relaunch |
| Edge | Agent not installed / not logged in; agent crashes mid-turn; Stop during a tool call; close window with running chats; Agents switched off mid-chat; folder deleted under a project; send while previous message queued | Clear plain message, nothing left running (check `ps`) |

## I. Privacy, security, passwords, site settings

| # | Do | Expect |
|---|---|---|
| I1 | Content Blocking on/off, EasyList toggle, per-site off | Ads/trackers blocked; per-site exception works |
| I2 | Privacy Report | Shows trackers for last 30 days |
| I3 | Clear Browsing Data (each range/type); Forget This Site | Actually removes (check History, signed-in sites); the Privacy Report loses only the range's days / only that site's rows |
| I4 | Passwords: save on sign-in, autofill, Passwords card, Import CSV, Check Passwords | Saved in Keychain; check flags weak/reused |
| I5 | Addresses autofill | Fills form |
| I6 | Site permissions: camera/mic/location/notifications/pop-ups/autoplay | Prompts appear; per-site choice remembered |
| I7 | Lock Private Windows (Touch ID) | Lock card; unlock works |
| I8 | HTTPS upgrade, link cleaning, cookie banners | Applied per settings |
| Edge | Private window: downloads, history, extensions, agents not offered | Nothing persists after close |

## J. Extensions, Web Apps, Flight Paths (ATC), system integration

| # | Do | Expect |
|---|---|---|
| J1 | Install an extension from Chrome Web Store ("Add to Aere"), use it, toolbar pill, remove | Works end to end |
| J2 | Add to Dock (web app), open from Dock, Manage Web Apps, remove | Own window, slim strip; the Dock launcher opens the installed Aere (/Applications first), never a build in DerivedData or /tmp; a Release launcher's script has no test switches |
| J3 | Flight Paths: route links from another app by rule | Opens in chosen Space/Little window |
| J4 | Default browser setting, open a link from Mail/Notes | Opens in Aere per Flight Paths |
| J5 | Handoff / Share menu / Services | Works or not offered |

## K. Settings, onboarding, import, updates, shortcuts

| # | Do | Expect |
|---|---|---|
| K1 | Open every Settings tab; change every control; relaunch | Each persists; labels plain-language; fits the window (no clipping) in Light and Dark |
| K2 | Settings ▸ Shortcuts: rebind, conflict swap, unbind, reset | Menu bar follows; refuses ⌘Q etc. |
| K3 | Replay Onboarding end to end (incl. agents step) | Each step works; skip works; agent set-up auto-installs safely |
| K4 | Import from another browser (Safari/Chrome/Arc/Firefox/Zen if present), then import the same browser again | Imports bookmarks/history/Spaces. The second time it adds nothing and says "Nothing new to import from …. Already here: …". A bookmark removed in Aere comes back; renamed imported Spaces are reused. Bookmarks differing only by #fragment, two folders of the same name, and your own "From Chrome" folder are all kept apart; a second bookmarks file gets "Imported Bookmarks 2" |
| K5 | Check for Updates / Preview Update Card | Card shows; no false update |
| K6 | Every main-menu item once | Does something sensible, enabled state correct |
| Edge | Settings window on ultrawide and a small window; VoiceOver labels on main controls; keyboard-only navigation of Settings | Usable |

---

## Pure-logic property tests (tear trial, separate from play-testing)
`tools/props/` SwiftPM package, tear pinned to an exact tag: AddressResolver, AgentRPCChannel (model test), JSON-RPC parsing / AgentChatText, SpaceColor JSON, KeyCombo storage and shortcut-binding rules. Version/appcast parsing (needs Sparkle) and filter-list parsing are not covered yet; see tools/props/README.md.
Note: the AgentRPCChannel timeout bug from the tear evaluation is already fixed on main (commit 362eae2); the model test should now pass and stays as a guard.
