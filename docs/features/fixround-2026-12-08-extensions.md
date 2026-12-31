# Extensions: stores, updates, native programs and trust

How Aere installs, updates and removes extensions, and what one may do outside its web pages. The code is in
`Aere Browser/Features/Extensions/`. Lessons #868 to #873, #930 to #949, #1084, #1087 and #1088 in `docs/bugs-and-lessons.md`.

On other pages: install steps and the Extensions card in [atc-blocking-boosts-extensions-easels.md](atc-blocking-boosts-extensions-easels.md);
tab events, site access, badges and .crx signatures in [m15b-extensions-easels-atc.md](m15b-extensions-easels-atc.md); private windows in
[deferred-features.md](deferred-features.md); the security audit in [security-audit-2026-12-12.md](security-audit-2026-12-12.md).

**The rules everything here keeps:**

- **An extension is only who it can prove to be.** What it says about itself (Gecko id, manifest `key`, store slug) opens nothing.
- **Starting a program on the Mac has its own question.** The permissions given at install don't cover it.
- **No answer is not a yes.** A dismissed card, or no window to ask in, grants nothing.
- **An update never widens what the person allowed.**

## How it is built

| Type | What it does |
|---|---|
| `ExtensionManager` | One WebKit controller per profile (one more for private windows), installs, permission cards, tabs and windows |
| `ExtensionRegistry` | The stored records and the person's answers |
| `ExtensionPackage`, `SafeZip`, `CRXVerifier` | Unpack a folder, .zip, .xpi or .crx safely; check a .crx signature |
| `ExtensionManifestNormalizer` | Prepares the manifest and adds `_aere_shim.js` where needed |
| `ExtensionShimBridge` | Aere's side of the shim: side panel, offscreen page, sign-in, notifications |
| `NativeMessagingHostBridge` | Talks to programs on the Mac (`sendNativeMessage`, `connectNative`) |
| `ExtensionUpdater` | Checks the stores 60 s after launch, then every 6 hours, and on "Check for Updates" |
| `ChromeWebStore`, `FirefoxAMOStore`, `ExtensionStoreDownload` | Store addresses and downloads (at most 64 MB) |
| `ExtensionStorePageScript` | The "Add to Aere" button on the stores' own pages |

