# Sign-in Slip: other apps' sign-ins in Aere (2026-12-14)

When Aere is the default browser, an app's "Sign in with…" (an `ASWebAuthenticationSession`, AuthenticationServices) now
opens in Aere instead of Safari. It opens in a **Sign-in Slip**: a small paper window titled in plain words ("Signing in
to accounts.google.com"), with the page's site and a lock under the title, a hint naming the app that was in front
("Started while Slack was in front. Aere can't tell which app asked."), a **Cancel** button, and the sign-in page. When the page
reaches the app's callback address, the app gets that whole address and the slip closes.

Before this Aere had no AuthenticationServices code at all, so macOS sent every such sign-in to Safari even with Aere as
the default browser.

## What macOS asks of a browser

From Apple's "Supporting Single Sign-On in a Web Browser App" and the macOS 27.3 SDK headers (Xcode 27.2; measured on
macOS 27.2)
(`ASWebAuthenticationSessionWebBrowserSessionManager.h`, `ASWebAuthenticationSessionRequest.h`):

| Piece | Where in Aere |
|---|---|
| `ASWebAuthenticationSessionWebBrowserSupportCapabilities` in Info.plist: `IsSupported`, `EphemeralBrowserSessionIsSupported`, `AdditionalHeaderFieldsAreSupported`, `CallbackURLMatchingIsSupported` (all `YES`) | `Aere Browser/Info.plist` |
| No entitlement is needed (none is documented; the app is not sandboxed) | — |
| Set `ASWebAuthenticationSessionWebBrowserSessionManager.shared.sessionHandler` once at startup | `AppSignInCenter.install`, called first thing in `applicationWillFinishLaunching` (before any window is restored) |
| `wasLaunchedByAuthenticationServices`: the system launched the browser only for a sign-in | `AppSignInCenter.launchedForSignIn` → `AereAppController.launch` keeps the last session's windows back |
| `begin(_:)` / `cancel(_:)` per request (`uuid` identifies it) | `AppSignInSessionHandler` → `AppSignInCenter.begin` / `cancel(requestID:)` |
| Watch every main-frame navigation for `request.callback.matchesURL` (macOS 14.4+), or the old `callbackURLScheme`; complete with the whole URL | `WebKitTab.mainFrameAddressTaker` → `AppSignInWindowController.take` |
| `cancelWithError` when the person closes the window or it fails | `AppSignInFinish.cancel` with `ASWebAuthenticationSessionError(.canceledLogin)` |
| `shouldUseEphemeralSession`: use no existing browsing data and keep nothing afterwards | a throwaway incognito `TabProfile` → `WKWebsiteDataStore.nonPersistent()`, released when the slip closes |
| `additionalHeaderFields` (14.4+): on the first request only, never over the browser's own headers | `AppSignInHeaders.allowed` + `WebKitTab.load(_:fromExtension:headers:)` |

## How it works

`Aere Browser/Features/AppSignIn/`:

- **`AppSignInRequest.swift`**: `AppSignInRequesting` (the request behind a protocol, so tests drive the whole flow with a
  fake), `SystemAppSignInRequest` (the real one), `AppSignInCallback` (the system's `Callback`, or the old scheme
  compared without case; a web scheme like `https` is never a callback by scheme alone), `AppSignInFinish` (answers a
  request **exactly once**: the first of callback / Cancel / closing / the app's cancel / quitting wins, the rest do
  nothing) and `AppSignInHeaders` (drops the browser's own and cache-steering headers: `User-Agent`, `Cookie`, `Host`,
  `Accept`, `Accept-Charset`, `Accept-Encoding`, `Accept-Language`, `Cache-Control`, `Pragma`, `Priority`, `Origin`,
  `Referer`, `Connection`, `Content-Length`, `TE`, `Transfer-Encoding`, `Upgrade`, `Sec-*`, `Proxy-*`, `If-*`, and any
  name that isn't a plain token or value with a control character; `Authorization` and the app's own `X-…` pass).
