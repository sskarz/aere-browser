# Download Pause, Resume and Try Again (2026-12-13)

Play-test inventory row E2 ("Cancel, retry, pause/resume a big download") was a GAP: a download could only be cancelled,
and a failed one (PR #59: the failure notice, the cut-off file removed) could only be started again from the page.

## What the person sees

| Where | Running | Paused | Failed |
|---|---|---|---|
| Download tag (`aere.downloadTag`) | "Downloading", the name, % and a **Pause** button (`aere.downloadTagAction`, value `pause`) when it is the only running download | "Paused", the name, the % it stopped at, the ink line left where it stopped in quieter ink, **Resume** (value `resume`) | "Download failed", the name, **Try Again** (value `retry`) |
| Downloads card row | "42 %", **Pause** (`aere.downloadPauseButton.<name>`), Cancel | "Paused — 42 %" ("Paused" while no size is known), **Resume** (`aere.downloadResumeButton.<name>`), Cancel | "Failed — <reason>", **Try Again** (`aere.downloadRetryButton.<name>`) |
| Library ▸ Downloads | "Downloading… 42 %", **Pause** (`aere.libraryPauseButton.downloads.<id>`), Cancel | "Paused — 42 %", **Resume** (`aere.libraryResumeButton.downloads.<id>`), Cancel | "Failed", **Try Again** (`aere.libraryRetryButton.downloads.<id>`), Remove from List |

The tag's button is a real `ScribbleIconButton` inside the card, shown only while the card is at rest (not while it
springs out or folds: it would not follow the drawn motion); the title, name and ink line make room for it. Its VoiceOver
label names the file ("Pause report.pdf"). Pausing from the tag keeps the tag out saying "Paused" with Resume; Try Again
turns it back into the running tag. With several downloads running the tag offers no button (the card lists them).

**With the one-row sidebar footer (PR #73).** The footer shows Downloads only while it has something to show. A paused
download counts (`DownloadActivity.paused`, button value `paused`, tooltip "Downloads — 1 paused", the plain arrow with
no ring or dot), so the button doesn't vanish under the tag when the last running download is paused, and Resume stays
one click away. A failed download alone doesn't keep the button. Its Try Again is in the tag, in the Downloads card (the
+ menu ▸ Downloads, or the Command Bar's "Downloads") and in Library ▸ Downloads.

Pause, Resume and Try Again are offered only for a download that can be asked for again: a GET over http(s)
(`DownloadCenter.restartURL(of:)`). A form's POST would be sent twice; `blob:` / `data:` files only exist in their page.
Those keep only Cancel, as before.

## How it works (`Engine/DownloadCenter.swift`)

- **Pause** (`pause(_:)`): the item turns `.paused` at once, then `WKDownload.cancel { resumeData in … }`. WebKit writes
  straight to the destination (`_pathToDownloadTaskFile`), so the bytes so far are at the real name when the cancel
  lands; they move to a hidden file next to it, `.<name>.<8 hex>.partial` (`partialURL(for:id:)`), and the resume data
  is kept on the item. **Nothing incomplete is ever left under the real name.** The name stays reserved while paused, so
  another download doesn't take it.
- **Resume** (`resume(_:)`): Aere asks for the rest itself, in the same profile's data store (a hidden web view per
  profile, `WebKitTabEngine.downloadWebView(for:)`, dropped with the profile, so cookies and a private window's session
  are the same as the first time): `Range: bytes=<bytes on disk>-` with `If-Range: <ETag, or Last-Modified>`
  (`DownloadItem.validator`, noted from the first response). A `206` starting at exactly that byte is written to a
  hidden `.<name>.<id>.rest.partial` and added to the kept bytes when it ends (`append(_:to:)`, off the main thread),
  which then take the real name; the row's progress counts the kept bytes too (`progressBase`). A `200` means the server
  ignores ranges or the file changed: the kept bytes go and the whole file is saved under the same name. A failure or
  Pause while carrying on adds what arrived to the kept bytes. The same path serves Try Again and a Resume after a
  relaunch.
