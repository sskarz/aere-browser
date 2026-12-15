# tools/props: property and model tests for Aere's pure logic

A side SwiftPM package that checks Aere's pure logic with [tear](https://github.com/anomalyco/tear)'s
`TearPBT` property tests. It generates hundreds or thousands of inputs per property, shrinks any failure to a
minimal case and prints a replay token. It adds a quick second layer next to the E2E suite: no xcodebuild, no
slot and no windows, so it is safe to run from parallel worktrees.

The sources are the app's own files, linked in through relative symlinks in `Sources/AereLogic` and
`Sources/AereAgentLogic`. Small stand-ins in `Stubs.swift` and `FakeAgentChatProcess.swift` replace the app
types those files mention but the tests don't exercise. Both targets compile like the Xcode project: Swift 5
mode, default MainActor isolation, approachable concurrency.

## Run

```sh
cd tools/props && swift test -j 2
```

`tools/unit.sh` and `tools/unit.sh --quick` run these too, so a change to the app that breaks their build shows up.

The first build fetches tear and takes about a minute. After that a run takes seconds.

## What is covered

| File | Properties |
|---|---|
| `Engine/AddressResolver.swift` | `javascript:` in any case, with whitespace or invisible characters, never becomes a URL. Inner whitespace is always a search. The search URL's `q` decodes back to the query. |
| `AgentKit/AgentRPCChannel.swift` | Concurrent requests with 0-2 ms timeouts always resolve. This is the regression check for 362eae2: with that fix reverted, the property fails. Each request ends with its own answer. Exit closes every open request. `parse` handles junk, responses, requests and notifications, and boolean ids. `AgentChatText.line` gives one clean line. |
| `Design/SpaceColor.swift` | Stored JSON round-trips. Decoding any numbers gives a normalised colour. Junk never crashes. |
| `Features/Shortcuts/KeyCombo.swift`, `ShortcutBindings.swift` | A combo from any key event survives storage. After any sequence of bind, swap, unbind and reset edits, no combo belongs to two shortcuts, none is reserved or missing ⌘/⌃, and a relaunch reads back the same bindings. |

Three properties found real app bugs on their first run, all fixed in the same change and kept as their
guards: a boolean response id in `parse` answered request 0 or 1, `AgentChatText.line` could end in a space
after its 300-character cut, and `SpaceColor.Stop` hue normalisation drifted by one ulp on a second pass. Each
test's comment explains its bug. A new bug a property finds can be parked with Swift Testing's
`withKnownIssue` (with the shrunk counterexample in a comment) until the app is fixed.

Some code is left out on purpose because it is AppKit, WebKit or MainActor UI, or needs Sparkle: the updater
and appcast code, drawing, windows and `AgentChatProcess` itself. To add a file, symlink it into the matching
target, stub only what fails to compile, and make sure a planted bug fails the new property before you trust
it.

## The tear pin

`Package.swift` pins `.package(url: "https://github.com/anomalyco/tear", exact: "0.3.1")`. That is tear's
latest release, and the root `Package.swift` at the tag exposes `TearPBT`. `Package.resolved` is committed.
tear is young (0.x, mostly one author, a prebuilt unsigned Rust static library linked into the test binary,
and an API that is still moving). For now it stays out of the Xcode project and CI. Bump the pin deliberately,
then run everything again.

## When a property fails

The failure report shows the shrunk counterexample and a replay line:

```sh
PBT_REPLAY=tpbt2_... swift test -j 2 --filter <testName>   # replays exactly that case
PBT_MAX_RUNS=100000 swift test -j 2                         # a longer campaign
PBT_SEED=<seed> swift test -j 2                             # rerun a whole run
```

`timedRequestsAlwaysResolve` is a stress property. tear doesn't control Swift's scheduler, so a token replays
the same burst of requests but not the same thread interleaving. Run a failure several times, or with a
larger `PBT_MAX_RUNS`.

Failing cases are also saved to `.tear-failures/`, which is gitignored, and replayed first on the next run. Delete the folder to start fresh.
