# Sync between Macs — design (not built)

Status: design only (gap round, 2026-12-10). Nothing here is implemented. Building it needs the owner's decision on the questions at the end.

## What would sync

| Data (table / folder) | Sync? | Why |
|---|---|---|
| Profiles (`profiles`) | Yes | Everything else hangs off a profile. |
| Spaces (`spaces`: name, theme, colour, icon, order) | Yes | Arc's core promise. |
| Favorites, Pinned tabs, pinned folders (`sidebar_items`, kind tab/folder) | Yes | Titles, URLs, home URL, order, parent. Never the live page state. |
| Today tabs | Optional, off by default | Arc synced them; they churn a lot and leak what you are reading now. |
| Easels (`easels` + `EaselImages/`) | Yes | Document JSON as a record, pictures as assets. Undo history stays local. |
| Notes (`notes`) | Yes | Text + title. |
| Boosts (`boosts`), ATC rules (`atc_rules`), site search engines, custom shortcuts | Yes | Small, hand-made, painful to redo. |
| Live Folder sources (`live_folders.feed_url`) | Yes | Items are refetched on each Mac. GitHub tokens never sync. |
| Site settings (`site_settings`) | Later | Per-site answers (zoom, autoplay, dark, privacy switches) are nice to have; camera / mic / notification answers stay per Mac. |
| History, page vectors, archive, windows, captures, favicons, downloads | No | Large, private, or per Mac. |
| Passwords, addresses | No | Passwords live in the Keychain (iCloud Keychain already syncs them if the user wants); addresses stay local. |
| WebKit website data (cookies, storage) | Never | Not ours to move. |
| Incognito | Never | Nothing is stored. |

## Two ways to do it

**A. CloudKit private database (recommended).** No server for us to run or pay for, the user's Apple ID is the account, data is end-to-end encrypted for `encryptedValues` fields, works with Advanced Data Protection. Use `CKSyncEngine` (macOS 14+): it handles change tokens, batching, retries, push-triggered fetches and account changes. One record zone per profile (`profile-<uuid>`), record types `Space`, `SidebarItem`, `Easel`, `Note`, `Boost`, `ATCRule`, `Setting`; Easel pictures as `CKAsset`. Needs: an iCloud container in the developer account (`iCloud.com.sanskarthapa.Aere-Browser`), the iCloud + push entitlements on the Release app, a provisioning profile (Developer ID builds can use CloudKit with a provisioning profile embedded). The Dev build would use the development CloudKit environment, so tests never touch production data.

**B. Our own server.** Works off Apple platforms later, but needs accounts, hosting, encryption we design ourselves, and a privacy policy. Not worth it for a macOS-only browser.

## Shape inside the app (for A)

- **Change tracking:** every synced table gets `modified_at REAL` and a `sync_state` (clean / dirty / deleted) column, or one `sync_outbox(table, id, op, at)` table filled by triggers so existing write paths need no changes. Deletes become tombstones until the server confirms.
- **Engine seam:** a `SyncEngine` protocol (like `TabEngine` / `AIEngine`) with `CloudKitSyncEngine` and a `FakeSyncEngine` for tests that simulates two Macs in one process (two stores, one fake server, delivery order under test control).
- **Conflicts:** last writer wins per field for names, colours, order; sidebar order uses the existing gap-allowed sort orders so concurrent inserts rarely clash; an Easel or Note edited on two Macs offline keeps both (the loser becomes "<title> (conflict)") rather than merging JSON.
- **Applying remote changes:** through `Workspace` like any other mutation (memory → store → observers), never by writing SQLite behind its back, so open windows update live; a remote delete of the selected tab closes it as if the user had.
- **Privacy:** synced URLs pass through `URLCopier.shareable` (no credentials) and the tracking-parameter cleaner; GitHub tokens, passwords, cookies never leave the Mac.
- **Settings:** Settings ▸ General "Sync with iCloud" (off by default), per-kind switches, "Last synced" line, "Remove data from iCloud" (deletes the zones).
- **Tests:** two-store scenarios with the fake engine: create / rename / move / delete on each side, offline edits on both then reconnect, profile delete, account sign-out (local data kept, sync off), schema upgrade with an older peer, 5,000 items.

## Questions for the owner

1. CloudKit (A) or our own server (B)? A is recommended.
2. Create the iCloud container `iCloud.com.sanskarthapa.Aere-Browser` in the developer account (agents can't), and accept that sync works only in Release / properly signed builds.
3. Sync Today tabs (Arc did), or only Pinned / Favorites?
4. Site settings in the first version, or later?
5. Should Shared Spaces (live, Arc Members style) come after sync? The no-server "Share Space…" export built in this round covers one-way sharing.
