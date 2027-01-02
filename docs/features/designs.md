# Designs

2026-12-29. A design is an artifact ([artifacts.md](artifacts.md)) of kind `design`: frames side by side on a canvas, each a page of plain HTML. An agent draws them, the person changes them by hand, and both go on from what the other did.

Aere adds tools, a skill and UI. It changes nothing about how a harness runs.

## What it is on disk

A folder like any artifact's, with `design.json` as its main file and one `.html` file for each frame.

- **`design.json`** (`ArtifactDesign`, in AereAgentKit): `frames` (id, name, file, x, y, width, height; no height: as tall as its page), `notes`, `lines` (pen strokes), `dials`. One item to a line, so an agent can change one. Nothing in it is trusted: what can't be drawn is left out, and it never fails.
- **Pages without a `design.json`** are set side by side.
- **A frame without a width** is as wide as its page's viewport says (`<meta name="viewport" content="width=390">`), else 1280. The agent's answer to a whole design names those that are 1280 only for that; one page sent alone is as wide as the frame before it. A frame listed before it has a page stays without a width in `design.json` (drawn 1280 wide) until its page comes and says it (so does the place of one beside it that nobody gave a place), and the answer to that page says so if it doesn't.
- **Dials** are the controls an agent makes for one design. A colour or a range is a CSS variable (`--accent`) in every frame; a switch or a choice is an attribute of `<html>` (`html[data-badge="on"]`).
- **Between frames:** `<a href="pay.html">` or `data-goes-to="pay.html"`. The canvas draws them as links; Play follows them.
- `design-cases.json` has the cases that the canvas (JavaScript) and the Kit (Swift) must read alike.

## Where the code is (`Aere Browser/Agents/Artifacts/`)

| File | What |
|---|---|
| `Canvas/` | The canvas page: plain JavaScript, the same in every Aere app. `canvas-page.js` reads and changes a frame's page, `canvas-hands.js` is pointer, keys and fingers, `canvas-slides.js` the strip of slides, `canvas-parts.js` the panels, `canvas.js` holds it together |
| `Canvas/doc.js`, `ArtifactDocHTML.swift`, `ArtifactDoc.swift` (AereAgentKit) | The page a doc is typed in; that page from Markdown; two people's changes to one text |
| `ArtifactCanvas.swift` | One canvas (or doc) in its web view, and its queue of saves |
| `ArtifactViewerView+Design.swift` | What the canvas and the viewer tell each other; Play |
| `ArtifactDesignEdits.swift` | Versions: sittings, turns, joining |
| `ArtifactDesignComments.swift` | Comments and their answers |
| `ArtifactBuild.swift` | A thread that builds a design, asked for by an older phone |
| `ArtifactDrawing.swift` | A design drawn out of sight: pictures for agents and files, and what is wrong with a frame |
| `ArtifactDesignExport.swift` | PNG, a folder of PNGs, PDF (a page for each frame), HTML, ZIP |
| `../Remote/Host/RemoteHostArtifacts.swift` | What a phone gets of a design, and does to it |
| `ArtifactPresenter.swift` | Slides on the whole screen |
| `SlidesFile.swift` (AereAgentKit), `Canvas/slide-words.js` | The PowerPoint file, and the words of a slide for it |

## The canvas

- **Frames can't run anything.** Each is an iframe with `sandbox="allow-same-origin"` and no scripts, so the canvas can read and change it while nothing in it runs. The Content-Security-Policy is the artifacts' own.
- **It hears everything itself.** WebKit calls no listener inside a frame without scripts, so the caret, the selection and the text field are the canvas's.
- **To the app** (`webkit.messageHandlers.aereCanvas`, else `window.aereCanvasHost(json)`): `ready` with the design it shows, `changed {design, files, steps}` (an Undo counts -1), `picked`, `tool`, `escape`, `ask`, `fix`, `play`, `comment`, `free`, and for slides `slide` (the one shown now).
- **From the app** (`window.aereCanvas`): `load(state)`, `comments(list)`, `openComment(id)`, `tool`, `undo`, `redo`, `fit`, `zoom`, `flush()`, `view()`, `dropPick()`, `waits()`.
- **Undo and Delete:** the dock shows Undo and Redo (dimmed when empty; ⌘Z / ⇧⌘Z also work). Every picked item has a Delete button on its bar, and a phone's sheet header carries Undo, Redo and Delete.
- **Nothing is taken from under the person's hands.** While they type, are in a field or hold something, `load` with other files answers false (as `waits()` answers true), and `free` comes when they are done, after their `changed`. The app gives what is stored then. What stands around a design (comments, that an agent works) is taken at once.
- `document.documentElement.dataset.aereReady` is `1` once every frame stands.

