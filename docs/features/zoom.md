# Zoom: ⌘+, ⌘− and ⌘0 (2026-12-29)

Sanskar: "magnifying the browser or page or agent doesn't work at all (cmd + or -)". Websites could be zoomed before, most other
things couldn't, and agent chats never could.

## What the keys act on

What the person looks at (`BrowserWindowController+Zoom.swift`, `zoomTarget`), the first of these that is there. **Never something hidden
behind it:** where there is nothing to zoom, the keys do nothing.

1. A card over the page: the page in an open Fold ("Peek" in code), an article in Reader (one size for all articles, kept) or a saved
   copy (`ZoomingCard`). Any other card in the middle, and the Library, keep the keys from what is behind. A small card beside the
   page (Share, Downloads) leaves the page in view, so the page is zoomed.
2. A project of another Mac: its chat.
3. An artifact beside a chat, if the keyboard is in it (until it is closed). A design zooms its own canvas, which says its percentage
   itself; ⌘0 shows all of it.
4. An agent chat in front, wherever the keyboard is.
5. The agent chat beside a page, if the keyboard is in it. Else the page.
6. A Sketchbook's canvas. A note and Learn have nothing to zoom, and stay quiet.
7. The page in front (the focused pane of a split).

With the address bar open the keys go to the page under it (`CommandBarPanel`). A Paper Plane ("Little Arc") and a web app's window answer the keys themselves (`zoom(_:)` in their controllers), and so does the page of a sign-in window (`zoomOwnPage`; not kept). View ▸ Actual Size,
Zoom In and Zoom Out do the same in whatever window is in front (`AereAppController.zoomFrontWindow`), and nothing in a window that has
no page or chat: Settings, sheets, the welcome tour, a private window that is locked. The zoom card ("110 %") stands
over what was zoomed: the side of a split, the chat (under its header) or the artifact beside it (`BrowserRootView.showZoom(_:over:)`).

## The keys

| Key | |
|---|---|
| ⌘= , ⇧⌘= (⌘+), number pad + | Zoom In |
| ⌘− , ⇧⌘−, number pad − | Zoom Out |
| ⌘0, number pad 0 | Actual Size |

`KeyCombo` calls a "+" with a key of its own "=", as on the number pad. Before, a German, Spanish or Italian ⌘+ was taken for the
American key at that place, ⌘], which is Forward, and a Swedish or Danish one for ⌘−.

## Pages

- `Workspace.stepPageZoom(_:of:)` is the one way: the next of `zoomSteps`, kept for the website in the profile, and given to each open
  tab of it. A Fold, a Paper Plane and a web app's window take the website's zoom as a page comes in (`applyPageZoom(to:)`).
- **A page that is no website** (a file on this Mac, an artifact in a tab) has no row in `site_settings`, whose keys are websites. Its zoom
  is kept by its address in `placeZooms`, until Aere quits. Before, the keys only beeped there.
- ⌘0 also ends a pinch (`WKWebView.magnification`).
- **Whose zoom:** the profile whose data the tab uses (`webDataProfileID`), for reading and for keeping. The two differed for an agent's tab.

## Agent chats

- `AgentChatZoom`: one size for all chats, in all windows, kept across launches (`aere.agentChat.zoom`), 75 % to 200 % in the pages' steps.
  A change posts `didChange`, and every chat on screen draws itself again.
- `AgentPaneStyle.scale` draws it. The style's own sizes are scaled already. What has a size of its own takes it through `style.sized(_:)`
  (fonts) or `style.room(_:)` (places and heights, on whole points). At 100 % both give back what they get, so nothing moved there.
- **New rows and cards must do the same**, in `restyle()` or `resize()`, or their text is cut at 150 %. `ZoomUnitTests` measures the
  common ones.
- The column grows with the text, so a line keeps its number of words until the window is full.
- The new chat's page grows too: its heading, the folder and Recent.
- **Not scaled:** buttons, menus ("/" as well), the message box's choices, the header and the lines of other agents at work. They are the window's.
- Chats on another Mac (`RemoteChatView`) are drawn the same way.

## iPhone

Aere Browser had it: ⌘+, ⌘− and ⌘0 on a keyboard change the page's text size, and so does the page's menu. ⇧⌘− and the "+" of other
keyboards are new. Aere Agents follows the text size of iOS, and the same keys now make all its words larger or smaller than that
(`TextSteps`).
