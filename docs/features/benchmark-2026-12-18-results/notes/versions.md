# Browser versions and sources (installed 2026-12-18 ~01:25 PT, Mac mini, macOS 27.2.1 26B131)

| Browser | Version (build) | Source | Checks |
| --- | --- | --- | --- |
| Aere Browser | 1.0.0 beta 37 (971) | GitHub release v1.0.0-beta.37 (published 2026-12-18 09:17 UTC), `Aere-Browser-1.0.0-971.dmg`, 28,535,112 bytes = appcast.xml on main; sha256 db78278a…8550 | codesign --deep --strict OK; spctl: Notarized Developer ID (UK7W47N4TX) |
| Ardia | 0.2.51 (155), arm64 | GitHub release ardia-browser/ardia v0.2.51 (2026-12-13), `Ardia-0.2.51.dmg`; sha256 85647d9d…7790. Newer items on that page are engine pre-releases only | codesign --deep --strict OK; spctl: Notarized Developer ID (U5L5T3NGVV) |
| Zen | 1.26b (126.12.10) | already installed; = latest GitHub release 1.26b (2026-12-10), no update needed | spctl: Notarized Developer ID; codesign --strict flags "detritus" xattr on libgkcodecs.dylib (non-strict OK) |
| Chrome | 159.0.8154.113 | already installed; the official dmg (dl.google.com …/stable/GGRO/googlechrome.dmg) fetched tonight is the same 159.0.8154.113. versionhistory.googleapis.com lists 160.0.8195.45 as current stable (staged rollout not yet served by the dmg); not updated | spctl: Notarized Developer ID; codesign --strict flags "detritus" xattr in a helper (non-strict OK) |
| Dia | 1.62.2 (93918) | already installed; = newest item in releases.diabrowser.com/BoostBrowser-updates.xml; profile ~/aere-bench-profiles/dia untouched | codesign --deep --strict OK; spctl: Notarized Developer ID |
| Safari | 27.2 (22625.2.8.11.9) | system, macOS 27.2.1 (kept per owner) | — |
| macmon | 0.12.2 | brew install macmon (bottle) | — |

Previous Aere (1.0.0 build 969) backed up to ~/browser-app-backups/20261218/Aere Browser 969.app
