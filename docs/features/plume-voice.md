# Plume: voice control (experimental, 2026-12-18)

Plume is Aere's voice helper: hold ⌃⌥ (or click the ink drop at the page card's bottom-left corner), say a command,
let go. It is experimental, off by default, and only on while **Settings ▸ AI ▸ Use on-device AI** and
**Plume voice control** are both on. It never runs in private windows.

Background and the plan it follows: the OpenDive study (owner picked "Browser first, Apple models" on 2026-12-18).
Step 1 (this change) handles Aere's own commands, Spaces, sites and searches without any model. Step 2 adds acting on
page elements (the agent driver's page list, Apple's on-device model picking one item). Step 3 adds ask-first rules
for final actions and handing open-ended asks to the person's own agent.

## How a turn goes

| State | Mascot | Bubble |
| --- | --- | --- |
| `resting` | eyes closed, breathing (still under Reduce Motion and tests) | none |
| `listening` | eyes open, feather up, ink rings | the words so far, as they are heard |
| `thinking` | eyes up, feather curled | the words |
| `done` | happy eyes | what it did ("New Tab", "Switched to Work", "Stopped") |
| `confused` / `failed` | feather droops | why, in plain words |

- A hold shorter than 0.25 s is a stray tap and ends quietly.
- Any other key while ⌃⌥ is held is a ⌃⌥ shortcut: listening ends quietly and the key goes on as usual. So does
  adding ⌘ or ⇧ (a ⌃⌥⌘ / ⌃⌥⇧ shortcut, ⌘-Tab); only letting go of ⌃⌥ ends a turn.
- The window stops being key while ⌃⌥ is held (another app, a prompt): the turn ends quietly, since the release
  would never arrive.
- With VoiceOver on, ⌃⌥ is VoiceOver's key, so holding it never starts Plume; click Plume (or press its button).
- The microphone is never opened for a turn that was stopped or ended while the recognizer was still getting ready,
  and it is closed as soon as Plume acts.
- Esc while Plume listens or thinks stops it; nothing runs.
- After letting go, Plume waits up to 2 s for the recognizer's final words, then uses the last partial ones.

## What it understands (`PlumeIntentParser`, no model)

- Aere's commands as whole sentences (`PlumeIntentParser.phrases` → `BrowserShortcut`), run through
  `BrowserWindowController.perform(_:)`, the same path as the key: "new tab", "close this tab", "go back",
  "reopen the closed tab", "zoom in", "show my downloads", "summarise this page", "group tabs", "tab 3", "last tab".
  A command never matches inside a longer sentence ("close the tab with my bank" is not "close tab").
- "switch to / go to / open X": a Space named X first, then a site ("github dot com", "news.ycombinator.com", or a
  well-known name in `knownSites` such as "gmail" or "hacker news"), else a search. One unknown word is searched,
  never guessed as a .com ("go to sleep" searches).
- "new tab" opens the tab itself (⌘T opens the Command Bar to type into, which a spoken command doesn't need).
- "search for X", "google X", "look up X": a web search with the person's search engine.
- Polite words are dropped ("could you … for me, please"). Anything else is `confused`, never a guess.

## Listening (`PlumeListener.swift`)

`PlumeSpeechListener` uses Apple's on-device recognizer (`SpeechAnalyzer` + `SpeechTranscriber` with volatile
results, macOS 26) on the default microphone through `AVAudioEngine`. The recognizer's language files download once
through the system if missing. Audio is never kept or sent. Under the XCTest host and `--ui-testing`,
`PlumeScriptedListener` is used instead: tests push words with `hear(_:)`; the microphone is never touched.

The microphone prompt's text (`NSMicrophoneUsageDescription`) now also names Plume.

## Ids and keys

| Thing | Id / key |
| --- | --- |
| Settings switch | `aere.settings.ai.feature.voiceControl`, key `aere.ai.feature.voiceControl` (default off; group "Experimental") |
| Mascot (button) | `aere.plume`, accessibility value = the state code |
| Bubble text | `aere.plume.line` |

`AIFeature.isExperimental` makes a user-started feature start off (`defaultOn`).

## Files

- `Features/Plume/PlumeIntent.swift`: the parser.
- `Features/Plume/PlumeListener.swift`: real and scripted listeners.
- `Features/Plume/PlumeController.swift`: one per window; states, ⌃⌥ / Esc, acting through `PlumeActing`.
- `Features/Plume/PlumeView.swift`: the mascot (Core Animation shape layers) and bubble.
- `BrowserShell/BrowserWindowController+Plume.swift`: the window's `PlumeActing`; `BrowserWindow.plumeEventHandler`
  sees flags changes and key-downs first.

## Tests

- `PlumeUnitTests`: parser cases, the switch rules, a turn's states, Esc, ⌃⌥ hold and shortcuts, a microphone failure.
- `PlumeE2ETests`: the mascot follows the switch in a real window; ⌃⌥ and Esc through `BrowserWindow.sendEvent`; a
  spoken "open a new tab" opens a tab.
- Real path: not yet run on the real recognizer and microphone (play-test on the Mac mini owed). Fakes only so far.
