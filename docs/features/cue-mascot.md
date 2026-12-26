# Cue, the face of Aere's agents (2026-12-24)

Cue is the index card with eyes from the Aere Agents icon. The owner asked for him in the browser too: on the sidebar's Agents
button (until then "Ink tap", a dot and a red stroke) and as the mascot of the agents' chats and projects, with every change
animated. Picked from a playable mockup: **Peek**, he looks over the edge of something, as on the icon.

One drawing, `CueFigure` (`Design/CueFigure.swift`), in the icon's own units (`CueArt`), for every place:

| Place | View | What he does |
| --- | --- | --- |
| Sidebar's Agents button | `CueButtonView` (`Design/CuePeek.swift`) in `AgentPaneButton` | pointer: comes up, blinks, looks at it · press: ducks · pane open: up, red ink under him · agents at work: a red pen runs along the edge and his eyes go with it · needs you: red "!" · done: happy eyes and a red check for 2.4 s |
| Ask button on selected text | `CuePeek.svg` in `HighlightsScript` | the same picture at rest; comes up under the pointer, ducks when pressed (CSS) |
| Row of an agent's chat among the tabs, a thread's tab | `ScribbleGlyph.agent` | the same in one color |
| A chat, on this Mac or another one's | `CuePerchView` (`Agents/Pane/UI/AgentPaneCue.swift`) | below |
| Voice helper | `CueMascotView` (`Features/Cue/CueView.swift`) | whole; [cue-voice.md](cue-voice.md) |
| Learn Aere's cards | `CueTeacherView` (`Features/Learn/CueCard.swift`) | looks over the card at the thing it is about |

## In a chat

He stands behind the topmost thing over the message box: the box, waiting messages, a question's card or the plan. In a new chat
he is large, between the heading and the box, and takes the place of the Aere mark (on a project's page: of the project's stamp
and the "Coordinator · agent" line; the heading there is "What's next for <name>?"). The first message takes the box down, and
him with it.

| Agent | Cue |
| --- | --- |
| at rest | looks at the caret while the box has words and the keyboard, else at a pointer within 190 pt (anywhere, in a new chat); asleep after 8 s, awake again with either |
| at work | looks at the pen of the working line; blinks |
| needs you | comes up, red "!", looks at the question or the pointer on it |
| done | happy eyes, red check, 2.4 s |
| can't go on (its agent stopped) | tilted, red "?" |
| another chat is picked | goes down and comes up again |
| the pointer is on him, words are behind him | goes down until it has left for 0.35 s |

- There is no bar behind him (2026-12-25, the owner's ask): the chat goes on behind him down to the edge he looks over, and is read
  and selected there. The room he needs is kept free under the last line instead (`AgentPaneTranscriptView.foot`), so at the end of a
  chat nothing is behind him. Another Mac's chat ends above the line of what waits, which has no paper of its own.
- `AgentPaneView.layout` says where he stands (`cueLedge`); `settleParts` passes on how the
  box moves, so both go on the same spring. Where the chat would get too low, and in a thread's panel, an archived project or
  the off note, he isn't there. In a new chat the gap over the box closes point by point as the box grows
  (`CuePerchView.gap`), and he goes where he no longer fits.
- He shows only once he has a place, and stays under the edge until he is given one. After a slide between Spaces he is simply
  there (`CuePerchView.arrive`): the picture that slid had him in it already.
- `AgentPaneController.refreshWorking` says what the agent does. "Done" is a turn that ended well (`lastTurnWentWell`): not one
  that was stopped, nor one that ended before the chat was opened. Another Mac says it of its chats (`RemoteChatState.wentWell`).
- The button's states come with the sidebar's content (`ProjectSectionModel.agents`): every chat and project of the profile.
- His view covers the pane under its boxes, takes no clicks and is hidden from VoiceOver. The button's help says
  "2 waiting for you".

## How he moves

- Layers only. Every pose is in the model at once; what changes goes there on a spring sampled in closed form
  (`CueFigure.Feel`), on from where it is at the speed it has. `ToastMotion.plan(for:)` gates it.
- Reduce Motion: one pose fades into the next, his eyes don't follow the pointer, nothing runs.
- Nothing runs where he can't be seen: a closed sidebar, a covered window (`CueStageView.updateMotion`).
- At rest nothing runs. A `Loop` (the pen while agents work, the voice helper's poses, the teacher's blink) goes at 15 to 30
  frames a second in the render server and ends with its state. Sleep, the blink at work and the end of "done" are one work item
  each.
- A ghost or a drag picture has him in it: `cacheDisplay` takes his layers, as long as every transform is flat
  (`CueFigure.set`).

## Pictures

[The button](cue-mascot/button.png), [the pane](cue-mascot/pane.png), [a tab](cue-mascot/tab.png) and
[the voice helper](cue-mascot/voice.png), light and dark, made by `CueStillsUnitTests` (opt-in, its header has the command).
From the play-test of 2026-12-24, real agents on a test copy: [docs/pr-screenshots/cue](../pr-screenshots/cue).

## Tests

`CueFigureUnitTests` (states and faces), `AgentPaneE2ETests+Cue` (a real turn: new chat, work, a question; the chat behind him),
`HighlightsE2ETests+AgentMark`, `AgentPaneE2ETests+ProjectPage`.
