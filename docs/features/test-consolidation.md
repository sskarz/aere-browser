# Consolidated tests: how merged tests work, and the rules

On 2026-12-06 the E2E suite went from 1,391 tests in 151 classes to 520 in 54, and a full run from 33 to 16 minutes. Every behaviour and every guarded lesson kept at least one check. The map from old test names to new ones is in this file's Git history (before 2026-12-24).

Where a new test belongs (unit or E2E) is in [unit-tier.md](unit-tier.md). Waiting without fixed sleeps is in [test-sleeps.md](test-sleeps.md). This page is about tests in `Aere BrowserE2ETests`.

## How a merged test works

- One class per feature: `Features/<Feature>E2ETests.swift`, with `+<Topic>.swift` extension files. Whole-app classes are in `Suite/`.
- A test runs 2 to 5 old tests as named parts: `scenario("<OldClass>.<oldTest> (#lessons)") { … }`. Every failure inside a part starts with its name (#782), so a failure in a merged test still says which behaviour broke. The old class names in these strings no longer exist as classes.
- Sessions do not wait for WebKit to remove their data stores. Stores are swept every 30 tests and at the end of a class (#781), and the Networking process restarts every 30 tests (#780).

## Rules for new tests

1. **Put a test in its feature's class.** Past about 1,500 lines, add `<Feature>E2ETests+<Topic>.swift` with `extension <Feature>E2ETests`. No new class per milestone, QA round or bug. Opt-in tests (network, real model, real data, videos) stay in their own `Real*` or demo classes, which skip without their environment variable.
2. **Prefer a new scenario in an existing test** when the setup is the same: `try await scenario("<what it guards> (#NNN)") { … }`.
   - At most 5 scenarios in a test.
   - The scenario's name says the behaviour and its lesson numbers.
   - The test's doc comment lists "Guards lessons: #…", with one-digit lessons written as `#005`.
   - A part that can `XCTSkip` is a test of its own: a skip also skips every later scenario (#786).
3. **Each scenario starts from a known state.**
   - `relaunchSession(…)`, or `resetScenarioState()` for a fresh fixture server and session.
   - Reset every static hook at its start (`defer`) and in `tearDownWithError` (#785).
   - Count fixture requests from a baseline or `clearRequests()` taken in that scenario (#784).
4. **No overrides for speed.** Don't add relaunch or teardown overrides, and never shut a session down by hand: the harness also cleans the defaults suite. A class that must see stores gone right after a session sets `waitsForDataStoreRemoval = true`.
5. **Waits.** A positive wait is `waitUntil { … }`. A wait for "nothing happens" follows [test-sleeps.md](test-sleeps.md). A test that shortens a guard for speed keeps one scenario on the real value (#792). A query that is expected to be empty needs a positive control in the same query (#795).
6. **Speed in the test build.** Pixel or array work over large images uses Accelerate or libc, because Swift loops are slow with `-Onone` (#790; `LayoutInk` in `Harness/LayoutSupport.swift`). Seed sidebar items across Spaces, not thousands into one (#791).
7. **Prove that it bites.** When a test guards a lesson, break the app on purpose once and check that the test fails with the scenario's name. Where the app has layered guards, break every layer (#787).
8. **Helpers.** Shared ones go in `Harness/<Area>Support.swift`. One copy per class; an extension file uses the class's helper. Before merging two helpers with the same name, compare their bodies: with different parameter lists Swift silently picks the other one (#783).

## Method for a next round

1. **List every test** with its file, duration and the lessons it guards. Measure again on the current harness first; old durations can be wrong by a factor of three (#789).
2. **Look for waiting before merging.** A session's start and teardown cost about 0.06 s then, so merging alone saved almost nothing (#799). The time was in the wait for data stores, a few slow tests, and fixed sleeps.
3. **Merge per feature family,** one builder and then a separate checker. The checker compares old and new test by test, breaks the app on purpose at least six times and expects a failure that names the scenario, and runs the classes twice.
4. **Check coverage with a script:** every old test has one destination that exists, and every lesson it guarded is still named there.

What saved most: seeding 50 items per Space instead of 1,000 in one (154 s to 8 s), vImage and `memcmp` instead of Swift pixel loops (187 s to 20 s), shorter fake-engine delays (50 s to 2 s; #796), and one wait for the end of a crossfade instead of a fixed sleep (55 s to 16 s).

## Lessons

#780 to #799 in [bugs-and-lessons.md](../bugs-and-lessons.md). Not named above: a cancelled result is not proof of a rejection (#788), stored `let`s in a test extension (#793), three-digit lesson numbers for the coverage script (#794), memory deltas after a sleep (#797), empty defaults files that cfprefsd writes back (#798).

## Known gaps

- The fallback colour of `beginBackdrop` (#505) is only checked through its result.
- #430 (layout reading back animated frames) is caught only by the opt-in `RealSiteRenderingE2ETests`.
- The real hover delay of link previews has no test, and neither have lessons #724 and #726.
