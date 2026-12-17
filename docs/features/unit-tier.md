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

Classes: `AgentBridgeUnitTests`, `AgentDriverUnitTests`, `AgentMonitorUnitTests`, `AgentPaneUnitTests`, `AgentSafetyUnitTests`, `AgentSettingsUnitTests`, `AIUnitTests`, `CommandBarCommandsUnitTests`, `CommandBarHistoryUnitTests`, `ContentBlockingUnitTests`, `ExtensionsUnitTests`, `FavoritesPreviewBadgesUnitTests`, `HistorySwipeUnitTests`, `PasswordsUnitTests`, `ShortcutsUnitTests`, `SpaceSuggestUnitTests`.

A unit test:
- subclasses `AereUnitTestCase` (never `AereE2ETestCase`) and uses `@testable import Aere_Browser` (`import AereAgentKit` where needed; the framework is reached through the host, as in E2E);
- never starts a session, opens a window or a `WKWebView`, uses the fixture server, or sends real key / mouse events. Real child processes (the fake ACP / Codex agents, fake CLIs) and files in its own temp folder are fine;
- resets any static hook it sets in `tearDown`, and removes what it keeps in `AereSettings.shared.defaults` (`UnitTestDefaults.remove`). Under XCTest, with no session, that is the host's own ephemeral `<bundle id>.uitest.<uuid>` suite (`AereLaunchOptions.isolatedUserDefaults`), never the app's real defaults.

**Helpers are copies.** `Aere BrowserE2ETests/Harness/` is shared plumbing for the E2E target and stays unchanged; the few helpers the moved tests need are copied into `Support/` (or next to the tests that use them). E2E files that still use a helper keep their own copy.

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

## What moved (2026-12-14)

196 tests moved from 19 E2E classes (45 files); 195 remain after main's agents redesign deleted one (see "After merging main" below). Whole methods were moved, never rewritten: names, bodies and `scenario(...)` names are unchanged; only the class changed. Every candidate was read, together with everything it calls; when a test touched a session, `AgentServices.shared`, the socket, Agents on/off, a window, a view or the fixture server, or when that was unclear, it stayed in E2E.

