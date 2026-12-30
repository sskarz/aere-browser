# What every browser has

(2026-12-29) Small things people know from Safari, Chrome and Firefox and expect without thinking: keys, mouse buttons, menus, files, the right-click menu. Checked against the three, and what was missing is here.
Printing is in [printing.md](printing.md), downloads in [downloads-menu.md](downloads-menu.md), on the iPhone it is [iphone-browser.md](iphone-browser.md).

## What works how

| Thing | How | Where |
|---|---|---|
| Next / previous tab | ⇧⌘] / ⇧⌘[ (Safari) and ⌥⌘→ / ⌥⌘← (Chrome) beside Aere's own keys. They aren't shown and nobody's conflict: a shortcut that is given one of them has it, and they stop once the person chose other keys for Next Tab | `BrowserShortcut.familiarKeys`, `ShortcutBindings.shortcut(for:)` |
| Back / forward | ⌘← / ⌘→, only when the page itself didn't use the key (in a field it moves the cursor), and a mouse's side buttons. In a Paper Plane and in a Fold they are about its own page, as ⌘R, ⌘[ and ⌘. are; before, those went to the window behind it | `BrowserWindow.keyDown`, `takesSideButton`, `historyStep` |
| Open File… ⌘O | Web pages, PDFs, pictures, text, sound and video; each in a tab of its own. Opens a window when there is none | `OpenFile.swift`, `LocalFiles` |
| A file dropped on a page | A page that takes files gets it. Where it doesn't, WebKit says "not here" and nothing happened; Aere opens it in a tab and the page stays | `AereWebView.answer`, `WebKitTab.openableFiles` |
| Reload Ignoring Cache ⌥⌘R | Asks for everything again. It was in Developer Mode only | `hardReload()` |
| Edit ▸ Find on Page…, Find Next, Find Previous | ⌘F, ⌘G and ⇧⌘G worked, the menu didn't have them | `BrowserCommands` |
| ⌘-click, middle click, ⇧-click in a frame | As on the page itself, but only for a press WebKit saw | `WebKitTab.mayLeaveItsFrame` |
| Right-click ▸ Search with … | The person's search engine, in a new tab. WebKit's own asks macOS, which opens the Mac's default browser | `decorateWebKitItems`, `selectedText` |
| Right-click ▸ Copy Image Address | For http and https pictures | `contextImageURL` |
| Right-click ▸ Open … in New Tab | WebKit says "New Window"; it has always been a tab here. WebKit asks for it as if the page had opened a window by itself, so it was held back as a pop-up; now the choice lets that one address through, for two seconds | `decorateWebKitItems`, `WebKitTab.noteOpenedFromMenu` |
| Esc stops a page that is loading | Only when the page had no use for the key | `BrowserWindow.cancelOperation` |
| Right-click on Back or Forward | The tab's pages in that direction, the nearest first, 15 at most | `historyMenu(back:)` |
| ⌘Return and ⌥Return in the address bar | Open in a new tab. ⌥Return on an artifact still opens it beside the chat | `CommandBarController.commitSelection(inNewTab:)` |
| Paste and Match Style ⇧⌥⌘V | Whatever has the caret pastes without the text's look | `BrowserCommands` |
| A link dragged to the sidebar | Opens in a tab. Web addresses only | `SidebarView.droppedLink` |
| ⇧⌘T with no window open | Opens the window again; its tabs belong to the Space | `AereAppController.perform` |
| Save Page As… on a PDF | The PDF itself, through Downloads, from the cache where it is still there. It asks where, whatever the setting says. Before, it was a web archive nothing could open | `savePageAs`, `DownloadCenter.savePage` |
| An address that didn't open | The address bar, the tab and ⌘L name it, so that a typo can be corrected; WebKit is back at the page before by then. Back goes to that page (`offersBack`). When the tab comes back later the address is asked for again (a file only after a question). Before, it stood there white. The page gets the keyboard back when a card over it goes | `TabWebState.failedURL`, `WebKitTab.wake` |
| A tab opened only for a file | Goes once the file is among the downloads, and ⇧⌘T doesn't fetch it again | `WebKitTab.hadOnlyADownload` |
| ⌘ keys with no page in the view | Go to the menu bar. WebKit took them and asked nobody: ⌘Q did nothing on a crashed page or an empty tab | `AereWebView.performKeyEquivalent` |
| The name of a PDF's tab | The file's name, unless it has a title | `TabWebState.fileName` |
| Find in a PDF | "Found" or "No matches": WebKit doesn't say how many. Before, it always said "No matches" | `FindSession.isUncounted` |
| Quitting while something downloads | It is paused first and waits in the list for the next launch. Before, a cut-off file stayed under its real name, in no list. A download that can't be asked for again, or of a private window, is cancelled and leaves nothing. The quit waits for this, 3 seconds at most | `DownloadCenter.stopForQuit`, `AereAppDelegate.putDownloadsAway` |
| Misspelled words are underlined while typing | WebKit's own switch, on unless the person turned it off (Edit ▸ Spelling and Grammar) | `WebKitTabEngine.registerPageDefaults` |
| Save in the bar of an open PDF | A download like any other: list, notice, folder or "Ask where to save" | `_webView:saveDataToFile:…`, `DownloadCenter.save` |
| A site asks where you are | The same card as for the camera. On macOS 26 every site was refused before | `_webView:requestGeolocationPermissionForOrigin:…` |

## Rules

- **Two functions Apple doesn't document**, with the owner's yes of 2026-12-29: the PDF's Save and the location question of macOS 26. Both are delegate methods: where WebKit doesn't call them, nothing happens and nothing breaks. On macOS 27 WebKit asks the public one first.
- **An agent's tab** asks before a PDF is saved, as for its other downloads, and never opens a dropped file. What the person opens from there with the right-click menu is the person's own tab.
- **A page can make up a click with ⌘.** In a frame only a press that WebKit reports as the person's opens a tab.
- **A PDF that is saved is written beside its place first**, under a hidden name, and moved when it is whole. A file it replaces comes back when writing fails.
- **The selection is read on a pasteboard of our own**, never the person's clipboard.

## Tests

`BrowserBasicsUnitTests` (keys, buttons, files, the words that are searched), `DownloadListUnitTests` (a PDF's Save), `BrowserShellE2ETests+Basics` (most of it in a real window), `testQuittingPausesWhatIsDownloading`, `ShortcutsE2ETests` (the menus).
