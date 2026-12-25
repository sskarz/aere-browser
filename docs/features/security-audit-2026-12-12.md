# Security audit (overnight red-team, 2026-12-12)

Seven parallel reviews of Aere's own code: the agent bridge and `aere` helper, agent sessions / driver / pane, the
engine and web content, extensions and content blocking, data and storage, updates and release tooling, and every
JavaScript bridge. Only local builds and local fixture pages were used. Product rules were kept as decisions, not
treated as bugs: agents get the user's full login environment, and Aere never changes how a harness behaves.

No Critical issue was found. The page-world bridges, password autofill, CRX verification, zip extraction, native
messaging, certificate handling, private-window storage and the Sparkle wiring held up.

## Findings, by severity

| ID | Severity | Finding | Status |
|---|---|---|---|
| EN-4 | High (if WebKit doesn't mark downloads itself) | Downloads had no `com.apple.quarantine` mark, so Gatekeeper never checked a downloaded app or `.command` | Patched (`DownloadCenter.applyQuarantine`); private downloads carry no addresses |
| BR-1 | Medium | Agent processes inherited Aere's open descriptors: the bridge's listening socket, live helper connections, other chats' pipes (a child could steal pane keys) | Patched (`POSIX_SPAWN_CLOEXEC_DEFAULT`, CLOEXEC on bridge sockets and pipe ends), test added |
| EN-1 | Medium | Page links (any frame, `a.click()`) launched other apps (`ssh:`, `smb:`, custom schemes) with no prompt | Patched: typed addresses and `mailto:` open; page links need a gesture and an "Open “App”?" card |
| EN-2 | Medium | Camera / mic / location card could be answered by a Return the page provoked; the grant is remembered | Patched (card press guard, like notifications) |
| EN-3 | Medium | Pill and lock named a page-started pending load's site while the attacker's page stayed on screen | Patched (`TabWebState.shownURL`), sidebar pill too |
| EX-1 | Medium | Custom filter lists could use `trusted-replace-fetch-response` and arbitrary `set-constant` strings on any site | Patched (trusted-only for built-in lists), test added |
| EX-2 | Medium | Extensions could open `file:` / `javascript:` URLs via `tabs.create` / `tabs.update` / `windows.create` | Patched |
| EX-3 / EN-6 | Medium | A web page could send the tab to any extension page (reissued as browser-initiated, skipping `web_accessible_resources`) | Patched (`ExtensionManager.extensionPageIsWebAccessible`), test added |
| AG-1 | Medium | Pane page text, selection, tab and history titles went into the user's own message unfenced (prompt injection) | Patched (untrusted-nonce fence) |
| AG-2 | Medium | A trailing-dot host (`checkout.stripe.com.`) slipped past agent hard blocks | Patched, test added |
| SC-1 | Medium | `update-appcast.sh` could run a planted `sign_update` from shared `/tmp` and hand it the Sparkle key | Patched (owner / mode / symlink checks) |
| SC-2 | Medium | Release and Dev builds reused fixed `/tmp` build folders another account could pre-seed | Patched (dmg, install-dev, e2e and bench scripts) |
| SC-3 | Medium | The Sparkle private key sits as a plain file in the home folder | Partly patched (script refuses loose permissions); **owner action: keep it in the Keychain and delete the file** |
| AG-6 | Medium | Agent adapters' npm dependencies aren't lock-pinned; Aere's `node_modules/.bin` is first on the agent's PATH | Versions patched 2026-12-24: `npm install --before` the review day (`AgentAdapterInstaller.packagesReviewed`); PATH order stays |
| DA-1 | Medium | Backups (7 daily, 4 weekly, `Replaced-*`) keep history and notes after Clear History / profile deletion | Patched 2026-12-24 for history: Clear History and Forget This Site reach the backups and `Replaced-*` (`BackupHistory.swift`), which go after 30 days. A deleted profile and deleted notes stay in the backups until they are rotated out |
| SC-4 | Low | Sparkle's `SUVerifyUpdateBeforeExtraction` was off | Patched (`Info.plist`); signed feed left for later |
| BR-2 | Low | The `aere` helper sent its key to whatever listened at the socket path | Patched (`getpeereid` owner check) |
| EX-6 | Low | Extension-triggered permission cards could be answered by an instant Return | Patched (press guard; the install card unchanged) |
| AG-3 | Low | Download card file names could carry bidi overrides (`invoice‮fdp.exe`) | Patched |
| AG-4 | Low | Watch mode looked only at the page's host, not the acted frame's | Patched (ref-based actions) |
| AG-5 | Low | Permission card cut commands at 240 characters | Patched (full command in tooltip) |
| DA-2 | Low | Deleted rows stayed readable in SQLite free space | Patched (`secure_delete=FAST`) |
| DA-3 | Low | Restore applied `settings.plist` without the manifest check | Patched |
| SC-5 | Low | Test-only launch switches worked in the Release app | Patched (Dev flavor only) |
| SC-6 | Low | Untracked source files could ship in a "clean" release | Patched |
| JS-1 | Low | Re-adding the `aere` handler to a shared extension controller could crash | Patched |
| BR-3 | Low | Unverified or denied MCP clients can hold all 16 bridge slots | Flagged |
| EX-4 | Low | Optional-only shimmed APIs usable without a grant | Flagged |
| EX-5 | Low | Filter-list regexes run on the main thread (UI freeze with a hostile list) | Patched 2026-12-24 (20 ms a match, then the pattern is dropped; lesson 2414) |
| EN-5 | Low | Downloads start without a gesture, including from iframes | Patched 2026-12-24: one a page starts by itself asks first (`PageDownloadStarts`) |
| AG-7 | Low–Medium (unconfirmed) | Page could move an iframe under the pointer between hit-test and click | Flagged (needs a run on a Mac) |
| Info | Info | BR-4/5/6, AG-8/9/10, EN-7/8/9, EX-7, JS-2/3/4, SC-7/8 | See the per-area notes below |

## Notes on the Info items

- BR-4: Connect-key hashes and "Always" answers live in user defaults any same-user process can write (documented).
- BR-5: the ChatGPT sign-in callback port allows reuse; PKCE keeps a stolen code useless.
- BR-6 / AG-8: the ACP file sandbox and upload folders limit the browser, not an agent that already has the user's
  full permissions by product rule.
- AG-9: a Unicode look-alike host an agent supplies may show unconverted on the first grant card.
- AG-10: the one-line page title in pane messages is not fenced (200 characters, control characters stripped).
- EN-8: `Info.plist` registers `.webarchive` files; web archives have historically let a page run as another site.
  Worth dropping the type unless it is used.
- EN-9: `userInitiatedURL` is kept for the tab's life.
- EX-7: Firefox `.xpi` packages are not signature-checked (https to Mozilla hosts only).
- SC-7: no secrets in the 134 commits of history; `.gitignore` now covers key and token file patterns.
