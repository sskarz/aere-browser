# Fix round 2026-12-08: extensions

Owner's report (installed Release build 377): extensions are "untrusted": "I wouldn't trust it was made correctly
either, so investigate test and fix." Two streams: **audit-fix** (core parity, shims, native messaging; this section)
and **real-store** (Chrome Web Store / AMO / updater against the real stores; its own section).

## What was built around it

- **The 2026-12-08 round** (lessons #868 to #873): extension pages in tabs, `commands`, `contextMenus`, `windows.create` and the full tab API;
  installs and updates from the Chrome Web Store and Firefox Add-ons (`ExtensionUpdater` replaces the files in place and keeps the record,
  its folder and `chrome.storage`); `ExtensionManifestNormalizer` adds `_aere_shim.js` only where an extension uses an API
  WebKit lacks (`sidePanel`, `offscreen`, `identity`, `notifications`).
- **Removing one** (2026-12-09, #1084): right-click its toolbar icon (Manage, Disable, Remove…; only Manage in incognito), Remove… in the
  Extensions card, or Settings ▸ Websites & Extensions, whose Manage… opens that card. Each asks at the button. Settings has no list of its own.
- **The store pages' button** (2026-12-09, #1087, #1088): `ExtensionStorePageScript` draws it in Aere's look, dark only when the page itself is
  dark (Firefox Add-ons stays light in Dark Mode). It follows the install on the open page: Add to Aere, Adding…, Installed in Aere,
  Try Again (the error is its tooltip). A dismissed card or a removal brings back Add to Aere. The states come through functions in
  the script's isolated world, which the page cannot call.
- Tests: `ExtensionsE2ETests.testToolbarMenuAndSettingsRemoveExtensions`, `testStoreButtonScribbleStyleAndLiveInstallStates`. The button's
  look and live states were only checked on fixture pages, and the toolbar icon's real pop-up menu was never opened in a test.

## Audit findings

### How the audit was run

The old suite drove every extension through paths that only exist under the XCTest host: non-persistent
controllers, an empty native-host folder list that each test replaced with its own, a recording notification sink,
`simulateNotificationClick`, fixture store templates. So the audit first listed every test-only branch (table below),
then wrote tests that go through what the Release app does, committed them alone (`7464808`, test-only) and ran them
on the unfixed code (`8a9b476`):

```
tools/e2e.sh --slot 4 --wait \
  -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests/testRealPath_NativeHostGetsCallerOriginAndAsksBeforeLaunching" \
  -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests/testRealPath_SelfDeclaredIDsNeverReachHostsRegisteredForChrome" \
  -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests/testRealPath_ExtensionOriginAndStorageSurviveReloadAndRelaunchOnThePersistentController" \
  -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests/testRealPath_NormalizedExtensionsStillRunEverythingWebKitProvides"
```

Old code (`8a9b476` + the test commit): **3 of the 3 bug tests fail** (the 4th, the normaliser proof, first failed only
on WebKit's "Missing or empty `description`" warning for the plain variant; once the test compared the shimmed
variant's errors with the plain one's it **passes on the old code**, which is the finding: the normaliser is sound):

| test | old code |
|---|---|
| `…NativeHostGetsCallerOriginAndAsksBeforeLaunching` | FAIL `Running a native program asks first (the old code started it without asking)` |
| `…SelfDeclaredIDsNeverReachHostsRegisteredForChrome` | FAIL `A self-declared Gecko id reached the host (old code launched it)`; the host's reply was `argv: ["/var/folders/…/argv_host.py"]` — its own path, not the caller |
| `…ExtensionOriginAndStorageSurviveReloadAndRelaunchOnThePersistentController` | FAIL `("1ced0db2-…") is not equal to ("61844362-…") - Switching an extension off and on keeps its origin` |
| `…NormalizedExtensionsStillRunEverythingWebKitProvides` | pass (after the warning fix) |

New code (`ba5cf7b` and later): the 4 tests + the 4 native / shim tests 8/8, the whole class 38/38 (numbers under
"Verification").

### Findings

Line numbers "old" are at `8a9b476`; "new" at the fix commits.

| # | Issue | Where (old) | Real-app impact | Why the old tests passed | Fix / decision |
|---|---|---|---|---|---|
| #930 | A native host got **its own path** as `argv[1]`, not the caller's origin | `NativeMessagingHostBridge.swift:420`, `:507` `process.arguments = [manifest.executableURL.path]` | Chrome passes `chrome-extension://<id>/` as `argv[1]` (Foundation adds `argv[0]`). Hosts that check their caller (1Password, Bitwarden, KeePassXC-Browser, many enterprise hosts) refuse or misbehave; the host also ran with Aere's working directory. | The test hosts echoed messages and never read `argv` | `makeProcess(for:stdin:stdout:)` (new `:606`): `arguments = [manifest.callerOrigin]` (the allowed origin that matched), working directory = the host's folder, stderr to null. Test asserts `argv[1:] == ["chrome-extension://<id>/"]` |
| #931 | **Self-declared ids reached hosts registered for a real Chrome extension.** `record.crxID` stored `storeID ?? crxID ?? geckoID`; the bridge trusted any `crxID` as `chrome-extension://<crxID>/`, and also matched `allowed_extensions` (Firefox's key) against it | `ExtensionManager.swift:493`; `NativeMessagingHostBridge.swift:585-588`, `:191-201` | A zip with `browser_specific_settings.gecko.id` = the 32-letter id of e.g. a password manager's Chrome extension could talk to that password manager's installed host (the host manifests in `~/Library/Application Support/Google/Chrome/NativeMessagingHosts` were searched). Also made the record look like that Web Store item (dedupe, update checks). | Every native test installed a CRX whose id was really verified; nobody installed a zip or folder claiming someone else's id | `chrome-extension://<id>/` only for an id proven by a CRX3 signature: Web Store records, or a `.aere-verified-crx-id` marker written by `ExtensionPackage.install` for verified CRX3 installs only (a marker shipped inside the package is deleted first) (`ExtensionManager.verifiedChromeExtensionID(of:)` new `:92`, `ExtensionPackage.writeVerifiedID` new `:130`). Gecko ids shaped like Chrome ids are never stored as `crxID` (`recordedStoreID`, new `:566`). Only `allowed_origins` is read. Test: Gecko-id zip and a folder whose manifest `key` is the victim's public key both get "host not found", no card, no process |
| #932 | **A native program ran without asking.** Granting `nativeMessaging` at install launched any host the extension named | `NativeMessagingHostBridge.swift:389-420`, `:485-507` | One install-time "nativeMessaging" answer let an extension start every host on the Mac that listed it, with no prompt naming the program | Tests granted `nativeMessaging` and checked framing / limits, never "is the user asked which program runs" | First use of each host per extension shows `aere.extensionPermissionCard` naming the host and its executable path ("running the program "com.x.y" on this Mac (/path)"), presses ignored for 0.5 s and no default key (`ExtensionPermissionCard.guardsPresses`), answer stored as `nativeMessaging:<host>` in the record's granted / denied permissions (never passed to WebKit: `apply()` skips entries with ":"), concurrent requests share one card (`ExtensionManager.askNativeHostConsent`, new `:685`), Deny is remembered, no window = refused (`consentUnavailable`). `connectNative` buffers the extension's first messages (≤ 64) until the answer. The host manifest is re-read after the answer and must be the same |
| #933 | `nativeMessaging` counted as declared when the metadata file was missing | `NativeMessagingHostBridge.swift:573` `metadata?.declaredNativeMessaging ?? true` | An extension without `_aere_meta.json` (installs from before the normaliser, or a metadata write that failed) skipped the "declared in the original manifest" check | Every test extension went through the normaliser | Without metadata, WebKit's parsed manifest decides (`requestedPermissions` / `optionalPermissions` contain `.nativeMessaging`, new `:686`) |
| #934 | **An extension's origin changed on every load.** `context.baseURL` was never set, so WebKit gave each load a random `webkit-extension://<uuid>/` | `ExtensionManager.swift:180`, `:705` (only `uniqueIdentifier` set) | In the Release app (persistent controller) switching an extension off/on, updating it or relaunching Aere moved its pages to a new origin: `localStorage` / IndexedDB of its pages, cookies on its origin and anything keyed by `location.origin` were lost each launch. (Whether `chrome.storage` survived on the old code wasn't checked: the test stops at the origin assertion.) | Tests used `.nonPersistent()` controllers and never reloaded or relaunched an extension and compared origins | `context.baseURL = webkit-extension://<record uuid lowercased>/` before loading (`ExtensionManager.baseURL(for:)`, new `:85`, set at `:208` and `:790`; private controller too). Test runs on the persistent controller (`usesPersistentStorageForTesting`), off/on and a relaunch keep the host and read back `chrome.storage.local` and `localStorage`; it deletes the extension's `~/Library/WebKit/<bundle id>/WebExtensions` data afterwards |
| #935 | Native host folder was the literal `Aere Browser/NativeMessagingHosts` | `ExtensionManager.swift:78` | The Dev app (and slots) read the Release app's host folder; against the docs/development.md rule that storage names come from `AereBuildIdentity` | Under tests the list was empty and each test set its own | `defaultNativeMessagingHostsDirectories(applicationSupport:storageFolderName:)` (new `:72`) uses `AereBuildIdentity.current.storageFolderName`; Chrome's user and system folders kept (hosts installed for Chrome work, now only for proven ids, #931) |
| #936 | **Clicking an extension's notification did nothing in the real app** | `ExtensionShimBridge.swift:89-105` (no `userInfo`), `:1017` (`simulateNotificationClick` the only caller) | `SystemExtensionNotificationSink` posted with no routing data, and the app's one `UNUserNotificationCenter` delegate (`SystemNotificationSink`, Features/Notifications) handed every click to the website path, which refused it. `notifications.onClicked` never fired; if no website notification had been posted the delegate wasn't even installed | Tests called `shimBridge.simulateNotificationClick` directly, a path no real click takes | Posted notifications carry `aereExtension` / `aereExtensionNotification` in `userInfo` (`SystemExtensionNotificationSink.userInfo(extensionID:notificationID:)`), posting installs the delegate (`SystemNotificationSink.shared`), and `ExtensionNotificationRouting.activate(userInfo:)` delivers `onClicked`. **Needs a 3-line change outside this area** (see "Out of area"); until it lands, clicks still do nothing in the real app. The notifications test now clicks through the router with the sink's `userInfo` |
| #937 | The normaliser (shimmed permissions → `nativeMessaging`, `_aere_shim.js` via `importScripts` / `import` / script tag) | `ExtensionManifestNormalizer.swift` | **No bug found.** With real `WKWebExtensionController` loads, a classic service worker, a module service worker and an MV2 background page, each plain and shimmed, all load, run storage, runtime messaging to a content script on a loopback page, the popup and the badge; WebKit reports no error for the shimmed variants that the plain ones lack; the shim never appears in the page world (`typeof window.__aereShimInstalled` and `typeof chrome.notifications` are `undefined` there) nor in content scripts; the shim only adds APIs WebKit lacks | The old tests checked the rewritten files, not WebKit loading them | Kept. `testRealPath_NormalizedExtensionsStillRunEverythingWebKitProvides` guards it |
| #938 | Test-only branches (inventory below) | | See the table | | Persistent controller now covered by a test (it found #934) |
| #939 | `chrome.identity` redirect is `https://<record uuid>.chromiumapp.org/` | `ExtensionShimBridge.swift:769-787` | OAuth clients registered for the Chrome extension's redirect (`https://<chrome id>.chromiumapp.org/`) reject the UUID one, so `launchWebAuthFlow` / `getRedirectURL` fail against real providers for Web Store extensions | Tests used a loopback fixture "provider" that accepted any redirect | **Owner decision** (not changed): allow `<verified chrome id>.chromiumapp.org` for proven ids (#931's rule) so real providers accept it. The callback is caught in Aere's own auth web view, so the domain is never actually loaded |

### Test-only branches: what the real app does

| Branch (old line) | Under tests | Release app | Works? |
|---|---|---|---|
| `ExtensionManager.swift:72-82` host folders | empty list, each test sets its own | `Aere Browser/NativeMessagingHosts` (literal) + Chrome's user + system folders | Searched, but #930–#932, #935; fixed |
| `:84-86` store / AMO / Omaha templates | nil (fixture templates set by tests) | real Chrome Web Store / AMO / Omaha endpoints | real-store stream |
| `:88`, `ExtensionUpdater.swift:151` scheduler | off | automatic update checks | real-store stream |
| `:140`, `:218-224` controllers | `.nonPersistent()` unless `usesPersistentStorageForTesting` | `Configuration(identifier: profile.dataStoreID)` | Loads and stores; origin unstable (#934); now tested |
| `:182`, `:706` `#if DEBUG context.isInspectable` | inspectable | not inspectable in Release | Intended |
| `:295` install-from-folder panel | no `NSOpenPanel` | `NSOpenPanel` | Not exercised (needs a real panel) |
| `ExtensionShimBridge.swift:327` notification sink | `RecordingExtensionNotificationSink` | `SystemExtensionNotificationSink` | Posts; clicks never routed (#936) |
| `:608` side panel occlusion | occlusion detection off | normal | Fine |
| `:709-723`, `:787` identity loopback | http loopback auth allowed | https only | Correct; redirect domain #939 |
| `:843` identity auth window | headless web view | `NSPanel` "<name> Sign In" | Not exercised (real panel) |
| `ExtensionUpdater.swift:305` manifest `update_url` | loopback allowed | https only | real-store stream |

### Verification

| Run | Command | Result |
|---|---|---|
| Old code, new tests | `tools/e2e.sh --slot 4 --wait -only-testing:…/testRealPath_*` (4 tests, above) on `8a9b476` + `7464808` | 4 run: 3 bug tests fail as listed; normaliser test passes after the warning fix (`ext-audit-fix-old.log`, `ext-audit-fix-old-normalized.log`) |
| New code, targeted | 4 RealPath + `testShimsNative_NativeMessagingHostsBridgeSecurityAndStreaming`, `…ForgedMetaAndShimCommentInjectionBlocked`, `…NativeMessagingHardeningMaliciousFramingAndNoZombies`, `…IdentityLaunchWebAuthFlowAndCookieIsolation` | 8 / 8 pass, 0 data stores left |
| New code, class | `tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests"` at `ba5cf7b` | 38 / 38 pass, 0 data stores left |
| New code, class with #936 | same command at `0ed289a` | 38 / 38 pass, 0 data stores left |

Existing tests changed on purpose: the native-messaging tests pre-grant host consent (`grantNativeHostConsent`)
before launching hosts, since a launch now asks; the notifications test clicks through `ExtensionNotificationRouting`.

### Left open / risks

- **Existing installs from build 377:** local records lack the verified-id marker, so a locally installed `.crx`
  loses `chrome-extension://<id>/` native messaging until reinstalled (Web Store records keep it). Old records whose
  `crxID` is a self-declared Gecko id shaped like a Chrome id keep that value in the store; the bridge no longer
  trusts it, and (fixed by the real-store QA) `ExtensionUpdater.isUpdatable` now takes Web Store updates only for
  `sourceStore == "cws"` records, so such a record is never replaced by a Web Store item.
- Extension pages' `localStorage` from build 377 is already lost each launch (#934); nothing to migrate.
- A deleted profile leaves its `~/Library/WebKit/<bundle id>/WebExtensions` data.
- (Fixed by the real-store QA) An update that adds permissions now leaves them ungranted and asks again.
- Every card is one overlay slot: a native-host consent card and an update-permission card shown at the same moment
  dismiss each other (the dismissed one answers "no answer": the host is refused this time and asked again next
  use; the update's new permissions stay ungranted and are asked at the next update). Native-host cards queue
  among themselves (#945).
- `notifications.onClosed` for a user dismissing the banner is not reported (needs a category with
  `customDismissAction`).
- Untested by the suite: real Notification Center clicks, the real install panel and identity `NSPanel`, real
  third-party hosts (1Password etc.), Release build.

### Out of area

`Aere Browser/Features/Notifications/NotificationSink.swift`, in
`userNotificationCenter(_:didReceive:withCompletionHandler:)` (needed for #936):

```diff
         DispatchQueue.main.async {
             MainActor.assumeIsolated {
-                if isDefaultAction { SystemNotificationSink.shared.onActivate?(info) }
+                if isDefaultAction, !ExtensionNotificationRouting.activate(userInfo: info) {
+                    SystemNotificationSink.shared.onActivate?(info)
+                }
                 completionHandler()
             }
         }
```

### QA of the audit fix (lessons #945-#947)

Adversarial tests: `Aere BrowserE2ETests/Features/Extensions/ExtensionsE2ETests+RealPathQA.swift` (12 tests, real
host processes through real `WKWebExtensionController` loads, real card presses). Test-only commit first, run on the
unfixed code (`ext-qa-old.log`), then the fixes.

| # | Bug | Cause | Fix | Regression test |
|---|---|---|---|---|
| #945 | Two native hosts asked at once: the second card replaced the first, so the first host was refused with "no answer" though the user never saw its question | `askNativeHostConsent` presented a card at once; `presentOverlay` dismisses the card showing (`ExtensionManager.swift`) | Questions queue; one card at a time; the next is shown after the answered card is dismissed (async, or the pending dismissal would close it). A question whose extension was removed / switched off while queued answers none | `testRealPathQA_OneExtensionAskingForTwoHostsGetsTwoCardsInTurn` (old code: FAIL "A card for each host") |
| #946 | **The first messages of a first connection never reached the host.** `connectNative` waited for the consent card before calling WebKit's completion handler; WebKit drops what a page posts before that (the early handler never ran), so "buffers up to 64 early messages" was dead code and `port.postMessage(x)` right after `connectNative` was lost whenever a card was shown | `NativeMessagingHostBridge.handleConnect` | While the user is asked, the port is reported connected at once (messages arrive in the early buffer, bounded 64, in order); a refusal or failed start closes the port with the error (`disconnect(throwing:)`). Validation failures before asking still fail the connect | `testRealPathQA_EarlyMessagesAreBoundedAndKeepTheirOrder` (old code: host saw only the late message, `[1000]` instead of `0...63, 1000`) |
| #947 | A notification click with a malformed extension id (or no notification id) fell through to the website path | `ExtensionNotificationRouting.activate` returned false when the UUID didn't parse | The `aereExtension` key alone marks an extension notification; it is always consumed | `testRealPathQA_NotificationRoutingConsumesExtensionClicksAndLeavesWebsiteOnes` (old code: FAIL "A malformed id...") |

Checked and found sound (tests pass on the audit fix): presses in the first 0.5 s and Return don't answer, Esc /
dismissal is not Deny and asks again; two extensions asking for the same host are asked separately; an extension
switched off or removed while its card is up never launches the program; a host manifest replaced while the card is
up is refused; a port closed before the answer starts nothing; planted markers (zip and folder) are deleted, a bad
CRX signature installs nothing, marker variants (33 bytes, upper case, oversize, directory, symlink, dangling link,
swapped id) prove nothing; host manifest origin variants (no trailing slash, wildcards, `allowed_extensions`,
another record's origin, unproven id) don't match and `argv[1]` is exactly the matched origin; every extension
has its own `webkit-extension://<record id>/` that survives off / on.

Verification: `tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests"`: 50 / 50 pass,
0 data stores left (one earlier run of the same command had 49 / 50: `testShimsNative_NativeMessagingHardeningMaliciousFramingAndNoZombies`
reported `shimSpoofBlocked == false`; it passed alone and in the next two full-class runs, not reproduced).

Not tested: a consent question from the private (incognito) controller (the card is asked in a window of the
record's profile; the private context shares the record's grants), consent answers across a real relaunch (the
answers go through the same `setPermissions` store path as other permissions), a profile deleted while a card is up,
real third-party hosts.

- **#945** Never present a second modal card from a feature that can be triggered by a page / extension without
  queueing: presenting one dismisses the first, which reads as "no answer" to its waiters.
- **#946** WebKit drops messages an extension posts on a native port before the delegate's completion handler runs.
  To wait for the user, complete first and close the port with an error if the answer is no; test it with a message
  posted right after `connectNative`, not with a mock.
- **#947** A routing key identifies the owner of a notification; validate the rest after deciding who owns it, and
  consume malformed ones instead of passing them on.

## Lessons (#930–#939)

- **#930** Chrome starts a native messaging host with the caller's origin (`chrome-extension://<id>/`) as `argv[1]`
  and the host's folder as working directory; `Process.arguments` excludes `argv[0]`, so `[executable.path]` handed the
  host its own path. Hosts that check the caller refuse it. Test by having the host echo `sys.argv[1:]`.
- **#931** Only a CRX3 signature proves a Chrome extension id. Gecko ids, a manifest `key` and store slugs are
  self-declared; never store or match them as `chrome-extension://<id>/` (hosts registered for real Chrome extensions
  live in folders Aere searches). Keep a proof (store source or a marker written after verification, never one shipped
  in the package).
- **#932** Starting a program on the Mac needs its own consent, per host and extension, naming the executable; the
  install-time `nativeMessaging` grant isn't that. Store answers as `nativeMessaging:<host>` and keep such entries out
  of WebKit's permission set.
- **#933** A missing metadata file must not mean "allowed": fall back to WebKit's parsed manifest, never `?? true`.
- **#934** `WKWebExtensionContext.baseURL` is random per context unless set; setting `uniqueIdentifier` doesn't fix
  it. Set `baseURL` from a stable id before loading or every reload / relaunch moves the extension's origin (and its
  web storage) on a persistent controller.
- **#935** Storage paths come from `AereBuildIdentity` (`storageFolderName`), never a literal app name, or Dev and
  Release share files.
- **#936** A system notification posted by a feature needs routing data in `userInfo` and the app's single
  `UNUserNotificationCenter` delegate must dispatch it; a test-only `simulate…Click` hides that no real click arrives.
  Drive clicks through the same entry point the delegate uses.
- **#937** Prove a manifest rewriter by loading the rewritten extension in a real `WKWebExtensionController` next to
  an unrewritten twin and comparing WebKit's errors and behaviour, not by reading the rewritten files.
- **#938** Every `isTesting` branch is a place the suite doesn't test the shipped app: list them with the real-app
  behaviour, and give the important ones (persistent controllers) at least one test on the real configuration.
- **#939** `chrome.identity` redirect URLs are registered by providers against the Chrome id
  (`<id>.chromiumapp.org`); a per-install UUID domain can't sign in to real providers.

## Real store run

Opt-in test class `Aere BrowserE2ETests/Suite/RealExtensionsE2ETests.swift`, enabled with `TEST_RUNNER_AERE_REAL_EXTENSIONS=1` (the test host sees `AERE_REAL_EXTENSIONS=1`; without it all 4 tests skip with a reason). It switches the REAL templates (`ChromeWebStore.downloadTemplate`, `updateCheckTemplate`, `FirefoxAMOStore.metadataTemplate`; they are nil under tests) on for the session only and calls `ExtensionManager.installFromStore`, the code behind "Add from Store" and "Add to Aere". Content blocking is switched off for the Space so only the extension is measured. Everything lives in the session's temporary storage (0 data stores left).

Command: `TEST_RUNNER_AERE_REAL_EXTENSIONS=1 tools/e2e.sh --slot 4 --wait -only-testing:"Aere BrowserE2ETests/RealExtensionsE2ETests"` -> 4 tests, 4 passed, 0 skipped (final run 2026-12-08 10:55). Without the variable: 4 skipped. Default area run `-only-testing:"Aere BrowserE2ETests/ExtensionsE2ETests"`: 34 passed, 0 failed.

| What | Result (real network, 2026-12-08) |
|---|---|
| Dark Reader, Chrome Web Store (`eimadpbcbfnmbkopoojfekhnkhdbieeh`) | v4.9.135, 858,730 byte CRX3; `CRXVerifier.verify(expectedID:)` passes; record `crxID` = id, `sourceStore` = cws, `updateURL` = clients2 update address; permissions 3 + 1 patterns granted (2 patterns); loaded; install 0.4-0.5 s after the answer; loopback page background rgb(255,255,255) -> rgb(24,26,27), 9 `style.darkreader` elements (so its background worker answered the content script) |
| uBlock Origin Lite, CWS (`ddkjiahejlhfcafbddmgiahcphecmpfh`) | v2026.1204.2038, 9.2 MB CRX; installed in 1.2 s, `declarativeNetRequest` + `<all_urls>` granted. A script from `pagead2.googlesyndication.com` loaded before the install (baseline) and was refused after it. The first three reloads after the install still loaded it: the blocking took about 6 s to start (rules compile). A real user's first pages after installing are therefore not blocked for a few seconds |
| Dark Reader, Firefox Add-ons (`darkreader`) | API v5 answer parsed (v4.9.137, `.xpi` under `addons.mozilla.org/firefox/downloads/file/...`), install, loaded, record version = the announced version, page background rgb(255,255,255) -> rgb(24,26,27) |
| Real updater (CWS Omaha, AMO v5) | Current version: checked 1, updated 0, failed 0 (0.0-0.1 s). Stored version forced to 0.0.1: upgraded in place (same record, same folder, reloaded, version = the store's) in 0.2-0.3 s. Stored version 99.0.0: not downgraded. Real Omaha answer: `<gupdate>` with `<app appid=... status="ok"><updatecheck codebase="https://clients2.googleusercontent.com/crx/blobs/..." version=... status="ok"/>`, which `OmahaUpdateParser` reads correctly |
| "Add to Aere" on the REAL pages | CWS detail page: the real button (`<button ... disabled>` with label spans) is rewritten and enabled, a scripted click installs nothing, a real click opens the permission card. AMO detail page: see root cause 1 |

### Root causes found by the real run

1. AMO never got an "Add to Aere" button (`ExtensionStoreSupport.swift`, `findButtons`). The script looked for `.AMInstallButton-button` / the text "Add to Firefox". Those exist only when the visitor is Firefox. In every other browser AMO renders `<a class="Button ... GetFirefoxButton-button">Download Firefox and get the extension</a>`. The fixture page had the Firefox button, so every fixture test passed. Old code failing on the real page: `a scratch folder: ext-real-store-old.log` ("amo: the real store page's install button was not rewritten to Add to Aere", buttons listed). Fixed: the selector and the text match include the real button; the footer "Download Firefox" link is not matched.
2. The real CWS button is rendered `disabled` and its framework can set that again; the script observed only child-list changes, so a re-disabled button would have stayed dead. It now observes `disabled` / `aria-disabled` / the key attribute, and writes attributes only when they differ (an attribute write is a mutation even with the same value, which would loop).
3. A page script could install through the button: the click handler took the extension id from `el.dataset.aereStoreKey` (the page shares the DOM, so it can rewrite it) and did not check `event.isTrusted` (`el.click()` fires the listener). Now: untrusted events are ignored, the id is recomputed from `location` at click time, and (own commit, `ExtensionManager.handleStoreScriptMessage`) the native side only accepts an id that is a path component of the page's real address. Only store hosts (CWS, AMO) run the script, so this needs a script running on those hosts; it is defence in depth. The permission card still shows for any extension that asks for permissions; one with none installs without a card after the click.
4. Everything else the audit looked at works against the real services: download template and `prodversion=136.0.0.0` (HTTP 200, `application/x-chrome-extension`, redirect to `clients2.googleusercontent.com` is https), Omaha XML shape, AMO v5 JSON (`current_version.file.url`), the 64 MB cap (largest tried 9.2 MB), CRX3 verification for both sizes, `.xpi` install with Mozilla's signature files.

Untested: the real CWS "Add to Chrome" click through to an actual install (the click is proven to open the permission card; the install path itself is the same `installFromStore` the rest of the class runs); Bitwarden / 1Password; Release build (Release has the same store templates, and persistent controllers, which the test host replaces with `.nonPersistent()`); the store pages change their DOM without notice, so the AMO / CWS button check can break again (the opt-in test will show it).

### Lessons

- #940: A fixture that copies the page you expect is not the page you get. AMO shows a different button to non-Firefox browsers; only a test against the real page found that "Add to Aere" never appeared there. Keep a real-DOM check for every script that rewrites a third-party page.
- #941: A script that observes attributes must never write an attribute that already has that value: `setAttribute` with the same value is still a mutation record, which makes a self-triggering loop.
- #942: Anything a page can rewrite (dataset, attributes, `el.click()`) is not an authorisation. Read the id from the address at click time and require `event.isTrusted`; the native side checks the same id against the page's own address.
- #943: Blocking from a freshly installed declarativeNetRequest extension starts several seconds after the install (uBlock Origin Lite: about 6 s). A test, and a user, who loads a page right away sees ads; wait and reload.
- #944: A denied permission card still installs the extension (with the permissions denied); only dismissing the card installs nothing. Tests that "deny" must remove the record afterwards.

### QA (real-store stream, 2026-12-08)

Tests: `Features/Extensions/ExtensionsE2ETests+StoresUpdatesQA.swift` (9). Committed first, run on the unfixed code (`a scratch folder: ext-real-store-qa-old-keep.log`: 7 run, 3 red = the three bugs below; the 4th red was my own wrong expectation for an oversized Omaha answer, which correctly counts as a failed check) and again after the fixes (9 of 9 pass).

1. **Updater treated any Chrome-shaped `crxID` as a Web Store item** (`ExtensionUpdater.isUpdatable`, `omahaCheckURL`). Records made by build 377 (and any local folder / .xpi) can hold a self-declared Gecko id shaped like a Chrome id; the updater would ask the Web Store about it and could replace the extension with a different item. Now: `cws` records need a valid id, `amo` a valid slug; every other record (local, nil, unknown) is updated only from the update address its own manifest names (https, or loopback under tests), and the template (Web Store) fallback in `omahaCheckURL` is only for `cws` records or a manifest that names `clients2.google.com`. Test: `testUpdaterNeverTreatsAChromeShapedLocalIDAsAStoreItem` (old: 1 checked, Omaha asked), `testWhichRecordsTheUpdaterMayTouch`.
2. **An update could add permissions silently** (`ExtensionManager.applyInPlaceUpgrade`; its own hunk, minimal). WebKit grants nothing without a stored answer, so the new permissions were never active, but the user was never told. Chosen behaviour (smallest correct): the update applies, new permissions / sites stay ungranted, and a card (`aere.extensionPermissionCard`, title "<name> (update)") asks only about what no earlier answer covers; Allow grants, Deny stores the denial, dismissing leaves them ungranted (asked again with the next update). It does not hold up the update check; no window of the profile open = nothing asked, nothing granted; a second update meanwhile is folded into the same prompt loop. Test: `testStoreUpdateThatAddsPermissionsAsksAgain` (old: no card appeared; 2.0 adds `storage` + a site, 3.0 adds `alarms`, 4.0 nothing new = no card; also checks `context.hasPermission`).
3. **AMO package address was accepted from any https host** (`FirefoxAMOStore.parseAddonMetadata` used the generic redirect rule). Now `isAllowedPackageURL`: against the real service the package must be https, no credentials, on `addons.mozilla.org` or `*.mozilla.net`; every redirect of the package download is held to the same rule (`ExtensionStoreDownload.fetch(_:allowedHost:)`, `FirefoxAMOStore.packageHostFilter`); the loopback fixture store keeps the generic rule. Mozilla's signature on the .xpi is still NOT verified (owner's instruction: not implemented); trust is https to Mozilla's hosts. Tests: `testAMOMetadataFileAddressMustBeOnMozillaHosts` (old: `https://evil.example/a.xpi` accepted), `testAMOPackageDownloadRefusesRedirectsOffMozilla`.

Attacked and found sound (tests kept as regressions): an id only in the query or fragment is not a target and a forged message naming it installs nothing (`testOneClickIDMustBeInThePathNotTheQueryOrFragment`); three fast real clicks plus one while the card is up give one download, one card, one record, and a click after the install on the old page adds nothing (`testOneClickRapidClicksInstallOnce`); after `history.pushState` to another item the click installs the item on screen, not the one the page loaded for (`testOneClickAfterPushStateInstallsTheAddressOnScreen`; `WKFrameInfo.request.url` followed the pushState, so no native change was needed); an iframe store page was already covered (`forMainFrameOnly`, main-frame check). Omaha answers for another appid, a codebase on plain http, a redirect to plain http, `1.0.0.0.0` and `1e3` as versions (neither is newer than 1.0), a 3 MB answer and a 50,000-deep one never change the installed version, never wedge the updater, and an honest answer afterwards still updates (`testUpdateCheckSurvivesHostileOmahaAnswers`).

Not tested / limits: the real AMO CDN host name after the redirect is allowed by the `*.mozilla.net` rule (rechecked: the opt-in real run passed 4 of 4 after the AMO host rule, 2026-12-08 11:2x; Dark Reader AMO installed and updated through it); a permission card pending when the app quits is not asked again (the permissions stay ungranted, the next update asks); persistent-controller grants of a previous run are not reconciled with the stored answers.

- #948: Every address inside a store's own JSON answer is untrusted data. "https" is not a host rule: the AMO file address came from the metadata and was accepted on any https host. Name the hosts the real service uses, hold redirects to the same rule, and keep the fixture (loopback) path on its own rule so tests still run.
- #949: Decide what an update may touch by where the record came from (`sourceStore`), not by what its id looks like: a self-declared Gecko id can be shaped like a Chrome id. And an update is a new permission request: applying it must not make the user's earlier answer stand for permissions they never saw.