- **`AppSignInCenter.swift`**: the handler macOS calls and the list of open slips (one per request; several apps can sign
  in at once, a repeated request is ignored). A request that arrives while the store is still opening waits and gets its
  slip from `workspaceDidOpen`. `begin` / `cancel` run at once on the main thread and keep their order from other
  threads; a cancel that still overtakes its begin is remembered, so that begin opens nothing. Quitting answers every
  open or waiting request "cancelled" (`cancelAll` in `prepareForTermination`: windows get no close on quit). Only the
  kind of answer is logged, never the callback address (it can hold a one-time code). Only an http(s) page is opened: anything else is cancelled with
  `.presentationContextInvalid`. The slip's profile is the front normal browser window's Space, else the default Space,
  never a hidden profile (the Agent profile) and never a private window's, so a site the person is already signed in to
  (Google, GitHub…) is reused.
- **`AppSignInWindowController.swift`**: the slip (an `NSPanel` that never becomes the main window) and its pop-ups. Its tab
  is an ordinary `WebKitTab` (content blocking, privacy rules, HTTPS-First, Passwords autofill, permission prompts and
  the HTTP sign-in sheet all apply) with no sidebar row, no History entries and no agent control. Ways out:
  - the page reaches the callback (link, script, form, server redirect, a redirect WebKit didn't put through the
    policy callback, or a load WebKit refused as an unsupported URL) → `complete(withCallbackURL:)`, the navigation is
    cancelled (the callback page is never loaded), the slip closes on the next turn of the run loop;
  - **Cancel**, ⌘W or closing the window → `.canceledLogin`. Esc stays the page's (a site's menu, an autofill list,
    stopping a load) and never ends a sign-in;
  - the app or macOS cancels → the slip closes, no second answer.
- **Pop-ups**: a sign-in page's `window.open` (Google's or Apple's own sign-in windows, which report back through
  `window.opener`) opens as a small window of the slip, with its opener kept. The callback is watched in it too; a pop-up
  that calls `window.close()` closes itself only; all pop-ups close with the slip.
- **Requesting app**: `ASWebAuthenticationSessionRequest` doesn't say which app asked. The title therefore names the
  site, and a hint under it says only what is certain: which app was in front when the request came ("Started while Slack
  was in front. Aere can't tell which app asked."; none when that was Aere). The title follows the site on screen, the
  site row and lock read like the address pill (the page on screen, its real security), a pop-up's title is "Sign-in
  window: <site>" (never the page's own title), and there is no "Visit anyway" past a bad certificate (nightly
  2026-12-15, SEC-W1 to W3). For a normal (non-private) session macOS has already asked the person
  "“App” wants to use “site” to sign in"; a private session skips that alert.
- **A launch only for a sign-in** (`wasLaunchedByAuthenticationServices`): Aere shows only the slip. The last session's
  windows are kept (`AereAppController.windowsHeldForSignIn`) and come back with the first normal window the person asks
  for: ⌘N / `openBrowserWindow`, the Dock icon (a slip open on its own counts as no window), or a link Air Traffic
  Control routes to a Space (`openTab(url:inSpace:)`). A link that opens in Paper Plane leaves them held. Every save
  while they are held writes them together with the open windows, so they are never lost (agent background windows or
  a quit included).

### Changes outside the folder

- `Engine/WebKitTab.swift`: `mainFrameAddressTaker` (asked first in `decidePolicyFor`, in
  `didReceiveServerRedirectForProvisionalNavigation` and in `didFailProvisionalNavigation`), `load(_:fromExtension:headers:)`
  and the first main-frame redirect of a load with extra headers loaded again without them (#2200; the first decision
  is the headed request itself and is left alone; a commit or failure without a redirect ends the watch).
- `Aere_BrowserApp.swift`: `install` in `applicationWillFinishLaunching`, `workspaceDidOpen` after the store opens,
  `cancelAll` on quit, the held windows (`restoreWindowsHeldForSignIn` from `openBrowserWindow`, `openTab(url:inSpace:)`
  and the Dock icon; `saveWindowSession` keeps them).

### Limits

- Web extensions run in the slip as in any tab (a password manager's autofill works). In a private sign-in they use
  Aere's private extension controller; an extension can still write to its own storage, so "no cookies or site data are
  kept" is about website data, not about what an extension chooses to keep.
- The title can't name the app that asked (the API doesn't say); see "Requesting app".

## Tests

