# Aere on Windows: is a Chromium fork feasible?

Research only, 16 December 2026. No decision has been made.

## Short answer

Yes, a Chromium-based Aere for Windows is feasible, and yes, it is a total rewrite of the app: none of today's 189,000 lines of Swift run inside Chromium. What carries over is the design, the product decisions, the agent protocols and about 7,300 lines of page scripts, not the code.

The build itself is not the hard part. Keeping it safe is: Chrome now ships a new major version every two weeks, and a fork has to follow every one within days. That cost is the reason The Browser Company gave for shutting Arc down on 22 December 2026.

The fork is only sensible for one person if it sits on top of an existing, well-maintained Chromium patch set (Helium, GPLv3 like Aere) rather than raw Chromium, and if Aere's own changes stay a thin layer. Start with a two-week trial that measures one real upstream update before committing.

## What carries over from the Mac app

Almost no code carries over, because Chromium's browser layer is C++ and Aere is Swift on AppKit and WebKit. From a read of the repo (main, 16 December 2026): the app is about 189,000 lines of Swift in 516 files; 295 files import AppKit, 88 import SwiftUI and 78 import WebKit. The 199 files that import none of those (about 54,000 lines) are still Swift written against Apple's Foundation, so they would be translated, not reused.

| Part of Aere | Size today | In a Chromium fork |
| --- | --- | --- |
| Features (48 folders: Command Bar, Library, Passwords, Notes, Sidebar, Workspace and more) | \~93,000 lines | Rebuilt in C++ or Chromium's web-based UI. The behaviour specs and tests are a ready-made checklist. |
| Agents (pane, projects, artifacts, MCP bridge, driver) | \~61,000 lines of Swift | Rebuilt. The ACP and MCP protocols, tool schemas and skill text carry over as designs. |
| Agent driver and page scripts (snapshot, targeting, actions, comments) | \~7,300 lines of JavaScript inside Swift | Largely reusable: they run in the page, and Chromium runs the same JavaScript. |
| Browser shell (windows, sidebar, splits, swipe) | \~11,000 lines | Rebuilt on Chromium's own window and tab code. |
| Engine layer (the `TabEngine` seam over WKWebView) | \~9,000 lines | Replaced by Chromium itself. The seam helps only a Mac app that switches engine, not a fork. |
| Scribble design system | \~4,600 lines | Redrawn. Colours, spacing and motion rules carry over as tokens. |
| AereAgentKit (ACP client, credentials, processes) | \~5,200 lines, no AppKit | Could run as a separate helper program using Swift on Windows, the way Arc used Swift there. |

