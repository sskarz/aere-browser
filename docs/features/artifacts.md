# Artifacts (agent experience PR C)

2026-12-31. An artifact is a finished thing an agent made for the person to look at and keep: one of six `ArtifactKind` cases (`page`, `design`, `slides`, `doc`, `diagram`, `image`; designs, slides and typing in a doc: [designs.md](designs.md)). `design` is the default for HTML mockups, web pages, prototypes, screens, flows and posters; `page` stays for backwards compatibility with existing HTML artifacts and renders on the same unified canvas. Aere stores it outside any repo, keeps its versions and lists it per project. Any agent in Aere makes one with Aere's MCP tools. Only the person deletes one. Design: `docs/design/agent-experience/design.md`, mockups 01 and 12–15.

Aere adds tools, a skill file and UI. It changes nothing about how a harness runs.

## Where the code is (`Aere Browser/Agents/Artifacts/` unless another folder is named)

| File | What |
|---|---|
| `AereArtifacts.swift` | `AereArtifact`, `AereArtifactVersion`, and the main-actor store: create, update, rename, delete, limits, `changed` |
| `ArtifactFiles.swift` | `ArtifactKind`, `ArtifactLimits`, the bytes on disk, and the checks on what an agent hands over |
| `ArtifactMCPTools.swift`, `ArtifactSkill.swift` | The tools and the `aere-artifacts` skill |
| `ArtifactSchemeHandler.swift` | The `aere-artifact://` sandbox and the settings every artifact view uses |
| `ArtifactSurfaceView.swift`, `ArtifactRender.swift` | One version on screen; the HTML Aere writes for docs, diagrams and images |
| `ArtifactThumbnailer.swift` | The pictures on cards |
| `ArtifactCards.swift`, `ArtifactCardRow.swift` | The cards in chats |
| `ArtifactViewerView.swift`, `ArtifactMenus.swift`, `ArtifactExport.swift` | The viewer, its menus, Share |
| `ArtifactTab.swift`, `ArtifactAddress.swift` | The `aere://artifact/…` tab and its address |
| `ArtifactDeletion.swift` | Delete with 8 s to undo |
| `ArtifactGlyphs.swift` | `ArtifactLook`: glyph, picture (decoded once per thumbnail), "by t3 (deleted)", sizes |
| `ArtifactShelfModel.swift`, `ArtifactShelfView.swift`, `ArtifactGridView.swift` | The shelf and the grid |
| `ArtifactShelfMenu.swift` | The right-click menu of every card and Library row |
| `BrowserWindowController+Artifacts.swift` | `openArtifact`, `openArtifactTab`, `deleteArtifactAsking` |
| `Agents/Remote/Client/RemoteArtifactStore.swift` | Remote Mac artifact adapter (`RemoteArtifactStore` and `RemoteArtifactSchemeHandler`) backing the shelf, grid, viewer, canvas and tab for projects on another Mac |
| `Features/Library/` | Library ▸ Artifacts |
| `Features/CommandBar/ArtifactCommandRows.swift` | "Open artifact" rows |

Metadata is in AereStore (schema v32, with optional `based_on_artifact_id` and `based_on_version` lineage columns added in v35, and `pinned` added in v36). Files are in `<storage>/Artifacts/<artifact-id>/v<version>/` (folders 0700, files 0600), written to a temporary folder and renamed into place, so a version is whole or absent.

Files that must go (a deleted artifact's, a deleted profile's, or those of a new one that has no row yet) are noted in the `aere.artifacts.toRemove` default until they are gone, and the next launch finishes what a quit cut off. Nothing else on disk is swept, so a lost or restored database never costs the person a file.

A `path` is checked on the file Aere opened (a regular file, really inside an allowed folder, within the limit), not on its name, because the agent's own programs can swap a file between a check and a read. Agent text is drawn without anyone asking (thumbnails), so it is read in one pass: no backtracking patterns, and a budget for a doc's closing marks (`SearchBudget`).

An id is `a1`, `a2`… per project, or per profile for chats outside projects. A number is never used again: `a4` stays the one the person deleted, and the tools say so.

## Shelf and grid (the threads panel)

