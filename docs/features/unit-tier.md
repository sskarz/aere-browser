# Unit tier (2026-12-14)

**Rule: a unit test unless the behaviour needs a real window, WebKit or real input** (Firefox's and Chromium's rule; `docs/development.md`, "Rules for every change" 2).

Every `Aere BrowserE2ETests` test subclasses `AereE2ETestCase`, whose `setUp` starts a fixture server and a whole app session with a browser window: about 1.5 s per test before the test's own first line. A parser, a ranking or a config writer pays that for nothing. The unit tier runs those tests as plain `XCTestCase`s in the same test host with no session at all.

## Layout

```
Aere BrowserUnitTests/                     # folder-synchronized, bundle.unit-test, TEST_HOST = the Dev app, parallelizable
├── Support/
│   ├── AereUnitTestCase.swift             # continueAfterFailure = false; scenario(...) (sync / async) and waitUntil, as in AereE2ETestCase
│   ├── UnitTestDefaults.swift             # removes keys from AereSettings.shared.defaults; removes the host's .uitest.<uuid> suite at class end
│   ├── UnitHostLedger.swift               # records the host's storage id for tools/unit.sh's cleanup (TEST_RUNNER_AERE_UNIT_HOSTS_DIR)
│   ├── AgentPaneProtocolSupport.swift     # copies of the pane protocol helpers (scratch folder, event log, fake agent launch)
│   └── AgentFakeCLIs.swift                # copy of Harness/AgentSettingsFixtures.swift's AgentFakeCLIs (fake login shell and CLIs)
└── <Feature>/<Feature>UnitTests.swift (+ `+Topic` files)
```

One folder per feature (`ls "Aere BrowserUnitTests"`).

A unit test:
- subclasses `AereUnitTestCase` (never `AereE2ETestCase`) and uses `@testable import Aere_Browser` (`import AereAgentKit` where needed; the framework is reached through the host, as in E2E);
- never starts a session, opens a window or a `WKWebView`, uses the fixture server, or sends real key / mouse events. Real child processes (the fake ACP / Codex agents, fake CLIs) and files in its own temp folder are fine;
- resets any static hook it sets in `tearDown`, and removes what it keeps in `AereSettings.shared.defaults` (`UnitTestDefaults.remove`). Under XCTest, with no session, that is the host's own ephemeral `<bundle id>.uitest.<uuid>` suite (`AereLaunchOptions.isolatedUserDefaults`), never the app's real defaults.

A test that needs a session, `AgentServices.shared`, the agents' socket, Agents switched on or off, a window, a view or the fixture server belongs in `Aere BrowserE2ETests`; so does one where that is unclear.

**Helpers are copies.** `Aere BrowserE2ETests/Harness/` is shared plumbing for the E2E target and stays unchanged; the few helpers unit tests need are copied into `Support/` (or next to the tests that use them). E2E files that still use a helper keep their own copy.

**The fake agent scripts stay in one place.** `AgentPaneFakeACPAgent.py` and `AgentPaneHostileAgent.py` are bundled into the E2E target, whose pane tests run them too. The unit tier runs the same files from the source tree (`AgentChatScripts.url`, through `#filePath`, as the README recorders find the repository), so there is no second copy to drift.

## Running

```bash
tools/unit.sh --quick                                                # after every change: all but the five slow classes
tools/unit.sh                                                        # the whole unit target
tools/unit.sh -only-testing:"Aere BrowserUnitTests/AgentPaneUnitTests"
tools/unit.sh -test-iterations 3 -run-tests-until-failure            # extra xcodebuild arguments go through as they are
tools/unit.sh --verbose ...                                          # the whole xcodebuild log
AERE_UNIT_DD=/tmp/aere-dd-unit-2 tools/unit.sh                       # own derived data (default /tmp/aere-dd-unit)
```

**`--quick`** leaves out `AgentPaneUnitTests`, `AgentBridgeUnitTests`, `ArtifactCommentsUnitTests`, `ArtifactRenderUnitTests` and `ArtifactToolsUnitTests` (real child processes, drawing, huge inputs). Measured 2026-12-15 on the Mac mini: 8.6 to 10.1 s from starting the app to the last test; the command itself takes about 16 s with nothing to build, because `xcodebuild` checks the build first. With the whole target and with `--quick`, the property tests in `tools/props` run at the same time and count in the exit status.

`tools/unit.sh` runs `xcodebuild test -scheme "Aere Browser Unit" -only-testing:"Aere BrowserUnitTests…" -parallel-testing-enabled YES AERE_BUNDLE_SUFFIX=.unit`.