Two things get easier on Chromium: Chrome Web Store extensions work natively (Aere today bridges them through Apple's newer `WKWebExtension`), and most of the roughly 30 private WebKit calls Aere relies on (listed in `tools/private-api.txt`, such as page mute, close, before-unload, autoplay policy and the inspector) have public or DevTools Protocol equivalents.

## How Arc got to Windows

Arc did not port its Mac app, and it did not reskin Chrome either. It kept its own native UI on each platform, written in Swift, on top of a Chromium engine the team built and maintained itself.

- **Engine:** Arc and its successor Dia embed their own Chromium build. An analysis of Dia found a private `ArcCore.framework` reporting Chromium 143, "a Chromium branch maintained by the Arc team", with AppKit drawing everything around the page ([Dia deep dive](https://everettjf.github.io/2026/01/02/dia-analyze)).
- **Language:** they brought Swift to Windows rather than rewriting in C# or C++. A Swift core team member on their staff led that work ([Swift Everywhere](https://swift.org/blog/swift-everywhere-windows-interop/)).
- **UI:** WinUI 3 from the Windows App SDK. They wrote and open-sourced Swift/WinRT, a generator that lets Swift call Windows APIs ([Swift, meet WinRT](https://speakinginswift.substack.com/p/swift-meet-winrt), October 2023).
- **Design:** Windows got its own layout, such as a "top bar" in place of the Mac menu bar ([Thurrott Q&A](https://www.thurrott.com/?p=301845)).
- **Timeline:** a Windows beta in December 2023, then 1.0 for Windows 11 on 30 April 2024, with Windows 10 later ([TechCrunch](https://techcrunch.com/2024/04/30/the-browser-company-releases-arc-for-windows/), [Wikipedia](<https://en.wikipedia.org/wiki/Arc_(web_browser)>)).

What happened next matters more. Arc went into maintenance in May 2025, Atlassian bought the company for $610 million in September 2025, and on 22 October 2026 it announced Arc stops working on 22 December 2026 on Mac and Windows. Its stated reason was that keeping a browser secure "takes constant, dedicated work that is only increasing in the age of AI" ([TechCrunch](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/)). Dia's code is now arranged for cross-platform sharing to ease a Windows port, but no Dia for Windows had shipped in the sources found ([mjtsai roundup](https://mjtsai.com/blog/?p=47898)).

The lessons for Aere: a funded team chose "own native UI on a Chromium core" over "modified Chrome UI"; it still needed its own Swift-on-Windows toolchain work to share code; and the security treadmill outlasted the product.

## How Chromium forks are built and kept safe

Every fork is a pinned Chromium version plus a stack of changes that is reapplied to each new upstream release; the smaller and more isolated that stack, the cheaper each update. Since Chrome 153 (September 2026) Google ships a major release every two weeks instead of four, and Edge and Brave moved with it ([TechCrunch](https://techcrunch.com/2026/09/08/chrome-is-now-shipping-updates-every-2-weeks-as-ai-changes-the-security-landscape/)). A fork that falls behind leaves known, public holes open.

| Browser | How its changes are kept | Team | Keeping up |
| --- | --- | --- | --- |
| [Brave](https://github.com/brave/brave-browser) | Own repo beside Chromium: a folder of patch files plus files that override Chromium's at build time ([how Brave patches](https://instagit.com/brave/brave-browser/brave-chromium-patch-management/)) | Large company (approximate: hundreds of staff) | Same day or close to Chrome |
| Arc / Dia | Private Chromium branch packaged as a framework; own native UI in Swift | Funded startup, then Atlassian | Kept up, then cited the cost when sunsetting Arc |
| Vivaldi | Chromium with its own UI written in web technology on top | Mid-sized company (approximate: tens of developers) | Usually within days |
| [Helium](https://github.com/imputnet/helium) | About 488 patches in an ordered series: upstream fixes, pieces borrowed from Brave and Bromite, then Helium's own core, settings and UI patches, with separate Mac, Linux and Windows folders ([patch layout](https://www.greptile.com/grepository/imputnet/helium/docs/patch-assembly)) | Small team | On Chromium 159.0.8154.58 today, with a Windows build |
| Cromite, Thorium | Patch sets kept by one or two people | Solo or near-solo | Gaps of a month and a half without updates have been reported ([Privacy Guides thread](https://discuss.privacyguides.net/t/cromite-add-a-note-about-update-lag/37604/10)) |

The pattern is clear: one person maintaining a full patch set falls behind on security; small teams stay current by borrowing other projects' patches and keeping their own few and separate.

## How Aere's features map onto Chromium

Chromium already has more of Aere's basics than it did a year ago, so several features start from existing code; the distinctive parts (Spaces, the Scribble look, the agent layer) are new work either way.

| Aere feature | Chromium starting point | Work |
| --- | --- | --- |
| Vertical sidebar | Chrome's native vertical tabs, stable since April 2026 ([Google](https://blog.google/products-and-platforms/products/chrome/new-chrome-productivity-features/)) | Medium: restyle and extend, keep the patch small |
| Split View | Chrome's own split view | Small to medium: grid layouts are extra |
| Spaces (own pins, colour, optional profile) | Tab groups and profiles exist; nothing like Spaces | Large: the core of the product, touches tabs, sessions and the sidebar |
| Command Bar | The omnibox and its suggestion providers | Medium: a new popup over existing ranking |
| Fold (link over the page) | Nothing built in | Medium |
| Ad and tracker blocking | No built-in blocker; Brave's open-source `adblock-rust` engine or a bundled uBlock Origin | Medium; forks can keep older-style extensions Chrome dropped |
| Extensions | Full Chrome Web Store support out of the box | Better than today |
| Agent pane, projects, artifacts | A side panel drawn in web technology (WebUI) | Large: rebuild the UI; reuse the protocols and page scripts |
| ACP and MCP harnesses | Run the harnesses from a helper process, the same as on Mac | Medium: Windows paths, shells and installers differ |
| Agent driving the page | Chrome DevTools Protocol, a richer and documented control channel than WebKit offers | Easier than on Mac |
| Scribble look | Views theming plus WebUI CSS | Medium; hand-drawn outlines everywhere means many small patches |
| Passwords | Chromium's password manager, locked with Windows Hello | Small, minus Google sync |
| Page translation | Chrome's translate needs Google's service, which forks can't use | Open question: find another translator or drop it |
| Mac-only features (Handoff, Sign-in Slip, Apple Translation) | None | Dropped or replaced with Windows ones (jump lists, default-browser setup) |

The more of this lives in Chromium's web-based UI rather than in C++ patches, the cheaper each upstream update stays, and the better agents are at writing it.

## Machines, signing, updates and video

The fork needs a dedicated Windows build machine; the Mac mini can't build it, and Google's remote build service is closed to outsiders for Windows builds.

- **Build machine.** Chromium's own guide asks for Windows 10 or newer, Visual Studio 2026, the Windows 11 SDK, 100 GB or more of free disk, and says 20+ cores and 64 GB of RAM "isn't excessive". The first download alone can take over an hour, and outside contributors get `sccache` caching, not Google's build farm ([Chromium Windows build guide](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/windows_build_instructions.md)). Approximate figures, not measured: a full release build takes a few hours on 8 cores and about an hour on 32; a small change rebuilds in minutes. A 32-core, 64 GB desktop costs roughly $2,500 to $4,000, or a cloud machine roughly $1 to $3 an hour when running.
- **Code signing.** Without a signature Windows SmartScreen warns every new user. Microsoft's Artifact Signing (formerly Trusted Signing) starts at $9.99 a month, but eligibility for individuals and young companies has been patchy, with users reporting US and Canada limits ([Microsoft announcement](https://techcommunity.microsoft.com/t5/security-compliance-and-identity/trusted-signing-is-now-open-for-individual-developers-to-sign-up/ba-p/4273554)). A traditional certificate from a reseller is the fallback.
- **Updates.** Windows has no Sparkle. Options are Chromium's own updater, which Helium already patches for Windows, or a small installer-and-feed setup like the Mac appcast. Each release ships on Chrome's two-week rhythm plus emergency security fixes.
- **Netflix and other protected video.** These need Google's Widevine module, which requires a licence from Google and a signature from its verification service. Small browsers have reported waiting months or getting no answer, though that report dates from 2020 ([Samuel Maddock](https://blog.samuelmaddock.com/posts/the-end-of-indie-web-browsers/)). Without it, Netflix, Disney+ and Spotify's web player don't play, which most Windows users will notice in week one. Apply early; it is out of your control.
- **Testing.** The E2E suite and play-tests are Mac-specific, so the fork needs its own Windows test machine and harness.

## Effort and running cost

Estimate: about 9 to 12 months to a Windows beta that feels like Aere, then a permanent 25 to 40 percent of one person's time just to stay current. These are judgement estimates for one developer directing agents, built on a Helium-style base; from raw Chromium, add months and double the upkeep.

1. **Trial, 2 weeks.** Build Helium for Windows on a rented machine, rename it Aere, then carry it through one real Chrome update and time it.
2. **Foundation, 1 to 2 months.** Branding, installer, signing, updater, crash reports, the content blocker, and the Widevine application sent off.
3. **Core Aere, 4 to 6 months.** Sidebar and Spaces, Command Bar, Split View grids, Fold, the Scribble look, Library and settings.
4. **Agents, 2 to 4 months.** Harness helper for Windows, the agent pane and projects in WebUI, artifacts, the MCP bridge, the page driver over DevTools Protocol.

Running costs, approximate:

| Item | Cost |
| --- | --- |
| Build machine | $2,500 to $4,000 once, or about $100 to $300 a month in the cloud |
| Code signing | From $9.99 a month (Artifact Signing), or a few hundred dollars a year for a certificate |
| Upstream updates | 1 to 3 days every two weeks, plus security point releases within days |
| Mac app | Grows slower: every feature is now built twice |

Agents help most with the web-based UI and test writing. They help least with merge conflicts in Chromium's C++, where every attempt waits on a long build, so upkeep is where the human time goes.

## The fork next to other routes

All three routes are a new Windows app; they differ in who keeps the engine safe and how much of the browser you control.

| Route | Who patches the engine | Control over the browser | Extensions | Upkeep for one person |
| --- | --- | --- | --- | --- |
| Chromium fork (Helium-based) | You, every two weeks | Total: tabs, profiles, network, UI | Full Chrome Web Store | High |
| Native app on WebView2 (Edge's engine) | Microsoft, through Windows Update | App-level, like WKWebView on Mac today | Limited | Low |
| App on CEF (Chromium as a library) | You update CEF, which follows Chrome stable | Middle | Very limited | Medium |

The WebView2 route is the closest twin of today's Mac design (system engine, own UI) and the cheapest to keep safe. The fork buys full extension support and deep control, and pays for it in upkeep.

## Recommendation

If Chromium is the direction, build a Windows-only Aere on top of Helium's patch set, keep the Mac app on WKWebView, and decide after a two-week trial.

- **Base it on Helium, not raw Chromium.** Helium is GPLv3 like Aere, already builds for Windows, and its team absorbs most of each upstream update. Aere's patches go on top as their own small, separate series.
- **Put Aere's UI in WebUI where possible.** The sidebar, Command Bar, agent pane and settings drawn in web technology touch far fewer Chromium files, survive updates better, and suit agents.
- **Keep the Mac app as the Mac app.** A fork could later run on Mac too, but it would give up WebKit's memory and battery edge, which is Aere's pitch, and throw away 189,000 tuned lines.
- **Share what can be shared.** Move the agent core (ACP client, harness launch, MCP tools) into one helper program both apps use, so agent features are built once.
- **Run the trial first.** Rent a 32-core Windows machine for two weeks: build Helium, rebrand it, ship it to yourself, then carry it through one Chrome update and time every step. Apply for Widevine on day one. If the update takes more than three days, choose WebView2 instead.

The trial costs roughly $200 to $400 in cloud time and changes nothing in the Mac app.

## Sources

Code figures come from a read of the aere-browser repository on 16 December 2026. Costs and timings marked approximate are estimates, not measurements.

- [Chrome moves to two-week releases (TechCrunch, Sept 2026)](https://techcrunch.com/2026/09/08/chrome-is-now-shipping-updates-every-2-weeks-as-ai-changes-the-security-landscape/)
- [Arc sunsets 22 December 2026 (TechCrunch, Oct 2026)](https://techcrunch.com/2026/10/22/arc-browser-sunsets-december-22-as-the-browser-company-doubles-down-on-dia/)
- [Arc for Windows release (TechCrunch, Apr 2024)](https://techcrunch.com/2024/04/30/the-browser-company-releases-arc-for-windows/)
- [The Browser Company answers questions on Arc for Windows (Thurrott)](https://www.thurrott.com/?p=301845)
- [Swift, meet WinRT (The Browser Company, Oct 2023)](https://speakinginswift.substack.com/p/swift-meet-winrt)
- [Swift Everywhere: interoperability on Windows (swift.org)](https://swift.org/blog/swift-everywhere-windows-interop/)
- [Dia technical deep dive (Jan 2026)](https://everettjf.github.io/2026/01/02/dia-analyze)
- [Arc and Dia roundup (Michael Tsai)](https://mjtsai.com/blog/?p=47898)
- [Arc on Wikipedia](<https://en.wikipedia.org/wiki/Arc_(web_browser)>)
- [Checking out and building Chromium for Windows](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/windows_build_instructions.md)
- [Helium patch assembly](https://www.greptile.com/grepository/imputnet/helium/docs/patch-assembly)
- [How Brave manages Chromium patches](https://instagit.com/brave/brave-browser/brave-chromium-patch-management/)
- [Cromite update lag (Privacy Guides)](https://discuss.privacyguides.net/t/cromite-add-a-note-about-update-lag/37604/10)
- [Chrome vertical tabs (Google)](https://blog.google/products-and-platforms/products/chrome/new-chrome-productivity-features/)
- [Trusted Signing for individual developers (Microsoft)](https://techcommunity.microsoft.com/t5/security-compliance-and-identity/trusted-signing-is-now-open-for-individual-developers-to-sign-up/ba-p/4273554)
- [The end of indie web browsers, on Widevine (2020)](https://blog.samuelmaddock.com/posts/the-end-of-indie-web-browsers/)
