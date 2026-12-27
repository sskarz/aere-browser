# Long chats

A chat makes the views of the messages near what is in view and no others, so that a chat with hundreds of messages opens
as fast as a short one. (2026-12-27; before, every message was made each time the person went from Tabs to Agents, and
drawn again in another style just before it was thrown away on the way back.)

## How it works (`AgentPaneTranscriptView`)

- `rows` has one row for every entry. An entry nobody has come near has an `AgentPaneWaitingRow`: no view in the window,
  only about how high it will be.
- `makeNear` makes the real rows in view and three quarters of a screen above and below. It runs after a scroll, a layout, a change of
  the entries or of a row's height. The last 12 rows are always made: a chat comes in before it has a size.
- A row made above what is read can be higher or lower than it was taken for, and a row there can change. The first made row in view stays where it is,
  or the chat's end when that is in view.
- Passing notes and the steps next to them share a line, so they are made together (`sharesLine`).
- A row that was made stays until the chat goes. Its text selection, half-written card and playing video stay with it.
- With VoiceOver on, every row is made: it goes through them without scrolling first.
- When the chat on show is loaded anew, waiting rows are as high as the rows were (`drawn`). From Tabs, a chat comes in at its end.
- A chat beside a page goes to the Agents side and back in the same view, drawn another way and as wide as it is there: the words
  at the top stay there (`readingPlace`).
- A row above what is read that grows by itself (the state of a pull request arrives) moves nothing.
- Known: while the scroll bar's knob is dragged up through rows that aren't made yet, the text can step back once, by some 60 points
  for one frame. The knob goes by the chat's height, which changes meanwhile.

## Rules

- Nothing that happens to a chat may cost more the longer it is, apart from adding up its heights. A change from the agent
  touches its own row.
- A view that is about to go isn't drawn again (`AgentPaneController.dismissView`).
- Code that goes through `rows` meets waiting rows. They are hidden and have no superview; ask for the row's class before using it.

## Measured

On the Mac mini, an optimized test build with checks on (compare the numbers with each other, not with the app you use).
Longest standstill in ms, to Agents / back to Tabs, before and after:

| Chat | Before | After |
|---|---|---|
| 3 questions | 82 / 61 | 82 / 43 |
| 20 questions | 196 / 135 | 90 / 48 |
| 60 questions | 472 / 307 | 90 / 49 |
| 130 questions (390 rows) | 999 / 646 | 94 / 50 |
| 130 questions, the agent writing | 1,108 / 680 | 98 / 49 |
| 130 questions, beside the page before | 936 / 1,112 | 115 / 138 |

The code that measured is in commit 6127037 (pull request 428), not in the app.
