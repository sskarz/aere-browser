# Designs

2026-12-29. A design is an artifact ([artifacts.md](artifacts.md)) of kind `design`: frames side by side on a canvas, each a page of plain HTML. An agent draws them, the person changes them by hand, and both go on from what the other did.

Aere adds tools, a skill and UI. It changes nothing about how a harness runs.

## What it is on disk

A folder like any artifact's, with `design.json` as its main file and one `.html` file for each frame.

- **`design.json`** (`ArtifactDesign`, in AereAgentKit): `frames` (id, name, file, x, y, width, height; no height: as tall as its page), `notes`, `lines` (pen strokes), `dials`. One item to a line, so an agent can change one. Nothing in it is trusted: what can't be drawn is left out, and it never fails.
- **Pages without a `design.json`** are set side by side.
- **Dials** are the controls an agent makes for one design. A colour or a range is a CSS variable (`--accent`) in every frame; a switch or a choice is an attribute of `<html>` (`html[data-badge="on"]`).
- **Between frames:** `<a href="pay.html">` or `data-goes-to="pay.html"`. The canvas draws them as links; Play follows them.
- `design-cases.json` has the cases that the canvas (JavaScript) and the Kit (Swift) must read alike.

## Where the code is (`Aere Browser/Agents/Artifacts/`)

| File | What |
|---|---|
| `Canvas/` | The canvas page: plain JavaScript, the same in every Aere app. `canvas-page.js` reads and changes a frame's page, `canvas-hands.js` is pointer, keys and fingers, `canvas-parts.js` the panels, `canvas.js` holds it together |
| `ArtifactCanvas.swift` | One canvas in its web view, and its queue of saves |
| `ArtifactViewerView+Design.swift` | What the canvas and the viewer tell each other; Play |
| `ArtifactDesignEdits.swift` | Versions: sittings, turns, joining |
| `ArtifactDesignComments.swift` | Comments and their answers |
| `ArtifactBuildSheet.swift` | Build This… |
| `ArtifactDrawing.swift` | A design drawn out of sight: pictures for agents and files, and what is wrong with a frame |
| `ArtifactDesignExport.swift` | PNG, a folder of PNGs, PDF (a page for each frame), HTML, ZIP |
| `../Remote/Host/RemoteHostArtifacts.swift` | What a phone gets of a design, and does to it |
| `HouseStyle.swift` | The project's house style |

## The canvas

- **Frames can't run anything.** Each is an iframe with `sandbox="allow-same-origin"` and no scripts, so the canvas can read and change it while nothing in it runs. The Content-Security-Policy is the artifacts' own.
- **It hears everything itself.** WebKit calls no listener inside a frame without scripts, so the caret, the selection and the text field are the canvas's.
- **To the app** (`webkit.messageHandlers.aereCanvas`, else `window.aereCanvasHost(json)`): `ready` with the design it shows, `changed {design, files, steps}` (an Undo counts -1), `picked`, `tool`, `escape`, `ask`, `askDials`, `fix`, `play`, `comment`, `free`.
- **From the app** (`window.aereCanvas`): `load(state)`, `comments(list)`, `openComment(id)`, `tool`, `undo`, `redo`, `fit`, `zoom`, `flush()`, `view()`, `dropPick()`, `waits()`.
- **Nothing is taken from under the person's hands.** While they type, are in a field or hold something, `load` with other files answers false (as `waits()` answers true), and `free` comes when they are done, after their `changed`. The app gives what is stored then. What stands around a design (comments, that an agent works) is taken at once.
- `document.documentElement.dataset.aereReady` is `1` once every frame stands.

## Versions

