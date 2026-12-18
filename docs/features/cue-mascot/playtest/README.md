# Cue play-test, 2026-12-18 (Mac mini, real clicks and keys, `tools/playtest/pt`)

Build b5d9ba3, a fresh profile, `say -o` recordings fed through the real recognizer (`--cue-audio-file`), a local
fixture page with "Sign in", "Sort by", "Buy now" and 60 paragraphs. These shots were taken before the bubble fix
in the same commit: the bubble's last words are cut short ("Pressed “Sign…"); it is now as wide as its words.

- `01-settings-cue-on.png`: Settings ▸ On-Device AI, Cue voice control on (off by default).
- `02-sign-in-pressed.png`: "click the sign in button" pressed the real button (tab title "Signed in"), done stamp.
- `03-asking-buy-now.png`: "press buy now" asks first; Esc left it alone, Return bought.
- `04-no-agent-confused.png`: "ask my agent to summarize this page" with no agent set up.
- `05-light-poses.png`: light appearance, resting, listening, done.
- `06-private-window-no-cue.png`: a private window has no Cue (the main window's Cue shows behind it).