**The shim.** WebKit lacks `sidePanel`, `offscreen`, `identity` and `notifications`. Only an extension that uses one of them gets the shim, in
its background code and its own pages, never in web pages or content scripts. The shim needs WebKit's `nativeMessaging` permission; the card then
names the real API instead. Files called `_aere_shim.js` or `_aere_meta.json` in a package are replaced (#871).

**An extension's address is `webkit-extension://<record id>/`,** set before loading (`ExtensionManager.baseURL(for:)`). Without it WebKit picks
a new one at each load, and the extension's pages lose their storage at every launch (#934).

## Installing

- From a file or folder ("Load Extension…"), a store address or id ("Add from Store"), the recommended ones, or the button on a store page.
- The card lists permissions and sites. **Allow** grants them, **Deny** installs the extension with everything denied, and closing the card
  installs nothing (#944). One that asks for nothing installs without a card.
- **Mozilla's signature on an .xpi isn't checked** (the owner's decision). Instead the package must come over https from `addons.mozilla.org` or
  `*.mozilla.net`, at every redirect too, because the address in the store's answer is not trusted (#948).
- A store's answer can't send Aere to a server on this Mac: loopback addresses count only when the check itself began there, as in tests.

### The button on store pages

- It is drawn in Aere's look and follows the install: Add to Aere, Adding…, Installed in Aere, Try Again (the reason is its tooltip). Open
  pages hear of installs and removals at once, through functions in the script's own world, which the page can't call (#1087). Each store
  install reports only its own error, never the shared `lastError` banner from another install (#2590).
- It is dark only when the page itself is dark (#1088).
- **A page can't press it.** Only real clicks count (`isTrusted`), the id is read from the address at that moment, never from the button, and
  `handleStoreScriptMessage` accepts only an id that is in the path of the page's address (#942).
- Firefox Add-ons shows other browsers a different button ("Download Firefox and get the extension"), so the script looks for both (#940).
- The Chrome Web Store disables its button again and again; the script watches for that, and writes an attribute only when it differs (#941).
- Not in private windows.

## Updates

- The files are replaced in place. The record, its folder, its address and its storage stay. Never to an older or equal version.
- Update checks are tracked per profile (`ExtensionUpdater.ProfileCheckCoordinator`, #2590): concurrent checks for the same profile coalesce,
  while another profile runs its own check and gets its own result. `checkForUpdatesAll()` reuses any profile check already in flight.
- **Which records may be updated goes by where they came from, not by what their id looks like** (`ExtensionUpdater.isUpdatable`, #949):
  - `cws`: from the Chrome Web Store, or the https address the manifest names. The .crx must be signed for the same id.
  - `amo`: from Firefox Add-ons.
  - Others: only with a Chrome-shaped id and an update address in their own manifest.
- **New permissions stay off and are asked about** in the same card, titled "<name> (update)". Closing it leaves them off until the next update
  asks again. The card doesn't hold up the update.

## Removing

- Right-click its toolbar icon: Manage Extensions…, Disable Extension, Remove Extension… (in a private window only Manage Extensions…). Or
  Remove… in the Extensions card. Settings ▸ Websites & Extensions ▸ Extensions ▸ Manage… opens that card. Settings has no list of its own.
- Each asks first (`aere.extensionRemoveAsk`). Its files and stored data go too, also when it was switched off or its profile is deleted.

## Programs on the Mac (native messaging)

A password manager's extension, for example, talks to its app through a small program. A file `<host>.json` names the program and the
extensions it accepts.

**Where Aere looks:** `NativeMessagingHosts` in the app's own storage folder (named by `AereBuildIdentity`, so that Dev and Release don't share
one, #935), then Chrome's folders for the user and for the Mac.

**Who may talk to one:**

- The manifest declared `nativeMessaging` and the person granted it. If Aere's metadata file is missing, WebKit's reading of the manifest
  decides, never "yes" (#933).
- The host's `allowed_origins` has the extension's address. `chrome-extension://<id>/` counts only for a proven id
  (`verifiedChromeExtensionID(of:)`, #931): a Web Store install, or a .crx whose signature was checked at install. For the latter Aere writes
  `.aere-verified-crx-id` into the folder and deletes any such file that came in the package.
- A Gecko id that looks like a Chrome id is never stored as one. `allowed_extensions` (Firefox's key) isn't used to allow anyone, and a
  wildcard anywhere refuses the host.

**The question** (`askNativeHostConsent`, #932):

- The first time an extension wants a host, a card names the program and its path. Presses in the first 0.5 s don't count and Return doesn't
  answer, since the extension chooses the moment.
- The answer is stored as `nativeMessaging:<host>` in the record. Entries with a colon are never given to WebKit. Deny is remembered.
- **One card at a time:** a second card would close the first, which would then count as "no answer" (#945).
- After the answer everything is checked again: a host file that changed, or an extension that was removed meanwhile, starts nothing.

**Starting it:** the caller's address is `argv[1]`, as in Chrome, because hosts check it (#930). The working folder is the program's own, and its
error output is dropped. A one-time message waits 15 s for the answer. Messages to a host may have 64 MB, from it 1 MB. A program that doesn't
stop is killed (#873).

**`connectNative` reports "connected" while the card is up.** WebKit drops what an extension posts before that, so the first message was lost.
Up to 64 early messages wait in order, and a refusal closes the port with an error (#946).

## Notifications and sign-in

- **A click on an extension's notification** reaches it through `userInfo`: the app's one notification delegate (`SystemNotificationSink`) asks
  `ExtensionNotificationRouting` first. Anything with the key `aereExtension` is handled there, even when broken, and never treated as a
  website's (#936, #947).
- **`identity.launchWebAuthFlow`** opens a sign-in window with storage of its own, https only. The return address must have
  exactly the expected scheme, host and port (any path below it is fine), not just begin alike (#872).

## Limits and known gaps

- **Sign-in with real providers fails for most store extensions.** The return address is `https://<record id>.chromiumapp.org/`, but providers know
  the Chrome id (#939). Allowing `<proven Chrome id>.chromiumapp.org` would fix it. This waits for the owner's decision.
- **The answer about a program is for the host's name.** If its file later names another program, Aere doesn't ask again.
- A program's card and another card at the same moment close each other: the host is refused this once and asked about again; new permissions
  wait for the next update.
- With no window of the profile open, or when Aere quits with the card up, new permissions of an update stay off until the next update.
- `notifications.onClosed` isn't sent when the person dismisses the banner.
- A .crx installed from a file before the marker existed must be installed again to reach Chrome's hosts.
- After installing uBlock Origin Lite the first pages still show ads for some seconds, while its rules compile (#943).
- The stores change their pages without notice, so the button can break. The opt-in test shows it.
- **Never tested:** real password managers and their programs, real clicks in Notification Center, the file chooser, the sign-in window, a
  question from a private window, the whole way from a click on the real store page to an installed extension, a Release build.

## What differs under the XCTest host

Each of these is a place where the tests don't run what the person gets (#938).

| What | In tests | In the app |
|---|---|---|
| Controllers | nothing kept, unless `usesPersistentStorageForTesting` | kept per profile |
| Host folders | none; each test sets its own | Aere's and Chrome's |
| Store addresses | none, or the local test server | the real stores |
| Update timer | off | on |
| Notifications | recorded | macOS |
| Sign-in | no window; http on this Mac allowed | a window; https only |
| File chooser | replaced by `sourceResponder` | the real panel |

## Tests

```
tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests"
tools/unit.sh -only-testing:"Aere BrowserUnitTests/ExtensionsUnitTests"
TEST_RUNNER_AERE_REAL_EXTENSIONS=1 tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/RealExtensionsE2ETests"
```

`ExtensionsE2ETests` is in `Aere BrowserE2ETests/Features/`, its other files in `Features/Extensions/`:

| What | Test or file |
|---|---|
| Identity, the question, `argv[1]`, storage after a relaunch | `+RealPath`, `+RealPathQA` (real programs, real presses) |
| Shim, native messaging limits, sign-in, notifications | `+ShimsNative` |
| Store installs, updates, hostile answers | `+StoresUpdates`, `+StoresUpdatesQA` |
| Extension pages, commands, menus, windows, tabs | `+CoreParity` |
| Removing; the store button's look and states | `testToolbarMenuAndSettingsRemoveExtensions`, `testStoreButtonScribbleStyleAndLiveInstallStates` |

- **The manifest rewriter is proven by loading,** not by reading its files: each kind of background code runs with and without the shim, and
  WebKit must report nothing new (`testRealPath_NormalizedExtensionsStillRunEverythingWebKitProvides`, #937).
- Tests that start a program answer the question first (`grantNativeHostConsent`).
- **The real run is opt-in** and uses public extensions only: Dark Reader from both stores and uBlock Origin Lite, the updater against the real
  servers, and the button on the real pages. No accounts or forms.
