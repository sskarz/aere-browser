# Separate profiles (owner's report, 2026-12-05)

> "Why is there only one profile I can make when pressing the plus button at the bottom left? It's only Personal. I should be able to make a new profile that shares nothing with other profiles: separate passwords, history and so on."

## Why only "Personal"

Nothing was broken. Profiles exist since M4 (`Workspace.createProfile`, one `WKWebsiteDataStore(forIdentifier:)` each, switcher card, manager card), but:

- The + at the bottom left is `newSpaceButton`: it only made a Space.
- The one way to a new profile was footer pill (`aere.profileSelector`, "Personal") → "Manage Profiles…" → type a name in the field at the bottom of the manager → "Add Profile". Five clicks, and not mentioned anywhere near the +.
- The New Space editor shows a "Profile" chip row, but with one profile it is a single chip that looks like a label.
- A profile made in the manager had no Space until you chose it in the switcher (it then got one lazily), so it did not show in the footer.

Model kept (Arc's): a profile owns its Spaces, a Space belongs to exactly one profile, choosing a Space of another profile switches the window's profile (`switchToSpace`; the pill follows). Verified by `testChoosingASpaceOfAnotherProfileSwitchesTheProfile`.

## UI

| Where | What | ids |
|---|---|---|
| Sidebar + (bottom right of the footer; kept `aere.newSpaceButton`) | A Scribble card anchored on it: "New Space" (opens the Space editor as before), "New Profile…" | `aere.newMenuCard`, `aere.menu.newSpace`, `aere.menu.newProfile` |
| Footer profile pill → switcher card | "New Profile…" above "Manage Profiles…" | `aere.switcherNewProfileButton` |
| Command Bar / Tools ▸ New Profile… | `AppCommand.newProfile`, keywords "new profile", "add profile", "create profile", "profile(s)", "separate profile" (whole words); not offered in incognito (`refusedProfileRequests`) | |
| The naming card | Name field (Return creates), a note saying nothing is shared, Create / Cancel; empty and duplicate names (case-insensitive, "Private" and "Incognito" reserved) show an error and keep the card open | `aere.newProfileCard`, `aere.newProfileNameInput`, `aere.newProfileCreateButton`, `aere.newProfileCancelButton`, `aere.newProfileError` |
| Manager's Add Profile | Now also makes the first Space | unchanged ids |

`Workspace.createProfileWithSpace(name:)` makes the profile and a Space named after it (paper theme; a failed Space rolls the profile back). The naming card then switches the window to that Space, so the pill reads the new name and the footer shows its dot. The cards are in-window `OverlayCardView`s (no `NSMenu`, no sheet), so tests press the same buttons a person does. Profiles have no icon or colour in the model, so the card does not offer one (adding that is a schema change; not done).

Existing tests that pressed + to get the Space editor now press `aere.menu.newSpace` too (`SpacesSidebarSmoke`, `SpaceColorSmoke`). No new transitions were added (the cards use the shared overlay fade).

## Isolation audit

"Before" says what the code did before this change. "Fix" is what changed. Test names are in `AdversarialProfileIsolationE2ETests` unless noted.

| Data kind | Where stored | Keyed by | Isolated before? | Fix | Test |
|---|---|---|---|---|---|
| Cookies, localStorage, caches | `WKWebsiteDataStore(forIdentifier: profile.dataStoreID)` under `~/Library/WebKit/<bundle id>/WebsiteDataStore/` | profile's data store id | yes | none | `testCookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins` (127.0.0.1 and localhost; also `ProfilesSmokeE2ETests`) |
| History + its FTS index | `history` (+ `history_fts` external-content index, triggers) | `(profile_id, url)` UNIQUE | yes | none | `testHistoryAndItsSearchIndexAreSeparate` (rows, search, Command Bar provider, raw FTS join) |
| Command Bar: history suggestions | `searchHistory(profileID:)` | window's profile | yes | none | `testCommandBarNeverSuggests…` |
| Command Bar: tabs / pinned / favorites | memory (`todayItems`, `pinnedTree`, `favorites(for:)`) | Space / profile | **no**: tabs and pinned tabs of every other Space were suggested | only Spaces of the current profile (#649) | `testCommandBarNeverSuggests…`; `ScenarioWorkflows.testMultiProfileResearchDay` (changed) |
| Command Bar: "Switch to Space" | all Spaces' names | none | shared by design: names only, it is how you reach another profile | documented | same test (positive) |
| Passwords | login keychain, service `<prefix>passwords.<profile id>` (tests: `InMemoryPasswordStore`) | profile id | yes | none | `testPasswordsAndNeverSaveExceptionsAreSeparate` |
| "Never save for this site" | `password_exceptions` | `(profile_id, origin)` | yes | none | same |
| Addresses | `addresses` | `profile_id` | yes | none | `testAddressesAreSeparate` |
| Site settings (zoom, camera, mic, location, content blocking per site) | `site_settings` | `(profile_id, origin)` | yes | none | `testSiteSettingsZoomAndPermissionsAreSeparate` |
| Notification permissions | `site_settings.notifications` | `(profile_id, origin)` | yes | none | `testNotificationPermissionsAreSeparate` |
| Favicons | `Favicons/<profile id>/` + memory | `Key(profileID, origin)` | yes | none | `testFaviconsAreSeparate` |
| Downloads list (card + Library) | `DownloadCenter.items` (app-wide); files go to ~/Downloads | `DownloadItem.profile` | **no**: card and Library listed every persistent profile's downloads | `listsDownload(_:)` filters by the Space's profile (#647) | `testDownloadsListsAreSeparate` |
| Easels + pictures | `easels` (via Space), `EaselImages/<profile>/<easel>/` | Space, profile folder | yes | none | `testEaselsAndTheirPicturesAreSeparate` |
| Notes + FTS | `notes`, `notes_fts` | `profile_id` | yes (search); **restore re-bound a note to another profile** | `restoreNote` refuses a different profile (#648) | `testNotesAndTheirSearchAreSeparate`, `testArchiveIsSeparate…` |
| Live Folders | `live_folders` / `live_folder_items` via their sidebar rows | row's profile (cascade) | yes | none | `testLiveFoldersAreSeparate` |
| Captures | `Captures/<profile id>/` | folder | yes | none | `testCapturesAreSeparate` |
| Archive (drawer) | `archived_tabs` | `profile_id` | yes (drawer); Easel restore already refused another profile | note restore now also refuses | `testArchiveIsSeparate…` |
| Closed-items stack (⇧⌘T) | per window, memory | none | **no**: reopened any entry into the Space in front | entries carry their profile; ⇧⌘T takes the newest of the profile in front (#648). Decision: entries of other profiles wait; they are not dropped when you switch | `testReopenClosedItemOnlyReopensWhatTheProfileInFrontClosed`; `AdversarialEaselCanvasQA…AnotherProfile…` (changed) |
| Library card | built from the workspace and stores | current profile | yes, except Downloads | Downloads filtered (above) | `testLibraryShowsOnlyTheProfileInFront` |
| Extensions | `extensions` rows + one `WKWebExtensionController` per profile | `profile_id` | yes | storage removed with the extension; controller dropped with the profile (#651) | `CrossFeatureProfiles` (existing), `testBoostsAreSeparateAndExtensionsInstallIntoTheProfileInFront`, deletion test |
| Boosts | `boosts` | `(profile_id, origin)` | yes | none | `testBoostsAre…`, `CrossFeatureProfiles` (existing) |
| Content-blocking switch | per Space (meta) + per-site in `site_settings` | Space / profile | yes | none | `CrossFeatureProfiles` (existing) |
| Peek | tab uses the Space's profile | Space | yes | none | `CrossFeatureProfiles.testPeekCarriesTheSpaceProfileCookies` (existing) |
| Little Arc | tab uses the profile of the Space it would open in (ATC target / default); moving to another profile's Space reloads | Space | yes (M15a) | none | `LittleArcProfilesSmoke` (existing) |
| Importers | Spaces, bookmarks, history | target Space | **no**: Spaces went to the first profile, history to the target's | `importSpaces(_:profileID:)` (#650) | `testAnImportGoesIntoTheProfileOfItsTargetSpace` |
| Window restore | `windows` → Space | Space (cascade) | yes | none | `AdversarialPersistence` (existing) |
| Split groups, selected items | via Space | Space | yes | none | |
| Autofill suggestions | from `addresses` / keychain by tab profile | profile | yes | none | `AddressAutofill`, `Passwords` classes (existing) |

Shared on purpose (settings, not browsing data): Settings (search engine, shortcuts, layout, site-search list), Air Traffic Control rules (they route links *to* a Space; a rule's target Space belongs to one profile), custom content-blocking rules, filter lists, the app's Spaces list in "Switch to Space". Incognito is a separate non-persistent workspace and is untouched.

"Move a Space to another profile" in the Space editor re-binds that Space's rows (and Easels / notes) to the other profile on purpose; the pages reload under the other profile's cookies. That is the user's own action, not a leak.

## What deleting a profile removes (`Workspace.deleteProfile`)

All of it, checked by `testDeletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone` with a second profile filled with the same kinds:

- Memory: Spaces, sidebar items, Easels, notes, Live Folders, Boosts, extension records (and files of the installed copy), passwords (store `removeAll`), "never" exceptions, addresses, site settings and notification answers, delivered notifications, the profile's tabs/Peek/Little Arc (closed before the store goes), download list entries (new), the extension controller (new).
- Disk: the data store (`WKWebsiteDataStore.remove(forIdentifier:)`, retried up to ~5 s; the test checks it is gone from `allDataStoreIdentifiers`), `Favicons/<profile>/`, `Captures/<profile>/`, `EaselImages/<profile>/`.
- SQLite (cascade from `profiles`): spaces, sidebar_items, history (+ `history_fts` rows by trigger), archived_tabs, site_settings, password_exceptions, addresses, notes (+ `notes_fts` by trigger), boosts, extensions, easels / split_groups / windows (via spaces), live_folders / live_folder_items (via sidebar_items). The test counts every table with a second SQLite connection, plus FTS `MATCH` for both indexes and orphan Live Folder rows.
- Personal's rows, files, logins, data store and favicon folder are checked untouched.

Schema: none (v19 was reserved and not used).

## Unverified

- The real Keychain path (`KeychainPasswordStore`): the suite uses the in-memory store; isolation there rests on the service name carrying the profile id (asserted) and the query code. Deleting a profile's keychain items on a real Mac was not run.
- Extension storage removal with a persistent `WKWebExtensionController`: tests use non-persistent controllers, so `removeData` is compiled and reasoned about but never reaches real storage.
- The New menu card and naming card on a real screen (position near the + at different sidebar widths; snapshots `/tmp/aere-e2e-snapshots-slot3/separate-profiles-plus-menu.png` and `…new-profile-card.png` show the test-host layout only).
- Real downloads into ~/Downloads, real Notification Center, real WebKit data store removal under a long-running profile with many tabs.
- Release build.

## Decisions to confirm

1. Command Bar no longer suggests tabs/pinned tabs of other profiles' Spaces (it used to switch Space and profile). Say if you want them back.
2. ⇧⌘T keeps other profiles' entries until you are back in their profile (instead of dropping or reopening them in the wrong one).
3. Downloads card / Library list only the profile in front's downloads.
4. No profile icon or colour (the model has none).

## QA findings (adversarial round)

`AdversarialProfilesQAE2ETests` (14 tests, all pass). What was tried and what it found:

| Probe | Result |
|---|---|
| Blank, zero-width-only, bidi-override, control-character, 61- and 300-character, emoji (joined too), RTL, case / composed-vs-decomposed duplicates, "INCOGNITO", rename to a twin | **Bug #655**: no length cap, invisible / direction characters kept (a zero-width-only name passed as non-empty). Fixed (cap 60, cleaning); duplicates by case and normalization were already refused |
| Imported Space with a 300-character name | would have failed `createSpace` after the cap and been skipped silently (`try?`): `uniqueSpaceName` cuts suggested names (#655) |
| + card: Return, Esc, outside click; naming card Esc / outside click / Create pressed twice + Return | **#656**: card ignored the keyboard. Fixed. Double press makes one profile and one Space |
| Incognito: + card, naming card, Tools / Command Bar entry, switcher button | refused / absent, counted in `refusedProfileRequests`; no profile made |
| Delete the profile in front, create "Work" again | new profile id and data store id, no cookie, localStorage, history (+ FTS), password or address; old store gone from disk |
| Delete with a Peek and a running download open; with a Little Arc open | Peek and Little Arc closed, download entry gone, no web view keeps the store |
| Delete the last remaining profile | refused (`lastProfile`) |
| Tab moved to another profile's Space (cookie, localStorage) | reopens under the new data store, nothing travels (existing behaviour, now pinned) |
| Split pane moved to another profile | leaves the split; the split it left keeps the other panes; cannot be added back from another profile |
| Space moved to another profile (editor) with an Easel picture | **Bug #657**: pictures stayed under the old profile's folder. Fixed (`EaselImageStore.moveEasel`) |
| ATC rule routing a link into another profile's Space, two windows | tab uses the target profile's store with no Personal cookie; the other window stays on its profile |
| Animated Space slide from Personal to Work (held clock) with a second window already on Work | pill, sidebar and Command Bar switch profile; Personal's tab is not suggested; the other window unaffected |
| Relaunch after creating one profile and deleting another | profile, Space, selected Space and pill restore; no orphan rows in spaces / sidebar_items / windows |

Not tested: the real Keychain delete, extensions toolbar / Boosts / content-blocking list switching on a slide beyond what existing classes cover (Boosts and rules are keyed by profile / Space and already tested by `CrossFeatureProfiles`), a real trackpad swipe between profiles, onboarding import into a non-default profile through the UI (the importer target is covered by the build round's test).
