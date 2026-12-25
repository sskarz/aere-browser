# Cue: voice control (experimental, 2026-12-18)

The mascot is Cue, a little index card with eyes. Since 2026-12-24 he is drawn as on the Aere Agents icon, the same Cue as in
the agents' chats ([cue-mascot.md](cue-mascot.md)). [His poses](cue-mascot/voice.png), light and dark: resting, listening,
thinking, done, puzzled, and last the teacher of Learn Aere's cards. Before that the voice helper had a wider card of its own,
which the pictures in [`cue-mascot/playtest/`](cue-mascot/playtest/README.md) still show.

Cue is Aere's voice helper: hold ⌃⌥ (or click the little index card at the page card's bottom-left corner), say a command,
let go. It is experimental, off by default, and only on while **Settings ▸ AI ▸ Use on-device AI** and
**Cue voice control** are both on. It never runs in private windows.

Background and the plan it follows: the OpenDive study (owner picked "Browser first, Apple models" on 2026-12-18).
Step 1 handles Aere's own commands, Spaces, sites and searches without any model. Step 2 presses buttons and links
on the shown page and scrolls it; Apple's on-device model picks an item only when the words don't settle it. Step 3
asks before anything that could be final and hands bigger asks to the person's own agent ("ask my agent to …").

## How a turn goes

| State | Mascot | Bubble |
| --- | --- | --- |
| `resting` | eyes closed, a slow sway (still under Reduce Motion and tests) | none |
| `listening` | eyes open, the words scribble onto its lines | the words so far, as they are heard |
| `thinking` | eyes up, the card turns round | the words |
| `done` | happy eyes, a red check stamp | what it did ("New Tab", "Switched to Work", "Stopped") |
| `asking` | eyes open, words on its lines | "Press “Buy now”? Return: yes · Esc: no" |
| `confused` / `failed` | tilted, a red “?” | why, in plain words |

- A hold shorter than 0.25 s is a stray tap and ends quietly.
- Any other key while ⌃⌥ is held is a ⌃⌥ shortcut: listening ends quietly and the key goes on as usual. So does
  adding ⌘ or ⇧ (a ⌃⌥⌘ / ⌃⌥⇧ shortcut, ⌘-Tab); only letting go of ⌃⌥ ends a turn.
- The window stops being key while ⌃⌥ is held (another app, a prompt): the turn ends quietly, since the release
  would never arrive.
- With VoiceOver on, ⌃⌥ is VoiceOver's key, so holding it never starts Cue; click Cue (or press its button).
- The microphone is never opened for a turn that was stopped or ended while the recognizer was still getting ready,
  and it is closed as soon as Cue acts.
- Esc while Cue listens or thinks stops it; nothing runs.
- After letting go, Cue waits up to 2 s for the recognizer's final words, then uses the last partial ones.

## What it understands (`CueIntentParser`, no model)

- Aere's commands as whole sentences (`CueIntentParser.phrases` → `BrowserShortcut`), run through
  `BrowserWindowController.perform(_:)`, the same path as the key: "new tab", "close this tab", "go back",
  "reopen the closed tab", "zoom in", "show my downloads", "summarise this page", "group tabs", "tab 3", "last tab".
  A command never matches inside a longer sentence ("close the tab with my bank" is not "close tab").
- "switch to / go to / open X": a Space named X first, then a site ("github dot com", "news.ycombinator.com", or a
  well-known name in `knownSites` such as "gmail" or "hacker news"), else a search. One unknown word is searched,
  never guessed as a .com ("go to sleep" searches).