- **Shelf:** one row at the top of the Threads tab's list, so it scrolls with the threads while the tabs and the search stay put. Not shown when the project has no artifacts. With artifacts but no threads, the empty line sits under it.
  - The heading "Artifacts · 6" folds it. The fold is kept per project in `aere.projects.shelfFolded`, a dictionary by project id.
  - Cards are 132 × 104 pt, the newest change first: picture (or the kind's glyph), title, "a4 · 2h". They scroll sideways by swipe or with the arrow buttons.
  - A new card slides in. With Reduce Motion it appears. More than three at once (the store's list arriving) don't slide.
  - An updated artifact moves to the front with a red "v4" tick for 2 s.
  - Only the cards in view, and one on each side, have views.
- **Grid ("All ›"):** takes the list's place. "← Threads" and "5 artifacts · 6.1 MB" (what is listed, all kept versions) above the search, then Kind and Made by menus, then two columns, newest first. The filters and the grid reset when another project opens.
- **Search:** every word must be in the title or id. The shelf shows only matches, unfolded. "Nothing matches" shows only when neither a thread nor an artifact matches. Return opens the first thread, or the first artifact when no thread matches.
- **A thread's chip** ("▤ 2") shows only that thread's artifacts on the shelf ("Artifacts by t3 · 2"). "Show all" goes back. A search looks through all of them.
- **Right-click on a card:** Open, Open in Tab, Pin / Unpin, Rename…, Delete Artifact.
- **Pinned foundation artifacts:** Pinning keeps an artifact sorted ahead of unpinned items on the shelf, grid, `list_artifacts` (tagged `[pinned]`), remote Macs, and iPhone/Duo (`RemoteArtifactEdit.pin`, capability `RemoteProjects.pinsArtifacts`). Pinned cards show a subtle pin badge at the top left.
- **Project Settings → Artifacts (`ProjectArtifactSpecSection`):** Optional, domain-agnostic per-project, per-kind Artifact Specs (`design`, `doc`, `slides`, `page`, `diagram`) stored in Project Kit (`<storage>/Project Kits/<project>/artifact-spec.json`) with read-only fallback to `<primary folder>/.aere/artifacts.json` (directory-descriptor `openat` traversal rejecting symlinks at the configured project root directory and relative path components `.aere` / `artifacts.json`, plus hard links, bounded to 64 KB; malformed Project Kit or repo JSON never masks a valid fallback or crashes). Each kind configures optional `base` artifact, `mode` (`"factual"` default or opt-in `"require_override"`), `surfaces`, `modes`, `states`, and `sections`. Clearing the last local requirement removes the Project Kit override file and immediately reloads any active repo fallback.
- **The project's settings:** the About line ends with "6 artifacts · 12 MB" when there are any.

The list is read once per refresh and counted once for every row's chip.

## Library ▸ Artifacts

The last section: every artifact of the current profile, grouped by project (the latest change first) with **Chats** (made outside projects) last. The search also looks at the id, the kind and the project's name. A click opens the artifact's tab; right-click is the cards' menu. The open drawer follows `AereArtifacts.changed`. A private window doesn't have the section.

## Command Bar

An artifact whose title has every typed word (two letters or more), or whose id is the text, gets an "Open artifact · a4 · Aere Site" row with its project's stamp. Return opens its tab, ⌥Return opens it beside the chat. At most two rows, after open tabs, projects and Spaces and before suggestions, notes and History. On a full card only those three give way, search suggestions first. The first row never changes. None in a private window.

## Tools

Offered to every Agent pane chat: `create_artifact`, `update_artifact`, `edit_artifact`, `list_artifacts`, `read_artifact`. In a project, any of its agents may change any of its artifacts. A chat outside projects sees only its own and those of the chat it carries on from ([earlier-chat-and-memory.md](earlier-chat-and-memory.md)). There is no delete tool.

- **Save-time diagnostics (`ArtifactDiagnostics`):** `create_artifact`, `update_artifact` (including unchanged saves where normalization stripped keys) and `edit_artifact` append factual static checks wrapped in an untrusted fence: widthless frames, dropped unrecognized `design.json` keys, estimated same-page overlapping frames (auto-height frames assumed 800 tall), broken intra-design `href`/`data-goes-to` links via an attribute-aware scanner (`ArtifactDrawing.brokenLinkTargets`), HTML files unused as frames, and a heuristic scan for missing `prefers-color-scheme`, `color-scheme: light dark`, theme/mode dial, or theme attribute across scanned files alongside hardcoded colors.
- **Pagination (`read_artifact`):** Optional 0-based integer `offset` and `limit` (clamped to `1...ArtifactLimits.readCharacters`, default `60_000`) return continuation metadata (`chars X..Y of Z; pass offset: Y for more`). `ArtifactDesignEdits` tracks merged character ranges per version/revision so both short complete reads with an explicit `limit` and multi-page reads of files over 60,000 characters count as seen once every character is covered.
- **Layering and lineage (`create_artifact` `based_on`):** Optional `based_on` (`"a13"` or `"a13@v2"`, resolved strictly within the same project/scope and revalidated before publication) copies the base version into v1 server-side. Exact copies preserve existing drafts (including frames awaiting HTML). Passing `path` (folder for multi-file kinds, single file for `image`/`diagram`) or `content` alongside `based_on` overlays those files while preserving untouched base files. Lineage persists in `artifacts` (`based_on_artifact_id`, `based_on_version`, added in migration v35) and appears in `list_artifacts`, the viewer caption, and the version menu.
- **Project Artifact Spec coverage (`ArtifactSpec`, `ArtifactSpecEvaluator`):** Zero system-prompt tokens and zero extra tool-schema bytes for plain chats and projects without `require_override` (`skip_spec_reason` is advertised only when a project enables `require_override`). When a project has a spec or pinned base, `list_artifacts` prepends a terse 1–2 line factual header. When `create_artifact`, `update_artifact`, or `edit_artifact` runs on a kind with a spec, coverage evaluates statically (no WebKit) using `design.json` (`covers`, `dials`, frame/page names), a forward-only O(n) HTML tokenizer (skipping comments, `<script>`, and `<style>` bodies; extracting `data-surface`, `data-state`, `data-mode`, `data-theme`, `<button>`/`role="tab"` labels, and `prefers-color-scheme`/`color-scheme`), and CommonMark ATX headings (`#`–`######`, at most 3 leading spaces, skipping code fences). Default `"factual"` mode always saves and appends a terse untrusted-fenced coverage summary; opt-in `"require_override"` mode refuses missing items (with checklist names wrapped in an untrusted fence) unless a non-empty `skip_spec_reason` is passed, reserving note space so the reason is preserved on that version's note only for changed saves that were missing items.
- **Quiet viewer coverage chip (`ArtifactCoveragePill` / iPhone `ArtifactScreen`):** Shows a muted pill (e.g. `4/7`) in the viewer toolbar ONLY when a project spec exists, items are missing, and coverage matches the currently viewed version/content stamp; clicking/tapping opens a scrollable matched vs missing checklist popover. Hidden when complete, unconfigured, or viewing an older remote version without matching coverage.
- **Design metadata:** `ArtifactDesign.Frame` accepts an optional `covers: [String]?` array on designs (omitted on slides, matching `page` and layout fields; mirrored in `canvas-design.js` and `design-cases.json`).

## Unified interactive canvas

`design`, `slides` and legacy `page` artifacts (`ArtifactKind.usesCanvas` / `ArtifactRules.usesCanvas`) all open on the same pan/zoom canvas in `ArtifactViewerView`:

- **Modes (`CanvasMode`, default `.interact`):** **Interact** runs each board's inline HTML/CSS/JS live on the canvas; **Edit** pauses scripts so the person can move, reword, recolour and edit by hand; **Comment** pins comments over the current state. The floating bottom-center icon dock switches Interact, Pan, text/frame/note/pen tools and Comment; a standalone bottom-right zoom pill offers Fit all, 50%, 100% and 200%. Each frame's header row has Reset, Play and Focus icons.
- **Quiet top chrome (`a26`):** the version and title share one dropdown on the left; Play and Dials sit on the right (Dials only when the design has dials).
- **Page tabs:** `design.json` accepts an optional `"pages": [...]` list and per-frame `"page"` field (for example `["Mac", "iPhone", "Rust"]`). When two or more pages are defined, `ArtifactPageTabsView` shows a 32 pt tab bar directly under the toolbar (`aere.artifact.pages`); without them, all frames appear together with no tab bar.

## Sandbox

- Each view's `aere-artifact://` handler serves one version of one artifact. Other artifacts, `..`, links and absolute paths are refused. `aere-artifact://kit/notebook.css` is Aere's stylesheet for pages.
- Every response has a Content-Security-Policy, repeated as a `<meta>` in HTML:
  - Non-canvas views generally use `ArtifactRules.csp` (scripts load only from the page, cdn.jsdelivr.net, unpkg.com and cdnjs.cloudflare.com; styles also allow `https://fonts.googleapis.com`, `https://cdn.jsdelivr.net` and `aere-artifact://kit`; fonts from `https://fonts.gstatic.com`; `connect-src`, `frame-src`, `form-action` and `base-uri` are `'none'`). For remote non-canvas artifacts rendered outside a canvas play frame (`ownOnly && page == nil`), `RemoteArtifactSchemeHandler` (`RemoteArtifactStore.swift`) sends `ArtifactRules.ownCSP` instead.
  - Unified canvas wrappers and their opaque-origin `srcdoc` boards use `ArtifactRules.canvasCSP(artifact:version:)`: allows only that artifact version's own origin (plus `'unsafe-inline'`, `data:`, `blob:`, and `aere-artifact://kit` for styles) with no external CDNs, `connect-src 'none'`, `frame-src 'none'`, `form-action 'none'`, and `base-uri 'self' <origin>` so nested board `<base>` assets resolve.
  - When a canvas `.aere-view.html` wrapper arrives from an older host whose head `<meta>` CSP uses `base-uri 'none'` or CDN sources (or lacks a CSP `<meta>` tag), `ArtifactRules.upgradingCanvasHTML(_:artifact:version:)` replaces the existing `<head>` CSP `<meta>` tag or inserts one after the doctype / at the start of the document (leaving `#aere-state` untouched).
- The CSP doesn't cover WebRTC, WebTransport, preconnect and prefetch, so `ArtifactWebView` switches those WebKit features off.
- Content rules (`ArtifactSchemeHandler.siteRules`) block every site but those CDNs once more, also where neither of the two has a say.
- Each view has its own non-persistent store. It doesn't navigate, open windows or download, and camera, microphone and location are refused. A link the person clicks opens in a normal tab; a script's own `click()` doesn't.
- Aere's script (page errors, the link under the pointer) runs in a content world of its own. The page can't see it or its message handler.
- Content rules (`ArtifactRules.siteRules`) block every site but those CDNs once more, also where neither of the two has a say. A phone shows nothing without them.
- **What is left:** a page can put text in the address of a request to one of the allowed CDNs.

## On the iPhone

A project's artifacts stand above its threads in Aere Agents ([the app](iphone-app.md)), all of them on the page "Artifacts" in its sidebar, and a card in a chat opens its own. The pages and their files stay on the Mac.

- **What a phone gets** (`RemoteHostArtifacts`): those of each open project and of the chats outside projects (`RemoteEvent.artifacts`: names, makers, small pictures), and each file as the view on the Mac gets it (`ArtifactSchemeHandler.served`), in parts of 256 KB. It renames, duplicates and deletes them and makes an older version the newest (`RemoteArtifactEdit`). A Mac says what it can (`RemoteProjects.showsArtifacts`, `listsArtifacts`); with an older one the lists aren't there, or the card is only its words.
- **It follows the Mac** (`RemoteEvent.artifactChanged`): a rename, a new version and a delete with its Undo show at once. A new version is made ready behind the one on screen and fades in. When the line drops while a file comes, it goes on where it was.
- **The same rules** (`ArtifactRules`, used by both apps): the scheme with one origin for each version, the Content-Security-Policy, the script that takes WebRTC away, a store that keeps nothing, no navigation, windows, downloads, camera, microphone or motion.
- **Two differences**, because iOS has no public switches for single features: the phone's view runs in Lockdown Mode, which turns WebRTC off (and with it 3D graphics and fast scripts), and it has a proxy that goes nowhere for every site but the allowed CDNs. No file picker either: iOS would offer the camera.
- A link asks first and names its site, without a name or password before it (`PhoneText.site`), and only after a touch: a page can press its own links.
- **Share:** PDF, and the agent's own file (with the rules in it) when it is the only one.
- A design has its canvas there too, with comments and Play ([designs.md](designs.md), "On the iPhone").
- Not on the phone: comments on other artifacts, and showing the files in Finder.

## On another Mac

A Mac viewing another Mac's project uses `RemoteArtifactStore` together with the same `ArtifactShelfView`, `ArtifactGridView`, `ArtifactViewerView`, `ArtifactSurfaceView`, `ArtifactCanvas` and `ArtifactTab` as local artifacts (replacing the former `RemoteArtifactSheet`).

- **Protocol and scheme:** `RemoteArtifactStore` talks over the existing `RemoteMachineLink` protocol (`.artifacts`, `.artifact`, `.artifactEdit`) and `RemoteArtifactSchemeHandler` (in `RemoteArtifactStore.swift`) serves files into WebKit via `store`.
- **Caching and ordering:** Thumbnails (`NSCache`, 200 items / 24 MB limit) are stripped from persistent metadata structs; fetched files (`NSCache`, 32 MB limit) are validated chunk-by-chunk with `RemoteArtifactSchemeHandler.isValidChunk` and tracked with an `NSCacheDelegate` eviction index. Per-artifact refresh generations ensure late or superseded metadata/thumbnail responses never overwrite a newer refresh or `.gone` state, and clear in-flight markers only for their owning generation.
- **Older-host compatibility:** When a remote host does not serve `.aere-design.json` for a `.page` artifact, `fetchDesignState` synthesizes the canvas state locally from `index.html`; `resolveCanvasHTML` prefers building the trusted wrapper locally and otherwise falls back to `ArtifactRules.upgradingCanvasHTML`.
- **Viewer states:** Shows explicit disconnected, missing and retry states (`messageRetryButton`), queues pending artifacts for automatic retry when the link reconnects, and tracks own design change IDs so host echoes do not reload the active canvas.

## Comments

The person presses **Comment** in the viewer (beside the chat or in the tab), clicks something or selects words, and writes a note. Unsent comments sit in the tray under the artifact until they are sent or removed.

| File | What |
|---|---|
| `ArtifactComments.swift` | `ArtifactCommentAnchor` (what a pin is on), `ArtifactComment` (and its message), and the main-actor store |
| `ArtifactCommentScript.swift` | Aere's script: what is under a point, the words between two points, where the pins are now |
| `ArtifactCommentOverlay.swift`, `ArtifactCommentTray.swift` | The native outline, pins, note and button; the tray |
| `ArtifactCommentsController.swift` | One viewer's comment mode |
| `ArtifactCommentSending.swift` | Who comments can go to, and sending them |

- **The page can't see it.** The outline, pins and note are native views over the web view, and they take every click in comment mode. WebKit is told to send the page only scrolling (`_setIgnoresNonWheelEvents:`); without that switch a page would still notice the pointer moving. The script runs in its own content world and only reads. A page can still guess that someone comments, never what they write: the tray makes it shorter, scrolling arrives with the pointer's place, and pressing a row scrolls to its element.
- **The page isn't trusted.** The script takes DOM getters from the prototypes, so a field named `parentElement` can't answer for the page. `ArtifactCommentAnchor(page:)` checks every answer: known words for the kind, a plain selector, finite numbers, and text on one line of at most 80 characters (200 for a selection), without characters that don't show, with its quotation marks made single. Only text the page shows is quoted: what is hidden, see-through, tiny, clipped away or off the page is left out, as are `alt` and `aria-label`. The note shows the whole line that will be sent. The artifact's title, an agent's words too, is quoted and cleaned the same way. Ids and classes are named only when short (`btn-primary`), so one can't be a sentence.
- **Pins** follow scrolling, resizing and the width menu. A picture, a drawing without words or an empty part of the page gets a position ("At 40% across, 25% down the picture"). After an update a pin finds its element again by selector and words. If it can't for half a second, the comment stays in the tray as "not on this version". While a new version loads behind the old one, clicks wait. A page that doesn't answer gives a place "in the part of the page on screen", without a pin.
- **Send** posts one message through the chat's own `send`, as if the person had typed it:

  ```
  Comments on a4 · “Pricing page” (v3):
  1. On the heading “Simple pricing for teams”: make it shorter.
  2. On the button “Start free” (a.cta, 2nd): this should be red.
  ```

  The selector shows when the words alone don't tell which element. A comment made on an older version than the header's says so: `(v2)`.
- **It comes back** as unsent when that turn never starts (stopped while it waited, the chat closed, Aere quit) or fails before any answer; the tray says so. A comment being rewritten as the others go stays too. Files waiting in the chat's composer stay there (`send(takesFiles: false)`).
- **Who gets it:** the maker, else the coordinator. ▾ also offers every running thread. Outside projects, only the chat that made the artifact. A chat that is asleep is started again first. One that is working, waiting for an answer or stopped gets nothing: the comments stay and the tray says why.
- **Done:** a comment is done, and leaves the tray, when the chat it went to saves a new version, or another chat does in a turn that began after the send (the coordinator hands work to a thread). A call that came before the send doesn't count, nor does anything while the comment is still on its way. The person's own "Make v2 the Latest" doesn't count.
- Rows are in `artifact_comments` (draft, sent or done), at most 50 unsent per artifact and 2,000 characters each. They go with their artifact or its project, and stay when that delete is undone. Clear and × have an 8 s Undo.

Ids: `aere.artifact.comment` (the button); `aere.artifact.comments.overlay`, `.pin.<n>`, `.note`, `.note.field`, `.note.save`, `.note.cancel`, `.note.remove`; `.tray`, `.row.<n>`, `.sent.<n>` (each with `.remove`), `.caption`, `.clear`, `.send`, `.pick`; `aere.menu.artifact.comments.to.<t3|coordinator|chat>`; `aere.artifactCommentsClearedToast`, `.undo`.

Tests: `ArtifactCommentsUnitTests`, `AgentPaneE2ETests+ArtifactComments.swift`.

## Limits (`ArtifactLimits`)

| Limit | Value |
|---|---|
| `content` text | 2,000,000 bytes |
| One version | 25 MB, 200 files |
| One file | 20 MB (SVG 2 MB) |
| Versions kept | 50 (v1 always stays) |
| Versions a minute, per artifact | 10 |
| Artifacts per project, or in a profile's chats outside projects | 500 |
| New artifacts a minute, per chat | 20 (not the person's Duplicate) |
| All of a profile's artifacts | 2 GB |
| Title, summary, note | 80, 200, 140 characters |

## Viewer

`openArtifact` shows the artifact beside the chat when the Agents side fills the window, else in its tab. Another profile's artifact is refused.

- **Size:** 55% of the chat and panel together, at least 480 pt; the chat keeps 420 pt. The panel folds behind it and its button brings it back on top. When both don't fit, the viewer covers the chat and has "← Chat". Esc closes it.
- **Toolbar:** kind glyph, title (double-click renames), versions (who, note, time, "Make this the latest"), page width (pages only, while the viewer is under 1280 pt), Open in tab, Share, ···, ×.
- **Share:** Copy, Save as HTML / Markdown / Mermaid / SVG / image, PDF or PNG as the kind allows, Show in Finder. Several files save as a folder, never over one already there (Aere says to pick another name).
- **A new version** reloads in place, keeps the scroll position and says "Updated to v4 · Undo". Undo shows the version before, in that view only.
- **Delete** (right-click, ··· or ⌫; no question) hides the artifact for 8 s with Undo, then removes it and its files. Closing the window or quitting makes it final; after a crash the artifact is back.

## Tab

`aere://artifact/<project-or-chats>/<id>` is a normal tab row with a viewer instead of a web view. It restores at launch and waits for the artifacts to be read before it can say one was deleted. A typed address may also use names (`aere://artifact/aere-site/a4`). Web pages, popups, redirects and extensions can't open `aere://` addresses.

## Chat cards

`create_artifact` shows "Making “Title”…" where the call happened, then the saved card. An update adds a smaller card. A refusal the person can act on (a limit, a path outside the folder, storage) shows in warning ink with the sentence the agent got; a malformed call is only a failed step. However the call ends, its card does too. The coordinator gets the same card "from t3" through `ProjectInbox.post`, and one line in its thread-update note. `open: true` opens the viewer only when that chat fills the front window.

## Thumbnails

Drawn offscreen in the same sandbox, always light, 1200 × 750 scaled to a 480 × 300 PNG, one at a time, 5 s each. A version that fails isn't tried again until Aere restarts; its cards show the kind's glyph.

## Accessibility ids

- Shelf: `aere.artifacts.shelf`, `.heading`, `.all` (`.showAll` while a chip filters), `.previous`, `.next`; cards `aere.artifacts.card.a4`. A card reads "Artifact a4, Pricing page, page, version 3, by t3".
- Grid: `aere.artifacts.grid.back`, `.summary`, `.kind`, `.madeBy`, `.order`; cards `aere.artifacts.grid.card.a4`. Menu items `aere.menu.artifacts.kind.<all|page|design|slides|doc|diagram|image>`, `aere.menu.artifacts.madeBy.<anyone|t3>`.
- Thread chip: `aere.threads.chip.artifacts`. Card menu, also on the cards in a chat: `aere.menu.artifact.open`, `.openInTab`, `.duplicate`, `.reveal`, `.rename`, `.delete`.
- Library: `aere.library.section.artifacts`, `aere.library.header.artifacts.<project id|chats>`, `aere.libraryRow.artifacts.<id>`.
- Chat cards: `aere.card.<entry id>` (value `making`, `saved`, `updated`, `refused`, `deleted`), `.open`, `.openTab`, `.manage`.
- Viewer: `aere.artifact.viewer`, `.title`, `.versions`, `.width`, `.back`, `.openInTab`, `.share`, `.more`, `.close`, `.mode`, `.mode.<interact|edit|comment>`, `.pages`, `.page.<name>`; menus `aere.menu.artifact.…`; toasts `aere.artifactUpdatedToast`, `aere.artifactDeletedToast` (each with `.undo`).
- Command Bar: the usual `aere.commandBarResult.<n>`, with the help text `artifact`.

## Tests

- Unit: `ArtifactFilesUnitTests` (files, paths, limits), `ArtifactListsUnitTests` (order, search, chip, fold, tick, grid, Library groups, Command Bar rows).
- Unit: `ArtifactRenderUnitTests` (CSP, escaping), `ArtifactToolsUnitTests` (tools, cards, loading, skill, size of the tool definitions), `ArtifactViewerUnitTests`, `ArtifactDesignUnitTests`, `ArtifactPhase2UnitTests` (pinned artifacts, v36 persistence, wire round-trip, Project Kit vs `.aere/artifacts.json` precedence and safety, static coverage matching, factual vs `require_override` + `skip_spec_reason`, context budget).
- Unit (remote Mac): `RemoteArtifactStoreUnitTests` (13 tests: shelf mapping and thumbnail cache, legacy `.page` synthesis, chunk validation and cache reuse, rename/delete/design-change tracking, address round-trip, remote shelf/grid, viewer mode toggle, `design.json` page tabs, disconnected/missing/reconnect-retry states, metadata thumbnail stripping and eviction on `.gone`, legacy wrapper CSP upgrade, `NSCacheDelegate` eviction cleanup, and out-of-order refresh generation handling).
- E2E: `ArtifactSandboxE2ETests` (a hostile page, with a control that does get through), `ArtifactViewerE2ETests` and `AgentPaneE2ETests+ArtifactViewer` (viewer, tab, relaunch, delete, and `testInteractiveDesignShowsPageTabsAndSwitchesPages`), `AgentPaneE2ETests+ArtifactTools` (a real process calling the tools; a project's thread and coordinator).
- The iPhone: `PhoneArtifactTests` (phone/Kit), and `testThePhoneOpensWhatAnAgentMade` in `AgentPaneE2ETests+YourMachines` (parts, only what the chat names, changes).
- E2E: `ArtifactListsE2ETests.swift` (an extension of `AgentPaneE2ETests`): shelf, search, chip, grid and About; Library; Command Bar with Return and ⌥Return.
