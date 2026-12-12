# Split staples: a split's tabs share one sidebar card (2026-12-11)

Before this, a Split View showed in the sidebar only as an outlined row for each partner of the selected tab. The partners could sit anywhere in the list, so nothing said which tabs were together. Now a split's tabs are **stapled**: they sit together in one card, the way the panes sit together in the page card. The design was picked from three animated mockups (a stitch line, a collapsing bundle row, and this card). Mockups: the "Linked split-view tabs in the sidebar" canvas in the project.

## What it looks like

- **One card per split.** It has one row per pane, top to bottom in pane order. A dotted, hand-drawn seam separates each pair of rows, like the dividers between panes.
- **The split on screen** (the selected tab is in it) gets the selected tab's look: card face, ink outline and checker shadow. A red cursor (2.6 × 16 pt, the accent colour) sits at the left of the focused pane's row. This is the one red mark, used like a text cursor (brand rule).
- **A split not on screen** gets the quiet look: card face and a thin `inkSecondary` outline, with no shadow and no cursor. Selecting any of its rows shows the split again.
- The rows inside draw no card of their own (`TabRowView.isStapled`). They keep their hover wash, except the selected row. Partners keep `accessibilityHelp == "split"` as before.

## Grouping is presentation only

`SplitStapling.arrange` (`Features/Sidebar/SplitStaples.swift`) is a pure function over a section's rows (`Entry`: id, parent folder, is-tab):

1. For each split, find its tabs in the section.
2. The first one in the list anchors the card. Only tabs with the same parent (folder or none) as the anchor are stapled. Tabs elsewhere (another folder, a collapsed folder, the other section) stay where they are and keep the old outlined look when the split is shown.
3. The stapled tabs are removed and put back at the anchor's position, in pane order. Fewer than two together means no card and no move.

`BrowserWindowController.sidebarContent(for:)` calls `SidebarContent.applySplitStaples` with the Space's split groups. The stored order (`sortOrder`) never changes, so leaving the split puts every tab back where it was. Drag and drop targets are id-based (`before:<id>`), so they keep working on the shown order.

## The views

- `SplitStapleView` (`aere.splitStaple.<groupID>`, accessibility value `shown` / `resting`) sits in its section (`pinnedSection` / `todaySection`), behind the rows. `hitTest` returns nil, so clicks go to the rows. It draws the card in `draw(_:)`. The seam is a `CAShapeLayer` (`seamLayer`) and the cursor a `CALayer` (`cursorLayer`), so both can animate. Their colours are set in `draw` so they follow Light / Dark.
- `SidebarView.apply` calls `syncStapleViews()` once rows are placed. It marks stapled rows, makes or updates the cards (a card keeps its view when a pane joins or leaves), and returns the cards that went away. `layoutList` calls `layoutStaples()`, which puts each card from its first row's `faceRect` to its last.

## Motion (`AereMotion` kinds, all under the 0.25 s cap)

| Change | Kind / length | What moves |
|---|---|---|
| A split appears | `.splitStapleIn` 0.19 s, fast start | A mask grows from the focused row's card (with room for its shadow) to the whole card. The seam's `strokeEnd` goes 0 → 1, and the cursor fades in. The rows slide into place with the usual row blend (`.sidebarRows`). |
| A pane joins or leaves | `.splitStapleIn` | The mask grows or shrinks from the card's old size. |
| Focus moves to another pane | `.splitCursor` 0.12 s | The cursor's position hops between rows. A split coming on screen fades its cursor in. |
| The split ends | `.splitStapleOut` 0.12 s, exit curve | The card shrinks into the selected row's card and fades as the row draws its own again. Then the view is removed. |
| Reduce Motion | ≤ 0.1 s | Opacity fades only, with no mask and no hop. |

No animation runs across a Space switch (`sameSpace` is false). The usual gates apply: off screen, occluded, or the XCTest host without an override.

## Tests

`SplitViewE2ETests.testSidebarStapledSplitCard` (`SplitViewE2ETests+SidebarStaple.swift`):

- **Grouping rules (pure):** pane order at the anchor, nothing moved when already together, three panes with one far away, folder children staying in their folder, a split with one tab here, a folder id never stapled, two splits at once.
- **Card scenario:** the far tab sits with its split while stored order is unchanged. The card spans both rows, rows are stapled, shown with checker and cursor on the focused pane, and the cursor follows focus. It rests (outline, no cursor) when another tab is selected, and the same card grows to 3 panes and back. Dark mode is checked, and after unsplit no card remains and every row is back in its original order. Snapshots: `split-staple-{shown,resting,three,dark,growing}.png`.
- **Motion scenario (held clock):** the mask grows from one row's height with the 0.19 s token, the seam's `strokeEnd` animates and the mask is removed once landed. The cursor hop runs `.splitCursor`. The fold runs `.splitStapleOut` and removes the view at the end.
- **Reduce Motion:** opacity fade only, ≤ 0.1 s.

`MotionE2ETests` token checks include the three new kinds.
