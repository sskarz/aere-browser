# Artifacts (agent experience PR C)

2026-12-15. An artifact is a finished thing an agent made for the person to look at and keep: a page, a doc, a diagram or an image. Aere stores it outside any repo, keeps its versions and lists it per project. Any agent in Aere makes one with Aere's MCP tools. Only the person deletes one. Design: `docs/design/agent-experience/design.md`, mockups 01 and 12–15.

Aere adds tools, a skill file and UI. It changes nothing about how a harness runs.

## Where the code is (`Aere Browser/Agents/Artifacts/` unless another folder is named)

| File | What |
|---|---|
| `AereArtifacts.swift` | `AereArtifact`, `AereArtifactVersion`, and the main-actor store: create, update, rename, delete, limits, `changed` |
| `ArtifactFiles.swift` | `ArtifactKind`, `ArtifactLimits`, the bytes on disk, and the checks on what an agent hands over |
| `ArtifactMCPTools.swift`, `ArtifactSkill.swift` | The tools and the `aere-artifacts` skill |
| `ArtifactSchemeHandler.swift` | The `aere-artifact://` sandbox |
| `ArtifactGlyphs.swift` | `ArtifactLook`: glyph, picture (decoded once per thumbnail), "by t3 (deleted)", sizes |
| `ArtifactShelfModel.swift`, `ArtifactShelfView.swift`, `ArtifactGridView.swift` | The shelf and the grid |
| `ArtifactShelfMenu.swift` | The right-click menu of every card and Library row |
| `BrowserWindowController+Artifacts.swift` | `openArtifact`, `openArtifactTab`, `deleteArtifactAsking` |
| `Features/Library/` | Library ▸ Artifacts |
| `Features/CommandBar/ArtifactCommandRows.swift` | "Open artifact" rows |

Metadata is in AereStore (schema v32). Files are in `<storage>/Artifacts/<artifact-id>/v<version>/` (folders 0700, files 0600), written to a temporary folder and renamed into place, so a version is whole or absent.

An id is `a1`, `a2`… per project, or per profile for chats outside projects. Numbers count up from the highest one that still exists.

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
- **Right-click on a card:** Open, Open in Tab, Delete artifact….
- **Context tab:** About ends with "6 artifacts · 12 MB" when there are any.

The list is read once per refresh and counted once for every row's chip.

## Library ▸ Artifacts

The last section: every artifact of the current profile, grouped by project (the latest change first) with **Chats** (made outside projects) last. The search also looks at the id, the kind and the project's name. A click opens the artifact's tab; right-click is the cards' menu. The open drawer follows `AereArtifacts.changed`. A private window doesn't have the section.

## Command Bar

An artifact whose title has every typed word (two letters or more), or whose id is the text, gets an "Open artifact · a4 · Aere Site" row with its project's stamp. Return opens its tab, ⌥Return opens it beside the chat. At most two rows, after open tabs, projects and Spaces and before suggestions, notes and History. On a full card only those three give way, search suggestions first. The first row never changes. None in a private window.

## Tools

Offered to every Agent pane chat: `create_artifact`, `update_artifact`, `edit_artifact`, `list_artifacts`, `read_artifact`. In a project, any of its agents may change any of its artifacts. A chat outside projects sees only its own. Threads also get `update_status`, the line under the thread in the panel. There is no delete tool.

## Sandbox

- Each view's `aere-artifact://` handler serves one version of one artifact. Other artifacts, `..`, links and absolute paths are refused. `aere-artifact://kit/notebook.css` is Aere's stylesheet for pages.
- Every response has a Content-Security-Policy, repeated as a `<meta>` in HTML. Scripts load only from the page, cdn.jsdelivr.net, unpkg.com and cdnjs.cloudflare.com; styles also from fonts.googleapis.com, fonts from fonts.gstatic.com. `connect-src`, `frame-src`, `form-action` and `base-uri` are `'none'`.

## Limits (`ArtifactLimits`)

| Limit | Value |
|---|---|
| `content` text | 2,000,000 characters |
| One version | 25 MB, 200 files |
| One file | 20 MB (SVG 2 MB) |
| Versions kept | 50 (v1 always stays) |
| Versions a minute, per artifact | 10 |
| Artifacts per project | 500 |
| All of a profile's artifacts | 2 GB |
| Title, summary, note | 80, 200, 140 characters |

## Owned by other parts of PR C (from the spec; check after merging)

- **Viewer and tab:** versions menu, Comment, Share, the delete confirmation with its 8 s Undo, the tab `aere://artifact/<project-or-chats>/<id>`, and the web view's non-persistent store with no navigation, popups or downloads.
- **Thumbnails:** made offscreen in the same sandbox. Until one exists, cards show the kind's glyph.
- **Chat cards** and the thread status line from `update_status`.

## Accessibility ids

- Shelf: `aere.artifacts.shelf`, `.heading`, `.all` (`.showAll` while a chip filters), `.previous`, `.next`; cards `aere.artifacts.card.a4`. A card reads "Artifact a4, Pricing page, page, version 3, by t3".
- Grid: `aere.artifacts.grid.back`, `.summary`, `.kind`, `.madeBy`, `.order`; cards `aere.artifacts.grid.card.a4`. Menu items `aere.menu.artifacts.kind.<all|page|doc|diagram|image>`, `aere.menu.artifacts.madeBy.<anyone|t3>`.
- Thread chip: `aere.threads.chip.artifacts`. Card menu: `aere.menu.artifact.open`, `.openInTab`, `.delete`.
- Library: `aere.library.section.artifacts`, `aere.library.header.artifacts.<project id|chats>`, `aere.libraryRow.artifacts.<id>`.
- Command Bar: the usual `aere.commandBarResult.<n>`, with the help text `artifact`.

## Tests

- Unit: `ArtifactFilesUnitTests` (files, paths, limits), `ArtifactListsUnitTests` (order, search, chip, fold, tick, grid, Library groups, Command Bar rows).
- E2E: `ArtifactListsE2ETests.swift` (an extension of `AgentPaneE2ETests`): shelf, search, chip, grid and About; Library; Command Bar with Return and ⌥Return.
