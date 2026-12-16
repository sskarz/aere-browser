# Project page like Claude Projects: mockup (2026-12-16)

Approved by Sanskar 2026-12-16 1:39 PM PT ("Yeah, it looks great. Keep going. Build it.").

Stills here: 01-today … 06-resolved, light and dark. `demo.html` is the animated mockup: open it in a browser with
`?t=<seconds>` (0–42) and `&dark=1` to see any moment; `render(t)` draws one frame. Timeline: 0 today, 3–5 morph to
the new layout, 7–10 scroll in the margin, 11–17 t2 reports back (note flight, ink while reading, reply), 18–19 click
t2 opens it in the panel, 24–25 ⤢ expand, 28–29 ⤡ back, 30 ‹ to the list, 33 open Resolved, 36–38 coordinator
asks t3 and t1 (notes fly to their rows, they start working).

## What changes

1. **Connected layout.** Today the coordinator chat is a centred column of at most 720 pt
   (`AgentPaneView.projectColumnWidth`) and the scroll view is only that column, so the wheel does nothing in the
   margins. New: the chat's scroll view spans the whole chat side (margins included, scroller at the panel's edge);
   the reading column grows to 880 pt with 48 pt minimum margins; the panel is wider by default (340 to 440 pt,
   range 320 to 600) on raised card paper, with one header rule across chat and panel.
2. **No × in the project header.** The sidebar and ⌘W already close it. The panel button moves to the panel's band,
   next to a new ⤢ expand button, like Claude Projects.
3. **Passing notes.** Report cards and the "Told the coordinator" bubble go. Instead one quiet line:
   "t3 and t4 reported back" (thread names are links that open the thread). Motion: a small paper note slides from
   the thread's row into the chat line; while the coordinator reads, the line shows the Paper Feed ink trail
   ("Reading what t2 found"); outgoing messages show "Asked t3 and t1 to …" and notes slide to those rows, which start
   writing. Reduce Motion: no flight, the line just fades in.
4. **Threads open in the panel.** Clicking a thread (row or name in the chat) opens it inside the panel: ‹ back,
   agent logo, title, ⋯, the thread's own transcript and "Reply in thread" box. The coordinator chat never changes.
   ⤢ makes the thread fill the page, ⤡ puts it back, ‹ / Esc / ⌘[ returns to the list.
   Thread view shows the person's forwarded message + "Forwarded by the coordinator · time" (thread-messages decision)
   and a small "Reported back to the coordinator · time" line, never the report text.
5. **Resolved group** at the bottom of the list, folded, check glyph. How threads get resolved and rest is the other
   thread's work (notification count, working-then-idle flicker, idle resources).

## Build notes
- Biggest piece: the window has one pane chat today (`AgentPaneController.chat`); `openProjectThread` swaps it.
  The panel needs its own transcript + composer view for a thread, so the coordinator stays on screen.
- Report/inbox text still goes to the coordinator agent unchanged; only what the chat draws changes.
- Builds on PR 156 (header) and PR 157 (Paper Feed ink).
