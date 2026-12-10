# Adblock Engine, Floating Miniplayer, WebExtensions Parity, and Floating Sidebar Hide (2026-12-08)

Summary of the 2026-12-08 round covering four items merged onto `main`:
1. **Upgraded native content blocking (`b07ecdf`)** — `AdguardTeam/SafariConverterLib` (`4.3.2`, `ContentBlockerConverter`), vetted `.page`-world scriptlets, isolated-world ExtendedCss, `$removeparam` navigation cleaning, instant per-site allowlist without filter-shard recompiles, upgraded runtime filter lists & custom subscriptions UI.
2. **Arc-style floating video miniplayer (`331c472`)** — borderless floating `MiniplayerPanel` (`NSPanel`), live `WKWebView` reparenting with fixed desktop viewport scaled via `CALayer`, DOM `<video>` isolation + ancestor style restoration, two-finger trackpad pan/throw with multi-monitor corner snapping, pinch-to-resize with corner-anchor preservation, and Scribble hover HUD.
3. **Floating collapsed-sidebar hide animation fix (`626e4df`)** — explicit Core Animation `transform.translation.x` slide-out on `[floatingShadow, sidebar, header, resizeHandle]` with mid-slide reversal and generation-guarded completion.
4. **WebExtensions parity (`56ed4fd`)** — `webkit-extension://` tabs/options, `commands` / `contextMenus` / `windows.create` / full `WKWebExtensionTab` parity, Chrome Web Store + Firefox AMO (`.xpi`) one-click install & background auto-updates (schema v20), and unpack-time `ExtensionManifestNormalizer` + `sendNativeMessage` shims (`sidePanel`, `offscreen`, `identity`, `notifications`, permission-gated `NativeMessagingHosts`).

---

## 1. Phase 0 Shared Seams (`a9fe7cb`)

