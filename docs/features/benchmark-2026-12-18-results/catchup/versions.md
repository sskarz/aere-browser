# Catch-up round: browser versions (installed 2026-12-18)

| Browser | Version | Source | sha256 of the download | Signature |
|---|---|---|---|---|
| Helium | 0.23.4.1 (arm64) | github.com/imputnet/helium-macos release 0.23.4.1, `helium_0.23.4.1_arm64-macos.dmg` (111,513,841 bytes) | `58cfa73de95d0a0ee843680797baa93819bd82e33dff40a266162f550ef85337` (matches the release's published digest) | Developer ID imput LLC (S4Q33XPHB4); app notarized and stapled (the dmg itself is not notarized) |
| Aside | 2.0.2650.118 (arm64) | releases.aside.com/dev-updater, `Aside-2.0.2650.118-arm64.dmg` (217,456,161 bytes) | `31aed1f4fe1aa2419707f37f8354c5c3d284f53b19fbb392a02bac0a8e463d8f` (matches Homebrew's cask) | Developer ID At Inc. (8CPD4K4TBB); dmg and app notarized (no stapled ticket on the app) |
| Ardia | 0.2.51 | /Applications/Ardia.app (already installed); a copy in ~/aere-agent-bench/app for the agent bench | n/a | codesign verified |
| Ardia CLI | 0.9.0 | github.com/ardia-browser/plugins release cli-v0.9.0, `cli-plugin-0.9.0-macos-arm64.tar.gz` | `7128c3a0b29a2d4171636ef99dd342a317301b7fd6ad949b7a95b3c02fe3beee` (the digest Ardia 0.2.51's signed app pins) | binaries signed, team U5L5T3NGVV |

Aside is a Chromium browser; its first run offers sign-in with "Use Aside without an account". The speed rows run
without an account; its AI agent needs one.

The Ardia CLI is installed the way Ardia's Settings › Plugins installs it (copy in
~/Library/Application Support/Ardia/Programs/cli, link ~/.local/bin/ardia), without the post-install steps that write
agent skills into Claude Code / Codex (`skills install --auto`, `skills refresh`) or update cua-driver
(`computer refresh`). The agent bench installs Ardia's skill into each run's own workdir.
