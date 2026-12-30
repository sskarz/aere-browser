# Cards and their buttons

(2026-12-29) How the buttons of a card look and where they go, on the Mac and on the iPhone. The owner picked this from three
mockups ("On the picture").

**Why.** Every button was a small card of its own, with an outline and a checker shadow, inside a card with the same outline and
shadow. Four of them in a row weighed the same, so nothing said what to press. The floating agent card's four buttons were three
actions: Take over already paused the agent and opened its tab.

## The kinds of button

| Kind | Looks | For | In code (`ScribbleNSButton`) |
|---|---|---|---|
| Main | filled with ink | the one thing most people want; one per card | `.solid`, `style = .primary` |
| Soft | a light tint | the "no" and other answers | `.solid` (the default) |
| Bare | words or an icon, a tint under the pointer | what the card can also do | `.bare(…)` |
| Icon | bare, an icon alone, with a tooltip | what everybody knows by its picture: save, trash, copy, pause | `.icon(…)` |
| Row | icon and words, as wide as the card | a menu | `.row(…)` |
| Stop | a hand-drawn red ring with an ink square | Stop, everywhere the same | `look = .stop` (`ScribbleStop`) |

`.card` (outline and checker shadow) is left for a Space's colour chips. `.flat` and `.popUp` are Settings'.

## Where they go

- **The outline and the shadow belong to the card**, never to a button on it.
- **A card with a picture:** its buttons lie on the picture, on a small dock at the bottom centre (`ScribbleDockView`): icons, then the
  main one. It may stay out of sight until the pointer is over the picture, if a press on the picture does the usual thing, VoiceOver
  and the keyboard have the buttons all the time, and it stays while the person is needed.
- **A card without a picture:** one row at the bottom (`ScribbleButtonRow.layout`): extras bare at the far left, the "no" beside the
  main one, the main one at the bottom right.
- **Many answers, or long ones:** rows under each other. Numbered when they answer a question, with icons when they are a menu.
- **Closing** is the ✕ at the top right, never a "Done" beside other buttons. **Removing** is a trash icon, or it is in ⋯.
- **What worked says so on the button** ("✓ Copied", `flashDone`), not in a line of text.
- No explaining text, and no button that does what another one or a press on the picture does.

## Where it is used

| Card | Buttons |
|---|---|
| Floating agent card | Stop in the header (and in the pill). Dock: Pause, Take over; Resume or Give back; Take over when it needs you; Open when it is over. A press on the page opens the tab |
| Screenshot | Dock: Save…, Sketchbook ▾, Copy. ✕ |
| Library's capture | Dock: Sketchbook, ⋯, Copy |
| An agent asks for a site, or to be let in | Always allow, Show page (bare); Deny, Allow |
| A chat's permission | a numbered row per answer of the agent's |
| An agent's [change of its project](../features/project-changes.md) | Don't add, Add (Don't change, Change) |
| The page's chip, an agent outside the pane | Stop, Take over (Give back) |
| Spaces & More, Share a Space | rows |
| Notices, update, undo, bug report, highlight, Ask AI, summary | the one row |

**iPhone** (`phone/Shared/Look.swift`): `.inkPrimary` and `.inkSmallPrimary` are main, `.ink` and `.inkSmall` soft, `.word` bare,
`PenMark` with `.press` an icon. Needs you has the agent's choices as numbered rows (`AnswerButton(isRow:)`). A message that didn't
arrive: trash, Edit, Send Again. A page that doesn't open: Try Again, Go Back.

## Keep

- An answer's words are the agent's own and are never cut to fit: a row wraps.
- The press guards of the agent cards hold for every button here, the dock's too: a press in the first 0.5 s after the card came,
  moved or got other buttons does nothing. The dock coming under the pointer doesn't start it: the person moved there.
- The dock's shadow is soft, as a question's sheets are. Everything else keeps the hard checker shadow.
- `CardButtonsUnitTests` covers the row, the dock, the sizes and `flashDone`.
