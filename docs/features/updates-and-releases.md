# Updates and releases

Version numbers, Sparkle 2 auto-update, and the owner's steps to publish a release. Lessons: `docs/bugs-and-lessons.md` #450–#452.

## Version numbers

- `VERSION` (repo root, one line `x.y.z`, starts at `1.0.0`) is the marketing version: the Release build's `CFBundleShortVersionString`.
- The build number (`CFBundleVersion`) is `git rev-list --count HEAD` (plus 576 when the history starts at the squashed public root commit, so public builds continue past build 575): a plain integer that only goes up as long as releases are cut from `main`'s history (never from a branch that is shorter than the last release, and never after rewriting history).
- `tools/make-aere-browser-dmg.sh` reads both and passes them as `MARKETING_VERSION=` / `CURRENT_PROJECT_VERSION=`; it then checks that the built app's Info.plist says the same. Dev / Debug builds keep the project defaults (`1.0` / `1`).
- The script refuses to build when tracked files have uncommitted changes (`git diff --quiet HEAD`), so a build number always maps to one commit. `--allow-dirty` overrides it for local experiments (it warns; never publish such a build).
- Output: `dist/Aere-Browser-<version>-<build>.dmg` (gitignored).
- `tools/bump-version.sh <major|minor|patch|x.y.z>` edits `VERSION` only; it commits nothing.
- Settings ▸ General shows `Version 1.0.0 (412)` (`aere.settings.versionLabel`, both flavors; Dev shows the project defaults).

## Sparkle 2

- Package `https://github.com/sparkle-project/Sparkle`, `up-to-next-major-version` from **2.10.1** (resolved to 2.10.1), linked to the `Aere Browser` app target only (`package-product-members`). Xcode embeds `Sparkle.framework` into `Contents/Frameworks/` and signs it with the app's identity (`-o runtime`, Hardened Runtime) during the build; the XPC services are not used because the app is not sandboxed (`SUEnableInstallerLauncherService` etc. stay unset), and no signing script is needed. `tools/make-aere-browser-dmg.sh` still runs `codesign --verify --deep --strict` on the app, which covers the framework and its nested helpers (Autoupdate, Updater.app).
- `Features/Updates/AereUpdater.swift` owns one `SPUUpdater` with Aere's own user driver (the update card below; until 2026-12-10 an `SPUStandardUpdaterController` with Sparkle's standard windows), created only when **all** hold:
  1. Release flavor (`AereBuildIdentity.current`): a Dev build must never offer or install a Release app over itself;
  2. not the XCTest host / `--ui-testing`;
  3. Info.plist has an `https` `SUFeedURL` and a non-empty `SUPublicEDKey`.
  Otherwise there is no Sparkle object at all (no network, timers, alerts) and `AereUpdater.status` is `.disabledDevBuild`, `.disabledUnderTests` or `.notConfigured`, with a one-line `reason`. The decision is the pure `AereUpdater.status(identity:isTesting:info:)`.