- "new tab" opens the tab itself (⌘T opens the Command Bar to type into, which a spoken command doesn't need).
- "search for X", "google X", "look up X": a web search with the person's search engine.
- "scroll down / up", "page down", "go to the top / bottom": scrolls the page, or the scrolling box in the middle of
  it (a web mail's list). Smooth unless the person asked for less motion.
- "click / press / tap / hit / select / choose / follow X", "open the X link": presses the item named X on the shown
  page (below). "hit refresh" or "click back" is Aere's own command when X is one.
- "ask my agent to X", "tell the agent X", "agent, X": X (as spoken, capitals kept) goes into the agent pane's
  message box after anything already typed there; the pane opens with the focus in it and the person sends it.
  Cue never sends anything to an agent itself. With no agent set up: "Set up an agent first".
- Polite words are dropped ("could you … for me, please"). Anything else is `confused`, never a guess; the line
  suggests "ask my agent to …" for bigger asks.

## Pressing things on the page (step 2, `CuePage.swift`, `CuePicker.swift`)

1. Cue reads the shown tab's visible buttons, links, tabs, checkboxes and menu items (`CuePageScript.items`, in
   Aere's own script world, main frame only; at most 300, on-screen first). Names come from the label, text, title
   or image alt text. Hidden, disabled, `aria-hidden` and `inert` items are left out. Text fields are never listed,
   so Cue never types and never touches a password.
2. `CuePageMatcher` matches the spoken name by words, no model: exact name, then the name containing the words
   (shorter names first), then partial overlap; on-screen items win ties. One clear match is pressed. Short words
   the recognizer often mishears are also tried respelled ("sign and" → "sign in", "by" → "buy"), a little lower:
   they decide alone only when nothing matches the words as heard, and otherwise still compete, so "by" with both
   "Sort by" and "Buy now" on the page is never a silent press of either (the model picks). A press keeps a closing
   "now" that other commands drop ("press buy now" names "Buy now"; "hit refresh now" is still Refresh).
3. Several close matches: Apple's on-device model picks from up to 8 (`AITask.cuePick`, a guided number, page names
   in a data block, 6 s limit). No words match at all ("log in" for "Sign in", a misheard word): the model looks at
   up to 30 on-screen items. With no model answer, the best close match is pressed only when it is a fair one
   (score ≥ 0.6) and not one of two items with the same name ("There's more than one “next” here"); otherwise Cue
   says it couldn't find it.
4. Items that could be final are never pressed without a yes (`CuePageItem.isFinal`): buy, pay, order, send, post,
   delete, remove, unsubscribe, confirm, agree, accept, reply, share, apply, sign out, check out, close account,
   "Cancel order"…, a form's "Sign up" button, any button of a password form other than signing in, and any answer
   to an alert dialog but Cancel / No / Close. Cue asks ("Press “Buy now”?", state `asking`): Return or a spoken
   "yes" / "go ahead" / "do it" (hold ⌃⌥ or click Cue to say it) presses it; Esc, "no", silence or 20 s leave it
   alone; any other words leave it and are a new command. While asking, Cue takes a plain Return / Esc before the
   page does (not while text is being composed with an input method); any other key or a click elsewhere in the
   window ends the question and goes on as usual.
5. The press is a real click at the item's middle (after scrolling it into view), delivered to the web view like the
   person's own click, so the page sees a trusted event. If something covers that point (an overlay, a banner),
   Cue says so and presses nothing; it never presses what the person can't see. The click goes only to the tab
   the items were read from (read numbers are unique across tabs), and only if the turn is still wanted right
   before it (Esc while the page answers stops it). A pinch-magnified page isn't clicked ("pinch back first").

Cue uses its own small reader, not the agent driver: the agent driver works only in agent tabs, with its own
grants; this is the person's own tab and their own voice. While Cue looks it is still `thinking`, so Esc stops it
before anything is pressed.

## Listening (`CueListener.swift`)

`CueSpeechListener` uses Apple's on-device recognizer (`SpeechAnalyzer` + `SpeechTranscriber` with volatile
and fast results, macOS 26; without fast results no words arrive until the turn ends) on the default microphone
through `AVAudioEngine`. The recognizer's language files download once through the system if missing. Audio is
never kept or sent. Under the XCTest host and `--ui-testing`, `CueScriptedListener` is used instead: tests push
words with `hear(_:)`; the microphone is never touched.

The microphone prompt's text (`NSMicrophoneUsageDescription`) now also names Cue.

Play-tests: the Dev build takes `--cue-audio-file=<path>` (for example a `say -o /tmp/cue.aiff "click sign in"`
recording). Every turn then hears that file through the real recognizer instead of the microphone (which is never
opened), even with `--ui-testing`; the turn still ends when ⌃⌥ is let go. Release builds ignore the switch. For the
real model's picks under test mode, also pass `AERE_REAL_AI=1` and `--ai-engine=apple`.

## Ids and keys

| Thing | Id / key |
| --- | --- |
| Settings switch | `aere.settings.ai.feature.voiceControl`, key `aere.ai.feature.voiceControl` (default off; group "Experimental") |
| Mascot (button) | `aere.cue`, accessibility value = the state code |
| Bubble text | `aere.cue.line` |

`AIFeature.isExperimental` makes a user-started feature start off (`defaultOn`).

## Files

- `Features/Cue/CueIntent.swift`: the parser.
- `Features/Cue/CueListener.swift`: real and scripted listeners.
- `Features/Cue/CueController.swift`: one per window; states, ⌃⌥ / Esc, acting through `CueActing`.
- `Features/Cue/CuePage.swift`: page items, the word matcher, the final-item rule, the page scripts, the click.
- `Features/Cue/CuePicker.swift`: the on-device model's pick.
- `Features/Cue/CueView.swift`: the mascot (Core Animation shape layers) and bubble.
- `BrowserShell/BrowserWindowController+Cue.swift`: the window's `CueActing`; `BrowserWindow.cueEventHandler`
  sees flags changes and key-downs first.

## Tests

- `CueUnitTests`: parser cases, the switch rules, a turn's states, Esc, ⌃⌥ hold and shortcuts, a microphone failure;
  step 2: scroll and press sentences, word matching, final items, pressing / scrolling / no page, when the model is
  asked, Esc while reading the page or pressing; step 3: asking first (Return, Esc, spoken yes / no, other words,
  timeout), handing over to the agent.
- `CueE2ETests`: the mascot follows the switch in a real window; ⌃⌥ and Esc through `BrowserWindow.sendEvent`; a
  spoken "open a new tab" opens a tab; "click the sign in button" really clicks a fixture page's button (trusted
  event), "press buy now" asks first and Return presses it for real, "scroll down" scrolls.
- Real recognizer (2026-12-18, Mac mini, macOS 27.2, en_US already installed): `say -o` recordings through
  `CueSpeechListener(audioFile:)`. Final words come 0.04–0.1 s after `finish()`; fed in real time, the first words
  show about 1 s in. Heard right: "Open a new tab.", "Scroll down.", "Go to GitHub.com.", "Search for the weather in San
  Francisco.", "Ask my agent to summarize my unread email.", "Switch to work.", "Yes." Misheard: "click the sign in
  button" → "Click the sign and button.", "press buy now" → "Press by now."; with the sound-alikes these now match
  "Sign in" and "Buy now" (rechecked the same day by running the real `CueIntentParser` and `CuePageMatcher` on the
  recognizer's words). A sound file is fed all at once, so a play-test shows no words until ⌃⌥ is let go.
  The microphone itself is still owed a play-test.
