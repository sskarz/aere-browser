# Print, Export as PDF, Save Page As, and where downloads go

⌘P prints the page in front, File ▸ Export as PDF… writes the whole page, ⇧⌘S saves it as a `.webarchive` (a PDF as itself). A switch in Settings makes every download ask where to save.

## How it works now

The page work is in `Engine/PageOutput.swift`, the commands and the notice are in `Features/PageTools/PageOutputCommands.swift`.

### Which page

An open Peek's page, else the selected tab (the focused pane in Split View). Reader lies over the page, so the page itself is printed. Everything else is refused with a small notice at the bottom of the page (`aere.pageNotice`), never an alert and without a beep:

- no page (start page, `about:blank`), or a page that isn't http, https or a file;
- a Sketchbook;
- a crashed page;
- another print or export of the same window is still running;
- the tab went to another page during an export.

All three work in private windows and record nothing.

### Print

- `WKWebView.printOperation`, run window-modal with `runModal(for:)`. Never `run()`: it blocks the main thread while WebKit renders in its own process, and hangs (#118).
- Print uses the page's print CSS.
- A PDF is printed without margins of ours (`pagePrintInfo(margin:)`): WebKit prints it as large as it is and cuts it off at them.

### A site's own Print button (`window.print()`)

- `Features/PageTools/PagePrint.swift`. WebKit hands it only to a private delegate method, and prints one frame only through a private call. A WebKit without them does nothing here; ⌘P works either way.
- What asked is printed: the page, one frame, or a PDF in a frame. The page's script waits until the print window is gone, as in other browsers. Not when a PDF may be printed as it loads: WebKit reads it only once the page goes on, so the print comes a second later (else the paper is blank). A button pressed beside a PDF that is already there prints the page as usual. Google Docs' File ▸ Print doesn't ask for this: it sends a PDF, which is saved, as in Safari.
- One window for each press on the page. Prints nobody was seen to press for (a "print view" as it opens, VoiceOver's press) open one too, with waits of 2, 8, 32, then 60 seconds between them, so a page that prints over and over holds nobody (`PagePrints`).
- Nothing opens for a tab that isn't on screen, an agent's tab, a window that already has a sheet, or a page whose dialogs were blocked.

### Export as PDF

- The save panel comes first, then the PDF, then the file. Nothing is written unless the PDF was made.
- `createPDF` renders the whole page with its screen CSS. WebKit splits a page over 14 400 pt into several PDF pages, so the height is the sum of all of them (#121).
- The page is then rendered again in slices of the paper's shape and joined with PDFKit; text and links stay. A cut goes through a real gap between text lines, looked for in the lower half of the sheet (#119, #124). Without a gap it moves up to the top of what it would cross, but never above half a sheet.
- At most 200 pages (`PageOutput.maxPDFPages`); the notice then says "the first 200 pages".
- A mark on the document is checked after each slice. A navigation or reload removes it, so the export stops instead of mixing two pages (#122).

### File names

The page's title, else the host, else "Untitled", cleaned like a download's name (`DownloadCenter.sanitizedFilename`): no path separators or control characters, no leading dot, at most 255 bytes. A title of only invisible characters becomes "Untitled".

### Ask where to save each download

Settings ▸ Media & Downloads. Off by default, read at each download.

- A file the person chose to replace is moved aside first. It is put back if the download fails or is cancelled, and deleted when the download is done (#123).
- A folder is never replaced or deleted. The download then goes beside it as "name (2)", as it does when another running download already has that path.
- Cancel in the panel stops the download before a byte is written, and its row goes.

What a download shows, and pause and retry, are in [download-pause-retry-2026-12-13.md](download-pause-retry-2026-12-13.md).

### One place for save panels

`WebKitTabEngine.presentSavePanel` shows every one of them. Tests answer it with `savePanelResponder`, or later with `savePanelDeferredResponder`. Print jobs go to `printResponder`. Under tests no panel shows, and nothing reaches a printer or the real Downloads folder.

## Limits

- A Little Arc window has no page commands of its own: ⌘P there prints the main window's page.
- Sketchbooks can't be printed or exported. Printing the canvas with an `NSPrintOperation(view:)` would be the next step.
- Export ignores print CSS (`@media print`, `break-before`); Print follows it.
- A page that changes all the time is rendered at a different moment for each slice, so moving content can repeat or be missing. Only navigations and reloads are caught.
- A single line taller than half a sheet, or a picture taller than 400 px, can be cut.
- PDFKit reads some Japanese characters back as look-alike radicals (日 as U+2F47). That is in the system's mapping.
- Closing the tab during an export still saves the page. Closing the window finishes the file without a notice.
- If Aere quits during a download that replaces a file, the old file stays in the temporary folder it was moved to.
- Save Page As has no "page source" format. A `.webarchive` opens in Safari and Aere.
- Never tried by a test: the real print panel, the real save panel, a real printer, and a PDF shown in a tab.

## How it is tested

`Features/PrintSaveE2ETests.swift` with `+Ask.swift` and `+Playtest.swift`. They read the PDFs and archives that come out: every paragraph once and whole, at 75, 100 and 150 % zoom, on an endless page, on a page that changes every 15 ms, and with frames, print CSS and text that isn't Latin. They navigate and close tabs during an export, use hostile titles and folders that can't be written, let downloads fail over an existing file, and answer several panels out of order.
