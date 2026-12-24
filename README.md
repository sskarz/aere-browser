<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/banner-dark.svg">
    <img src="docs/media/banner-light.svg" alt="Aere Browser — a calm, hand-drawn browser for the Mac" width="100%">
  </picture>
</p>

<p align="center">
  <b>Spaces, vertical tabs, Split View and your own AI agents, on Apple's WebKit, drawn like a sketchbook.</b><br>
  <sub>macOS 26+ · Swift · WebKit · GPLv3 · <i>beta</i> · <a href="https://discord.gg/uMwEbeAF6b">Discord</a></sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-dark.png">
    <img src="docs/media/hero-light.png" alt="Aere Browser with a coral Space, a pinned folder and a page open" width="92%">
  </picture>
</p>

Aere is a native macOS browser with the workspace ideas people liked in Arc and Zen: Spaces, a vertical sidebar, a Command Bar, Split View and quick looks at a link over the page. It is written in Swift on Apple's own WebKit, and everything is drawn in Aere's **Scribble** style: ink outlines, hard checker shadows, dot-grid paper and one red accent used like a text cursor.

If you already use a coding agent such as Claude Code or Codex, it can work in the browser with you. If you don't, Aere is a calm browser without any AI: agents and on-device AI are both off until you turn them on.

> **Beta.** Aere is used every day by its author, but it is young. Expect rough edges, and please report them: **Help ▸ Report a Bug…** needs no account, or open an [issue](https://github.com/sskarz/aere-browser/issues). Passkeys don't work yet; they need Apple's approval, which has been asked for.

**[Download the newest beta](https://github.com/sskarz/aere-browser/releases)** · [Coming from Arc?](#coming-from-arc-or-another-browser) · [Website](https://aere.sanskar.dev/browser) · [Discord](https://discord.gg/uMwEbeAF6b)

---

## ✎ Your tabs, in order

- **Spaces.** One for work, one for home, each with its own pinned tabs, Today tabs, colour and, if you like, its own profile. Swipe with two fingers on the sidebar, press ⌃1, ⌃2, ⌃3, or ask the Command Bar.
- **Favorites, Pinned and Today.** Favorites stay on top in every Space of a profile. Pinned tabs and folders stay until you let them go. Tabs you leave alone in Today move to the archive after a while.
- **Paint a Space.** Up to three colours on a dot pad, with intensity and grain, and a light or dark sidebar.
- **Command Bar** (⌘T). Search, addresses, open tabs, pinned tabs, history, Spaces and commands in one place. Type a site's keyword and press Tab to search only that site.
- **Split View.** Two to four live pages in one card: side by side, stacked or in a grid. Drag a tab onto the page to add one.
- **Fold.** ⇧-click a link and it opens in a card over the page. Unfold it into a tab without reloading.
- **Paper Plane.** Links from other apps land in a small window you can keep or let go. **Flight Paths** send a site's links straight to the Space you choose.
- **A sidebar that gets out of the way.** ⌘S hides it, the edge of the window brings it back. It can sit on the left or the right.
- **Recent and closed tabs.** Hold ⌃ and press ⇥ for your last few tabs. ⇧⌘T brings back what you closed, where it was.
- **Tabs that nap.** Tabs you haven't used go to sleep and free their memory; a click opens them where you left off. Tabs with sound, calls or notifications stay awake.

## ✎ Make the web yours

- **Touch-ups.** Hide a part of a site for good with one click, or change a site with your own CSS and JavaScript.
- **Sketchbooks.** A canvas for a project: clip a live page onto it, draw around it, leave a note.
- **Notes, Capture and Library.** Notes live in the sidebar beside your tabs. Capture a part of a page or all of it. Downloads, notes, Sketchbooks, captures and archived tabs are in one Library.
- **Feed Folders.** A folder in the sidebar that fills itself from an RSS feed or your GitHub pull requests.
- **Reading.** Reader, translation, Listen to Page, highlights and a Reading List.
- **Extensions.** From the Chrome Web Store, Firefox Add-ons or a file, each profile with its own. They run on WebKit, so not every one works.
- **Web apps.** Put a site in the Dock in a window of its own.

## ✎ Private and quiet

- **Ads and trackers are blocked** from the start, with the well-known filter lists compiled for WebKit. Add your own lists, or switch blocking off for one site or one Space.
- **Cookie banners are turned down for you** on the common banner systems, tracking tails are cut off links, and pages open over HTTPS first.
- **Profiles keep your browsing apart:** each has its own cookies, history, extensions and passwords. Private windows (⇧⌘N) lock themselves when your Mac does.
- **Passwords** are kept in the Mac's Keychain.

## ✎ Agents, if you want them

Aere works with the agent you already have and its own sign-in: **Claude Code, Codex, Antigravity, OpenCode** or **GitHub Copilot**. Aere adds no model and no subscription of its own. Turn it on in Settings ▸ AI Agents.

- **An agent with its own tab.** It browses in marked tabs, away from your own sign-ins unless you allow them, and asks before it visits a new site. Pause it, stop it or take over at any time.
- **You decide what it sees.** An agent can see the names and addresses of the tabs in your current Space, never those of private windows. It asks before it reads one of your pages or your history. If you let agents use your signed-in sessions, you can also lend one a tab with **Let an Agent Use This Tab**.
- **Projects.** Give agents a folder. A coordinator splits the work into threads that run side by side, and the project keeps its own memory, instructions, tools and skills.
- **Your Machines.** Open a project that lives on another Mac of yours, over your own SSH. There is no Aere account and no Aere server.
- **Work goes on without a window.** If you turn it on in Settings, agents keep working when Aere is closed, with a mark in the menu bar while they do.

## ✎ On-device AI, off by default

Group Tabs sorts a pile of tabs into named folders. Summarise a page, ask it a question in the find bar, look behind a link before you open it, find a page in History by what it was about. All of it runs on your Mac with Apple's on-device models: your pages and questions aren't sent anywhere. **Cue**, an experimental voice helper with its own switch, does what you say while you hold ⌃⌥.

## ✎ Light on its feet

On the same Mac, with the browser closed, a link opened from another app was on screen after **0.53 s** in Aere, 0.77 s in Chrome, 0.96 s in Safari and 1.23 s in Zen (the middle of three tries). With 20 tabs open and each browser as it ships, Aere used **576 MB** and Chrome 941 MB (one run; Aere puts unused tabs to sleep by default). Power use was level with Chrome's. Opening a new tab is still slower than in Chrome, 0.15 s against 0.09 s. The numbers: [launch and tabs](docs/features/benchmark-2026-12-18-results/round3/summary.md), [memory](docs/features/benchmark-2026-12-18-results/round3/as-shipped.md), [power](docs/features/speed-and-power-2026-12-23/README.md).

---

## Coming from Arc or another browser

Aere offers to bring your things over when you first open it, and any time later: type "Import from Another Browser" in the Command Bar, or find it in Settings.

| From | What comes over |
|---|---|
| **Arc** | Your Spaces with their pinned tabs and folders, Favorites and history. It works **after you have deleted the Arc app** too, as long as its data folder is still on your Mac. (Favorites, and importing without the app, are new in beta 48.) |
| **Zen** | Workspaces with their pinned tabs, bookmarks and history. |
| **Chrome, Brave, Edge, Vivaldi, Opera, Firefox** | Bookmarks, history, and the open tabs, pinned tabs and tab groups. What a browser keeps encrypted stays behind, and Aere tells you so. |
| **Dia** | Bookmarks, history and open tabs. |
| **Safari** | Bookmarks and history, once you give Aere Full Disk Access. |

The importer never reads passwords or cookies. To bring your passwords, export them as a CSV file from Safari, Chrome, Edge, Brave, Firefox, 1Password or Bitwarden and choose **Tools ▸ Import Passwords…**.

New here? **Help ▸ Five Quick Moves** shows the basics in a practice window, and **Help ▸ Learn Aere** has everything else.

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

## Licence

Aere Browser is free software under the [GNU General Public License v3.0](LICENSE). Third-party components and their licences are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). The name "Aere" and the logo are not covered by the GPL; see [`TRADEMARKS.md`](TRADEMARKS.md).
