# Settings redesign: "Picture on top"

Picked by the owner on 2026-12-21 from three mockups. It is modelled on Mac System Settings and drawn in Aere's own style. `pictures/` shows it; `mockup/Main.dc.html` holds exact sizes, colours and behaviour, `mockup/data.js` every section, group, row and wording, and `mockup/demos.py` every tutorial (picture, caption, steps, keyframes).

Status: built on 2026-12-21; how it works is in [settings-tabs.md](../../features/settings-tabs.md).

## Window

- One size for every page (900 x 700 pt to start). Switching pages never resizes the window. It may be resized by the person; the last size is kept.
- Sidebar, 228 pt: traffic lights, search field, the Aere Browser row (opens About & Updates), then three groups of sections with coloured icon tiles: Browser (ink), Web (blue), Smart help (moss). The selected section is a card with an ink outline and a short red underline.
- Main side: back button and serif italic page title, the picture panel, then inset groups of rows that scroll under it.
- Row: label and an optional note on the left; switch, menu or button on the right; a small red play mark before the control when the row has a tutorial. Dependent rows are indented and dim when their parent is off.
- Search lists single settings (label, note, section and tutorial words). Choosing one opens its page with that row chosen.

## Picture panel

- Fixed height (212 pt). It must not grow with its text: if it does, rows move under the pointer and the choice flickers.
- Shows the tutorial of the row that is pointed at, focused or pressed; the page's first tutorial to start with. A row without a tutorial leaves the picture alone. A page without tutorials has no panel.
- Pause button on the picture. Reduce Motion (the Mac's or Aere's own) shows the finished still picture and never animates.
- Animations are native (Core Animation), not a web view, and cost nothing when paused, off screen, on another page, or when the window is closed or covered.

## Sections

About & Updates; General, Appearance, Tabs & Spaces, Search, Shortcuts; Privacy & Security, Passwords & Addresses, Media & Downloads, Websites & Extensions; On-Device AI, AI Agents.

Rules for the move:

- Every setting that exists today stays, does the same thing and keeps its defaults key and its accessibility id. The mockup adds no setting; where the mockup and the app disagree, the app's real behaviour wins.
- Values in the mockup (version, backup time, site list, counts, agent states) are examples. The app shows the real ones.
- Lists and editors that already exist (shortcuts, search keywords, site permissions, agent sections) keep working as they do and are restyled to rows.
