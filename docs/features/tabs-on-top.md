# Tabs on top

Sanskar, 2026-12-24: horizontal tabs, and how every feature adapts. The picked look is "Dividers": the address and the tools above, the tabs below them as notebook dividers that run into the page.

## Choosing

One choice, `TabsPlace`: left, right or top. It is per Mac, for every window, and not synced: it goes with the screen. Left is what everybody has who never picks.

| Where | What |
|---|---|
| Settings ▸ Tabs & Spaces ▸ Tabs | Three pictures (`TabsPlacePicker`, `aere.settings.tabsPlace.left/right/top`) |
| The first run | "Where do you like your tabs?", left or top (scene `tabs`, after the import) |
| View ▸ Tabs, the Command Bar, a right-click on an empty spot | The same choice |

Keys: `aere.layout.tabsOnTop`, beside `aere.layout.sidebarOnRight`, which keeps the side the tabs go back to. Nothing is written until somebody picks: without the first key, `BrowserRootView.tabsOnTop` is false and the sidebar is laid out as before (`testThePlaceStaysForWhoeverDoesNotPickTheTop`, and `testTheTabsGoToTheTopAndBack` compares the frames).

## The two lines

- **First line, the same in every Space:** window buttons, hide, Spaces, back, forward, reload, Favorites, the address, the page's tools, extensions (three, then a button), what is playing, an update, the Library, the agent, the menu.
- **Second line, the Space's tabs:** Agents, what is pinned (icons), a thin line, Today with **the newest at the right**, a number once they don't all fit, +, Group Tabs, other devices.
- **A folder** opens a card with its tabs. A tab of a closed folder that is in front stands beside the folder, as in the sidebar.
- **Many tabs** get narrower to 84 pt, then scroll. What is out of sight shows as a pile at that end, and the number opens a list of all with a field to search.
- **Closing tabs one after the other:** nothing gets wider until the pointer leaves the line, so the next × comes to the pointer. With the pointer there the tab to the right comes to the front.
- **Agents** opens the projects and chats in a column beside the page.
- **Hidden (⌘S):** the page has the window, and its top edge brings both lines over the page.
- **Full screen:** the pointer at the screen's top edge brings the menu bar and the window's empty title bar, 62 pt over the window, which take the clicks there. The whole window goes down with them and comes up again once the pointer leaves the tabs (`FullScreenBars`), so the address and the tabs are always in reach. Hidden tabs come and go with the menu bar.
- **Narrow windows** (under 900 pt) keep the Space they are in, back, the address, the agent and the menu.

## How it is built

**One sidebar, two arrangements.** `SidebarView.isAcross` lays the same rows with the same ids, menus, drags and closures out in two lines. A second view would have needed every row feature twice.

| File | What |
|---|---|
| `BrowserShell/TabsPlace.swift` | The setting |
| `Features/Sidebar/Top/TopTabsLayout.swift` | Where everything stands, from numbers alone (`TopTabs`) |
| `Features/Sidebar/Top/TopTabsParts.swift` | What only the top has, and putting everything in its place |
| `Features/Sidebar/Top/DividerFace.swift` | A row drawn as a divider |
| `Features/Sidebar/Top/TopCards.swift` | The folder's card, the list of all tabs, the agents' column |
| `Features/Sidebar/Top/SidebarView+TopDrag.swift` | Where a drag lands in the line |
| `BrowserShell/FullScreenBars.swift` | Room for the menu bar in full screen |
| `BrowserShell/BrowserWindowController+TopTabs.swift` | The rows of a card, the order of ⌃Tab and ⌘1 to ⌘9, the way from one place to another |

- `TopTabs.leftToRight` turns Today's list round. A folder with what stands beside it, and a split's panes, keep their order.
- `BrowserRootView.layoutDescription` is "top", "top collapsed" or "top collapsed revealed".
- Changing the place: every tab that is in sight before and after goes from one to the other (`TabsTravel`), the page's card takes its new size meanwhile. Reduce Motion fades.
- Group Tabs draws no threads here: there is no margin beside the tabs. The button works and the tabs glide into their folders.

## iPhone

Tabs on top doesn't fit a phone: Aere Browser there has one page and a list of tabs, so there is nothing to choose.

## Tests

`TopTabsUnitTests` (the setting, the lines' numbers at every width), `TopTabsE2ETests` (in a window), `OnboardingE2ETests` (the question).