- **Its own scheme.** `Aere Browser Unit.xcscheme` builds the app and has one testable, `Aere BrowserUnitTests` (`parallelizable = "YES"`). The main `Aere Browser` scheme no longer lists the unit target, so `tools/e2e.sh`'s `build-for-testing` never compiles it and `tools/unit.sh` never compiles the E2E target.
- The `.unit` suffix gives the host its own bundle id (`com.sanskarthapa.Aere-Browser.dev.unit`), apart from `tools/e2e.sh`'s slots.
- It refuses `Aere BrowserUITests`, `Aere BrowserE2ETests`, other targets, test plans and `.xctestrun` files. `-only-testing` (joined with `:` or as a separate argument) must be exactly `Aere BrowserUnitTests` or `Aere BrowserUnitTests/…` (not a prefix such as `Aere BrowserUnitTestsX`); `-skip-testing` likewise. It sets `-scheme`, `-project`, `-destination`, `-derivedDataPath` and `-resultBundlePath` itself.
- It runs `tools/ai-guard.sh` first, like `tools/e2e.sh`, and takes a lock on its derived data (`<derived data>.lock`, a folder holding the owner's pid; a stale lock from a dead run is taken over), so a second run on the same folder fails at once (exit 75); give it its own `AERE_UNIT_DD`.
- **Cleanup.** Every test host makes its own `/tmp/aere-uitest-<uuid>/` folder and `<bundle id>.uitest.<uuid>` defaults suite. `tools/unit.sh` sets `TEST_RUNNER_AERE_UNIT_HOSTS_DIR`; each host records its id there once (`Support/UnitHostLedger.swift`, from `AereUnitTestCase.setUpWithError`). After the run the script removes those hosts' folders and their `com.sanskarthapa.Aere-Browser.dev.unit.uitest.<uuid>.plist` files when cfprefsd wrote them back empty (as `tools/e2e.sh` does for its slot), only when newer than the run's start and owned by you. Another run's files, unit or E2E, are never touched.
- It prints the result from the `.xcresult`, like `tools/e2e.sh`. `tools/e2e-affected.py` ignores `Aere BrowserUnitTests/` (no E2E class depends on it), so **`tools/e2e.sh --changed` never covers unit tests**; run `tools/unit.sh` as well.
- **Before every merge** `tools/e2e.sh --premerge` runs it, together with the E2E tests that matter most to the change (`docs/development.md`, "Parallel work").
- **`--nightly`** adds three tests that take 33 s between them (a huge diagram page, hostile text, huge JSON and TOML); every other run leaves them out. Naming one with `-only-testing` runs it.

## Random actions on tabs and Spaces (2026-12-15)

`Workspace/WorkspaceRandomUnitTests.swift` plays random lists of actions on the real `Workspace` and its real database, with a fake web engine and up to three windows (the real `WindowTabs`, without views), and checks after every step. It is for bugs that need a sequence nobody scripted.

| File | |
|---|---|
| `FakeTabEngine.swift` | `TabEngine` and tabs without WebKit: pages "load" when the test says so, the back/forward list is the saved state. `FakeWindow` is a window without views: the real `WindowTabs`, and what `BrowserWindowController` passes on to it. |
| `WorkspaceActions.swift` | The 57 actions and how often each comes up, made from a seed (SplitMix64): the same seed always gives the same list. |
| `WorkspaceState.swift` | A copy of everything that must be right, to compare before and after. |
| `WorkspaceRunner.swift` | Does each action, says what it may change, and checks. |
| `WorkspaceFoundBugsUnitTests.swift` | Each bug it found, as a small test of its own. |
| `WindowTabsUnitTests.swift` | What a window selects after a close or a delete, and ⇧⌘T. |
| `FolderTabReopenUnitTests.swift` | ⇧⌘T for tabs closed in a folder: moved from the E2E tier (2026-12-15), 3.4 s there and 0.3 s here. |

Checked after every action: ids are unique; folders, Spaces, profiles and Split View panes exist and match; what the action wasn't aimed at is unchanged, in the same order; a pinned item stays pinned and keeps its address; the archive holds exactly what was put away; no page stays open without a row. For each window: what it shows exists, is in its Space and is loaded; its selection moves only when the action should move it; a close selects a pane beside it, its opener or a neighbour; ⇧⌘T brings back the newest closed item that still can. Every ten actions the app quits or is force quit, in turn, and must come back the same; after a quit so must the windows (they are saved on a quit and when one closes, so after a force quit the last saved ones come back).

```bash
AERE_SEED=72 tools/unit.sh --quick                                   # replay one failure (add AERE_STEPS when its report does)
AERE_FIRST_SEED=50000 AERE_SEQUENCES=2500 AERE_STEPS=200 \
  tools/unit.sh -only-testing:"Aere BrowserUnitTests/WorkspaceRandomUnitTests" \
                -only-testing:"Aere BrowserUnitTests/WorkspaceRandomSecondHalfUnitTests"     # a long search: about 3 minutes
```

- The default is 200 sequences of 40 actions with fixed seeds, so a change is never failed by an old bug it only happened to meet. New seeds belong in a long search.
- `AERE_SECONDS=240` stops each half of a search after that time instead of a count. `tools/nightly.sh` plays 4 minutes of new seeds every night.
- A failure prints the rule, the seed and the shortest list of actions that still breaks it. Fix the bug, then add those few steps to `WorkspaceFoundBugsUnitTests`.
- A new action on the model: add a `Kind`, do it in `WorkspaceRunner.perform`, and name only what it is meant to change.
- `WorkspaceRandomChecksUnitTests` plants three bugs and expects them found, so the checks can't quietly stop working.

**Not covered:** what `BrowserWindowController` draws, and the list of windows `AereAppController` saves; ⇧⌘T after a relaunch (its list is kept in memory only); Sketchbook pictures and undo; agent tabs, Live Folders and imports; anything WebKit does.
