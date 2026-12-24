# Contributing to Aere Browser

Thanks for helping. Aere is a native macOS browser written in Swift on system WebKit. Read [`docs/start-here.md`](docs/start-here.md) first: the rules for every change, and which page to read for the part you touch.

## Before you start

- **macOS 26 or later**, and Xcode with the macOS 27.3 SDK (the project is in Xcode's JSON project format, `project.xcproj`).
- Open an issue for anything bigger than a small fix, so we can agree on the design first — or drop into the [Aere Discord](https://discord.gg/uMwEbeAF6b) (the official community for all Aere products) for questions and design discussion. Layout and behaviour may borrow from Arc, Zen or Safari, but everything is drawn in Aere's own "Scribble" style (ink outlines, hard checker shadows, dot-grid paper, one red accent). Never a straight visual copy.

## Build and test

```bash
# Compile the app and both test targets (safe: runs nothing)
xcodebuild build-for-testing -project "Aere Browser.xcodeproj" -scheme "Aere Browser" \
  -destination "platform=macOS" -derivedDataPath /tmp/aere-dd -skipPackagePluginValidation

# Run the unit tests (plain XCTestCase, no window; seconds)
tools/unit.sh

# Run the app-hosted E2E tests (they run behind your windows)
tools/e2e.sh -only-testing:"Aere BrowserE2ETests/<FeatureClass>"
```

**Before every merge, run `tools/e2e.sh --premerge`** (the unit tests and the E2E tests that matter most to your change, under 3 minutes after the build). When it says the change reaches the whole app, run the full suite too: `tools/unit.sh` and `tools/e2e.sh --workers 3`. The full suite also runs at night and before every release. `tools/e2e.sh --changed` picks E2E classes only; it never covers the unit tests.

**Never add XCUITest tests.** XCUITest puts macOS in Automation Mode and takes over your mouse and keyboard.

Debug builds are **"Aere Browser Dev"** (own bundle id, storage and icon), so they never touch a Release install.

## Pull requests

- One feature or fix per pull request, with E2E tests in the feature's test class (`Aere BrowserE2ETests/Features/<Feature>E2ETests*.swift`).
- Update the docs with the change: the feature's `docs/features/*.md`, `docs/development.md` (architecture item, layout), and a numbered lesson in `docs/bugs-and-lessons.md` for every real bug's root cause.
- **Managing things:** whatever a person (or an agent) can make, they can also find, open, rename, close and remove. Go through the checklist in [`docs/design/managing-things.md`](docs/design/managing-things.md#checklist-for-every-new-feature) and write the new thing down in `ManagedItems`; `tools/unit.sh` fails without it.
- Keep the shared design tokens (`AereTheme`, `AereMotion.Timing`); no hard-coded colours or durations in views.
- Expose a stable `aere.*` accessibility identifier on anything a test must find or press.

## Sign-off (DCO)

Every commit must be signed off under the [Developer Certificate of Origin](https://developercertificate.org/): add `Signed-off-by: Your Name <you@example.com>` with `git commit -s`. It states that you wrote the change (or have the right to submit it) under the project's licence, the GPL v3.

## Licence

By contributing, you agree that your contributions are licensed under the GNU GPL v3 ([`LICENSE`](LICENSE)).
