# What a playing video costs

Measured in the night of December 27, 2026 on the Mac mini (M5 Pro, macOS 27.3), alone on it: chip power (`macmon`: CPU, GPU, Neural Engine; the screen isn't in it), 60 s a row, two or three rounds, every second one in opposite order, a bare WebKit view of 1440 x 868 on a virtual display of 120 Hz. YouTube's watch page, one video in 4K at 60 frames (VP9, 3840 x 2160), no ads, no frame dropped.

## YouTube's glow

In its dark look YouTube lights the page around the player in the video's colours ("Ambient mode", in the player's settings menu).

| | Chip | Above no glow | GPU | WindowServer, CPU ms a second |
|---|---|---|---|---|
| Dark, with the glow | 1.50 W | 0.81 | 0.28 W | 175 |
| Dark, without it | 0.69 W | | 0.04 W | 95 |
| Light (has no glow) | 0.67 W | | 0.04 W | 95 |
| Glow without its blur | 1.13 W | 0.45 | 0.13 W | 186 |
| Glow without its fade | 0.90 W | 0.21 | 0.12 W | 119 |
| Blur on a box of 1/8 size, scaled up | 1.46 W | 0.77 | 0.27 W | 174 |
| Its fade in 25 steps instead of 75 | 1.23 W | 0.54 | 0.19 W | 130 |
| Blurred once, fade in 25 steps | 0.88 W | 0.19 | 0.08 W | 139 |
| Blurred once, fade in 10 steps | 0.77 W | 0.08 | 0.06 W | 114 |

**How YouTube builds it:** in `#cinematics` a box with `filter: blur(40px)` and `transform: scale(1.5, 2)` (2, 2 in theatre mode and full screen), in it two canvases of 110 x 75 pixels, stretched. They are drawn from the preview pictures of the seek bar, one every 5 s, not from the video: 40 % picture over #0f0f0f, with an edge of 15 pixels. The lower canvas gets the old picture, the upper one the new, which then fades in, opacity 0 to 1 in `steps(75)`: 15 changes a second, and for each the window server computes the big blur again. The page's own script does nearly nothing. Paused, the running fade ends and nothing follows; a jump starts a new one. Switching the glow off removes the box, switching it on builds it anew.

**What Aere does** (`VideoGlow`): draws the new picture once per fade into a small canvas, blurs it there, and paints the fade into one canvas of its own in 25 steps. No picture is brighter than 111 of 255, so a step changes a colour by four levels at the very most (YouTube's own: 1.3). The canvases can only be drawn, not read: the previews come from another site, which locks them. So the blur is the picture laid over itself, half and half, six times in each direction; see below for how close it comes. YouTube's canvases are hidden, its blur is off, and its fade gets `steps(1)`, which asks WebKit for no frames. Nothing is painted while the video covers the whole window or stands alone in the miniplayer. The script runs only on YouTube's own pages, in Aere's isolated world, and replaces no function of the page. If anything isn't built as described here, it does nothing or lets go, and YouTube's own glow shows.

Measured on YouTube's real page in the morning of December 27, three rounds:

| | Chip | Above no glow | GPU | WindowServer, CPU ms a second |
|---|---|---|---|---|
| YouTube's glow | 1.59 W (1.49 to 1.69) | 0.79 | 0.24 W | 415 |
| No glow | 0.79 W (0.78 to 0.80) | | 0.04 W | 241 |
| **Aere's glow** | 0.93 W (0.92 to 0.95) | **0.14** | 0.07 W | 290 |

(The Mac itself took a little more than in the night; compare within a table only.) The look, both as macOS showed the same still page: no difference to the eye, side by side. Measured, Aere's is a true 40 px blur and WebKit's own a little narrower: with the fade ended Aere's is up to 4 levels of 255 darker right at the player's edge and 1.5 brighter further out, single pixels up to 6; halfway through a fade less. The larger canvas doesn't make the page scroll further.

Tried and no better: a canvas four times as large (0.20 W above no glow), two blurred canvases faded by opacity (0.18). WebKit's canvas has 8 bits a colour, no 16: a blur made of many faint copies loses levels, halves don't.

`-aere.video.lightGlow "<false/>"` turns it off, to measure one against the other.

**What didn't matter:** "Smoother scrolling on 120 Hz displays". Keeping pages near 60 frames a second saves 0.07 W with the glow and nothing without it.

**Chrome** pays for the glow too, about 1.3 W; YouTube ended both tries after a minute, so that number is weak.

## A plain video file

The comparison of nine browsers (`power-2026-12-24/README.md`) found a local 1080p H.264 file to cost WebKit up to four times what it costs Chrome. The test's own server had a part in it. WebKit keeps about 26 s of video ahead, then asks for everything from there to the end and hangs up when it has enough. A server on the same Mac has sent the remaining 140 MB before it can: 2.9 GB a minute, for 60 MB of video. Chrome fetched 66 MB.

| | Chip | Fetched |
|---|---|---|
| Nothing on the page | 0.11 to 0.14 W | |
| WebKit, server without a limit | 0.43 to 0.50 W | 2.9 GB a minute |
| WebKit, server at 20 Mbit/s | 0.35 W | 75 MB a minute |
| WebKit, Media Source (as YouTube plays) | 0.35 W | |
| `AVPlayer` without WebKit | 0.35 W | |
| Chrome, server without a limit | 0.39 to 0.42 W | 66 MB a minute |

So at a real connection's speed a plain file costs WebKit what it costs Apple's own player. The limit explains only part of the nine browsers' gap: it saved WebKit 0.08 to 0.15 W, the gap was 0.26 and 0.36 W. Chrome wasn't measured with it. That row will be measured again. The bench server (`realworld.py`) sends at 20 Mbit/s since then; older numbers for "Local H.264 file" can't be set beside new ones.