- Linked `AdguardTeam/SafariConverterLib` (`4.3.2`, product `ContentBlockerConverter`) in `Aere Browser.xcodeproj/project.xcproj` (`Package.resolved` tracked) and added `-skipPackagePluginValidation` to `tools/e2e.sh` and `tools/make-aere-browser-dmg.sh` for the package's `GenerateVersion` build plugin.
- Added SQLite **schema v20** (`AereStore.swift`, `StoreRecords.swift`): nullable `crx_id`, `source_store`, `update_url`, and `side_panel_path` columns on `extensions` (idempotently checked against `pragma_table_info('extensions')`).
- Added `ContentBlockingRuntimeHook` (removed in the 2026-12-08/09 overnight round, #1016) and `ExtensionRuntimeHook` (removed 2026-12-09: `WebContentServices` calls its `ExtensionManager` directly) protocols in `Engine/WebKitTabEngine.swift` auto-wired in `WebContentServices.init`, plus `webkit-extension` scheme & configuration swapping in `WebKitTab.swift`, `$removeparam` navigation hook, context-menu item appending, keyboard command interception and `presentExtensionSidePanel` / `focusWindowForExtension` in `BrowserWindowController.swift`, `TabPaneView.attach` `CATransform3DIdentity` reset, and `AutoPictureInPicture` host callbacks (`onJumpToTab`, `onRestoreTabView`, `hostWindowProvider`, `enterManual`, `exitManual`, `tearDownAll`).

## 2. Upgraded Native Content Blocking (`b07ecdf`)

- **Converter (`Engine/FilterLists.swift`, `Engine/ContentBlocker.swift`)**: Replaced the custom ABP subset parser with `ContentBlockerConverter` (`SafariVersion.autodetect()`, `advancedBlocking: true`), batching at 40k lines to avoid `SafariCbBuilder`'s 150k single-call ceiling while preserving `#@#` and `$badfilter` across batches, and sharding under 50k rules per `WKContentRuleList`.
- **Vetted scriptlets (`Features/ContentBlocking/ScriptletCatalog.swift`)**: Static allowlist of 8 vetted scriptlets (`set-constant`, `json-prune`, `abort-on-property-read`, `abort-current-inline-script`, `no-setTimeout-if`, `trusted-replace-fetch-response`, `remove-attr`, `remove-class`) with uBO/AdGuard aliases, injected in `.page` world at `.atDocumentStart` for matched hosts with `JSONSerialization`-escaped arguments. Raw `#%#` JS rules are rejected unconditionally.
- **ExtendedCss (`Features/ContentBlocking/ExtendedCssEngine.swift`)**: Runs in isolated `WKContentWorld.world(name: "aere-adblock-css")` for `:has-text`, `:contains`, `:-abp-has`, `:-abp-contains`, `:upward`, `:style`, `#$#`, `#$?#`, `:remove`, `:matches-css`. Byte-level CSS scanner strips `/* ... */` comments and decodes hex escapes before rejecting `url(`, `image-set(`, `-webkit-image-set(`, `expression(`, and `@import`.
- **`$removeparam` (`Features/ContentBlocking/RemoveParamEngine.swift`)**: Cleans tracking query parameters on main-frame `http`/`https` navigations (`decidePolicyFor`), supporting exact, regex, negated, domain-scoped, `$important`, `$badfilter`, and `@@` rules, with redirect-loop protection.
- **Instant per-site allowlist & runtime lists (`FilterListManager.swift`, `ContentBlockingSettings.swift`, `ContentBlockingCard.swift`)**: Shared filter shards compile once instead of per-profile recompiles on site toggles (`applyBlocking` skips attaching shards/scripts on allowlisted origins). Default runtime HTTPS sources: `uBlock filters`, `uBlock Quick Fixes` (24 h refresh), `EasyList`, `EasyPrivacy`, `Peter Lowe's List` (on by default), plus optional `AdGuard Base` and `Fanboy Annoyances` (off by default) and up to 20 custom HTTPS subscription URLs. Runtime filter lists default ON for fresh real-app launches and OFF under XCTest (`meta[content_blocking_filter_lists]`).
- **Tests (`ContentBlockingE2ETests` + `Features/ContentBlocking/*.swift`)**: 21/21 passing (17 new tests).

## 3. Arc-Style Floating Video Miniplayer (`331c472`)

- **Floating panel & DOM isolation (`Features/Media/MiniplayerPanel.swift`, `MiniplayerController.swift`, `AutoPictureInPicture.swift`)**:
  - Borderless `.nonactivatingPanel` `NSPanel` (`.floating` in production, `.normal` + `orderBack(nil)` under XCTest) with `[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]`, Scribble rough rounded outline + hard checker shadow.
  - Reparents the background tab's live `WKWebView` at a fixed desktop viewport (`960 × round(960 / aspect)`) scaled purely via `CALayer.transform` so responsive players and ABR quality never drop to mobile sizes.
  - Isolates the target `<video>` in the `aere` content world (`position: fixed; inset: 0; z-index: 2147483647`), neutralizing ancestor containing blocks (`transform`, `translate`/`rotate`/`scale`, `filter`, `backdrop-filter`, `perspective`, `contain`, `will-change`, `container-type`, `position: fixed/sticky`) and restoring all inline styles and scroll offsets cleanly on return.
  - Sets `WebKitTab.isHostedInMiniplayer` (preventing hibernation), watches `documentSerial` to auto-dismiss if the tab navigates away, hands audio cleanly back to the sidebar `MediaControlsView` on `X` close, and preserves optional macOS native PiP fallback via `aere.media.useNativePiP` (default `false`).
- **Gestures & Scribble hover HUD (`MiniplayerGestures.swift`, `MiniplayerPanel.swift`)**:
  - `scrollWheel(with:)` distinguishes precise trackpad panning from discrete scroll wheel (mapped to volume), ignores inertial `momentumPhase` drift, computes 50 ms release velocity, projects `targetCenter = center + velocity * 0.18`, selects the nearest multi-monitor `NSScreen.visibleFrame` corner with 16 pt inset, and springs into place (with elastic edge rubber-banding).
  - `magnify(with:)` resizes smoothly within `[240 pt, floor(0.65 * visibleFrame.width)]` locked to video aspect ratio, pinning the outer docked corner when docked or preserving the pointer anchor when floating.
  - Single-finger click-drag uses the same corner snapper; double-click jumps back to the source tab/Space.
  - Hover HUD (`NSTrackingArea` `.activeAlways`) provides Play/Pause, Skip −15s / +15s, live interactive scrub bar, Mute, Back to Tab, and Close, with compact layout fallbacks down to 240 pt width.
- **Tests (`MediaE2ETests` + `Features/Media/*.swift`)**: 19/19 passing (15 new tests) + 2 cross-feature PiP/SpaceSwitch tests passing.

## 4. Floating Collapsed-Sidebar Hide Animation (`626e4df`)

- Replaced legacy `NSAnimationContext.runAnimationGroup` + `allowsImplicitAnimation` around `layoutSubtreeIfNeeded()` in `BrowserRootView.setSidebarRevealed(_:)` with explicit `CABasicAnimation(keyPath: "transform.translation.x")` on layer-backed `[floatingShadow, sidebar, header, resizeHandle]`.
- Keeps all four chrome views visible throughout slide-out (`applyChromeVisibility` checks `slidesInFlight > 0`), samples `layer.presentation()` on mid-slide reversal for zero-jump hover-back, guards completion with `slideGeneration` + safety timer, and matches `AereMotion.Timing.floatingHide` to `0.15 s` with `AereMotion.Curve.fastStart`.
- **Tests**: 38/38 passing (`SidebarCollapseE2ETests`, `SidebarLayoutE2ETests`, `MotionE2ETests`).

## 5. WebExtensions Parity (`56ed4fd`)

- **Core `WKWebExtension` parity (`Features/Extensions/ExtensionManager.swift`)**: Conformed `ExtensionManager` to `ExtensionRuntimeHook` (`context.webViewConfiguration` for `webkit-extension://` tabs/options, `extensionMenuItems`, `performCommand`); added `openOptionsPageFor`, `openNewWindowUsingConfiguration` (with frame clamping and incognito/profile isolation), `openNewTabUsing` index/pin/mute support, `#if DEBUG` `isInspectable = true`, `BrowserWindowController.focus(for:)` → `focusWindowForExtension()`, and full `WKWebExtensionTab` methods (`pendingURL`, `isPinned`/`setPinned`, `isPlayingAudio`, `isMuted`/`setMuted`, `zoomFactor`/`setZoomFactor`, `goBack`, `goForward`, `duplicate`, `close`).
- **Dual-store installs & auto-updates (`ExtensionStoreSupport.swift`, `ExtensionUpdater.swift`, `ExtensionPackage.swift`, `CRXVerifier.swift`, `ExtensionRegistry.swift`, `ExtensionCards.swift`)**:
  - Added Firefox AMO `.xpi` unpacking + v5 API metadata/download alongside CRX3 (`ChromeWebStore.prodVersion = "136.0.0.0"`), persisted schema v20 store/update/side-panel metadata.
  - Isolated-world (`aere-extension-store`) `WKUserScript` + `WeakExtensionStoreHandler` injects `"Add to Aere"` on `chromewebstore.google.com` and `addons.mozilla.org`.
  - Background `ExtensionUpdater` polls Omaha XML (`response=updatecheck`, DTD-entity guarded) and AMO v5, refuses downgrades/version lies, and swaps unpacked folders atomically in place while preserving `record.id`, `record.directory`, and `chrome.storage`.
  - Added Check for Updates and curated Recommended Extensions section to `ExtensionCards`.
- **Unpack-time shims & Native Messaging (`ExtensionManifestNormalizer.swift`, `ExtensionShimBridge.swift`, `NativeMessagingHostBridge.swift`)**:
  - `ExtensionManifestNormalizer` wipes forged `_aere_meta.json`/`_aere_shim.js` on unpack, strips incompatible CWS/AMO keys, leaves simple extensions untouched, and injects `_aere_shim.js` into MV3 service workers, MV2 scripts, and HTML pages.
  - `ExtensionShimBridge` (`com.aere.internal.shim`, rejected for unshimmed/forged callers) bridges `chrome.sidePanel` (`presentExtensionSidePanel`), `chrome.offscreen` (headless `1×1` `WKWebView`), `chrome.identity` (`getRedirectURL`, ephemeral `launchWebAuthFlow` with redirect-origin validation), and `chrome.notifications` (machine-safe recording sink under tests).
  - `NativeMessagingHostBridge` validates host manifests (symlink containment, regular file, 1 MiB cap, `allowed_origins`, explicit original `nativeMessaging` permission) and runs length-prefixed JSON stdio processes for `sendNativeMessage` and `connectNative` with `SIGTERM` → `SIGKILL` teardown.
- **Tests (`ExtensionsE2ETests` + `Features/Extensions/*.swift`)**: 34/34 passing (28 new tests).

## 6. Verification & Untested Items

- **Full E2E suite on `main` (`56ed4fd`, `tools/e2e.sh`)**: **711 total, 632 passed, 0 failed, 79 opt-in skipped**, 0 WebKit data stores left.
- **`tools/ai-guard.sh`**: passed (`ok`).
- **Untested in headless E2E**: Live external CDN filter-list fetches (`uAssetsCDN`, `easylist.to`, `pgl.yoyo.org`, `filters.adtidy.org`, `secure.fanboy.co.nz`), live external Chrome Web Store / Firefox AMO / Omaha network endpoints, `SystemExtensionNotificationSink` delivery, real physical trackpad ergonomics / multi-monitor compositing for `MiniplayerPanel` and floating sidebar, and Release `.dmg` build.
