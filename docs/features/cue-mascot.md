# Cue, the face of Aere's agents (2026-12-24)

Cue is the index card with eyes from the Aere Agents icon. The owner asked for him in the browser too: on the sidebar's Agents
button (until then "Ink tap", a dot and a red stroke) and as the mascot of the agents' chats and projects, with every change
animated. Picked from a playable mockup: **Peek**, he looks over the edge of something, as on the icon.

(2026-12-27) He got much more to do: he reacts to a person who taps, strokes, pulls or throws him, and to what the agents do. Picked from
a second playable mockup, in three strengths: **Playful**. He has no mouth and no brows: his eyes and his paper say it.

One drawing, `CueFigure` (`Design/CueFigure.swift`), in the icon's own units (`CueArt`), for every place:

| Place | View | What he does |
| --- | --- | --- |
| Sidebar's Agents button | `CueButtonView` (`Design/CuePeek.swift`) in `AgentPaneButton` | pointer: comes up, blinks, looks at it · press: ducks, squashed · pane open: up, red ink under him · agents at work: a red pen runs along the edge and his eyes go with it · needs you: red "!", he knocks once · done: he turns over, happy eyes and a red check for 2.4 s |
| Ask button on selected text | `CuePeek.svg` in `HighlightsScript` | the same picture at rest; comes up under the pointer, ducks when pressed (CSS) |
| Row of an agent's chat among the tabs, a thread's tab | `ScribbleGlyph.agent` | the same in one color |
| A chat, on this Mac or another one's | `CuePerchView` (`Agents/Pane/UI/AgentPaneCue.swift`) | below |
| Voice helper | `CueMascotView` (`Features/Cue/CueView.swift`) | whole; [cue-voice.md](cue-voice.md) |
| Aere Agents on the iPhone, the first page | `HomeCue` (`phone/Aere Agents/Screens/HomeCue.swift`) | behind the drawn Mac; the same body and the same acts |
| Learn Aere's cards | `CueTeacherView` (`Features/Learn/CueCard.swift`) | looks over the card at the thing it is about |

## In a chat

He stands behind the topmost thing over the message box: the box, waiting messages, a question's card or the plan. In a new chat
he is large, between the heading and the box, and takes the place of the Aere mark (on a project's page: of the project's stamp
and the "Coordinator · agent" line; the heading there is "What's next for <name>?"). The first message takes the box down, and
him with it.

| Agent | Cue |
| --- | --- |
| at rest | looks at the caret while the box has words and the keyboard, else at a pointer within 190 pt (anywhere, in a new chat); fidgets once after 4 s, asleep after 9.5 s (his eyes stay open in a new chat), awake again with either |
| thinks | a cloud beside him, his eyes wander |
| reads, searches, uses the browser | his eyes go line by line |
| writes, edits | he writes his card full, turns it over and goes on |
| does anything else, as a long command | looks at the pen of the working line; blinks, and fidgets every 13 s |
| runs several tools at once, for over a second | two smaller ones look over the edge beside him, where there is room |
| needs you | comes up, red "!", looks at the question; knocks after 5 and 12 s; leans to the answer under the pointer, to a no as much as to a yes |
| was answered | nods, or shakes his head |
| done | turns over: happy eyes, red check, 2.4 s; after a job of two minutes or more he jumps head over heels, with bits of paper |
| was stopped by the person | pulls up |
| can't go on (its agent stopped) | hangs his head, red "?" |
| used up its plan | tired, the ink of his red line is out; glad when the limit is over |
| is on a Mac that isn't there | asleep and pale; waves when it is back |
| another chat is picked | goes down and comes up again |
| the pointer is on him, words are behind him | goes down until it has left for 0.35 s |
| a menu opens over him | goes down until it closes |

Of another Mac's chat Aere knows only that it works, asks, is done or can't go on: there he looks at the pen, whatever the agent does.

A message that goes off, a file held over the pane and dropped, words that are deleted again: he sees it. In the first new chat after a launch
he looks round first and waves.

| A person | Cue |
| --- | --- |
| taps him | hops; again: dances, turns over, moves along, ducks and looks whether you are still there. Asleep: startled. At work, asking, stuck: a small answer that doesn't get in the way |
| holds him down | gets smaller, and springs up when let go |
| strokes him with the pointer, circles him | leans into it; gets dizzy |
| pulls him along the edge | slides, and stays there in this chat |
| pulls him up | holds on to the edge with his fingertips, then comes off it into the hand |
| lets him go, throws him | sails down as a sheet of paper falls; bounces off the sides of the pane and lands dizzy |

