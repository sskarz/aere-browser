<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/banner-dark.svg">
    <img src="docs/media/banner-light.svg" alt="Aere Browser — a calm, hand-drawn browser for the Mac" width="100%">
  </picture>
</p>

<p align="center">
  <b>Spaces, vertical tabs, Split View and Peek, on system WebKit, drawn like a sketchbook.</b><br>
  <sub>macOS 26+ · Swift · WebKit · GPLv3 · <i>beta</i> · <a href="https://discord.gg/uMwEbeAF6b">Discord</a></sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-dark.png">
    <img src="docs/media/hero-light.png" alt="Aere Browser with a coral Space, a pinned folder and a page open" width="92%">
  </picture>
</p>

Aere is a native macOS browser that takes the workspace ideas people liked in Arc and Zen (Spaces, a vertical sidebar, a Command Bar, Split View, link previews over the page) and builds them on Apple's own WebKit, so it stays light on memory and battery. Everything is drawn in Aere's **Scribble** style: ink outlines, hard checker shadows, dot-grid paper and one red accent used like a text cursor.

> **Beta.** Aere is used every day by its author, but it is young. Expect rough edges, and please [report them](https://github.com/sskarz/aere-browser/issues).

---

## ✎ Spaces that slide

Each Space has its own pinned tabs, Today tabs, colour and (optionally) profile. Swipe with two fingers on the sidebar, click a dot, or ask the Command Bar. The next Space's live page pushes in beside the current one, with no reload.

<p align="center"><img src="docs/media/spaces.gif" alt="Switching between three coloured Spaces" width="88%"></p>

## ✎ Paint a Space

Pick up to three colours in a harmony on a dot pad, set the intensity and grain, and choose a light or dark sidebar. Sidebar text always keeps a 7 : 1 contrast.

<p align="center"><img src="docs/media/space-colour.gif" alt="Dragging a colour around the Space colour picker" width="88%"></p>

## ✎ One bar for everything

⌘T or ⌘L opens the Command Bar: open tabs, pinned tabs, history, Spaces, commands and search, ranked as you type.

<p align="center"><img src="docs/media/command-bar.gif" alt="Typing into the Command Bar and jumping to a tab in another Space" width="88%"></p>

## ✎ Split View, side by side or in a grid

Two to four live pages in one card: side by side, stacked or 2 × 2. Drag a tab from the sidebar onto the page to add a pane.

<p align="center"><img src="docs/media/split-view.gif" alt="Adding panes and switching Split View layouts" width="88%"></p>

## ✎ Fold a link over the page

⇧-click a link to open it in a Fold, a card over the page. Unfold it into a tab without reloading.

<p align="center"><img src="docs/media/peek.gif" alt="A Fold opening over a page" width="88%"></p>

## ✎ A sidebar that gets out of the way

⌘S hides the sidebar and the page fills the window; touch the edge and it floats back in. Drag its edge to make it wider.

<p align="center"><img src="docs/media/sidebar.gif" alt="Collapsing the sidebar and revealing it from the edge" width="88%"></p>

## ✎ Sketchbooks

A canvas for each project: clip a live page onto it, draw around it, leave yourself a note.

<p align="center"><img src="docs/media/easel.gif" alt="Clipping a page to a Sketchbook, circling it and adding a note" width="88%"></p>

---

## Also inside

| | |
|---|---|
| **Profiles** | Separate profiles that share nothing: cookies, history, extensions, passwords. Private windows with ⇧⌘N. |
| **Paper Plane** | Links from other apps land in a small floating window you can move into any Space. Flight Paths send them to a Space by rule. |
| **Content blocking** | A built-in blocker, opt-in EasyList / EasyPrivacy compiled to WebKit rules, per-site and per-Space switches, a blocked-request count. |
| **Web Extensions** | WebKit extensions per profile, installed from the Chrome Web Store, Firefox Add-ons or a file. |
| **Notes, Library, Capture, Feed Folders** | Rich-text notes in the sidebar, one place for downloads, Sketchbooks, notes and captures, region / whole-page captures, RSS folders. |
| **Daily basics** | History with Clear Browsing Data and Forget This Site, passwords in the Keychain, address autofill, translation, notifications, print and PDF. |
| **Media** | A floating miniplayer with trackpad gestures, Picture in Picture that pops out on its own, tab mute, Now Playing and media keys. |
| **On-device AI (off by default)** | Group Tabs, Summarise Page, Ask the page, link previews and meaning search in History, run only on Apple's on-device model. Nothing leaves your Mac. |
| **Import** | Bookmarks, history and Spaces (and Arc's Favorites) from Arc, Zen, Safari, Chrome, Brave, Edge, Firefox and more. Passwords and cookies are never imported. |
| **Fast and light** | Hidden tabs sleep on a budget, pages render at 120 Hz on ProMotion, and the app starts in about half a second. Benchmarks against Safari, Chrome and Zen are in [`docs/features/m17-performance.md`](docs/features/m17-performance.md). |

---

## Get it

Download the newest beta from the [Releases](https://github.com/sskarz/aere-browser/releases) page: open the `.dmg` and drag Aere to Applications. Betas are signed and notarized by Apple, need **macOS 26 or later**, and update themselves.

Or build it yourself:

```bash
git clone https://github.com/sskarz/aere-browser.git
cd aere-browser
xcodebuild -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -configuration Debug \
  -derivedDataPath /tmp/aere-dd -skipPackagePluginValidation build
open "/tmp/aere-dd/Build/Products/Debug/Aere Browser Dev.app"
```

`-skipPackagePluginValidation` lets a package's build plugin (SafariConverterLib's version stamp) run without Xcode's trust prompt; in Xcode, trust it once instead. You need **macOS 26 or later** and Xcode with the macOS 27.3 SDK. Debug builds are called **Aere Browser Dev** and keep their own data, so they never touch a Release install. `tools/install-dev.sh` puts an optimized Dev build in `~/Applications`.

## Contributing

Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`docs/development.md`](docs/development.md) (layout, build, tests, conventions, architecture). Tests run inside the app, behind your windows, through `tools/e2e.sh`.

For questions, feedback and discussion, join the [Aere Discord](https://discord.gg/uMwEbeAF6b) — the official community for all Aere products.

The documentation index is [`docs/README.md`](docs/README.md). Security issues: see [`SECURITY.md`](SECURITY.md).

The clips above are recorded by an opt-in test (`ReadmeMediaE2ETests`) against invented local pages, then turned into GIFs by `tools/make-readme-media.sh`.

## Licence

Aere Browser is free software under the [GNU General Public License v3.0](LICENSE). Third-party components and their licences are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). The name "Aere" and the logo are not covered by the GPL; see [`TRADEMARKS.md`](TRADEMARKS.md).