## Slides

Slides (`kind: "slides"`) are a design with `"slides": true` in its `design.json`: the same canvas, tools, versions, comments and dials.

- **Every slide is 1280 by 720**, and they stand in the order of `frames`, which hold only id, name and file. There are no notes and no pen lines. The artifact's kind decides, whatever `design.json` says. Pages without one go by their names, 2 before 10.
- **On the canvas** one slide shows at a time, with a strip of all of them beside it, where they are moved, added, duplicated and deleted.
- **Joined** like frames; the order is the person's when they moved one, else the agent's.
- **Present** (`ArtifactPresenter`): each slide as the real page, on the whole screen its window is on. Arrow keys, space, Page Up and Down and a click turn them; Escape ends it, back at the slide it ended on. The screen stays awake, and another app in front ends it. On the iPhone (`PlayScreen`) a swipe or the two buttons turn them.
- **PowerPoint** (`SlidesFile`): each slide is a picture of the page without its words, and its words over it as text boxes that can be changed. `slide-words.js` reads each block of words with its place, letters and colour from the real page, then takes them out of the picture. Words a text box can't show as they are (turned, faded, filled with a gradient, covered, in an SVG) stay in the picture. `node tools/canvas/powerpoint.mjs <folder>` and `testMakesAFile` with `AERE_SLIDES=<folder>` make one from the samples.

## Docs

The person types in a doc right where it is shown. The file stays plain Markdown, and an agent reads and writes that.

- **The page** is Aere's own, from the doc's Markdown (`ArtifactDocHTML`). Each block says which lines it is from (`data-at="from-to"`), and a link or picture keeps what HTML can't hold of it (`data-md`). `#aere-state` holds the Markdown and the file's name.
- **`Canvas/doc.js`** turns what was changed back into Markdown, and nothing else: a block, item or row the person didn't touch keeps its lines as they were written, and a paragraph its line ends around the words that changed. It does nothing until the app says `canEdit`, so pictures, files and older versions are the plain page.
- **With the app** it talks as the canvas does: `changed {design, files, steps}` with the Markdown as `design` and no files, at a pause and every 3 seconds without one, `picked` and `ask` with `kind: "words"`, `escape`, `free`. `load({html, design})` gives it another text; blocks that are the same stay, and the caret stays with its words. A new version's page gets it from `view().spot`. After that the page hears `aere-draw`, and Mermaid drawings are made again.
- **Signs at the start of a line** make what they mean in Markdown (`# `, `- `, `1. `, `[] `, `> `), and an Undo gives the signs back. What is pasted comes as plain words, lines as lines. What is marked gets a bar: kind of block, bold, italic, link, Ask.
- **Ask** beside a chat puts the words with the next message, as a part of a design is. On the iPhone the bar takes the question itself.
- **Both at once are joined** (`ArtifactDoc.merged`) piece by piece: a paragraph, an item, a row, a code block. New ones stand in the order of the places they were written at. Where both changed the same piece, the person's stays; other spaces, line ends or numbers are no change.
- Comments on a doc are the artifacts' own ([artifacts.md](artifacts.md)).

## Versions

- **One sitting is one version.** What the person changes saves as they work, into the same version, until an agent saves one or the design is closed ("3 changes").
- **One turn of an agent is one version** too, however many frames it draws. Its card moves along instead of a new one for each.
- **Both at once are joined.** A save knows what it started from. Frames only one of them changed are kept from each; where both changed the same frame, the person's stays. A frame an agent took away while the person wrote in it stays; two new things with the same id are two.
- **An agent must have read the person's changes** before it writes over them: the frame it replaces, or for the whole folder each file they changed. The refusal names them. `edit_artifact` may always change what it finds.
- **On screen:** a canvas that saved something shows it already. The same version written again is shown in place; a new version is made ready behind the one on screen, with the view and what is picked kept.

## For agents

