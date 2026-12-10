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
- `Features/Updates/AereUpdater.swift` owns one `SPUStandardUpdaterController` (standard Sparkle windows), created only when **all** hold:
  1. Release flavor (`AereBuildIdentity.current`): a Dev build must never offer or install a Release app over itself;
  2. not the XCTest host / `--ui-testing`;
  3. Info.plist has an `https` `SUFeedURL` and a non-empty `SUPublicEDKey`.
  Otherwise there is no Sparkle object at all (no network, timers, alerts) and `AereUpdater.status` is `.disabledDevBuild`, `.disabledUnderTests` or `.notConfigured`, with a one-line `reason`. The decision is the pure `AereUpdater.status(identity:isTesting:info:)`.
- Info.plist: `SUFeedURL` = `https://raw.githubusercontent.com/sskarz/aere-browser/main/appcast.xml` (the file `appcast.xml` at the root of the public repository's `main`; not `releases/latest/download/…`, because GitHub's "latest release" never includes pre-releases, so that address found nothing while every release is a beta, #1409), `SUPublicEDKey` = the owner's key (created 2026-12-10, beta 5 is the first build with it: betas 1–4 have an empty key and never check, so their users install beta 5 by hand once), `SUEnableAutomaticChecks` true, `SUScheduledCheckInterval` 86400, `SUAutomaticallyUpdate` true (updates download in the background and install when Aere quits; after a week without quitting Sparkle offers to install).
- UI: "Check for Updates…" after About in the app menu (Sparkle's own window: release notes from the appcast item, Install Update) (disabled with the reason as its tooltip while inert; Sparkle's `canCheckForUpdates` otherwise), an `AppCommand.checkForUpdates` in the Command Bar (also in incognito windows; not in the Tools menu); Settings ▸ General "Check for updates automatically" (`aere.settings.autoUpdateToggle`, bound to `automaticallyChecksForUpdates`; disabled and off with `aere.settings.autoUpdateNote` saying why while inert); below it "Download and install updates automatically" (`aere.settings.autoInstallToggle`, bound to `automaticallyDownloadsUpdates`, enabled only while active and checking automatically). Sparkle's update window also has its own "Automatically download and install updates in the future" box; both write the same Sparkle default.
- Tests: `UpdatesSmokeE2ETests` (5): inert in the Dev host with no Sparkle calls, the decision table (Release active only with feed + key), Info.plist feed / schedule / key-matches-decision, menu item disabled + Command Bar finds it, Settings switch disabled with the reason and the version label. The active path (a real update) is not tested; it needs the key and a published release.

## Publishing a release (owner)

Nothing here is scripted; nothing uploads by itself.

One time (**done 2026-12-10**: key in the owner's login Keychain, account `ed25519`; backup `~/aere-sparkle-private-key`, mode 600 — move it somewhere safe and offline, e.g. a password manager, and keep a copy there; `tools/update-appcast.sh` uses that file when it exists, else the Keychain):
1. Create the signing key: `generate_keys` (in `~/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin/`, or `/tmp/aere-release-dd/SourcePackages/artifacts/sparkle/Sparkle/bin/` after a Release build). It stores the private key in your login Keychain and prints the public key.
2. Back it up: `generate_keys -x ~/aere-sparkle-private-key` and keep that file somewhere safe and offline (losing it means old installs can never update).
3. Put the printed public key into `SUPublicEDKey` in `Aere Browser/Info.plist` and commit. From then on Release builds (not Dev, not tests) check for updates.
4. For other people's Macs: join the Apple Developer Program, make a *Developer ID Application* certificate and build with `AERE_SIGN_IDENTITY="Developer ID Application: …" tools/make-aere-browser-dmg.sh`, then `xcrun notarytool submit dist/Aere-Browser-<v>-<b>.dmg --keychain-profile <profile> --wait` and `xcrun stapler staple dist/Aere-Browser-<v>-<b>.dmg`. Without this, Gatekeeper rejects the app elsewhere (an Apple Development signature only runs on this Mac).

Each release:
1. `tools/bump-version.sh patch` (or minor / major), commit on `main`.
2. `tools/make-aere-browser-dmg.sh` → `dist/Aere-Browser-<version>-<build>.dmg` (notarize and staple it, see above).
3. Make the appcast: `tools/update-appcast.sh dist/Aere-Browser-<v>-<b>.dmg <tag> [notes.md]` (what beta releases use, below). By hand instead: `generate_appcast dist/` (signs each archive with your Keychain key and writes `dist/appcast.xml`; keep older dmgs in `dist/` if you want deltas). For a single file: `sign_update dist/Aere-Browser-<v>-<b>.dmg` and paste the `sparkle:edSignature` and `length` into an `<item>`.
4. Create the GitHub release with both files, so `releases/latest/download/appcast.xml` resolves:
   `gh release create v<version> dist/Aere-Browser-<version>-<build>.dmg dist/appcast.xml --title "Aere Browser <version>" --notes "…"`
   Mark it as the latest release (it is by default); the appcast's enclosure URL must point at the dmg's release download URL (`generate_appcast --download-url-prefix https://github.com/sskarz/aere-browser/releases/download/v<version>/` does that).
5. Install the previous build, open it and choose Check for Updates… to see the round trip once.

## Beta releases today (owner's rule, 2026-12-10)

Every Release build is pushed and published; releases are **pre-releases (beta)** until the owner says otherwise. Builds come from the local `public` branch (squashed history, pushed to remote `aere` = `sskarz/aere-browser`), never from `main`:

1. Commit everything on `main`.
2. Put `main`'s tree on `public` as one commit: `git commit-tree <main>^{tree} -p public -m "Aere Browser <version> beta <n>: …"`, then `git branch -f public <new>`; `git diff --quiet public main` must succeed (the trees are identical; nothing is kept out of the public tree, check new changes for secrets or personal paths first).
3. Build in a worktree of `public`: `git worktree add ../browser-public public`, `tools/make-aere-browser-dmg.sh` there (build number = commit count + 576), move the `.dmg` into `main`'s `dist/` and delete the older one, remove the worktree.
4. `git push aere public:main`, then `gh release create v<version>-beta.<n> dist/Aere-Browser-<version>-<build>.dmg -R sskarz/aere-browser --target main --prerelease --title "Aere Browser <version> beta <n> (build <build>)" --notes-file …` (notes: what's new, Open Anyway steps, known limits, SHA-256).
5. Feed (only after the release exists, so the download is there before any copy sees the item): `tools/update-appcast.sh dist/Aere-Browser-<version>-<build>.dmg v<version>-beta.<n> <short notes.md>` signs the dmg (EdDSA, verified), checks the app inside has that build number and a `SUPublicEDKey`, and puts a new item first in `appcast.xml` (newest 10 kept; download address = the release asset under that tag; notes embedded as Markdown, shown in Sparkle's window). Commit it on `main` with the "Docs: beta <n> published" commit, give `public` the same tree again (`commit-tree` as in step 2) and `git push aere public:main`.

Installed copies then update themselves: Sparkle checks the feed at launch and once a day, downloads the newer build in the background, verifies its EdDSA signature against `SUPublicEDKey` and installs it when Aere quits. The build number (`sparkle:version` = `CFBundleVersion`) decides what is newer.

Published: beta 1 (build 579, 2026-12-09), beta 2 (build 581, 2026-12-10: both gap rounds and the Settings window fix), beta 3 (build 583, 2026-12-10: Settings ▸ AI in grouped tiles), beta 4 (build 585, 2026-12-10: Space icons in colour), beta 5 (build 587, 2026-12-10: the first build that updates itself; first item in `appcast.xml`), beta 6 (build 589, 2026-12-10: onboarding brought up to date, #1410; the first build delivered to beta 5 by Sparkle).

## Not verified

A real update round trip: beta 5 is the first build that checks; the first real update is beta 5 → beta 6. Notarization and a Developer ID signature (Sparkle requires the new app to be signed by the same team as the installed one; every beta is signed with the same Apple Development certificate).