- There is no bar behind him (2026-12-25, the owner's ask): the chat goes on behind him down to the edge he looks over, and is read
  and selected there. The room he needs is kept free under the last line instead (`AgentPaneTranscriptView.foot`), so at the end of a
  chat nothing is behind him. Another Mac's chat ends above the line of what waits, which has no paper of its own.
- `AgentPaneView.layout` says where he stands (`cueLedge`); `settleParts` passes on how the
  box moves, so both go on the same spring. Where the chat would get too low, and in a thread's panel, an archived project or
  the off note, he isn't there. In a new chat the gap over the box closes point by point as the box grows
  (`CuePerchView.gap`), and he goes where he no longer fits.
- He shows only once he has a place, and stays under the edge until he is given one. After a slide between Spaces he is simply
  there (`CuePerchView.arrive`): the picture that slid had him in it already.
- `AgentPaneController.refreshWorking` says what the agent does, every second and with each of its steps. A plan is used up when the last turn
  went wrong and a limit is reached (`lastTurnFailed`, `AgentChatUsage.spentUntil`): most agents are ready again after it. "Done" is a turn that ended well (`lastTurnWentWell`): not one
  that was stopped, nor one that ended before the chat was opened. Another Mac says it of its chats (`RemoteChatState.wentWell`).
- The button's states come with the sidebar's content (`ProjectSectionModel.agents`): every chat and project of the profile.
- His view covers the pane under its boxes and is hidden from VoiceOver. A click is his only on himself, and only while no words of the
  chat are behind him; the wheel and a right click always go to the chat (`CuePerchView.hitTest`). In the hand and in the air he is in a
  view over the whole pane (`CueFrontView`), as are his fingertips and what flies off him. The button's help says
  "2 waiting for you".

## How he moves

| File (`Design/`) | What | Also on the iPhone |
| --- | --- | --- |
| `CueArt` | his lines, from the icon | yes |
| `CueBody` | the paper: leans, bends, is squashed, turns over, folds an ear; eyes. Numbers on springs. `CueFace`: what he shows between his acts | yes |
| `CueFleck` | what flies off him: ticks, speed lines, z, bits of paper | yes |
| `CuePlay` | his acts, a finger on him, flying and landing | yes |
| `CueLayers` | draws a `CueBody` as shape layers; the loops | yes |
| `CueFigure` | on the Mac: his place, how far he is up, the clock, the gates | `HomeCue` |

The iPhone app has the shared files as links (`phone/Aere Agents/Mac/`): a change to one is a change to both. They import nothing of AppKit or
UIKit.

- An act (`CuePlay.Act`) is a list of moments; after it he goes back to his `face`. Acts that mean something finish; a fidget gives way to news.
- Where he stands and how far he is up go on a spring sampled in closed form (`CueFigure.Feel`), on from where it is at the speed it has, in the
  render server. His body goes by a display link that runs **only while something of him moves** (`CuePlay.isStill`).
- `ToastMotion.plan(for:)` gates it. Reduce Motion: an act is one pose that fades in and out; pulled out and let go he is simply back; his eyes
  don't follow the pointer, nothing runs.
- Nothing runs where he can't be seen: a closed sidebar, a covered window (`CueStageView.updateMotion`). He is back in his place then.
- At rest nothing runs. A `Loop` (reading, thinking, the pen while agents work, the voice helper's poses, the teacher's blink) goes at 15 to 30
  frames a second in the render server, on top of how he stands, and ends with its state. Sleep, the blink at work, a knock and the end of "done"
  are one work item each.
- A ghost or a drag picture has him in it: `cacheDisplay` takes his layers, as long as every transform is flat
  (`CueFigure.set`, `CueLayers`).

## Pictures

[The button](cue-mascot/button.png), [the pane](cue-mascot/pane.png), [a tab](cue-mascot/tab.png) and
[the voice helper](cue-mascot/voice.png), and [all his faces](cue-mascot/faces.png), light and dark, made by `CueStillsUnitTests` (opt-in, its header has the command).
From the play-test of 2026-12-24, real agents on a test copy: [docs/pr-screenshots/cue](../pr-screenshots/cue).

## Tests

`CuePlayUnitTests` (every act ends still and where it began; a finger on him), `CueFigureUnitTests` (states and faces), `AgentPaneE2ETests+Cue` (a real turn: new chat, work, a question; the chat behind him),
`HighlightsE2ETests+AgentMark`, `AgentPaneE2ETests+ProjectPage`.
