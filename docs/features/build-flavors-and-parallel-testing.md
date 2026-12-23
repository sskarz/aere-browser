# Build Flavors (Dev / Release) and Parallel E2E Runs

Approved by the owner on 2026-12-03. Two infrastructure changes, no new browser features:

- **A. Dev / Release split.** Two apps that macOS treats as different apps, with fully separate data.
- **B. Parallel-safe E2E runs.** Several `xcodebuild test` runs (for example one per worktree) can run at once without touching each other's data.

---

## A. Two build identities

| | Release | Dev |
|---|---|---|
| App name (`CFBundleName`, `CFBundleDisplayName`, file name) | `Aere Browser` / `Aere Browser.app` | `Aere Browser Dev` / `Aere Browser Dev.app` |
| Executable | `Contents/MacOS/Aere Browser` | `Contents/MacOS/Aere Browser Dev` |
| Bundle id | `com.sanskarthapa.Aere-Browser` (unchanged) | `com.sanskarthapa.Aere-Browser.dev` (+ `.slotN` for a test slot) |
| Icon set | `AppIcon` | `AppIconDev` (the same icon with a "DEV" sash) |
| Built by | `tools/make-aere-browser-dmg.sh` (Release configuration) | the Debug configuration (Xcode runs, the E2E test host, `tools/e2e.sh`) and `tools/install-dev.sh` (an optimized Release-configuration build with the Dev identity) |
| Swift module | `Aere_Browser` | `Aere_Browser` (pinned with `PRODUCT_MODULE_NAME`, so `@testable import Aere_Browser` is unchanged) |

### Mechanism: one build setting, `AERE_FLAVOR`

All of it hangs off one user-defined build setting in `Aere Browser.xcodeproj/project.xcproj`. Everything else is looked up from it with nested expansion (`$(NAME_$(AERE_FLAVOR))`):

```text
project level:
  AERE_FLAVOR[config=Debug]   = dev
  AERE_FLAVOR[config=Release] = release
  AERE_BUNDLE_SUFFIX          = ""                     (a test slot sets .slotN on the command line)
  AERE_BUNDLE_ID_dev          = com.sanskarthapa.Aere-Browser.dev$(AERE_BUNDLE_SUFFIX)
  AERE_BUNDLE_ID_release      = com.sanskarthapa.Aere-Browser
  AERE_APP_NAME_dev           = Aere Browser Dev
  AERE_APP_NAME_release       = Aere Browser
  AERE_APP_NAME               = $(AERE_APP_NAME_$(AERE_FLAVOR))
  AERE_APP_ICON_dev           = AppIconDev
  AERE_APP_ICON_release       = AppIcon

"Aere Browser" target:
  PRODUCT_BUNDLE_IDENTIFIER          = $(AERE_BUNDLE_ID_$(AERE_FLAVOR))
  PRODUCT_NAME                       = $(AERE_APP_NAME)
  PRODUCT_MODULE_NAME                = Aere_Browser
  INFOPLIST_KEY_CFBundleDisplayName  = $(AERE_APP_NAME)
  ASSETCATALOG_COMPILER_APPICON_NAME = $(AERE_APP_ICON_$(AERE_FLAVOR))

"Aere BrowserE2ETests" target:
  PRODUCT_BUNDLE_IDENTIFIER = com.sanskarthapa.Aere-BrowserE2ETests$(AERE_BUNDLE_SUFFIX)
  TEST_HOST                 = $(BUILT_PRODUCTS_DIR)/$(AERE_APP_NAME).app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/$(AERE_APP_NAME)
```

