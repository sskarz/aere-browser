# iPhone Duo: the clock strip, measured

Mac mini, 2026-12-24, simulator "iPhone Duo", iOS 27.3 (24C64), Xcode 27.3. App code: main 169dc654 plus an experiment that is not committed.
`disabled` = the app as it is on main. `automatic` = both places (`withoutSideBar()`, `ClockWindow`) set to `.automatic`. Points, not pixels (3x).

**The poses.** Open and held like a closed phone, the inner screen is WIDER than tall. So "upright" and "on its side" are easy to mix up there; the files say `open-wide` and `open-tall`.

## The clock's strip

| Pose | Screen | Bar | Safe area insets | Clock's region (occlusion, active) | toolbarVerticalEdge | Clock |
| --- | --- | --- | --- | --- | --- | --- |
| closed-up | 466 x 678 | disabled | top 82, bottom 34 | x 266, y 0, 200 x 82 | nil | side by side |
| closed-up | 466 x 678 | automatic | right 84, bottom 34, top 0 | x 382, y 0, 84 x 174 | trailing | one below the other |
| closed-side | 678 x 466 | disabled | top 82, bottom 34 | x 0, y 0, 84 x 82 | nil | not shown |
| closed-side | 678 x 466 | automatic | left 84, bottom 34, top 0 | x 0, y 0, 84 x 82 | leading | not shown |
| open-wide | 951 x 669 | disabled | top 82, bottom 34 | x 807, y 0, 144 x 82 | nil | side by side |
| open-wide | 951 x 669 | automatic | right 84, bottom 34, top 0 | x 867, y 0, 84 x 124 | trailing | one below the other |
| open-tall | 669 x 951 | disabled | top 82, bottom 34 | x 525, y 0, 144 x 82 | nil | side by side |
| open-tall | 669 x 951 | automatic | top 82, bottom 34 | x 525, y 0, 144 x 82 | nil | side by side |

Aere Agents has the same numbers in every pose and mode (measured on its list and, except closed-side, in a chat).

Other regions, the same in both modes:

- Closed: a second active occlusion, the camera: 37 x 37 at (399.7, 29.3) upright, at (29.3, 29.3) on its side.
- Open: the inner camera, NOT active: 58 x 37 at (677.3, 21) wide, 37 x 58 at (21, 215.7) tall.
- Division (the bend), NOT active while the phone is flat: 40 x 669 at (455.5, 0) wide, 669 x 40 at (0, 455.5) tall. None while closed.
  Half open was not measured.
- `UITraitCollection.verticalBarEdge` gives the edge also when the bar is disabled. Only SwiftUI's `toolbarVerticalEdge` says whether the strip is used.

## Answers

- **Is the 84 pt strip a safe area inset without any toolbar? Yes.** Aere Browser has no toolbar and gets 84 pt at the right (closed-up, open-wide) or left (closed-side).
- **Does iOS draw a background in it? No.** With one flat color over the whole screen (`browserflat-*`), the strip is that color and only the clock, or the black camera, lies on it. What is seen in the strip on a web page is the app's own page color.
- iOS chose light clock letters on that flat color by itself.
- **Open and tall, the clock stays side by side, in `.automatic` too.** Settings does the same there. That is iOS's own way.
- Safari keeps the clock side by side in both open poses, inside its top bar. Closed, it has the strip. Settings has it closed and open-wide. So Apple's own apps differ when open and wide.
- Settings does not turn when closed: its closed-side picture is the upright one.

## What goes wrong with only `.automatic`

- **Agents, chat: the row at the top with the title and Stop is gone**, closed-up and open-wide (`agents-automatic-chat-*`, compare `agents-disabled-chat-*`). Open-tall still has it.
- Agents: the first line starts right at the top edge (closed-up, closed-side), since the top inset is 0.
- Browser, search, closed-up: the panel runs under the clock, its corner is behind the letters. Rows stay beside the strip.
- Browser, closed-up: 84 pt less width for the page, 82 pt more height.

## Not measured

Half open, the strip on the other side, dark mode, a real iPhone Duo. Agents in a chat on its side while closed.