- Info.plist: `SUFeedURL` = `https://raw.githubusercontent.com/sskarz/aere-browser/main/appcast.xml` (the file `appcast.xml` at the root of the public repository's `main`; not `releases/latest/download/…`, because GitHub's "latest release" never includes pre-releases, so that address found nothing while every release is a beta, #1409), `SUPublicEDKey` = the owner's key (created 2026-12-10, beta 5 is the first build with it: betas 1–4 have an empty key and never check, so their users install beta 5 by hand once), `SUEnableAutomaticChecks` true, `SUScheduledCheckInterval` 86400, `SUAutomaticallyUpdate` true (updates download in the background and install when Aere quits; after a week without quitting Sparkle offers to install).
- UI: "Check for Updates…" after About in the app menu (since #1411 the update card shows the check and its result) (disabled with the reason as its tooltip while inert; Sparkle's `canCheckForUpdates` otherwise), an `AppCommand.checkForUpdates` in the Command Bar (also in incognito windows; not in the Tools menu); Settings ▸ General "Check for updates automatically" (`aere.settings.autoUpdateToggle`, bound to `automaticallyChecksForUpdates`; disabled and off with `aere.settings.autoUpdateNote` saying why while inert); below it "Download and install updates automatically" (`aere.settings.autoInstallToggle`, bound to `automaticallyDownloadsUpdates`, enabled only while active and checking automatically).
- Tests: `UpdatesSmokeE2ETests` (5): inert in the Dev host with no Sparkle calls, the decision table (Release active only with feed + key), Info.plist feed / schedule / key-matches-decision, menu item disabled + Command Bar finds it, Settings switch disabled with the reason and the version label. The active path (a real update) is not tested; it needs the key and a published release.

## The update card (2026-12-10, #1411)

Sparkle's standard windows are gone. `AereUpdater` now creates `SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: AereUpdateDriver, delegate: AereUpdateDriver)` (same status gating as before) and `AereUpdateDriver` (in `AereUpdater.swift`) turns each `SPUUserDriver` call into one phase of `AereUpdateCenter.shared` (`Features/Updates/AereUpdateCenter.swift`). Every browser window's sidebar shows that phase as `UpdateCardView` (`aere.updateCard`, value = the phase id), placed above the footer and below the mini-player; the list shrinks above it (`SidebarView.layout`). Wiring per window: `Features/Updates/UpdateCard+Window.swift`.

| Phase | Card | Buttons | Sparkle answer |
|---|---|---|---|
| `available` (update found, not downloaded) | "A fresh Aere is here", "Beta N · first line of the notes" | Update / Later | Update → `.install` (download starts), Later → `.dismiss` |
| `downloading(fraction)` | "Fetching fresh ink…", inked progress line + "N %" | × | × → the download cancellation |
| `preparing(fraction)` | "Almost there…" (line keeps filling) | — | — |
| `ready` | "Ready when you are", "Restart to finish Beta N. Your tabs come back." | Restart / Later | see below |
| `installing` | "Updating Aere…" with the working mark | — | — |
| `checking` (Check for Updates…) | "Looking for updates…" with the working mark | × | × → cancellation |
| `upToDate` | "You're up to date" + this version, a tick; hides after 4 s | × | acknowledgement |
| `failed(message)` | "Couldn't update" + one line (network errors: "Aere couldn't reach the update server…") | × | acknowledgement |

Restart answers whichever question is pending: the delegate's `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` (returns true: the usual path, a scheduled check with automatic install on downloaded in the background) runs the immediate block; `showReady(toInstallAndRelaunch:)` gets `.install`; a `showUpdateFound` whose stage is already downloaded gets `.install` and the following relaunch question is answered `.install` without asking again. Later leaves a downloaded update to install at quit. A failure of a check nobody asked for is acknowledged silently; an information-only item is dismissed. `Offer.name` turns the appcast title "Aere Browser 1.0.0 (v1.0.0-beta.6)" into "Beta 6" (else the short version); `Offer.firstLine` takes the notes' first non-empty line without Markdown / HTML / a leading "Beta 6:" label, ≤ 110 characters.

A check you asked for brings a collapsed sidebar out in the front window (`FloatingSidebarController.holdForOverlay`) and lets it go when the card hides; a scheduled offer waits in the sidebar.

**The celebration** (when an offer arrives and each time the pointer enters an available / ready card): 1.5 s one-shot at ≤ 30 fps (display link only while it plays or while the working mark runs; nothing ticks at rest). The window mark hops twice (7 pt, then 3 pt) with a tilt and a squash on landing while its traffic-light loops ripple and the red cursor types across, three ink ticks burst from the mark and then from the primary button, seven ink sparkles twinkle round the card's edge, the outline boils for 0.6 s, the red title underline is scribbled again, and the button wiggles. Not restarted while playing; none under Reduce Motion. Curves are pure (`UpdateCardView.pose(at:)`, `buttonJiggle(at:)`, `sparkle(_:at:in:)`); `timeOverride` pins a frame.

Dev builds have a Command Bar command "Preview Update Card" (`AppCommand.previewUpdateCard`, offered only when `AereBuildIdentity.current.isDev`): a pretend Beta 7 that downloads, prepares and offers Restart; presses are recorded in `AereUpdateCenter.actions`, nothing reaches Sparkle (`present(_:offer:userInitiated:)` does the same for tests).

Reach: the card ships in the first release that contains it; a beta 6 user still sees Sparkle's standard window for that one update.

Tests: `AppIdentityE2ETests.testUpdateCardShowsEveryPhaseAndAnswersSparkle` (5 scenarios: offer text, available → download → ready → Later in the sidebar + preview command, every Sparkle answer through the real reply path with fake closures, results + collapsed sidebar, celebration curves / no restart / Reduce Motion + 2 × 57 frames `update-card-hover-<light|dark>-NNN.png`). Not tested: a real Sparkle round trip with the new driver (next release), a real pointer hover.

## Publishing a release (owner)

Nothing here is scripted; nothing uploads by itself.

One time (**done 2026-12-10**: key in the owner's login Keychain, account `ed25519`; backup `~/aere-sparkle-private-key`, mode 600 — move it somewhere safe and offline, e.g. a password manager, and keep a copy there; `tools/update-appcast.sh` uses that file when it exists, else the Keychain):
1. Create the signing key: `generate_keys` (in `~/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin/`, or `/tmp/aere-release-dd/SourcePackages/artifacts/sparkle/Sparkle/bin/` after a Release build). It stores the private key in your login Keychain and prints the public key.
2. Back it up: `generate_keys -x ~/aere-sparkle-private-key` and keep that file somewhere safe and offline (losing it means old installs can never update).
3. Put the printed public key into `SUPublicEDKey` in `Aere Browser/Info.plist` and commit. From then on Release builds (not Dev, not tests) check for updates.
4. For other people's Macs (#1412): a *Developer ID Application* certificate (Xcode ▸ Settings ▸ Accounts ▸ Manage Certificates ▸ + ▸ Developer ID Application; only the Account Holder can make one) and notary credentials stored once under the profile name `aere-notary`: `xcrun notarytool store-credentials aere-notary --apple-id <Apple ID> --team-id <team id>` (asks for an app-specific password from account.apple.com). From then on `tools/make-aere-browser-dmg.sh` picks the Developer ID identity by itself, re-signs every piece of code inside the app with it (hardened runtime, secure timestamp), notarizes the dmg, staples the ticket and checks it with `spctl`. Other profile: `AERE_NOTARY_PROFILE=<name>`. Without a Developer ID identity it signs with Apple Development, skips notarization and warns: Gatekeeper on another Mac then says "Apple could not verify … is free of malware" (betas 1–7).

Each release:
1. `tools/bump-version.sh patch` (or minor / major), commit on `main`.
2. `tools/make-aere-browser-dmg.sh` → `dist/Aere-Browser-<version>-<build>.dmg`, notarized and stapled when a Developer ID identity exists (see above).
3. Make the appcast: `tools/update-appcast.sh dist/Aere-Browser-<v>-<b>.dmg <tag> [notes.md]` (what beta releases use, below). By hand instead: `generate_appcast dist/` (signs each archive with your Keychain key and writes `dist/appcast.xml`; keep older dmgs in `dist/` if you want deltas). For a single file: `sign_update dist/Aere-Browser-<v>-<b>.dmg` and paste the `sparkle:edSignature` and `length` into an `<item>`.
4. Create the GitHub release with both files, so `releases/latest/download/appcast.xml` resolves:
   `gh release create v<version> dist/Aere-Browser-<version>-<build>.dmg dist/appcast.xml --title "Aere Browser <version>" --notes "…"`
   Mark it as the latest release (it is by default); the appcast's enclosure URL must point at the dmg's release download URL (`generate_appcast --download-url-prefix https://github.com/sskarz/aere-browser/releases/download/v<version>/` does that).
5. Install the previous build, open it and choose Check for Updates… to see the round trip once.

## Beta releases today (owner's rule, 2026-12-10)

Every Release build is pushed and published. Betas 1–7 were GitHub pre-releases; from beta 8 (owner, 2026-12-10) each new build is published as the **Latest** release (`gh release create … --latest`, not `--prerelease`) so it shows on the repository's front page. The update feed doesn't depend on that (#1409). Builds come from the local `public` branch (squashed history, pushed to remote `aere` = `sskarz/aere-browser`), never from `main`:

1. Commit everything on `main`.
2. Put `main`'s tree on `public` as one commit: `git commit-tree <main>^{tree} -p public -m "Aere Browser <version> beta <n>: …"`, then `git branch -f public <new>`; `git diff --quiet public main` must succeed (the trees are identical; nothing is kept out of the public tree, check new changes for secrets or personal paths first).
3. Build in a worktree of `public`: `git worktree add ../browser-public public`, `tools/make-aere-browser-dmg.sh` there (build number = commit count + 576), move the `.dmg` into `main`'s `dist/` and delete the older one, remove the worktree.
4. `git push aere public:main`, then `gh release create v<version>-beta.<n> dist/Aere-Browser-<version>-<build>.dmg -R sskarz/aere-browser --target main --latest --title "Aere Browser <version> beta <n> (build <build>)" --notes-file …` (notes: what's new, Open Anyway steps, known limits, SHA-256).
5. Feed (only after the release exists, so the download is there before any copy sees the item): `tools/update-appcast.sh dist/Aere-Browser-<version>-<build>.dmg v<version>-beta.<n> <short notes.md>` signs the dmg (EdDSA, verified), checks the app inside has that build number and a `SUPublicEDKey`, and puts a new item first in `appcast.xml` (newest 10 kept; download address = the release asset under that tag; notes embedded as Markdown, shown in Sparkle's window). Commit it on `main` with the "Docs: beta <n> published" commit, give `public` the same tree again (`commit-tree` as in step 2) and `git push aere public:main`.

Installed copies then update themselves: Sparkle checks the feed at launch and once a day, downloads the newer build in the background, verifies its EdDSA signature against `SUPublicEDKey` and installs it when Aere quits. The build number (`sparkle:version` = `CFBundleVersion`) decides what is newer.

Published: beta 1 (build 579, 2026-12-09), beta 2 (build 581, 2026-12-10: both gap rounds and the Settings window fix), beta 3 (build 583, 2026-12-10: Settings ▸ AI in grouped tiles), beta 4 (build 585, 2026-12-10: Space icons in colour), beta 5 (build 587, 2026-12-10: the first build that updates itself; first item in `appcast.xml`), beta 6 (build 589, 2026-12-10: onboarding brought up to date, #1410; the first build delivered to beta 5 by Sparkle), beta 7 (build 591, 2026-12-10: the update card, #1411; delivered to betas 5–6 by Sparkle's standard window, the first build whose own updates show the card), beta 8 (build 593, 2026-12-10: the first build signed with Developer ID and notarized, #1412; built from beta 7's tree plus the signing change only, so `public` and `main` differ from here until the next release, owner's choice); betas 9–14 (builds 595–610, 2026-12-10/11: cherry-picked fixes on `public` while M18 stayed private), beta 15 (build 612, 2026-12-11: M18 agentic browsing, the agent monitor and the review fixes go public; `public` has `main`'s tree again), beta 16 (build 616, 2026-12-11: local HTML files open from Finder, #1710), beta 17 (build 618, 2026-12-11: the Agent pane (M18 Phase 5), back / forward swipe snapshot fix #1760, t.co links no longer blocked #1761–#1762, fluid miniplayer pinch #1607–#1608), beta 18 (build 651, 2026-12-11: the sidebar Agent button, the download slip and progress tag, the Settings redesign, split-view staples (PR 11), video fullscreen, the Agents-on launch crash, the Meet camera, the miniplayer pinch with another app in front and the new reload icon; the first release built, signed and notarized on the Mac mini, straight from GitHub `main`), beta 19 (build 655, 2026-12-11: one-press Claude Code adapter setup for the Agent pane (PR 13), with a Set up button in Settings ▸ AI Agents until it's done), beta 20 (build 663, 2026-12-11: agents set themselves up with Aere's own checksum-verified Node.js (PR 15), right-click Download Image / Linked File / Video save the file again (PR 16)), beta 21 (build 698, 2026-12-12: Antigravity replaces Gemini CLI and agents run with the full Terminal environment (PR 18), the Agent pane redesign (PR 19) and their review fixes, merged as PR 20), beta 22 (build 712, 2026-12-12: the "Set up your agents" onboarding step, agents connect automatically, the simpler permission card, Ask on selected text, Aere names for features and the beta 21 demo fixes, PR 22).

## Not verified

A real update round trip: beta 5 is the first build that checks; the first real update is beta 5 → beta 6. A notarized build on another Mac. The Developer ID switch keeps the Team ID (UK7W47N4TX), which is what Sparkle compares, and that works: the owner's beta 7 (Apple Development) updated itself to beta 8 (Developer ID, notarized) through Check for Updates on 2026-12-10.