- **WebKit's resume data** (`WKWebView.resumeDownload(fromResumeData:)`) is kept but used only when the server gave no
  validator. (#1803) `resumeDownload` never shows Aere the server's answer, so an expired link's 404 page was saved as the
  finished file. (#1802) The resume data of a download that was itself resumed counts the first part twice, which leaves
  a hole in the file, so it is never used. When it is used, the hidden file goes back under the real name and WebKit
  carries on writing there. WebKit takes that path from the resume data's `NSURLSessionResumeInfoLocalPath`, and Aere
  first checks that it names that same file, because `resumeDownload` raises on data it can't read
  (`resumeLocalPath(_:)`, #1800).
- **Settling:** after a cancel or failure returns, the file is moved aside only once its size has stopped changing
  (`waitForStableSize`, at most about 3 s), because the network process may still be writing; a Resume or Try Again
  pressed meanwhile waits for it (`settling`, `restartAfterSettling`).
- **A server without range support:** on Resume the server answers 200 with the whole file and it is saved from 0. The row just goes from "Paused" back
  to a running percentage; no error is shown. A server with no validators gives no resume data: the partial file is
  removed at Pause and Resume starts the address again from the beginning (same name and folder). Either way nothing
  says "failed".
- **An answer that isn't a file** (#1803): when the server answers a Resume / Try Again with an error (404 / 403 from an
  expired link, 5xx, 416), nothing is written, the kept bytes stay and the row fails with "The site didn’t send the
  file (error N)", so Try Again can be pressed again later. A 416 for kept bytes that already are the whole file finishes.
- **Joining the parts** (#1804): the joined file takes its name the way a restart does (a file the save panel's
  "replace" chose is set aside again; any other file that took the name keeps it, the download gets a numbered name). A
  Pause that lands while the parts are being joined is ignored; quitting settles a pause still in progress at once.
- **Try Again** (`retry(_:)`): when the failure came with a validator or resume data (a connection dropped half-way
  after an ETag / Last-Modified), the bytes so far were moved to the hidden name at the failure and Try Again carries on from them;
  otherwise the cut-off file is removed (as in #59) and Try Again starts the original address again in the same profile.
  A restart from the beginning never shows the save panel again: `restartTarget` makes `decideDestination` use the same
  folder and name (a name taken meanwhile gets " (2)"; a folder that is gone falls back to Downloads; a file the person
  chose to replace in the save panel is set aside and replaced again, as the first time).
- **Cancel while paused** deletes the hidden file and the saved record. Cancel or Resume pressed while a Pause is still
  settling wait for it (`pausing`, `resumeAfterPause`). A download that finishes at the very moment Pause is pressed still
  counts as finished (`downloadDidFinish` accepts it while the pause settles; the cancel then deletes nothing).
- A paused download is `isActive`: Clear and Remove leave it alone; it never counts as "running" on the Downloads button
  or for the tag's landing.

## Quitting while paused (decision)

**Paused downloads are saved and can be resumed after a relaunch.** `Paused Downloads.json` in the app's storage folder
(owner-only, 0600) lists each paused download of a normal profile: its address, file, hidden partial file, resume data,
progress, profile. At launch (`AereAppController.restorePausedDownloads`, after the workspace opens) they come back as
paused rows in the Downloads card and Library. Safety rules at restore:

- only a hidden `.<name>.<8 hex>.partial` file in the destination's own folder is ever touched or deleted;
- resume data is used only if it names the destination file; otherwise (or with the partial file gone) the row is still
  "Paused" and Resume starts again from the beginning;
- a record whose profile no longer exists is dropped with its partial file; a deleted profile's paused downloads are
  cancelled (`forgetProfile`) so Resume can never bring its data store back;
- private windows' paused downloads are never saved (they go with the window, and at quit);
- a list that can't be read *now* (the disk, permissions, too many open files) may be fine: it stays as it is and nothing is
  saved over it. What is new is saved beside it, in `Paused Downloads.json.next` (the finished ones in `Finished
  Downloads.json.next`). It is tried again at every save, clearing, quit and launch, and once it can be read the two are one again;
- a list that was read and is damaged is set aside as `Paused Downloads.json.bad` (owner-only, the last one only). The partial
  files it names stay, and are noted in `Paused Downloads.json.bad.parts`, with those of a copy it replaces. Only the first 8 MB
  of a damaged list are looked through: partial files that a longer one names after that, or whose own path was cut off, stay on
  disk as hidden files.

Clearing (Clear Browsing Data with History, Forget This Site, a deleted profile) and these lists:

- the `.bad` copy goes, with every partial file noted, **also those of other profiles**: damaged text doesn't say reliably whose a
  download was, and once the copy is gone nobody can resume them. Finished files are never touched;
- only a file with exactly the name Aere gives (`.<name>.<8 hex>.partial`), in the folder of a download on that list, is deleted;
- a damaged list that couldn't be copied (a full disk) goes itself, with the partial files it names;
- when the note can't be read, the copy still goes (it has the addresses) and the note waits for the next clearing;
- a list that couldn't be read at launch is read again, and then cleared like any other. If it still can't be, the list of finished
  downloads goes as a whole, also other profiles'; the list of paused ones stays, as clearing keeps what is paused, and a deleted
  profile's downloads leave it with their partial files as soon as it can be read.

At quit (`prepareForTermination`) the kept bytes of failed downloads are deleted (only Try Again in that session could use
them). The finished ones stay on the list since 2026-12-16 (`Finished Downloads.json`, `library-drawer-2026-12-14.md`).

Why not "turn into Try Again" after a relaunch: resume data is what Safari keeps for the same purpose, it carries no more
than the profile's own data store already keeps on disk, and losing a large half-finished download on every quit is the
failure people notice. The file is owner-only and deleted as soon as nothing is paused.

## Not built

- **Running downloads at quit** are still cut off by WebKit as before (no automatic pause on quit: the cancel is
  asynchronous and quitting doesn't wait); their partial file is WebKit's. Candidate follow-up: pause every running
  download in `applicationShouldTerminate` with a short reply-later.
- **Try Again for a cancelled download** and for `blob:` / `data:` / POST downloads (see above).
- The Downloads button draws no ring for paused downloads: it stays in the footer as a plain arrow (see above).

## Tests

`BrowserShellE2ETests+DownloadPauseRetry.swift` (fixtures: `Harness/DownloadResumeFixtures.swift` — a 1.5 MB slow file
with ETag / Last-Modified that honours `Range`, the same file from a server that ignores ranges, a file whose first answer
hangs up after 256 KB, and one whose later answers are 404):

- `testPauseAndResumeCarryOnFromTheBytesSoFar`: Pause from the tag (hit testing at the button's centre reaches the
  button; buttons are pressed with `performClick`, like the rest of the suite), hidden partial and nothing under the real
  name, tag "Paused" + Resume, progress stays, card row "Paused — N %", Resume from the card asks for exactly the bytes
  after those kept, with nothing under the real name while it runs, Pause / Resume again from the card (the second Resume asks for exactly the bytes after those on
  disk, #1802), the finished file is byte-identical; Cancel while paused leaves nothing.
- `testResumeOnAServerWithoutRangesStartsAgainQuietly`: Resume on a server that ignores ranges finishes the whole file,
  never shows a failure, same name.
- `testAPausedDownloadSurvivesARelaunch`: two paused downloads, the saved list is 0600, both come back paused after a
  relaunch with their progress; Library Cancel on one removes its bytes, Library Resume on the other finishes it from the
  kept bytes; the saved list is gone once nothing is paused.
- `testTryAgainOnAnExpiredLinkKeepsTheBytesAndSaysWhy` (#1803): the first answer hangs up, Try Again gets a 404: no
  error page under the real name, the hidden bytes stay, the row says "error 404" and still offers Try Again.
- `testTryAgainAfterADroppedConnection`: (also checks the Downloads card, as the + menu and Command Bar open it, offers
  Try Again) the cut-off file is not under its real name, the failure tag offers Try Again,
  pressing it turns the tag back to running and finishes the same file; the Library's Try Again does the same.
- `PrintSaveE2ETests.testTryAgainKeepsTheChosenFolderAndName`: "Ask where to save" into another folder, the download
  fails, Try Again finishes it in that folder under the chosen name without a second save panel.

Real path: verified against local fixture servers only (fakes of a real site's server). The play-test script in the PR
gives a `python3` server with a slow ranged file, a slow file without ranges and a file that hangs up.