Proof, from a script that parses both targets at the base commit and in the new tree (the "After" column is the tree after merging main's agents redesign, compared with `origin/main`):

| | Before (base `3e15af5`) | `origin/main` (`f71b15c`) | After (this branch + main) |
|---|---|---|---|
| `func test…` declarations in code (outside strings and comments) in `Aere BrowserE2ETests` + `Aere BrowserUnitTests` | 1,971 + 0 = 1,971 | 1,973 + 0 = 1,973 | 1,778 + 195 = 1,973 |
| …of which XCTest test methods (no parameters; the other 3 are E2E helpers: `AgentIdentity.test(_:)`, `testExtensionManifest(name:)`, `testExtensionFiles(name:key:popupBody:)`) | 1,968 + 0 = 1,968 | 1,970 + 0 = 1,970 | 1,775 + 195 = 1,970 |
| Test method names, E2E + unit, against `origin/main`'s E2E names (as a multiset) | | | equal: none missing, none extra |
| Moved tests matched to exactly one old test (same method name) | | | 195 of 195; no E2E test gone without a unit twin |
| Assertion lines (`XCTAssert*` / `XCTFail` / `XCTUnwrap` / `#expect`) in the moved tests | 1,348 | | 1,344 (the deleted test's 4 are gone); no test's multiset of assertion lines differs |
| Moved tests whose whole body is byte-identical to the old one (and to `origin/main`'s) | | | 195 of 195 |

### After merging main (agents redesign PR 2, test runner #92)

Main changed four of the files tests moved out of; every moved test was checked against `git diff 3e15af5 origin/main` of its original file:
- `AgentPaneE2ETests+Chooser.swift`: deleted on main with the chooser (`AgentPaneChooser.swift`), including `AgentPaneController.lastChatLine`. Its moved test `testLastChatLineSaysTitleAndWhen` is deleted from `AgentPaneUnitTests+Rules.swift` too (the function it tested is gone).
- (2026-12-16, PR 166) `AgentPaneUnitTests.testSignInCommandsPointAtAereOwnPrograms` is deleted with what it tested
  (`AgentAdapterInstaller.signInCommand`): agents sign in from Aere's sign-in sheet now, never Terminal (`AgentSignInUnitTests`).
- `AgentPaneE2ETests+Setup.swift`: main replaced three pane tests below the moved ones (`testSignedOutAgentSaysToSignInFromSettings` now); the seven moved installer tests and their helpers were untouched, so the unit copies stand and the E2E file is main's minus them.
- `AgentPaneE2ETests+ChatRedesign.swift`, `+ProjectSpaces.swift`: main changed pane tests only; `testPermissionDefaultMatchesEachAgentsOwnModes` and `testAtAgentRowsInTheCommandBar` are as main has them.
- Every app symbol the unit target uses (`Type.member` and type names, in the tests and `Support/`) still exists on main; `AgentPaneServices.resetForTests()` now also clears Recent, the agent used last, signed-out agents and the switch hint, all plain defaults keys, so it still needs no session.
- New tests main added to these files stay in E2E.

Notable tests that stayed in E2E, and why:
- `AgentBridgeE2ETests.testConnectDefaultNeverPointsAtTheRealHome` (now in `+ConnectDefault.swift`): it reads the running session's storage folder.
- The pane's chat tests in `+SessionHistory`, `+ProtocolKeys` and `+ProtocolQAKeys` (all but one): they switch Agents on, use `AgentServices.shared` or the socket.
- `AgentPaneE2ETests.testTheLaunchersClientsPromiseTheTurnEndMarker`: it needs the pane UI support's 300-line in-process fake client.
- `CommandBarHistoryE2ETests.testTheCursorStaysOnTheFirstRowWhenTheTopSiteArrives`: it builds a `CommandBarController` with its text field.
- View tests (cursor nib, Command Bar rows, monitor cards, the pane's Markdown and header) and every consolidated `scenario*` wrapper that drives windows (Capture, Easels, Importers, Space swipe / switch, Motion, Sidebar, Translation, Onboarding, Media and others).
- Everything in the opt-in `Real*` classes.

| Old (E2E) | New (unit) | File |
|---|---|---|
| `AIFoundationE2ETests.testChunkingAndPacking` | `AIUnitTests.testChunkingAndPacking` | AIFoundationE2ETests.swift → AIUnitTests.swift |
| `TidyTabsE2ETests.testModelAnswerChecks` | `AIUnitTests.testModelAnswerChecks` | TidyTabsE2ETests+Titles.swift → AIUnitTests.swift |
| `AIExtrasE2ETests.testQARowTitleIsOneSafeLine` | `AIUnitTests.testQARowTitleIsOneSafeLine` | AIExtrasE2ETests+QA.swift → AIUnitTests.swift |
| `AIExtrasE2ETests.testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem` | `AIUnitTests.testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem` | AIExtrasE2ETests+Downloads.swift → AIUnitTests.swift |
| `AgentBridgeE2ETests.testConnectAlreadyConnectedIsANoOp` | `AgentBridgeUnitTests.testConnectAlreadyConnectedIsANoOp` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectBackupIsWrittenOnce` | `AgentBridgeUnitTests.testConnectBackupIsWrittenOnce` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectClaudeCodeRunsItsOwnCommand` | `AgentBridgeUnitTests.testConnectClaudeCodeRunsItsOwnCommand` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectClaudeCodeWithoutClaudeFails` | `AgentBridgeUnitTests.testConnectClaudeCodeWithoutClaudeFails` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectConcurrentApplies` | `AgentBridgeUnitTests.testConnectConcurrentApplies` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectCreatesMissingFileAndFolders` | `AgentBridgeUnitTests.testConnectCreatesMissingFileAndFolders` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectFillsAnEmptyAntigravityConfig` | `AgentBridgeUnitTests.testConnectFillsAnEmptyAntigravityConfig` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectHelperPathWithSpacesAndQuotesRoundTrips` | `AgentBridgeUnitTests.testConnectHelperPathWithSpacesAndQuotesRoundTrips` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectInstallSkill` | `AgentBridgeUnitTests.testConnectInstallSkill` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectJSONAddsCommaAfterLastMemberWithComment` | `AgentBridgeUnitTests.testConnectJSONAddsCommaAfterLastMemberWithComment` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectJSONKeepsCRLFBOMAndUnicode` | `AgentBridgeUnitTests.testConnectJSONKeepsCRLFBOMAndUnicode` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectJSONKeepsCommentsTabsAndOtherServers` | `AgentBridgeUnitTests.testConnectJSONKeepsCommentsTabsAndOtherServers` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectJSONReplacesExistingEntryAndLastDuplicate` | `AgentBridgeUnitTests.testConnectJSONReplacesExistingEntryAndLastDuplicate` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectKeepsPermissionsAndWritesThroughSymlink` | `AgentBridgeUnitTests.testConnectKeepsPermissionsAndWritesThroughSymlink` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectRefusesAFileChangedSincePreview` | `AgentBridgeUnitTests.testConnectRefusesAFileChangedSincePreview` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectRefusesFilesItCannotEditSafely` | `AgentBridgeUnitTests.testConnectRefusesFilesItCannotEditSafely` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectTOMLAddsMissingKeysAndKeepsCRLF` | `AgentBridgeUnitTests.testConnectTOMLAddsMissingKeysAndKeepsCRLF` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectTOMLAppendsTableKeepingEverythingElse` | `AgentBridgeUnitTests.testConnectTOMLAppendsTableKeepingEverythingElse` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectTOMLRefusesInlineTableForms` | `AgentBridgeUnitTests.testConnectTOMLRefusesInlineTableForms` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectTOMLReplacesCommandAndArgsKeepingEnvSubTable` | `AgentBridgeUnitTests.testConnectTOMLReplacesCommandAndArgsKeepingEnvSubTable` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testConnectTargetsReportInstalledAndConnected` | `AgentBridgeUnitTests.testConnectTargetsReportInstalledAndConnected` | AgentBridgeE2ETests+Connect.swift → AgentBridgeUnitTests+Connect.swift |
| `AgentBridgeE2ETests.testQABackupIsNeverOverwrittenOrFollowed` | `AgentBridgeUnitTests.testQABackupIsNeverOverwrittenOrFollowed` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAClaudeStateFromTrickyClaudeJSON` | `AgentBridgeUnitTests.testQAClaudeStateFromTrickyClaudeJSON` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAClaudeThroughRealRunnerFailureAndHugeOutput` | `AgentBridgeUnitTests.testQAClaudeThroughRealRunnerFailureAndHugeOutput` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQACommentsBetweenKeyAndColonAndAfterValues` | `AgentBridgeUnitTests.testQACommentsBetweenKeyAndColonAndAfterValues` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAConcurrentSetupsOfDifferentTargetsAndTheSameTarget` | `AgentBridgeUnitTests.testQAConcurrentSetupsOfDifferentTargetsAndTheSameTarget` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAConfigThatIsADirectoryOrUnreadable` | `AgentBridgeUnitTests.testQAConfigThatIsADirectoryOrUnreadable` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQADanglingSymlinkCreatesItsTarget` | `AgentBridgeUnitTests.testQADanglingSymlinkCreatesItsTarget` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQADuplicateRootMcpServersEditsTheLast` | `AgentBridgeUnitTests.testQADuplicateRootMcpServersEditsTheLast` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAEmptyFileAndWhitespaceFileAreRefusedUntouched` | `AgentBridgeUnitTests.testQAEmptyFileAndWhitespaceFileAreRefusedUntouched` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAEmptyShapes` | `AgentBridgeUnitTests.testQAEmptyShapes` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAFIFOConfigDoesNotHang` | `AgentBridgeUnitTests.testQAFIFOConfigDoesNotHang` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAFileOverTheCapIsRefusedWithoutReadingIt` | `AgentBridgeUnitTests.testQAFileOverTheCapIsRefusedWithoutReadingIt` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAFileWithoutFinalNewlineKeepsItsEnding` | `AgentBridgeUnitTests.testQAFileWithoutFinalNewlineKeepsItsEnding` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAHostileHelperPathRoundTrips` | `AgentBridgeUnitTests.testQAHostileHelperPathRoundTrips` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAHugeJSONAndTOML` | `AgentBridgeUnitTests.testQAHugeJSONAndTOML` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAJSONStringsThatLookLikeStructure` | `AgentBridgeUnitTests.testQAJSONStringsThatLookLikeStructure` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQANestedMcpServersIsNotTheRoots` | `AgentBridgeUnitTests.testQANestedMcpServersIsNotTheRoots` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQANulAndInvalidUTF8AreRefusedUntouched` | `AgentBridgeUnitTests.testQANulAndInvalidUTF8AreRefusedUntouched` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAPreviewEditPreviewApplyAndRapidRepeats` | `AgentBridgeUnitTests.testQAPreviewEditPreviewApplyAndRapidRepeats` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAPrivateFileStaysPrivateAndBackupMatches` | `AgentBridgeUnitTests.testQAPrivateFileStaysPrivateAndBackupMatches` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQARunnerDrainsHugeOutput` | `AgentBridgeUnitTests.testQARunnerDrainsHugeOutput` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQARunnerEnvironmentIsMinimalAndArgvIsNotShellInterpreted` | `AgentBridgeUnitTests.testQARunnerEnvironmentIsMinimalAndArgvIsNotShellInterpreted` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQARunnerMissingOrNonExecutableProgramIsACleanError` | `AgentBridgeUnitTests.testQARunnerMissingOrNonExecutableProgramIsACleanError` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQARunnerTimeoutTerminatesAndKillsStubbornPrograms` | `AgentBridgeUnitTests.testQARunnerTimeoutTerminatesAndKillsStubbornPrograms` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQASkillOverwritesOnlyItsOwnFileAndKeepsMode` | `AgentBridgeUnitTests.testQASkillOverwritesOnlyItsOwnFileAndKeepsMode` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQASkillThroughSymlinkedFolders` | `AgentBridgeUnitTests.testQASkillThroughSymlinkedFolders` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQASymlinkLoopIsRefusedAndTheLinkStays` | `AgentBridgeUnitTests.testQASymlinkLoopIsRefusedAndTheLinkStays` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQASymlinkToOutsideHomeWritesThroughKeepingModeAndLink` | `AgentBridgeUnitTests.testQASymlinkToOutsideHomeWritesThroughKeepingModeAndLink` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLArrayTablesDottedKeysAndInlineFormsAreRefusedUntouched` | `AgentBridgeUnitTests.testQATOMLArrayTablesDottedKeysAndInlineFormsAreRefusedUntouched` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLHeaderCommentsCRLFQuotedHeaderAndNoFinalNewline` | `AgentBridgeUnitTests.testQATOMLHeaderCommentsCRLFQuotedHeaderAndNoFinalNewline` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLHeaderInsideMultilineStringIsNotATable` | `AgentBridgeUnitTests.testQATOMLHeaderInsideMultilineStringIsNotATable` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLMultilineArgsAreReplacedWhole` | `AgentBridgeUnitTests.testQATOMLMultilineArgsAreReplacedWhole` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLNoFinalNewlineAndTableLastWithoutNewline` | `AgentBridgeUnitTests.testQATOMLNoFinalNewlineAndTableLastWithoutNewline` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQATOMLOtherArrayTablesAreFine` | `AgentBridgeUnitTests.testQATOMLOtherArrayTablesAreFine` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAUnwritableFolderLeavesNothingBehind` | `AgentBridgeUnitTests.testQAUnwritableFolderLeavesNothingBehind` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAWrongShapesAreRefusedUntouched` | `AgentBridgeUnitTests.testQAWrongShapesAreRefusedUntouched` | AgentBridgeE2ETests+ConnectQA.swift → AgentBridgeUnitTests+ConnectQA.swift |
| `AgentBridgeE2ETests.testQAUntrustedNonces` | `AgentBridgeUnitTests.testQAUntrustedNonces` | AgentBridgeE2ETests+QAFraming.swift → AgentBridgeUnitTests+Framing.swift |
| `AgentDriverE2ETests.testQANativeRelayShapesAreValidated` | `AgentDriverUnitTests.testQANativeRelayShapesAreValidated` | AgentDriverE2ETests+QA.swift → AgentDriverUnitTests.swift |
| `AgentMonitorE2ETests.testHostileHostsAndNamesAreSanitised` | `AgentMonitorUnitTests.testHostileHostsAndNamesAreSanitised` | AgentMonitorE2ETests+AttentionQA.swift → AgentMonitorUnitTests.swift |
| `AgentMonitorE2ETests.testSingleLineOfALongTextEqualsFoldingTheWholeText` | `AgentMonitorUnitTests.testSingleLineOfALongTextEqualsFoldingTheWholeText` | AgentMonitorE2ETests+AttentionQA.swift → AgentMonitorUnitTests.swift |
| `AgentPaneE2ETests.testACPAgentExitingMidTurnEndsTheChatCleanly` | `AgentPaneUnitTests.testACPAgentExitingMidTurnEndsTheChatCleanly` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPCancelEndsTheTurnAndAnswersWaitingPermissions` | `AgentPaneUnitTests.testACPCancelEndsTheTurnAndAnswersWaitingPermissions` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPCloseKillsAnAgentThatIgnoresSIGTERM` | `AgentPaneUnitTests.testACPCloseKillsAnAgentThatIgnoresSIGTERM` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPEmbeddedContextAndTextFallback` | `AgentPaneUnitTests.testACPEmbeddedContextAndTextFallback` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPFileAccessIsConfinedToTheProjectFolder` | `AgentPaneUnitTests.testACPFileAccessIsConfinedToTheProjectFolder` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPFileCapabilitiesAreOffWithoutAProjectFolder` | `AgentPaneUnitTests.testACPFileCapabilitiesAreOffWithoutAProjectFolder` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPLaunchFailureIsAnErrorNotACrash` | `AgentPaneUnitTests.testACPLaunchFailureIsAnErrorNotACrash` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPMalformedAndOversizeLinesAreFailuresNotCrashes` | `AgentPaneUnitTests.testACPMalformedAndOversizeLinesAreFailuresNotCrashes` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPNotSignedInIsMapped` | `AgentPaneUnitTests.testACPNotSignedInIsMapped` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPPermissionAllowRejectAndCancelledAnswers` | `AgentPaneUnitTests.testACPPermissionAllowRejectAndCancelledAnswers` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPProcessIsGoneAfterCloseAndAfterDeinit` | `AgentPaneUnitTests.testACPProcessIsGoneAfterCloseAndAfterDeinit` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPStreamsMessageChunksInOrder` | `AgentPaneUnitTests.testACPStreamsMessageChunksInOrder` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testACPThoughtsToolCallsAndPlan` | `AgentPaneUnitTests.testACPThoughtsToolCallsAndPlan` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testFileSandboxCapsSizesAndKindsDirectly` | `AgentPaneUnitTests.testFileSandboxCapsSizesAndKindsDirectly` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testRPCZeroTimeoutsAlwaysFireAgainstASilentAgent` | `AgentPaneUnitTests.testRPCZeroTimeoutsAlwaysFireAgainstASilentAgent` | AgentPaneE2ETests+ProtocolACP.swift → AgentPaneUnitTests+ACP.swift |
| `AgentPaneE2ETests.testAntigravityDownloadWithTheWrongHashIsRefused` | `AgentPaneUnitTests.testAntigravityDownloadWithTheWrongHashIsRefused` | AgentPaneE2ETests+Antigravity.swift → AgentPaneUnitTests+Antigravity.swift |
| `AgentPaneE2ETests.testAntigravityInstallsGooglesVerifiedBuildIntoAereFolder` | `AgentPaneUnitTests.testAntigravityInstallsGooglesVerifiedBuildIntoAereFolder` | AgentPaneE2ETests+Antigravity.swift → AgentPaneUnitTests+Antigravity.swift |
| `AgentPaneE2ETests.testAntigravityIsFoundInItsInstallerFolderOutsideTheLoginPath` | `AgentPaneUnitTests.testAntigravityIsFoundInItsInstallerFolderOutsideTheLoginPath` | AgentPaneE2ETests+Antigravity.swift → AgentPaneUnitTests+Antigravity.swift |
| `AgentPaneE2ETests.testAntigravitySourceIsGooglesPinnedBuild` | `AgentPaneUnitTests.testAntigravitySourceIsGooglesPinnedBuild` | AgentPaneE2ETests+Antigravity.swift → AgentPaneUnitTests+Antigravity.swift |
| `AgentPaneE2ETests.testGeminiBecomesAntigravityEverywhere` | `AgentPaneUnitTests.testGeminiBecomesAntigravityEverywhere` | AgentPaneE2ETests+Antigravity.swift → AgentPaneUnitTests+Antigravity.swift |
| `AgentPaneE2ETests.testACPAgentWithoutSettingsShowsNone` | `AgentPaneUnitTests.testACPAgentWithoutSettingsShowsNone` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testACPConfigOptionsListChangeAndRefuse` | `AgentPaneUnitTests.testACPConfigOptionsListChangeAndRefuse` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testACPDiffsLocationsAndCommands` | `AgentPaneUnitTests.testACPDiffsLocationsAndCommands` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testACPImagesFallBackToLinksWhenTheAgentCantSeeThem` | `AgentPaneUnitTests.testACPImagesFallBackToLinksWhenTheAgentCantSeeThem` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testACPImagesGoAsPicturesWhenTheAgentTakesThem` | `AgentPaneUnitTests.testACPImagesGoAsPicturesWhenTheAgentTakesThem` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testACPLegacyModelsAndModesBecomeSettings` | `AgentPaneUnitTests.testACPLegacyModelsAndModesBecomeSettings` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexImagesGoAsLocalFilesAndDiffsArrive` | `AgentPaneUnitTests.testCodexImagesGoAsLocalFilesAndDiffsArrive` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexKeepsTheModelItsOwnConfigPicks` | `AgentPaneUnitTests.testCodexKeepsTheModelItsOwnConfigPicks` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexModelListEffortAndTurnParameters` | `AgentPaneUnitTests.testCodexModelListEffortAndTurnParameters` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexPermissionsFollowItsConfigUntilPicked` | `AgentPaneUnitTests.testCodexPermissionsFollowItsConfigUntilPicked` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexWithoutModelListOffersNoPicker` | `AgentPaneUnitTests.testCodexWithoutModelListOffersNoPicker` | AgentPaneE2ETests+ChatProtocol.swift → AgentPaneUnitTests+ChatProtocol.swift |
| `AgentPaneE2ETests.testCodexApprovalsBecomePermissionRequests` | `AgentPaneUnitTests.testCodexApprovalsBecomePermissionRequests` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCodexCancelInterruptsTheTurn` | `AgentPaneUnitTests.testCodexCancelInterruptsTheTurn` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCodexFailedTurnThrowsAndSignedOutIsMapped` | `AgentPaneUnitTests.testCodexFailedTurnThrowsAndSignedOutIsMapped` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCodexProcessIsGoneAfterClose` | `AgentPaneUnitTests.testCodexProcessIsGoneAfterClose` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCodexStreamsThoughtsToolsAndPlan` | `AgentPaneUnitTests.testCodexStreamsThoughtsToolsAndPlan` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCodexThreadConfigCarriesTheMCPServerAndLimits` | `AgentPaneUnitTests.testCodexThreadConfigCarriesTheMCPServerAndLimits` | AgentPaneE2ETests+ProtocolCodex.swift → AgentPaneUnitTests+Codex.swift |
| `AgentPaneE2ETests.testCommandsPerAgentAndTheKeyOnlyInTheEnvironment` | `AgentPaneUnitTests.testCommandsPerAgentAndTheKeyOnlyInTheEnvironment` | AgentPaneE2ETests+ProtocolLauncher.swift → AgentPaneUnitTests+Launcher.swift |
| `AgentPaneE2ETests.testMakeClientThrowsWhenNotInstalledAndTheTestLaunchWins` | `AgentPaneUnitTests.testMakeClientThrowsWhenNotInstalledAndTheTestLaunchWins` | AgentPaneE2ETests+ProtocolLauncher.swift → AgentPaneUnitTests+Launcher.swift |
| `AgentPaneE2ETests.testNothingIsDetectedBeforeTheChoicesAreAsked` | `AgentPaneUnitTests.testNothingIsDetectedBeforeTheChoicesAreAsked` | AgentPaneE2ETests+ProtocolLauncher.swift → AgentPaneUnitTests+Launcher.swift |
| `AgentPaneE2ETests.testQAClosedClientsAreNotKeptAliveByTheLauncher` | `AgentPaneUnitTests.testQAClosedClientsAreNotKeptAliveByTheLauncher` | AgentPaneE2ETests+ProtocolQAKeys.swift → AgentPaneUnitTests+Launcher.swift |
| `AgentPaneE2ETests.testTemporaryWorkingFolderIsPrivateAndRemovedOnClose` | `AgentPaneUnitTests.testTemporaryWorkingFolderIsPrivateAndRemovedOnClose` | AgentPaneE2ETests+ProtocolLauncher.swift → AgentPaneUnitTests+Launcher.swift |
| `AgentPaneE2ETests.testAgentsGetThePersonsWholeEnvironment` | `AgentPaneUnitTests.testAgentsGetThePersonsWholeEnvironment` | AgentPaneE2ETests+LoginEnvironment.swift → AgentPaneUnitTests+LoginEnvironment.swift |
| `AgentPaneE2ETests.testLauncherPlansCarryTheLoginEnvironment` | `AgentPaneUnitTests.testLauncherPlansCarryTheLoginEnvironment` | AgentPaneE2ETests+LoginEnvironment.swift → AgentPaneUnitTests+LoginEnvironment.swift |
| `AgentPaneE2ETests.testLoginEnvironmentIsReadLikeATerminalTabWithAFallback` | `AgentPaneUnitTests.testLoginEnvironmentIsReadLikeATerminalTabWithAFallback` | AgentPaneE2ETests+LoginEnvironment.swift → AgentPaneUnitTests+LoginEnvironment.swift |
| `AgentPaneE2ETests.testLoginEnvironmentParsesAfterTheMarkerAndDropsShellBookkeeping` | `AgentPaneUnitTests.testLoginEnvironmentParsesAfterTheMarkerAndDropsShellBookkeeping` | AgentPaneE2ETests+LoginEnvironment.swift → AgentPaneUnitTests+LoginEnvironment.swift |
| `AgentPaneE2ETests.testOpenCodeDownloadWithTheWrongHashIsRefused` | `AgentPaneUnitTests.testOpenCodeDownloadWithTheWrongHashIsRefused` | AgentPaneE2ETests+OpenCode.swift → AgentPaneUnitTests+OpenCode.swift |
| `AgentPaneE2ETests.testOpenCodeEnvironmentAddsOnlyWhatsMissing` | `AgentPaneUnitTests.testOpenCodeEnvironmentAddsOnlyWhatsMissing` | AgentPaneE2ETests+OpenCode.swift → AgentPaneUnitTests+OpenCode.swift |
| `AgentPaneE2ETests.testOpenCodeInstallsItsVerifiedReleaseIntoAereFolder` | `AgentPaneUnitTests.testOpenCodeInstallsItsVerifiedReleaseIntoAereFolder` | AgentPaneE2ETests+OpenCode.swift → AgentPaneUnitTests+OpenCode.swift |
| `AgentPaneE2ETests.testOpenCodeIsInEveryAgentList` | `AgentPaneUnitTests.testOpenCodeIsInEveryAgentList` | AgentPaneE2ETests+OpenCode.swift → AgentPaneUnitTests+OpenCode.swift |
| `AgentPaneE2ETests.testOpenCodeSourceIsThePinnedRelease` | `AgentPaneUnitTests.testOpenCodeSourceIsThePinnedRelease` | AgentPaneE2ETests+OpenCode.swift → AgentPaneUnitTests+OpenCode.swift |
| `AgentPaneE2ETests.testQAAgentThatClosesStdoutButStaysAliveEndsTheChat` | `AgentPaneUnitTests.testQAAgentThatClosesStdoutButStaysAliveEndsTheChat` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQABinaryGarbageAndDeepJSONAreFailuresNotCrashes` | `AgentPaneUnitTests.testQABinaryGarbageAndDeepJSONAreFailuresNotCrashes` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQACloseDuringInitializeAndUseAfterClose` | `AgentPaneUnitTests.testQACloseDuringInitializeAndUseAfterClose` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQACodexCancelBeforeTheTurnHasAnIdStillInterrupts` | `AgentPaneUnitTests.testQACodexCancelBeforeTheTurnHasAnIdStillInterrupts` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQACodexOddItemsAreQuietAndNeverCrash` | `AgentPaneUnitTests.testQACodexOddItemsAreQuietAndNeverCrash` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQACodexPermissionStormIsCapped` | `AgentPaneUnitTests.testQACodexPermissionStormIsCapped` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAEndlessLineThenNewlineThenNormalTrafficRecovers` | `AgentPaneUnitTests.testQAEndlessLineThenNewlineThenNormalTrafficRecovers` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAFailedStartLeavesNoProgramBehind` | `AgentPaneUnitTests.testQAFailedStartLeavesNoProgramBehind` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAFilePathMatrixAndHugeNumbers` | `AgentPaneUnitTests.testQAFilePathMatrixAndHugeNumbers` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAFloodOfUpdatesKeepsOrderAndStrayTrafficIsIgnored` | `AgentPaneUnitTests.testQAFloodOfUpdatesKeepsOrderAndStrayTrafficIsIgnored` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAForeignSessionUpdatesAndAnswersTwiceAreIgnored` | `AgentPaneUnitTests.testQAForeignSessionUpdatesAndAnswersTwiceAreIgnored` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAGrandchildDiesWithTheGroupOnCloseAndWhenTheAgentExits` | `AgentPaneUnitTests.testQAGrandchildDiesWithTheGroupOnCloseAndWhenTheAgentExits` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAPermissionStormIsCappedAndEveryRequestIsAnswered` | `AgentPaneUnitTests.testQAPermissionStormIsCappedAndEveryRequestIsAnswered` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAPromptInFlightWhenTheClientClosesThrowsClosed` | `AgentPaneUnitTests.testQAPromptInFlightWhenTheClientClosesThrowsClosed` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQARapidCancelsOverlappingPromptsAndBlindAnswersAreSafe` | `AgentPaneUnitTests.testQARapidCancelsOverlappingPromptsAndBlindAnswersAreSafe` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQASandboxLineAndLimitNeverTrap` | `AgentPaneUnitTests.testQASandboxLineAndLimitNeverTrap` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAStartAfterCloseStartsNoProcess` | `AgentPaneUnitTests.testQAStartAfterCloseStartsNoProcess` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testQAUnsupportedAndOddRequestsAreAnsweredNeverCrash` | `AgentPaneUnitTests.testQAUnsupportedAndOddRequestsAreAnsweredNeverCrash` | AgentPaneE2ETests+ProtocolQA.swift → AgentPaneUnitTests+QA.swift |
| `AgentPaneE2ETests.testAtAgentRowsInTheCommandBar` | `AgentPaneUnitTests.testAtAgentRowsInTheCommandBar` | AgentPaneE2ETests+ProjectSpaces.swift → AgentPaneUnitTests+Rules.swift |
| `AgentPaneE2ETests.testPermissionDefaultMatchesEachAgentsOwnModes` | `AgentPaneUnitTests.testPermissionDefaultMatchesEachAgentsOwnModes` | AgentPaneE2ETests+ChatRedesign.swift → AgentPaneUnitTests+Rules.swift |
| `AgentPaneE2ETests.testTheCommandBarOffersProjectRows` | `AgentPaneUnitTests.testTheCommandBarOffersProjectRows` | AgentPaneE2ETests+ProjectFlipSide.swift → AgentPaneUnitTests+Rules.swift |
| `AgentPaneE2ETests.testTheProjectSkillIsWrittenOnceAndHoldsNoKey` | `AgentPaneUnitTests.testTheProjectSkillIsWrittenOnceAndHoldsNoKey` | AgentPaneE2ETests+ProjectLead.swift → AgentPaneUnitTests+Rules.swift |
| `AgentPaneE2ETests.testOnlyAMissingSessionCountsAsAStaleLastChat` | `AgentPaneUnitTests.testOnlyAMissingSessionCountsAsAStaleLastChat` | AgentPaneE2ETests+SessionHistory.swift → AgentPaneUnitTests+SessionHistory.swift |
| `AgentPaneE2ETests.testSessionSummariesAreCleanedAndBounded` | `AgentPaneUnitTests.testSessionSummariesAreCleanedAndBounded` | AgentPaneE2ETests+SessionHistory.swift → AgentPaneUnitTests+SessionHistory.swift |
| `AgentPaneE2ETests.testAdapterInstallerReadsNodeVersionsAndNpmErrors` | `AgentPaneUnitTests.testAdapterInstallerReadsNodeVersionsAndNpmErrors` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentPaneE2ETests.testClaudeChoiceOffersSetupAndFindsAereInstalledAdapter` | `AgentPaneUnitTests.testClaudeChoiceOffersSetupAndFindsAereInstalledAdapter` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentPaneE2ETests.testInstallWithoutNodeGetsAereOwnVerifiedNodeThenTheAgent` | `AgentPaneUnitTests.testInstallWithoutNodeGetsAereOwnVerifiedNodeThenTheAgent` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentPaneE2ETests.testNodeDownloadWithTheWrongHashIsRefused` | `AgentPaneUnitTests.testNodeDownloadWithTheWrongHashIsRefused` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentPaneE2ETests.testOwnNewEnoughNodeIsUsedAndNothingIsDownloaded` | `AgentPaneUnitTests.testOwnNewEnoughNodeIsUsedAndNothingIsDownloaded` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentPaneE2ETests.testSignInCommandsPointAtAereOwnPrograms` | `AgentPaneUnitTests.testSignInCommandsPointAtAereOwnPrograms` | AgentPaneE2ETests+Setup.swift → AgentPaneUnitTests+Setup.swift |
| `AgentSafetyE2ETests.testAuditTextNeverHoldsWhatWasTyped` | `AgentSafetyUnitTests.testAuditTextNeverHoldsWhatWasTyped` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testHardBlockedAddresses` | `AgentSafetyUnitTests.testHardBlockedAddresses` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testKeyClassification` | `AgentSafetyUnitTests.testKeyClassification` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testOriginSpelling` | `AgentSafetyUnitTests.testOriginSpelling` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testStrictModeRuleList` | `AgentSafetyUnitTests.testStrictModeRuleList` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testWatchModeHosts` | `AgentSafetyUnitTests.testWatchModeHosts` | AgentSafetyE2ETests+HardBlocks.swift → AgentSafetyUnitTests+HardBlocks.swift |
| `AgentSafetyE2ETests.testHardBlocksSeeThroughATrailingDot` | `AgentSafetyUnitTests.testHardBlocksSeeThroughATrailingDot` | AgentSafetyE2ETests+Fields.swift → AgentSafetyUnitTests+Rules.swift |
| `AgentSafetyE2ETests.testHardBlocksSeeThroughMatrixParameters` | `AgentSafetyUnitTests.testHardBlocksSeeThroughMatrixParameters` | AgentSafetyE2ETests+Fields.swift → AgentSafetyUnitTests+Rules.swift |
| `AgentSafetyE2ETests.testPrintableKeyRule` | `AgentSafetyUnitTests.testPrintableKeyRule` | AgentSafetyE2ETests+Fields.swift → AgentSafetyUnitTests+Rules.swift |
| `AgentSafetyE2ETests.testQAOneLineCapHoldsAgainstCombiningMarks` | `AgentSafetyUnitTests.testQAOneLineCapHoldsAgainstCombiningMarks` | AgentSafetyE2ETests+QAReviewSecurity.swift → AgentSafetyUnitTests+Rules.swift |
| `AgentSettingsE2ETests.testPKCEMeetsRFC7636` | `AgentSettingsUnitTests.testPKCEMeetsRFC7636` | AgentSettingsE2ETests+CredentialsQA.swift → AgentSettingsUnitTests.swift |
| `AgentSettingsE2ETests.testQAOriginNormalizerRefusesHostileInput` | `AgentSettingsUnitTests.testQAOriginNormalizerRefusesHostileInput` | AgentSettingsE2ETests+UIQA.swift → AgentSettingsUnitTests.swift |
| `CommandBarCommandsE2ETests.testAtWordSearchesFirstWhileAgentsAreOff` | `CommandBarCommandsUnitTests.testAtWordSearchesFirstWhileAgentsAreOff` | CommandBarCommandsE2ETests+Agents.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testCommandsNeverPushMatchingTabsOffWithTheAskRow` | `CommandBarCommandsUnitTests.testCommandsNeverPushMatchingTabsOffWithTheAskRow` | CommandBarCommandsE2ETests.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testCommandsNeverPushTheSearchRowOff` | `CommandBarCommandsUnitTests.testCommandsNeverPushTheSearchRowOff` | CommandBarCommandsE2ETests.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testEveryTitleAndKeywordRunsItsOwnCommand` | `CommandBarCommandsUnitTests.testEveryTitleAndKeywordRunsItsOwnCommand` | CommandBarCommandsE2ETests.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testIncognitoStillFindsNewPrivateWindow` | `CommandBarCommandsUnitTests.testIncognitoStillFindsNewPrivateWindow` | CommandBarCommandsE2ETests+OpenedNames.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testIntranetNamesSearchFirstUntilOpenedThenOpenFirst` | `CommandBarCommandsUnitTests.testIntranetNamesSearchFirstUntilOpenedThenOpenFirst` | CommandBarCommandsE2ETests+OpenedNames.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testKeywordPlusWordsKeepsTheSearchRowSecond` | `CommandBarCommandsUnitTests.testKeywordPlusWordsKeepsTheSearchRowSecond` | CommandBarCommandsE2ETests.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testSearchFirstThenTheAddressUnlessTheSiteWasVisited` | `CommandBarCommandsUnitTests.testSearchFirstThenTheAddressUnlessTheSiteWasVisited` | CommandBarCommandsE2ETests+AddressBar.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testSiteSearchKeywordWithWordsSearchesThatSiteFirst` | `CommandBarCommandsUnitTests.testSiteSearchKeywordWithWordsSearchesThatSiteFirst` | CommandBarCommandsE2ETests+AddressBar.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarCommandsE2ETests.testWordsThatAreNotRealAddressesSearchAndEverythingElseStays` | `CommandBarCommandsUnitTests.testWordsThatAreNotRealAddressesSearchAndEverythingElseStays` | CommandBarCommandsE2ETests+AddressBar.swift → CommandBarCommandsUnitTests.swift |
| `CommandBarHistoryE2ETests.testAnOpenTabHidesTheSamePageInHistoryWhateverItsScheme` | `CommandBarHistoryUnitTests.testAnOpenTabHidesTheSamePageInHistoryWhateverItsScheme` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testDuplicatesCollapseAcrossSchemeWwwSlashFragmentAndTitle` | `CommandBarHistoryUnitTests.testDuplicatesCollapseAcrossSchemeWwwSlashFragmentAndTitle` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testLookAlikeHostsNeverBecomeTheTopSite` | `CommandBarHistoryUnitTests.testLookAlikeHostsNeverBecomeTheTopSite` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testPassThroughPagesAreNeverOffered` | `CommandBarHistoryUnitTests.testPassThroughPagesAreNeverOffered` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testPathsAndQueriesKeepTheirCase` | `CommandBarHistoryUnitTests.testPathsAndQueriesKeepTheirCase` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testSearchSuggestionsComeBeforeHistoryAndShareTheCard` | `CommandBarHistoryUnitTests.testSearchSuggestionsComeBeforeHistoryAndShareTheCard` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testTextThatStartsAVisitedSiteOpensThatSiteFirst` | `CommandBarHistoryUnitTests.testTextThatStartsAVisitedSiteOpensThatSiteFirst` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `CommandBarHistoryE2ETests.testTheMessengerListIsOneSiteRowThenSearchThenTheConversation` | `CommandBarHistoryUnitTests.testTheMessengerListIsOneSiteRowThenSearchThenTheConversation` | CommandBarHistoryE2ETests.swift → CommandBarHistoryUnitTests.swift |
| `ContentBlockingE2ETests.testListDetailTextCarriesCountsDatesAndShards` | `ContentBlockingUnitTests.testListDetailTextCarriesCountsDatesAndShards` | ContentBlockingE2ETests+BlockedCount.swift → ContentBlockingUnitTests.swift |
| `ContentBlockingE2ETests.testSiteHidingRulesGetTheirOwnShardsAndStayOffOtherSites` | `ContentBlockingUnitTests.testSiteHidingRulesGetTheirOwnShardsAndStayOffOtherSites` | ContentBlockingE2ETests+SiteHidingShards.swift → ContentBlockingUnitTests.swift |
| `EngineSecurityAuditE2ETests.testExtensionPageWebAccessibleMatching` | `ExtensionsUnitTests.testExtensionPageWebAccessibleMatching` | EngineSecurityAuditE2ETests.swift → ExtensionsUnitTests.swift |
| `ExtensionsE2ETests.testRealPathQA_NotificationRoutingConsumesExtensionClicksAndLeavesWebsiteOnes` | `ExtensionsUnitTests.testRealPathQA_NotificationRoutingConsumesExtensionClicksAndLeavesWebsiteOnes` | ExtensionsE2ETests+RealPathQA.swift → ExtensionsUnitTests.swift |
| `ExtensionsE2ETests.testVersionComparatorEdgeCases` | `ExtensionsUnitTests.testVersionComparatorEdgeCases` | ExtensionsE2ETests+StoresUpdates.swift → ExtensionsUnitTests.swift |
| `FavoritesPreviewBadgesE2ETests.testTitleRuleAcceptsCountsAndRefusesLookalikes` | `FavoritesPreviewBadgesUnitTests.testTitleRuleAcceptsCountsAndRefusesLookalikes` | FavoritesPreviewBadgesE2ETests.swift → FavoritesPreviewBadgesUnitTests.swift |
| `HistorySwipeE2ETests.testModelAbandonAndALostEnd` | `HistorySwipeUnitTests.testModelAbandonAndALostEnd` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelClaimsAHorizontalStartWithHistoryAndAFreeEdge` | `HistorySwipeUnitTests.testModelClaimsAHorizontalStartWithHistoryAndAFreeEdge` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelCommitByFlickSpeed` | `HistorySwipeUnitTests.testModelCommitByFlickSpeed` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelGivesBackWhatIsNotASwipe` | `HistorySwipeUnitTests.testModelGivesBackWhatIsNotASwipe` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelMomentumIsSwallowedOnlyAfterAClaimedGesture` | `HistorySwipeUnitTests.testModelMomentumIsSwallowedOnlyAfterAClaimedGesture` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelNaturalAndNonNaturalScrolling` | `HistorySwipeUnitTests.testModelNaturalAndNonNaturalScrolling` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelNudgeProgressAndCommitByDistance` | `HistorySwipeUnitTests.testModelNudgeProgressAndCommitByDistance` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `HistorySwipeE2ETests.testModelWaitsForThePageAtMostFiftyMilliseconds` | `HistorySwipeUnitTests.testModelWaitsForThePageAtMostFiftyMilliseconds` | HistorySwipeE2ETests.swift → HistorySwipeUnitTests.swift |
| `PasswordsE2ETests.testStrongPasswordGeneratorShapeAlphabetAndRules` | `PasswordsUnitTests.testStrongPasswordGeneratorShapeAlphabetAndRules` | PasswordsE2ETests+StrongPassword.swift → PasswordsUnitTests.swift |
| `ShortcutsE2ETests.testDefaultShortcutsNeverShareAKeyOrUseAReservedOne` | `ShortcutsUnitTests.testDefaultShortcutsNeverShareAKeyOrUseAReservedOne` | ShortcutsE2ETests.swift → ShortcutsUnitTests.swift |
| `SpaceSuggestE2ETests.testMemoryIsBoundedAndSafe` | `SpaceSuggestUnitTests.testMemoryIsBoundedAndSafe` | SpaceSuggestE2ETests.swift → SpaceSuggestUnitTests.swift |
| `SpaceSuggestE2ETests.testScoringRules` | `SpaceSuggestUnitTests.testScoringRules` | SpaceSuggestE2ETests.swift → SpaceSuggestUnitTests.swift |
| `SpaceSuggestE2ETests.testTextNeverCarriesMoreThanTitleAndHostWords` | `SpaceSuggestUnitTests.testTextNeverCarriesMoreThanTitleAndHostWords` | SpaceSuggestE2ETests.swift → SpaceSuggestUnitTests.swift |