Why this way:
- **Configurations already mean the right thing.** Debug is what Xcode runs and what tests build, so it is Dev. Release is what the `.dmg` ships, so it is Release. There is no third configuration to keep in step.
- **One override switches the identity.** `install-dev.sh` builds `-configuration Release AERE_FLAVOR=dev`: optimized code with every Dev name. The `.dmg` script passes `AERE_FLAVOR=release` explicitly and then checks the bundle id, so a mistaken environment can't ship a Dev build.
- **The product is renamed, not just the display name.** `CFBundleName` (the menu-bar app name, "About …", "Quit …") cannot be set from `Info.plist` while `GENERATE_INFOPLIST_FILE = YES`: the generated `CFBundleName = $(PRODUCT_NAME)` wins over the file (tried: the file's `CFBundleName` and an `INFOPLIST_KEY_CFBundleName` setting are both ignored; lesson #181). So `PRODUCT_NAME` follows the flavor, `PRODUCT_MODULE_NAME` is pinned, and `TEST_HOST` uses `$(AERE_APP_NAME)`. Release paths (`Build/Products/Release/Aere Browser.app`) are unchanged.

`Aere Browser/Info.plist` adds two keys the app reads at runtime:

```xml
<key>AereBuildFlavor</key>  <string>$(AERE_FLAVOR)</string>         <!-- dev / release -->
<key>AereBundleSuffix</key> <string>$(AERE_BUNDLE_SUFFIX)</string>   <!-- "" / .slot2 -->
```

The camera, microphone and location usage strings now start with `$(AERE_APP_NAME)`, so macOS's prompts name the right app.

### `AereBuildIdentity` (`Aere Browser/AereBuildIdentity.swift`)

One small `nonisolated` value type. `AereBuildIdentity.current` reads `Bundle.main` (under XCTest that is the host app, not the test bundle). It holds:
- `flavor`: from `AereBuildFlavor`. Without the key, the Release id means `.release` and anything else means `.dev`, so an unknown build never writes into the Release app's folders.
- `bundleIdentifier`, `bundleSuffix` (validated: empty, or `.` + letters/digits/dots/hyphens, ≤ 32 characters, no `..`), `slot` (`slot2` or nil).
- Derived names:

| Property | Release | Dev | Dev slot 2 |
|---|---|---|---|
| `appName` | Aere Browser | Aere Browser Dev | Aere Browser Dev |
| `shortName` (default-browser buttons) | Aere | Aere Browser Dev | Aere Browser Dev |
| `storageFolderName` (under Application Support) | `Aere Browser` | `Aere Browser Dev` | `Aere Browser Dev slot2` |
| `keychainServicePrefix` | `com.sanskarthapa.Aere-Browser.passwords.` | `com.sanskarthapa.Aere-Browser.dev.passwords.` | `com.sanskarthapa.Aere-Browser.dev.slot2.passwords.` |
| `testNamePrefix` (test defaults suites, test pasteboards) | the bundle id | the bundle id | the bundle id |

### What is separated, and how

| Data | Where | Separated by |
|---|---|---|
| SQLite store, extensions, content-rule list store, favicons, Downloads under tests | `~/Library/Application Support/<storageFolderName>/` (tests: `/tmp/aere-uitest-<uuid>/`) | `AereLaunchOptions.parse` now uses `AereBuildIdentity.current.storageFolderName` (it was the literal "Aere Browser") |
| WebKit data stores (cookies, local storage, IndexedDB, caches of each profile) | `~/Library/WebKit/<bundle id>/WebsiteDataStore/<uuid>` | bundle id (WebKit) |
| WebKit's default content-rule list folder | `~/Library/WebKit/<bundle id>/ContentRuleLists/` | bundle id (WebKit) |
| UserDefaults (`AereSettings`, onboarding flags, window frames) | `~/Library/Preferences/<bundle id>.plist` | bundle id (Foundation) |
| Test UserDefaults suites | `<bundle id>.uitest.<storage id>` | bundle id prefix (was the literal Release id) |
| Saved passwords | login keychain, service `<keychainServicePrefix><profile uuid>`, description "`<appName>` password" | `KeychainPasswordStore.servicePrefix = AereBuildIdentity.current.keychainServicePrefix` |
| Notification permission, Now Playing, TCC grants (camera, mic, location), saved window state, URL cache, HTTP cookies outside WebKit | system services | bundle id (macOS) |
| Test pasteboards | `<bundle id>.test-passwords.<storage id>`; Little Arc `<bundle id>.test.<uuid>` (released when the panel closes) | bundle id + a unique id. Little Arc's was a fixed name shared by every run, lesson #182 |
| Test data-store ledger | `/tmp/aere-test-datastores-<bundle id>.txt` | bundle id (was `/tmp/aere-test-datastores.txt`, lesson #180) |

Left as they are, on purpose:
- **`os.Logger` subsystems** (`com.sanskarthapa.Aere-Browser`): logs only, not storage. Filter Console by process name to tell the apps apart.
- **The sidebar drag type** `com.sanskarthapa.aere.sidebar-item`: it carries an item UUID. A drop from one app into the other finds no such item and does nothing.
- **`CFBundleURLTypes` (http, https):** both apps can be chosen as the default browser. macOS keeps one default by bundle id.
- **`~/Downloads`:** the user's folder. Both apps download there outside tests.

### Default browser in Dev

The Dev build keeps the button and names itself, so it is clear which app becomes the default:
- Settings: "Make Aere Browser Dev Your Default Browser"; after a press: "Asked macOS to make Aere Browser Dev the default. Confirm in its dialog." (shorter than the Release note so it fits the 480-pt pane).
- Onboarding's Customize step: "Make Aere Browser Dev your default browser", with the same note.
- Release keeps "Make Aere Your Default Browser" / "Make Aere your default browser" and its note word for word.

Hiding it was rejected: the owner may want to try the Dev build as the default for a while, and the request still goes through macOS's own confirmation.

### Telling the apps apart

- The menu bar, Dock, Finder, Spotlight, About panel and Activity Monitor say "Aere Browser Dev".
- The icon has an ink sash across the bottom-right corner with "DEV" written on it in paper, followed by a small red text cursor (the mark's one red). At 16 and 32 px only the sash is drawn, because letters would be unreadable.
- Settings shows a small grey label to the right of the title: "Dev build · com.sanskarthapa.Aere-Browser.dev" (`aere.settings.buildLabel`). It is hidden in Release.

The icon is drawn by `tools/make-aere-browser-icon.swift` (`devSash(small:tile:)`), which now writes both `AppIcon.appiconset` (byte-identical to before) and `AppIconDev.appiconset`, plus `brand/logo-dev-1024.png` for reference. Never hand-edit either set; rerun `tools/make-aere-browser-icon.sh`.

---

## B. Parallel-safe E2E runs

### What used to be shared

Two simultaneous `xcodebuild test` runs used to share:
1. **The bundle id**, so they shared `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/`, the default UserDefaults domain and the caches.
2. **The ledger `/tmp/aere-test-datastores.txt`.** Each test class's `setUp` removed every listed store not opened by its own process (#107). That would include the other run's live stores, deleting a profile's data under a running test.
3. **`-derivedDataPath /tmp/aere-dd`**: both builds would write the same products.
4. **Little Arc's test pasteboard**, a fixed system-wide name (`com.sanskarthapa.Aere-Browser.test`).
5. **`/tmp/aere-e2e-snapshots/`**: the same class in two runs overwrote the same PNGs.

### Slots

A slot is a number given to `tools/e2e.sh --slot N`:

| | Default (no `--slot`) | `--slot N` |
|---|---|---|
| `AERE_BUNDLE_SUFFIX` | empty | `.slotN` |
| App bundle id | `com.sanskarthapa.Aere-Browser.dev` | `com.sanskarthapa.Aere-Browser.dev.slotN` |
| E2E bundle id | `com.sanskarthapa.Aere-BrowserE2ETests` | `com.sanskarthapa.Aere-BrowserE2ETests.slotN` |
| Derived data | `/tmp/aere-dd` | `/tmp/aere-dd-slotN` |
| WebKit stores | `~/Library/WebKit/com.sanskarthapa.Aere-Browser.dev/WebsiteDataStore/` | `~/Library/WebKit/com.sanskarthapa.Aere-Browser.dev.slotN/WebsiteDataStore/` |
| Ledger | `/tmp/aere-test-datastores-com.sanskarthapa.Aere-Browser.dev.txt` | `/tmp/aere-test-datastores-com.sanskarthapa.Aere-Browser.dev.slotN.txt` |
| Snapshots | `/tmp/aere-e2e-snapshots/` | `/tmp/aere-e2e-snapshots-slotN/` |
| Demo video (opt-in) | `dist/onboarding-demo.mp4` | `dist/onboarding-demo-slotN.mp4` |
| Lock | `/tmp/aere-e2e-slot-default.lock` | `/tmp/aere-e2e-slot-slotN.lock` |

Test code reads the per-slot paths from `E2EPaths` (`Aere BrowserE2ETests/Harness/E2EPaths.swift`), which reads `AereBuildIdentity.current.slot`. The ledger lives in the app target (`TestDataStoreLedger`, `Engine/WebKitTabEngine.swift`) because the engine writes it.

### The ledger is also safe within one bundle id

Each line is now `<UUID> <pid>`. Every read-modify-write holds an exclusive `flock` on the file.
- `staleIDs(excluding:)` returns ids that are listed, still on disk, not opened by this process, and whose pid is no longer running (`kill(pid, 0)`; `EPERM` counts as running). A line without a pid (the old format) counts as stale.
- `compact()` keeps a line while its store is on disk, or while another running host owns it. It runs at the start and the end of every test class.

So two hosts with the same bundle id never remove each other's live stores. That covers XCTest's parallel workers and two runs started in one slot by mistake (the slot lock refuses the second one anyway).

### Checked: nothing else is shared

| Item | Why it's per run |
|---|---|
| Fixture server ports | `LocalHTTPFixtureServer` listens on `127.0.0.1:0` and `[::1]:0`; the kernel picks the ports. |
| Session storage | `/tmp/aere-uitest-<uuid>/` (a fresh UUID unless a test passes its own UUID). |
| UserDefaults suites | `<bundle id>.uitest.<uuid>`. |
| Fake browser homes, print/PDF output, extension and upload scratch folders | `/tmp/aere-import-home-<uuid>`, `/tmp/aere-m12b-<uuid>`, `/tmp/aere-m12bqa-<uuid>`, `$TMPDIR/aere-ext-fixtures-<uuid>`, `aere-upload-<uuid>.txt`, `aere-sample-<uuid>.mp4`. |
| `/tmp/aere-no-import-home-<storage id>` | per session. |
| `/tmp/aere-absolute-escape.js` | only ever checked for absence (an unzip must never write it). |
| Password test pasteboard | `<bundle id>.test-passwords.<storage id>`. |
| Notifications, Now Playing, Keychain | never touched under tests (recording sinks / in-memory store). |

### `tools/e2e.sh`

```bash
tools/e2e.sh                                                   # whole E2E target, default slot
tools/e2e.sh -only-testing:"Aere BrowserE2ETests/PasswordsSmokeE2ETests"
tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/AdversarialAddressesE2ETests"
TEST_RUNNER_AERE_REAL_SITES=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/RealSitesE2ETests"
tools/e2e.sh --verbose ...                                     # stream the whole log
```

- It always runs `xcodebuild test -project … -scheme "Aere Browser" -destination platform=macOS -derivedDataPath <slot dd> -resultBundlePath <dd>/Logs/e2e/e2e-<time>.xcresult AERE_BUNDLE_SUFFIX=<suffix>` plus your arguments.
- With no `-only-testing` it adds `-only-testing:"Aere BrowserE2ETests"`.
- It refuses (exit 64):
  - any argument naming `Aere BrowserUITests`;
  - an `-only-testing` outside `Aere BrowserE2ETests`;
  - `-testPlan`, `-xctestrun`, `-only-test-configuration` and `-skip-test-configuration`;
  - an xcodebuild action word.
- One run per slot: a second run in a busy slot exits 75. It warns when more than three runs are going.
- Output:
  - Only failures and the verdict are printed. The full log is `<dd>/Logs/e2e/e2e-<time>.log`.
  - Then the summary from `xcrun xcresulttool get test-results summary`: result, total, passed, failed, skipped, and the first 20 failures.
  - Then the number of WebKit data stores left in the slot's folder (0 after a clean run).
- The exit status is xcodebuild's.

### Faster runs (2026-12-12)

Three ways to spend less time waiting, measured on the Mac mini (M-series, 16 GB, macOS 27, Xcode 27.2) on one build of the same commit:

| Run | Wall time | Failures | Peak swap |
|---|---|---|---|
| Whole suite, 1 worker (the old way) | 44 min 50 s | 2 one-offs | 1.5 GB |
| Whole suite, `--workers 2` | 24 min 1 s | 8 (7 from a shared pointer / screen, 1 known fixture timeout) | 1.5 GB |
| Whole suite, `--workers 3` | 16 min 24 s | 4 (all from a shared pointer) | 1.4 GB |
| Whole suite, `--workers 3` + solo pass (after the review fixes) | 17 min 50 s | 2, both passed alone (one is now a `[solo]` entry in `tools/e2e-expectations.txt`) | 1.1 GB |
| `--build-only`, clean (warm package cache) | 54 s | | |
| `--build-only`, nothing changed | 6 s | | |

On the newer Mac mini (M5 Pro, 15 cores, 24 GB, macOS 27.3, Xcode 27.3), December 2026, whole suite and solo pass:

| Run | Wall time | Failures | Lowest free memory |
|---|---|---|---|
| `--workers 3` | about 19 min | 0 (beta 44) | not measured |
| `--workers 6` | 12 min 17 s | 7, all real | 61% |
| `--workers 8` | 8 min 7 s, 8 min 24 s, 9 min 40 s | 0 | 62% |
| `--workers 10` | 8 min 20 s | 5, all real | 65% |
| Two suites side by side, `--workers 5` each | 15 min 38 s for both | 0 (3 flaky) | 63% |

None of them added swap. Eight is the setting for the full suite: ten is no faster, and two suites side by side take as long as one after the other and make speed-sensitive tests flaky. Don't build during a run with many workers: a compile needs the same memory and processors.

**`--build-only` / `--no-build`.** `--build-only` runs `build-for-testing`; `--no-build` runs `test-without-building` on the products already in the slot's derived data, so several runs (a re-run of the failures, a second class, a parallel run) don't compile again. Every run that compiles now does it as `build-for-testing` followed by `test-without-building` (a plain run too), so a failed compile never reaches the tests. The script removes the stamp before compiling and, only after `** TEST BUILD SUCCEEDED **`, writes `<derived data>/aere-e2e-build.stamp` with the slot's bundle suffix and a fingerprint of the sources (`HEAD`, the uncommitted diff including binaries, and the untracked files under the app, AgentKit, test, project and `aere/` folders). `--no-build` refuses (exit 66) when there is no stamp, when the build was for another slot, or when the sources changed since, so it never tests stale code. A slot is still its own build: the bundle id (`.slotN`) is compiled into the app.

**`--workers N`.** XCTest parallel testing on one build: `-parallel-testing-enabled YES -parallel-testing-worker-count N`. Each worker is another copy of the test host with the same bundle id; the per-session folders and the `<UUID> <pid>` ledger already keep them apart (see "The ledger is also safe within one bundle id"). Classes are the unit XCTest hands out, so the longest class (AgentPaneE2ETests, about 4 to 5 min) sets a floor. A first run in a new build folder can leave a long class for last; the 6-worker run above ended with one class alone for 90 s, and the next run in that folder handed out the long ones first. An even split with one `xcodebuild test-without-building -xctestrun` per worker was tried and dropped: each of those processes took about 1.9 GB, so 8 workers ran out of memory. The limit comes from the Mac's memory: 3 workers on 16 GB, 8 from 24 GB (`AERE_E2E_MAX_WORKERS` changes it). If more than 6 GB of swap is already in use, the run falls back to 1 worker. The workers share one pointer, one key window and one screen, so the `[solo]` tests in `tools/e2e-expectations.txt` (Miniplayer gestures and hover, video full screen, a reader-card click) failed with 2–3 workers every time and pass alone. With `--workers`, those tests are skipped in the parallel pass and run afterwards on one worker (with the retries, one run at a time when suites with `--workers` go side by side) on the same build with the caller's other arguments (their `-skip-testing` included) (a second result bundle, `e2e-<time>-solo.xcresult`; both are summarised and the exit status is non-zero if either failed). Add a test there (with the date and the reason) when it fails only with workers because another host moved the pointer or took the screen.

**`--changed[=<ref>]`.** Runs only the classes `tools/e2e-affected.py` picks for the branch's changes against `origin/main` (committed, staged, unstaged and untracked). A changed test file picks its class (`Foo+Bar.swift` → `Foo`; a fixture → the classes in its folder); an app file picks the classes whose tests name a type it declares or extends, plus the class named after its feature folder; agent plumbing picks the `Agent*` classes. Shared plumbing (project, Info.plist, entitlements, build identity, app delegate, test harness, `tools/e2e.sh`), an app file that maps to no class, and a selection over 60 % of the classes print `ALL`, which runs the whole suite. Types more than a quarter of the classes use (the window controller, the store) don't select on their own. `tools/e2e-affected.py --explain` says why. On the last 8 merged PRs it picked 1 class, 0 (docs only) and `ALL` six times: it helps small fixes, not big feature PRs. It is for review runs; releases always run the whole suite.

**`--timings`.** Prints the 15 slowest classes and 10 slowest tests from the result bundle (test time, not wall time). Every run now also prints its wall time and swap before / after. Note that xcresult counts 1792 tests where XCTest's own log line says 1084 (it counts differently), so compare like with like.

### Flakes, retries and `--verify` (2026-12-14)

Every Aere flake on record passed alone and failed in a long or parallel run. Following DuckDuckGo, Firefox, Ladybird and WebKit (research report "What Aere can learn from how other browsers test"), the runner now tells flaky from broken instead of leaving it to whoever reads the log.

**Retry once, alone, and label it.** After the parallel pass (and the solo pass), every failed test runs once more on one worker, on the same build, with the caller's other arguments. The verdict then lists each failure as `FLAKY` (failed, then passed alone; "known flaky" when it is in `[flaky]`, "NEW flaky" otherwise) or `FAILED` (failed again). Only `FAILED` tests make the exit status non-zero; a flaky result never blocks a merge but always shows. More than 25 failures are a break, not flakes, and aren't retried. `--strict` turns the retry off (any failure fails), for flake hunting and when a release must be clean on the first pass. A run that failed without a failed test (a build or launch error) keeps xcodebuild's status, a failure outside any test (a class's `setUp` / `tearDown`, read from the result's suite nodes) is always `FAILED` and never retried, and a pass whose log shows a host that crashed or never started ("Early unexpected exit", "Restarting after unexpected exit", "never began executing tests") stays failed even when its failed tests pass alone: a crash is never a flake.

**Flake log.** Each failure of a run is appended to `~/Library/Logs/Aere/e2e-flakes.tsv` (`$AERE_E2E_FLAKE_LOG` to change it): time, commit, branch, slot, workers, test, outcome (`flaky`, `flaky-known`, `failed`, `failed-no-retry`), seconds and the first failure line. `tools/e2e.sh --flake-report[=DAYS]` prints the top offenders over the last 7 days (or DAYS) and flags a test that flaked twice or more but isn't in `tools/e2e-expectations.txt`. Run it in the nightly review.

**`--verify[=N]`: a gate for new and changed tests.** Picks the test methods the branch adds or changes against `origin/main` (committed or not, untracked files too; `tools/e2e-support.py changed-tests` maps the diff's lines onto test methods, from the doc comment and attributes above `func test…` to its matching closing brace; a change outside a test method is reported but picks nothing), or the tests named with `-only-testing`. It runs them `N` times in one host (`-test-iterations N -run-tests-until-failure`, default 10, so 10–20 is the gate), then 3 times more while busy loops (`nice -n 10 yes`) load half the cores, the "busy machine" every recorded flake needed (when another slot's run is going it adds no load: that run is load enough, and slowing it on purpose would fill the flake log with its timeouts). It stops at the first failure, never retries, and has a 20-minute cap: the run is stopped like Ctrl-C (and 30 s later killed, test host included), and reaching the cap FAILS the gate (exit 124), because a test that hangs or crawls is what the gate is for and an interrupted run may not record it. Name fewer tests or lower N when many tests changed. `-run-tests-until-failure` stops after the iteration in which a test failed, so with many tests the first failing round still runs all of them once. `--verify` and `--changed` fetch `origin/main` first, since a stale local ref picks tests other PRs already merged. The repeat flags are on the command line because Xcode ignores a test plan's repeat settings with `test-without-building`. It needs a build like `--no-build` does, and runs on one worker.

**One expectations file.** `tools/e2e-expectations.txt` replaces `tools/e2e-solo.txt` and the flaky list that lived in the project's notes (WebKit's TestExpectations, Ladybird's TestConfig.ini). Sections `[solo]`, `[flaky]`, `[slow]`, `[quarantined]`, `[nightly]`, `[ultrawide]`; each line is `<Class>/<testMethod> or <Class> | added | expires or - | reason`. Before every run `tools/e2e-support.py expectations check` refuses (exit 65) an entry whose test or class no longer exists, a duplicate, a line without a reason, a quarantine without an expiry, and an expired quarantine; other expired entries only warn. `[quarantined]` and `[nightly]` tests are skipped (with `-skip-testing`, and the run prints which) unless `--include-quarantined` / `--nightly` is given or the test is named exactly with `-only-testing`. `[slow]` and `[ultrawide]` are information for now (worker balancing; the preflight prints the display size). Firefox's rule applies: a test that turns flaky within 7 days of landing gets its change fixed or reverted, not listed.

**Preflight.** Before a run (not `--build-only`; `--no-preflight` skips it) the script prints the display size, memory available (`kern.memorystatus_level`) and swap, warns about an open Simulator and about Aere test hosts still running when no other run holds a slot lock (it never kills anything), and parks the pointer near the top-left of the main display with `CGWarpMouseCursorPosition` (no event, no Accessibility needed), because Miniplayer pointer tests fail when it sits bottom-right. It leaves the pointer alone while another run is going, since that run's pointer tests may be using it.

**Failure evidence.** `AereE2ETestCase.record(_:)` attaches, at the first issue of a failing test, a PNG of each visible app window (title bar included; AppKit's own drawing, so no Screen Recording permission, and WebKit's content may be blank) and a text view tree: window frame, key / main state, first responder, screen, then every view's type, frame, hidden flag, identifiers, label, and for web views the address, title and loading state, for buttons the title and state, for text the string (`Harness/FailureEvidence.swift`). After the run, `tools/e2e.sh` exports them with `xcresulttool export attachments --only-failures` to `<derived data>/Logs/e2e/e2e-<time>-failures/<result>/`, named `<test>--failure-<n>-<window>.png` and `…-views.txt` from the export's `manifest.json` (`tools/e2e-support.py name-attachments`), so an overnight failure can be read in the morning without Xcode. `AppIdentityE2ETests.testFailureEvidenceHasAWindowPictureAndViewTree` checks the capture.

Recommended:
```bash
tools/e2e.sh --slot 7 --build-only                       # once per change
tools/e2e.sh --slot 7 --no-build --workers 8             # whole suite in ~8 min on the 24 GB Mac mini (3 on 16 GB: ~17 min)
tools/e2e.sh --slot 7 --no-build --changed               # quick review run
tools/e2e.sh --slot 7 --no-build --verify                # before merging new or changed tests
tools/e2e.sh --slot 7 --no-build -only-testing:"Aere BrowserE2ETests/MediaE2ETests"   # re-run one class
```
Use fewer workers when another slot or a release build is running at the same time: every worker is a whole browser, whichever slot it belongs to.

### Before a merge: `--premerge` (2026-12-15)

`tools/e2e.sh --premerge` gives an answer in under 3 minutes once everything is built, and stops itself at 3 minutes (exit 124). In order:

1. **Fixed sleeps:** `tools/check-test-sleeps.sh --against=origin/main` fails when the branch adds any while the count is over the budget. Sleeps already on `main` don't block.
2. **The unit tier** (`tools/unit.sh`), random tab and Space actions and fake-agent tests included. A failure stops here.
3. **The `[premerge]` list** in `tools/e2e-expectations.txt`: 16 WebKit tests and 8 critical flows, about 33 s of test time. Each names its bug class.
4. **The E2E tests this branch changes**, then **those nearest the change** (`tools/e2e-affected.py --rank`: changed test files, then tests of the changed feature folder, then tests naming a changed type, rarer names first), while they fit 80 s on 6 workers by the times in `tools/e2e-times.tsv`, even if the longest class starts last; one class gets at most half of that. On 16 GB, or while another E2E run is going, it is 3 workers.

The unit tier gets at most 2 of the 3 minutes. Its derived data is per slot (`/tmp/aere-dd-unit-slotN`, or `AERE_UNIT_DD`), so two worktrees can run this at once; remove it with the slot's own.

When the change reaches the whole app or the test harness (`tools/e2e-affected.py` says ALL), it says so at the start and at the end: run the full suite before that merge. What else it leaves out it says: changed tests that need a run of their own (`[solo]`, `[nightly]`, no room), and how many tests near the change wait for the nightly run. After a change that moves many times, refresh the file from a full run: `tools/e2e-support.py times <result bundle>...`.

Failures are retried alone as in any run; that retry comes on top of the 3 minutes.

### `tools/install-dev.sh`

```bash
tools/install-dev.sh                      # → ~/Applications/Aere Browser Dev.app
tools/install-dev.sh --dest /some/folder  # → /some/folder/Aere Browser Dev.app
```

1. Builds `-configuration Release AERE_FLAVOR=dev AERE_BUNDLE_SUFFIX= ONLY_ACTIVE_ARCH=YES` into `/tmp/aere-dev-install-dd` (or `$AERE_DEV_DD`).
2. Checks that the built app is `com.sanskarthapa.Aere-Browser.dev` with flavor `dev`, and runs `codesign --verify --deep --strict`.
3. Refuses if a copy at the destination is running.
4. Copies the app with `ditto` to a staging name, then swaps it into place. It never launches the app.

### Releasing

1. `tools/make-aere-browser-dmg.sh` builds Release with `AERE_FLAVOR=release AERE_BUNDLE_SUFFIX=` and checks that `CFBundleIdentifier` is `com.sanskarthapa.Aere-Browser` and `AereBuildFlavor` is `release` before it packages anything.
2. Then follow the existing notarisation steps in docs/development.md and `docs/roadmap.md`: a Developer ID Application identity, `xcrun notarytool submit … --wait`, `xcrun stapler staple`, then upload the `.dmg` to GitHub Releases.
3. The Dev app never ships. If it is installed next to the release, it keeps its own data. Nothing migrates between the two.

---

## Proof runs (2026-12-03)

All runs below used the non-intrusive E2E target only (`tools/e2e.sh`, which always passes `-only-testing:"Aere BrowserE2ETests…"`).

**Two slots at once, pair 1.** Started in the same second:
- `tools/e2e.sh --slot 1 -only-testing:"Aere BrowserE2ETests/NotificationsSmokeE2ETests"`
- `tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/AdversarialAddressesE2ETests"`

The suites overlapped: 18:48:00–18:48:15 and 18:48:00–18:48:39.

| Slot | Bundle id | Result | Data stores left |
|---|---|---|---|
| 1 | `com.sanskarthapa.Aere-Browser.dev.slot1` | 10 / 10 passed | 0 |
| 2 | `com.sanskarthapa.Aere-Browser.dev.slot2` | 11 / 11 passed | 0 |

**Two slots at once, pair 2.**
- Slot 1: `CrossFeatureProfilesE2ETests` + `LittleArcSmokeE2ETests` (extra profiles, the Little Arc pasteboard): 9 / 9 passed, 0 stores left.
- Slot 2: `SettingsAuditE2ETests` + `ProfilesSmokeE2ETests` (the Dev default-browser labels must fit; profile stores created and deleted): 12 / 12 passed, 0 stores left.

**Full suite, default slot** (`tools/e2e.sh`, about 9 minutes):
- First run: 346 tests (342 + 4 new `BuildIdentitySmokeE2ETests`), 320 passed, 25 opt-in skips, **1 failed**: `DesignSystemSmokeE2ETests.testAppIconIsBundledAtFullResolutionWithInkAndCursorRed` looked up `AppIcon` in the Dev host (#184). Fixed; the class then passed 6 / 6.
- Second run (19:03–19:13): **346 tests, 321 passed, 0 failed, 25 opt-in skips**.
- Data stores left in `~/Library/WebKit/com.sanskarthapa.Aere-Browser.dev/WebsiteDataStore/`: 0.

**XCTest parallel workers** (`tools/e2e.sh --slot 3 -parallel-testing-enabled YES -parallel-testing-worker-count 2` on `ProfilesSmokeE2ETests`, `HistorySmokeE2ETests`, `CrossFeatureProfilesE2ETests`):
- Xcode started two Dev hosts with the same bundle id (pids 66905 and 66909) and gave each whole classes.
- 19 / 19 passed, 0 stores left. The pid-aware ledger (#180) is what makes this safe; before it, the second host's class `setUp` would sweep the first host's live stores.
- **Not adopted.** The two workers share one bundle id, so they share the default UserDefaults domain, WebKit's default content-rule-list folder and the slot's snapshot folder. This was one small sample. Separate slots are the supported way to run things in parallel.

**Release vs Dev identity** (`PlistBuddy` on the built `Info.plist`):

| Build | Product | `CFBundleIdentifier` | `CFBundleName` / `CFBundleDisplayName` | `CFBundleIconName` | `AereBuildFlavor` |
|---|---|---|---|---|---|
| `xcodebuild -configuration Release build` | `Aere Browser.app` | `com.sanskarthapa.Aere-Browser` | Aere Browser / Aere Browser | AppIcon | release |
| `tools/make-aere-browser-dmg.sh` (universal x86_64 + arm64, signed, `dist/Aere-Browser-1.0.dmg`, 7.7 MB) | `Aere Browser.app` | `com.sanskarthapa.Aere-Browser` (checked by the script) | Aere Browser | AppIcon | release |
| Debug (`build-for-testing`, the test host) | `Aere Browser Dev.app` | `com.sanskarthapa.Aere-Browser.dev` | Aere Browser Dev / Aere Browser Dev | AppIconDev | dev |
| `tools/install-dev.sh --dest <scratch>` (Release configuration, arm64) | `Aere Browser Dev.app` | `com.sanskarthapa.Aere-Browser.dev` | Aere Browser Dev / Aere Browser Dev | AppIconDev | dev |
| `tools/e2e.sh --slot 2` | `Aere Browser Dev.app` | `com.sanskarthapa.Aere-Browser.dev.slot2` | Aere Browser Dev | AppIconDev | dev |

None of these apps or the `.dmg` was opened or launched. `~/Applications` was not touched.

---

## Risks and gaps

- **Code signing for new bundle ids.** Automatic signing with the "Apple Development" identity works for `…dev` and `…dev.slotN` because the entitlements (camera, microphone, location) need no provisioning profile. An entitlement that needs a profile (for example the passkey browser entitlement in `docs/roadmap.md`) would need one App ID per slot, or slots signed "to run locally".
- **XCTest's own parallel testing** (`-parallel-testing-enabled YES`) is not adopted; see the proof section.
- **Test runs still leave empty preference files (an older leak, not caused by this change).** `~/Library/Preferences/<bundle id>.uitest.<id>.plist` files of 42 bytes (an empty dictionary) reappear after teardown deletes them. cfprefsd seems to write the emptied domain back after the file was removed.
  - Earlier runs under the Release id left 1,194 files named `com.sanskarthapa.Aere-Browser.uitest.*`. They were left in place; they are empty, and safe for the owner to delete.
  - Under the Dev id, a full run added about 38 (44 → 82).
  - They hold no data and never collide (unique names), but they pile up. A sweep of empty `<bundle id>.uitest.*` files at class setUp would fix it.
- **The old shared ledger** `/tmp/aere-test-datastores.txt` is no longer read or written. It is harmless and can be deleted.
- **The scheme's product reference** still says `Aere Browser.app`. Xcode resolves the real product name from the build settings, so builds, tests and `TEST_HOST` are unaffected. It is cosmetic in the Products group.
