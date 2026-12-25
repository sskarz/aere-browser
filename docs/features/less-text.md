# Less text

Sanskar, 2026-12-24: no explaining text in the UI unless it is critical for the person to read. Show it by motion, or leave it out when it's obvious.

## The rule

- A control's own label says what it does. No second line that repeats it or says how it works inside.
- An empty list says "No … yet." and nothing about what will come there. One more short sentence only when the way to start isn't on the screen.
- A picture, a drawing or a motion that shows the point needs no caption.
- **Stays, in few words:** what can't be undone, permissions, what leaves the Mac and who gets it, where secrets are kept, money, and an error with what to do about it.
- VoiceOver keeps the words a picture replaces (`setAccessibilityHelp`), and the settings search keeps finding a row by them: `SettingsRowSpec.otherWords` / `SettingsRowView.otherWords`.

## What it changed (2026-12-24)

Settings (every page, and the picture panel on top, which shows the picture and its name), AI Agents, onboarding, Learn Aere, tips and the practice walk, the Library, the cards, projects' Context page, the Agent pane and Your Machines. What agents read (tool descriptions, prompts, skills) is not UI and stayed.

## Would need a picture or a motion

Places where words still carry something that a small drawing could, or where the words went and a drawing would help. None is built yet.

| Place | What it would show |
|---|---|
| Settings ▸ AI, each feature | The feature at work: a page folding into three lines, tabs getting shorter names, threads summed up |
| Settings ▸ AI Agents ▸ Let agents use my signed-in sessions | An agent's own empty tab next to one with your sign-ins |
| Settings ▸ AI Agents ▸ Agents working at once | Chats waiting for a free slot |
| Tools & skills, and a project's Context page | A tool or a skill dropping into one project's chats and not the others |
| Project ▸ Memory | A note that one chat writes and the next one reads |
| Your Machines ▸ Connect | The same number on two Macs, and a project that shows up in the other sidebar |
| Content blocking ▸ Hide ad boxes on every site | A page closing the gap where an ad was |
| Library ▸ Tabs put away | A Today tab sliding into the Library |
| New Profile | Two sidebars with separate sign-ins |