- **Unit** (`Aere BrowserUnitTests/AppSignIn/AppSignInUnitTests.swift`): callback matching for a custom scheme (case, near
  misses `myapp2:` / `my-app:` / the scheme as a host / in a query), an https host + path (case, longer / shorter path,
  another host, a look-alike host, a subdomain, another scheme), the old scheme form never matching a web scheme or an
  empty one; exactly-once answering in both orders; the header filter (CR LF, browser and cache headers); the title and
  hint; the launch-hold rule.
- **E2E** (`Aere BrowserE2ETests/Features/AppSignInE2ETests.swift`, fake request on the fixture server):
  `testSignInEndsAtTheCallbackByRedirectScriptAndPath` (302 to a custom scheme, a script redirect, an http(s) callback
  path whose page is never requested; the slip's title, site, own tab, no agent control, the person's profile; no browser
  window opened), `testCancelCloseSystemCancelAndSeveralAtOnce` (Cancel, closing, ⌘W → `.canceledLogin` once, Esc
  doesn't end it; quitting cancels open and waiting ones; a cancel overtaking its begin; three at once, the app cancelling
  one; a request before the store opened; a `file:` page refused), `testPopupOfTheSignInPageKeepsItsOpener` (real click →
  pop-up window with `window.opener`, the opener finishing closes both; the callback reached in the pop-up's own page),
  `testPrivateSignInUsesItsOwnStoreAndKeepsNothing` (normal: profile cookies sent, persistent store; private:
  non-persistent store, no profile cookies, its cookie never reaches the profile), `testExtraHeadersOnTheFirstRequestOnly`
  (`Authorization` + an `X-` header on the first request, neither on the cross-origin redirect target, `User-Agent` not
  replaced), `testLaunchForASignInHoldsWindowsUntilAsked` (only the slip shows; ⌘N and a link routed to a Space each
  restore the held windows).
- **Play-test** (below): the real app with real clicks and keys, a sign-in injected by a Debug-only launch argument.
- **Owed hand test:** Aere as the default browser and a real app's `ASWebAuthenticationSession` (macOS routing to Aere,
  `wasLaunchedByAuthenticationServices`, the system's own request object). Setting the default browser shows a system
  prompt, so it waits for a person.

## Play-test (2026-12-14)

The play-test copy (`tools/playtest/pt`) driven with real pointer clicks and keys, against local pages
(`127.0.0.1`). The sign-in comes from a Debug-only launch argument that hands `AppSignInCenter.begin` a request like the
system's and logs how it was answered (`#if DEBUG`, `beginPlaytestRequest` in `AppSignInCenter.swift`):

```
pt start -- --app-sign-in-playtest=<page> [--app-sign-in-callback=<scheme>] [--app-sign-in-private]
            [--app-sign-in-with-windows] [--app-sign-in-log=<file>]
```

It behaves as a launch for a sign-in (windows held) unless `--app-sign-in-with-windows`. Results:

| Flow | What was done | Result |
| --- | --- | --- |
| Server redirect | Continue → `302` to `aereplay://done?code=abc123&state=xyz` | Window closed, `COMPLETED` with the full URL |
| Script redirect | Continue → `location.href = "aereplay://done?code=js123"` | Window closed, `COMPLETED` with the full URL |
| "Sign in with" pop-up | Sign in with Play ID → pop-up window (`window.opener` set) → Allow → opener goes to the callback | Both windows closed, `COMPLETED …?via=popup&code=pop123` |
| Cancel / ⌘W | Clicked Cancel; pressed ⌘W | `CANCELLED 1` (`.canceledLogin`) each, window closed |
| Esc | Pressed Esc | Nothing: the sign-in stays open (Esc belongs to the page) |
| Normal sign-in | Launch with kept data | The profile's cookie from the last sign-in is sent |
| Private sign-in | Fresh data, `--app-sign-in-private`, Continue (page sets a cookie), then a normal sign-in | "Private sign-in" note shown; no cookie sent either time, so nothing was kept |
| Launch for a sign-in | Default launch | Only the sign-in window; after it ends, the Dock icon brings back a browser window |
| Already has windows | `--app-sign-in-with-windows` | The sign-in window opens over the browser window |

Found and fixed during the play-test: the site line was cut short ("127.0.…"), and a sign-in that arrived during launch
opened under the launch's own windows (lesson #2205; its page looked blank because WebKit doesn't paint a covered page).

Screenshots: `docs/screenshots/sign-in-slip/` (`sign-in-window.png`, `private-sign-in.png`, `pop-up.png`).