- **One sitting is one version.** What the person changes saves as they work, into the same version, until an agent saves one or the design is closed ("3 changes").
- **One turn of an agent is one version** too, however many frames it draws. Its card moves along instead of a new one for each.
- **Both at once are joined.** A save knows what it started from. Frames only one of them changed are kept from each; where both changed the same frame, the person's stays. A frame an agent took away while the person wrote in it stays; two new things with the same id are two.
- **An agent must have read the person's changes** before it writes over them: the frame it replaces, or for the whole folder each file they changed. The refusal names them. `edit_artifact` may always change what it finds.
- **On screen:** a canvas that saved something shows it already. The same version written again is shown in place; a new version is made ready behind the one on screen, with the view and what is picked kept.

## For agents

- What an agent is told is what there is and how it fits together, never how to work or what looks good. An agent that makes no design carries only the kind and two inputs; the rest is in `designs.md` beside the `aere-artifacts` skill (`ArtifactSkill.designs`).
- `create_artifact` with `kind: "design"`; `update_artifact` with `file` replaces or adds one frame; `edit_artifact` with `file` changes a part, `design.json` included.
- `read_artifact` with `picture` answers with the frame drawn (or the whole canvas) and what is wrong with it: files that don't load, links that go nowhere, words that are cut off or hard to read.
- A design opens by itself beside the chat that makes it, only while that chat is on screen and nothing else is open there.
- **House style:** the ··· menu's "Use as House Style" makes a design the one a project's others follow. `list_artifacts` says which it is, and its colours stand on the canvas.

## The person's words

- **What is picked** goes along with the next message as a chip in the message box, and can be taken out. The words of a page stand in quotes they can't end, and only those a person can see are in it.
- **A comment** is a pin on a frame or a part of it. It goes at once, as one message ("Comment 2 on a4: make it red"), to the chat beside the design, else to the one that made it, which is woken when it sleeps. It waits there while the agent works. What the agent says to it (its first paragraph) is the answer on the pin, read from the chat, so every agent gives one without a tool of its own. Without an answer (stopped, failed, taken back) the pin offers Send again. Resolve takes it away, with Undo. A part that is gone leaves its pin where it was in the frame.
- **Fix**, on a frame that has a problem, sends that problem.

## Play

One frame as the real page, in the artifacts' own strict view, with its scripts. Links to other frames go there; every other link asks as in any artifact. Esc or the button ends it.

## Build This…

Share ▾ › Build This… starts a thread with the frames that are picked, in a project and with an agent the person chooses. The thread's first message names the design and its frames. A project's agents read only that project's artifacts, so a design goes into another project as a copy. Outside projects the design's own chat can build it.

## On the iPhone

The canvas is the Mac's own page, served by that Mac like any artifact's view ([artifacts.md](artifacts.md), "On the iPhone"); what the person does on it is saved there as if it was done there.

- **`PhoneDesign`** (AerePhoneKit) hears the canvas and sends one change after the other (`RemoteDesignEdit`), each with the design it was made on, so that the Mac can join it with what an agent changed meanwhile. `RemoteArtifact.stamp` names what a version holds by now, `change` whose change made it: its own is on the canvas already, anything else is loaded into it in place. A change that couldn't be saved goes with the next one, or when the Mac is back, also when the screen has gone by then.
- **On screen:** a message field, Play and Comment stand at the bottom; what is picked, its look and a comment open in a sheet there. While the Mac is away the design is only looked at.
- **Play** (`PlayScreen`) is one frame as the real page, under an artifact page's rules, on the whole screen. Its links lead to the design's other frames and nowhere else. A frame drawn wider than the screen is fitted to it.
- **Share** gives PDF, PNG and ZIP, made by the Mac (`ArtifactRules.exportFile`). **Build This…** is in the menu that holding the title or its card opens.
- A Mac says that it takes changes (`RemoteProjects.changesDesigns`). With an older one a design can't be changed from the phone.

## Tests

- `node tools/canvas/test.mjs`: the canvas in a real browser.
- `ArtifactDesignTests` in `phone/Kit`: reading, joining, the shared cases.
- `PhoneDesignTests` in `phone/Kit`: changes, joining, comments and words from a phone.
- `ArtifactDesignEditsUnitTests`: files, versions, the tools, the viewer, Play, comments, exports.