- What an agent is told is what there is and how it fits together, never how to work or what looks good. An agent that makes no design carries only the kind and two inputs; the rest is in `designs.md` beside the `aere-artifacts` skill (`ArtifactSkill.designs`).
- `create_artifact` with `kind: "design"` or `"slides"`; `update_artifact` with `file` replaces or adds one frame; `edit_artifact` with `file` changes a part, `design.json` included.
- An agent reads what the person changed before it can write over it. A read that was cut (more than 60,000 characters) does not count: `edit_artifact` still changes such a file, since its edits fit only what is there.
- `read_artifact` with `picture` answers with the frame drawn (or the whole canvas) and what is wrong with it: files that don't load, links that go nowhere, words that are cut off or hard to read.
- A design opens by itself beside the chat that makes it, only while that chat is on screen and nothing else is open there.
- A new design can follow an earlier one: agents read its files (`read_artifact`). There is no button for it (Sanskar, 2026-12-30: what the models can do, they do).

## The person's words

- **What is picked** goes along with the next message as a chip in the message box, and can be taken out. The words of a page stand in quotes they can't end, and only those a person can see are in it.
- **A comment** is a pin on a frame or a part of it. It goes at once, as one message ("Comment 2 on a4: make it red"), to the chat beside the design, else to the one that made it, which is woken when it sleeps. It waits there while the agent works. What the agent says to it (its first paragraph) is the answer on the pin, read from the chat, so every agent gives one without a tool of its own. Without an answer (stopped, failed, taken back) the pin offers Send again. Resolve takes it away, with Undo. A part that is gone leaves its pin where it was in the frame.
- **Fix**, on a frame that has a problem, sends that problem.

## Play

One frame as the real page, in the artifacts' own strict view, with its scripts. Links to other frames go there; every other link asks as in any artifact. Esc or the button ends it.

## Building a design

The person says it in the chat ("build this", with frames picked or not): what is picked goes along with the message, and the agent reads the design's files. There is no button for it (Sanskar, 2026-12-30: what the models can do, they do). A phone from before that still asks for it by its own request (`RemoteDesignEdit.build`), and the Mac starts the thread (`ArtifactBuildChoice`). An agent reads the designs of its own project or chat only: for another project the person exports it (Share) and hands it over.

## On the iPhone

The canvas (or a doc's page, `RemoteArtifact.isTypedIn`) is the Mac's own page, served by that Mac like any artifact's view ([artifacts.md](artifacts.md), "On the iPhone"); what the person does on it is saved there as if it was done there.

- **`PhoneDesign`** (AerePhoneKit) hears the canvas and sends one change after the other (`RemoteDesignEdit`), each with the design it was made on, so that the Mac can join it with what an agent changed meanwhile. `RemoteArtifact.stamp` names what a version holds by now, `change` whose change made it: its own is on the canvas already, anything else is loaded into it in place. A change that couldn't be saved goes with the next one, or when the Mac is back, also when the screen has gone by then.
- **On screen (`a26`):** an opened artifact fills the whole display, never half of a split Duo. The quiet top bar has the version and title dropdown on the left and Play, Dials (when the design has dials) and Close on the right; the Duo's 84 pt strip carries Close, Comment, Share and More. A floating bottom-center icon dock (Interact, Pan, Text, Frame, Note, Pen, Comment) and a standalone bottom-right zoom pill (Fit all, 50%, 100%, 200%) are drawn by the canvas page itself. What is picked, its look, the dials and a comment open in a sheet or popover. While the Mac is away the design is only looked at.
- **Play** (`PlayScreen`) is one frame as the real page, under an artifact page's rules, on the whole screen. Its links lead to the design's other frames and nowhere else. A frame drawn wider than the screen is fitted to it.
- **Share** gives PNG (slides: PowerPoint), PDF and ZIP, made by the Mac (`ArtifactRules.exportFile`).
- A Mac says that it takes changes (`RemoteProjects.changesDesigns`). With an older one a design can't be changed from the phone.

## Tests

- `node tools/canvas/test.mjs`: the canvas in a real browser.
- `node tools/canvas/doc.test.mjs`: a doc's page. With `--fuzz` it writes thousands of random docs, which `ArtifactDocHTMLTests` in `phone/Kit` reads back.
- `ArtifactDesignTests` in `phone/Kit`: reading, joining, the shared cases.
- `PhoneDesignTests` in `phone/Kit`: changes, joining, comments and words from a phone.
- `ArtifactDesignEditsUnitTests`: files, versions, the tools, the viewer, Play, comments, exports. `ArtifactSlidesUnitTests`: slides, PowerPoint, presenting. `SlidesFileUnitTests`: the file itself. `ArtifactDocEditsUnitTests`: a doc's versions, a phone, typing in the viewer. `ArtifactDocUnitTests`: joining.
