# Pinned tabs' home, and muting a tab

Lessons: #194, #197-#202, #2345.

## A pinned tab's home

A pinned tab or favorite keeps the address it was pinned with (`SidebarItem.url`). When a pinned tab has left it, its row shows a "/" after the icon. A click on the icon loads the home again in the same tab.

**Away or not** (`PinnedHome.isAway` in `Features/Sidebar/PinnedAddress.swift`, which the iPhone app uses too):

- Compared are scheme, host, port (80 and 443 dropped), path and query. Upper case in scheme and host, the fragment, user and password, an empty path and one trailing "/" don't count.
- **Redirects:** the address first requested (`currentItemInitialURL`, from the back / forward entry) counts too, so a home that redirects is still home (#197). For the same reason a page that calls `replaceState` stays home; `pushState` makes it away.
- `about:` is never away. `data:` and `blob:` are, so there is a way back, but they can't become the home (#198).
- Today tabs show no mark, nor does a tab not loaded since launch. A sleeping tab keeps its mark.

**The mark** is `PinnedHomeButton` (`aere.tabHomeButton.<tab id>`). It covers the icon, but the row takes the press, so an away row can still be dragged by its icon; only a click goes home (#200). Favorites have no mark, just the menu.

**Commands**

- **Back to Pinned URL:** row menu (`aere.menu.backToPinnedURL`), Command Bar, View menu. It selects the tab first. On a tab that isn't pinned it says so.
- **Set Pinned URL to This Page:** row menu (`aere.menu.setPinnedURL`). It takes the address and title of the page on screen (`Workspace.pageOnScreenURL`), not `WKWebView.url`, which is already the next page while one loads (#199).

## Muting a tab

A tab has one mute, `TabWebState.isAudioMuted`. The row, a favorite's tile, the sidebar's mini-player, the miniplayer, the row menu, the Command Bar and View ▸ Mute or Unmute Tab all set it. The mini-player and the miniplayer used to set the video's own `muted`, which players such as YouTube's undo (#2345).

- **The speaker** (`aere.tabMuteButton.<tab id>`, value `playing` or `muted`) shows while the tab makes sound or is muted. It sits left of the close button's place, so it doesn't move when that appears. A click on it doesn't select the tab.
- **How:** WebKit's private page mute (`PageAudio`, `_setPageMuted:`). It covers every frame and Web Audio, and the page can neither see nor undo it. The call takes the whole mask, so only the audio bit is changed; camera and microphone bits stay (#194).
- **Is it playing?** The private `_isPlayingAudio`, watched by KVO only if it exists (a missing key throws). It stays true while muted, so `isAudible` looks at the mute first.
- Without the private API, the page script mutes the main frame's media, again each time the page reports unmuted media.
- The mute lasts through reloads, new pages, sleep and a crash (set again on each new web view). It ends with the app.
- With a Peek open, the View menu and the Command Bar mute the Peek's page (#202). `muteDidChange()` refreshes the mini-player in every window (#201).
- Unmuting from the mini-player also lifts a mute the page set itself. A page's own mute shows no speaker on the row.
- Little Arc has no mute.

## Tests

- `SidebarLayoutE2ETests.testPinnedHomeMarkerRedirectsNonWebPagesAndHibernation`.
- `MediaE2ETests.testTabMuteAndTheMiniPlayerWithManyAudibleTabs`.
- Not covered: the page script's fallback mute, as the private API is always there.
