# Sync between Macs

Spaces, pinned tabs, folders, Favorites and the choices made in Settings, the same on all of a person's Macs, through their own iCloud. Off until they turn it on. Built 2026-12-22 as the first step of the plan the owner approved; the earlier design of 2026-12-10 is replaced by this page.

**State:** built, and tried against real iCloud on 2026-12-23 with two copies of Aere on one Mac (CloudKit's Development database). Not tried: two real Macs, so also not pushes, the Production database a release uses, and an iCloud whose encrypted data was reset. Until a build is signed for iCloud (see [development](../development.md), "Sync"), sync isn't in Settings and nothing mentions it.

## What syncs

| Syncs | Stays on each Mac |
|---|---|
| Profiles (their names), Spaces (name, theme, colour, icon, order), pinned tabs, the names given to them, folders, Favorites | Website sign-ins, passwords, addresses, history, private windows, downloads, what a site may do |
| Search engine, who "Ask AI" asks (2026-12-26), search keywords, changed shortcuts, Flight Paths. An iPhone has and changes all of them but the shortcuts | Agents: chats, projects, permissions, keys. The Agent profile and its tabs |
| The Reading List, highlights and notes (2026-12-26, "What is kept" below) | The Reading List's saved copies; where a note stands in the sidebar |
| The names of the person's Macs and when each was last used | Sketchbooks, Live Folders, Boosts (some may come later) |
| What is open in Today, as a list for the other devices ("Open tabs" below) | The Today tabs themselves: nothing done on one device opens or closes one on another |

A profile that is deleted on one Mac stays on the others: its sign-ins, history and passwords exist only there.

## How it behaves

- **Two Macs changed different things:** both stay. A Space renamed here and recoloured there gets both.
- **Two Macs changed the same thing:** the later one stays.
- **One deleted what the other changed:** the change wins and it comes back. Dragging something else past it is not a change of it.
- **A pinned tab deleted elsewhere while it is open here** drops to Today instead of closing.
- **A Space deleted elsewhere** goes, with a card that says so, what else was in it on this Mac (Sketchbooks and Live Folders don't sync, and another Mac doesn't know which notes are in it here), and "Put It Back". Its tabs are in the Library for 30 days, as when it is deleted here. The last Space of a Mac always stays.
- **No connection, iCloud full, signed out:** everything goes on working, the page says what waits, and it goes out later. Another Apple Account signed in: sync stops until the person chooses, and nothing of one account goes to the other.
- **A restored backup** turns sync off on that Mac. Otherwise iCloud would undo the restore, or the restore would bring back what was deleted since.
- **The second Mac:** "Keep everything from both" matches Spaces by name, folders by name and place, and tabs by address, and shows each once. For what both have, iCloud's version counts, but a tab's name or a Space's icon that only this Mac has is kept. "Use what's in iCloud" replaces this Mac's. A backup is made first either way, and also when sync is turned on again later; without one, nothing starts. The first one stays for 30 days: later backups of the same day or week don't take its place.
- **A sign-in inside an address** (`https://name:password@…`), of a pinned tab or a search keyword, stays on its Mac. An Aere from before beta 50 still sends a keyword's, and loses its own once when a newer one sends the keyword without it.
- **The names given to tabs can't be read on one Mac:** it takes iCloud's instead of deleting them everywhere, and the unreadable file is kept (lesson 2412). A `<uuid>.lost` recovery marker persists across relaunches (including when Sync is off or a partial file is written over the corrupt one) along with any tabs the person explicitly cleared while recovering, and is removed only after the recovered title file has been durably written to disk (lesson 2640).
- **A new Mac:** after the welcome screens, when iCloud has something, a card offers to bring it in.

## Open tabs (2026-12-25)

Under Today of each Space stands a line for every other Mac and iPhone that has something open there. It is folded until the person looks, and shows five tabs before "Show more". A press opens the page here, or goes to the tab that shows it already. The Command Bar offers up to two such pages ("On MacBook Pro") after what is open here. Settings ▸ Sync ▸ "Open tabs, listed under Today" is each device's own switch: off, it neither sends its list nor shows the others'.

- **A list, never tabs.** Each device writes its own into its `mac` record (`SyncOpenTabs.swift`) and only reads the others'. The lists never go through `plan`, so one that is lost, old or empty can't open or close anything.
- **What is on it:** Today's tabs with a web address, the one used last first, 200 at most. Not private windows, agents' tabs, tabs with website data of their own, pinned tabs (they sync anyway), notes and chats. A name and password inside an address are taken out. A tab an agent left behind in Today when its chat ended is the person's from then on.
- **When it is sent:** ten seconds after something was opened or closed, then every two minutes at most, every hour while Aere is behind other apps. When the person goes to another app what is left goes at once, every 30 seconds at most; when an iPhone's app is put away or a Mac falls asleep, right then, if the system still lets it. What was opened in the last moments before quitting goes out with the next launch. A new title or order alone is no reason to send.
- **How old:** a list that is two hours old or more says so ("yesterday"). After 30 days without its device it goes, from iCloud too, and is back when the device is. (A list that is back at once is one from a device with a wrong clock: it isn't shown, and isn't cleared twice, or the two would go on forever.) A device that is removed or turns sync off takes its list along.
- **In no backup:** the records of the devices are left out of backups, so Clear History and Forget This Site have nothing to look for there.
- **A Space this device doesn't have:** its tabs stand in the first one.
- **An older Aere** keeps the fields as they are and shows nothing.

## What is kept: Reading List, highlights, notes (2026-12-26)

They go with the switch "Spaces, tabs, Reading List and notes". On an iPhone they are in its Library ([Aere Browser for iPhone](iphone-browser.md)).

- **One thing, one record** (`SyncShelf`: `ShelfPage`, `ShelfMark`, `ShelfNote`), shared by the Mac and the iPhone, which check what comes in alike.
- **The same page added on two devices, or the same words marked twice, is one** (`joinTwins`): the one with the smaller id stays, on every device, and a remark on the other one isn't lost: two different remarks become one, below each other. The same when a remark was written while sync was off.
- **A note's text is written as a whole.** A field has a limit, so it is cut into up to 20 parts, but they always carry one stamp: two versions are never mixed. Changed on two devices at once, the later one stays the note and the other
  becomes a note of its own (`spared`). A note of more than 480,000 bytes as it is stored (about as many
  letters, less with much formatting or other scripts) stays on its device, and so does a highlight whose words or remark don't fit into a field. If the others know a shorter version of such a note and change or delete it, the long one stays as a note of its own.
- **What was written while sync was off is never lost by turning it on**, whichever answer is picked: a note that was changed here is kept beside the one in iCloud, and one that was deleted elsewhere meanwhile comes back.
- **What is being typed is written down before anything that came in is shown** (`PhoneSync.writeAll`, on the Mac `Workspace.saveNotesNow`), so the ledger sees both versions.
- **Put It Back brings the notes of a deleted Space too** (`deletedTogether`): the device that deleted it is the only one that knows which were in it, so it goes by the time.
- **A profile that is deleted on one Mac stays on the others, but its notes, highlights and Reading List go** with it everywhere.
- **A note from another device is in the Library ▸ Notes**, in no Space, until it is opened: then it is in Today like any other. Changes to it are shown in the sidebar and in an editor that is open.
- **Notes don't expire while sync is on** (`AereStore.expireArchive`). A note that was put away on one Mac would otherwise go from every device after 30 days. Turning sync off keeps those that are there, and those that synced never expire: turning it on again would otherwise delete them everywhere.
- **What came in and couldn't be written down** (a full disk) counts as not here (`AereStore.shelfFailures`, `SyncLedger.notWritten`): it is tried again, and never taken for something the person deleted.
- **They are in the database, not in memory** (`SyncMacShelf`), so they are read when `AereStore.shelfRevision` went up. Until that is done, `SyncLedger.unread` keeps sync from saying anything about them or changing them: what was just written
  can't be taken for deleted or be written over.

## How it is made (`Features/Sync/`)

| File | |
|---|---|
| `SyncRecord` | One record per thing (`space.<id>`), a dictionary of text fields. Each field has a stamp: when and on which Mac it was last changed. `merged` takes the later of each field, so it gives the same answer in any order and any number of times |
| `SyncOrder` | Places in a list as short texts between two others, so moving one tab changes one record |
| `SyncLedger` | What this Mac and iCloud last agreed on. A plain value: `observe` finds what the person changed by comparing (no hooks in the code that changes tabs), `merge` takes in what came, `settle` decides what every Mac must decide alike, `plan` says what has to change here |
| `SyncJoin` | Matches a Mac's own things with iCloud's when it joins. Matched things keep this Mac's ids, so a profile keeps its sign-ins |
| `Workspace+Sync`, `SyncChoices` | The sidebar and the settings as records, and a plan carried out through the same functions the person's own actions use |
| `SyncShelf`, `SyncMacShelf` | The Reading List, highlights and notes as records, and this Mac's in its database |
| `SyncTransport` | The line between the rules and iCloud. `CloudKitSyncTransport` is the real one (`CKSyncEngine`, the private database), `PracticeSyncTransport` the pretend one |
| `SyncTurn` | Whose turn it is to join |
| `SyncOpenTabs` | What is open on each device: the fields, when they are sent, and the others' lists. `Features/Sidebar/DeviceTabsView` shows them |
| `SyncCenter` | Runs a round: notes changes two seconds after they happen, sends, takes in, carries out when no mouse button is down |
| `SyncSetup`, `SyncCard`, `SyncSettingsView`, `SyncText` | What the person sees |

The agreed state is in the tables `sync_records` and `sync_state` (schema 33), written together with the place in iCloud it belongs to.

**In iCloud** there is one zone, one kind of record and one encrypted field that holds the whole record. New kinds and fields need no change in the CloudKit console, which could never be taken back. A field or kind this Aere doesn't know is kept as it is. `SyncPayload.version` goes up only for a change an older Aere would get wrong; it then leaves such a record alone and the page says a newer Aere is needed.

**When another Mac's change arrives:** iCloud tells the Mac with a silent push (`registerForRemoteNotifications`, no permission needed). Pushes to a Mac can be late or missing, so Aere also asks when it comes to the front, every five minutes while it is in front, and every hour otherwise. Asking reads the zone directly, with a change token of its own (`readZone`): `CKSyncEngine.fetchChanges` returns at once without asking unless a push or its own coming-to-the-front told it to, so after a launch it brought nothing and the page still said "Up to date". iCloud never pushes to the Mac that made the change, so **two copies of Aere on one Mac can't show that pushes work**; that needs two Macs.

**What comes from iCloud is checked like a shared Space from a stranger:** addresses, names, colours, icons, shortcuts and search templates go through the checks their own import has, and sizes are limited.

**Deleted things** leave a small mark in iCloud for good, so a Mac that was off for a year doesn't bring them back. Their addresses and names stay with it for 30 days, as long as the Library keeps them, and are then removed.

**Macs join in turn** (`SyncTurn`, 2026-12-24). Two Macs turned on right after each other would each find an iCloud that is empty or half full, and send everything: every Space and tab twice. So a Mac that was just turned on first writes one record, `turn`, that says it is its turn; iCloud takes that from one Mac only. Then it reads iCloud again, lets go of what it never sent, matches its things once more (`SyncJoin`), sends, and frees the turn. Every batch carries the `turn` record and is taken whole or not at all, so a Mac that slept in the middle and lost its turn can't go on. Nothing heard of a Mac for 150 seconds: the next one goes ahead, and the first joins again when it is back. The page says "Your MacBook is still sending its things. This Mac goes next.", and somebody who turns sync on in that moment is asked only once the other Mac is done.

**Accounts:** the transport runs only after the account that is signed in was found to be the one this Mac syncs with, and stops at once when CloudKit says that somebody signed in or out.

## Tests

`Aere BrowserUnitTests/Sync/`: `SyncRulesUnitTests` (merging, order, folders put into each other, damaged records) and `SyncMacsUnitTests`, where whole Macs with real databases sync through a pretend iCloud: joining, conflicts, lost connections, relaunches, another account, a restored backup, and random changes on three Macs that must end up the same (`SyncOpenTabsUnitTests`: what is open, as lists; `SyncShelfUnitTests`: the Reading List, highlights and notes, whose shared rules are tested in `phone/BrowserKit`, `ShelfTests`). That last one runs 6 sequences; `AERE_SEQUENCES` and `AERE_FIRST_SEED` run more or others.

`Aere BrowserE2ETests/Features/Sync/SyncE2ETests` checks the Sync page and every card in a real window, light and dark, against another Mac that is only a ledger. Its pictures are in `docs/pr-screenshots/sync/`.

By hand, on one Mac: two copies of the Dev app from two worktrees, so that each has its own bundle id and data (`tools/playtest/pt build` in both), each started with `--sync-practice-cloud=<one folder for both> --sync-mac-name=<its name>`. Not with `--ui-testing` (`pt start --test`): such a copy gives the focus away and takes no real keys.
