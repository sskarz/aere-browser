# Aere Browser documentation

Start with [`start-here.md`](start-here.md): the rules, and which page to read for the part you touch. Then, as needed:

| Document | What it covers |
|---|---|
| [`development.md`](development.md) | Rules for every change, repository layout, build and test commands, test conventions, architecture milestone by milestone |
| [`current-state.md`](current-state.md) | Settled decisions, open items, what was never tried for real |
| [`architecture.md`](architecture.md) | Why system WebKit, the AppKit / SwiftUI seam, the engine seam, the E2E harness |
| [`roadmap.md`](roadmap.md) | What isn't built yet, and the request for passkeys |
| [`bugs-and-lessons.md`](bugs-and-lessons.md) | Numbered root causes of real bugs, WebKit / SDK quirks and test lessons (code comments cite them as `#123`) |

## Feature notes (`features/`)

Each note says what was built, how it works in concrete terms, how it is tested and what was found in review.

**Shell and design**
[logo and design system](features/logo-and-design-system.md) ·
[cards and their buttons](design/cards-and-buttons.md) ·
[browser shell](features/browser-shell.md) ·
[what every browser has](features/browser-basics.md) ·
[sidebar: collapse, floating, width, side](features/ui-fixes-sidebar-layout.md) ·
[page fit](features/ui-fixes-page-fit.md) ·
[settings tabs](features/settings-tabs.md) ·
[less text](features/less-text.md) ·
[Learn Aere and the five quick moves](features/learn-aere.md) ([design](design/teaching/README.md)) ·
[Tips from Cue](features/tips.md) ·
[smooth transitions (Ink spring)](features/smooth-transitions.md) ·
[long chats](features/long-chats.md) ·
[Cue, the agents' mascot](features/cue-mascot.md) ·
[outline corners](features/outline-corners.md)

**Spaces, profiles and the sidebar**
[persistence, profiles, Spaces](features/persistence-profiles-spaces.md) ·
[separate profiles](features/separate-profiles.md) ·
[Space colour](features/space-colour.md) ·
[Space colour fixes](features/ui-fixes-space-colour.md) ·
[pinned tabs' home, muting a tab](features/pinned-tabs-and-mute.md) ·
[switching Spaces: swipe, wheel, click](features/zen-space-swipe.md) ·
[back / forward swipe (Ink Nudge)](features/history-swipe.md) ·
[Space keys, archive time, pinned-tab Peek](features/space-keys-archive-pinned-peek.md) ·
[Delete Folder deletes what is inside](features/folder-delete.md)

**Browsing features**
[Split View, Peek, Little Arc, page tools, media](features/split-peek-littlearc-chrome-media.md) ·
[Zoom: ⌘+, ⌘− and ⌘0](features/zoom.md) ·
[Split View layouts, drag and drop (M15a)](features/m15a-split-dnd-colour-littlearc.md) ·
[Split tabs stapled in the sidebar](features/split-staples.md) ·
[ATC, blocking, Boosts, extensions, Easels](features/atc-blocking-boosts-extensions-easels.md) ·
[extensions, Easels, ATC (M15b)](features/m15b-extensions-easels-atc.md) ·
[Easel canvas](features/easel-canvas.md) ·
[Easels in the sidebar](features/ui-fixes-easels-sidebar.md) ·
[deferred features (M9)](features/deferred-features.md) ·
[history and clearing data](features/history.md) ·
[printing, PDF, saving pages](features/printing.md) ·
[passwords](features/passwords.md) ·
[addresses](features/addresses.md) ·
[translation](features/translation.md) ·
[website notifications](features/notifications.md) ·
[shortcuts, site search, PiP (M13b)](features/m13b-shortcuts-search-pip.md) ·
[Notes](features/m14-notes.md) ·
[Live Folders](features/m14-live-folders.md) ·
[Capture](features/m14-capture.md) ·
[Library drawer](features/library-drawer-2026-12-14.md) · [how it pushes in](features/library-push.md) ·
[onboarding and import](features/onboarding.md) ·
[First Ink: the first-launch welcome](features/first-ink.md) ·
[disk image window and install card](features/install-card.md) ·
[importers on real data](features/importers-real-data.md) ·
[Sign-in Slip: other apps' sign-ins](features/sign-in-slip-2026-12-14.md)

**Ad blocking, media, extensions**
[ad block fixes](features/fixround-2026-12-08-adblock.md) ·
[miniplayer and media controls](features/miniplayer.md) ·
[extension fixes](features/fixround-2026-12-08-extensions.md) ·
[floating sidebar hide](features/fixround-2026-12-08-sidebar.md) ·
[download activity + tooltips](features/download-activity-2026-12-10.md) ·
[download pause, resume, try again](features/download-pause-retry-2026-12-13.md) ·
[download notice](features/download-notice-2026-12-11.md) ·
[recent downloads](features/downloads-menu.md)

**On-device AI**
[rules and decisions](features/m16-ai-draft.md) ·
[foundation](features/m16-ai-foundation.md) ·
[Tidy Tabs](features/m16-tidy-tabs.md) ·
[Summarise and Ask](features/m16-summarise-ask.md) ·
[previews, Ask rows, History search](features/m16-previews-ask-history.md) ·
[AI extras](features/m16-ai-extras.md) ·
[Cue voice control (experimental)](features/cue-voice.md)

**Motion**
[state blending](features/state-blending-transitions.md) ·
[faster motion](features/faster-motion.md) ·
[smoothness demo video](features/smoothness-demo-video.md) ·
[Ink spring: how Split View moves](features/split-spring.md) ·
[Ink Pop: toasts and notices](features/toast-motion.md)

**Gap rounds (2026-12-10)**
[shell](features/shell-2026-12-10.md) ·
[privacy](features/privacy-2026-12-10.md) ·
[light and dark pages](features/page-look.md) ·
[system](features/system-2026-12-10.md) ·
[sync between Macs](features/sync-design.md) ·
[security: pop-ups, Privacy Report, password checks, CSV import](features/security-2026-12-10.md) ·
[security audit](features/security-audit-2026-12-12.md) ·
[Report Bug (crash reports to GitHub issues)](features/bug-reports.md) ·
[reading: Listen to Page, Reading List, Highlights](features/reading-2026-12-10.md) ·
[apps: web apps, search suggestions, private window lock](features/apps-2026-12-10.md) ·
[M18 agent groundwork: hooks, identity, schema v29](features/m18-agents-groundwork.md) ·
[M18 agent driver: snapshots, refs, actions, waits](features/m18-agent-driver.md) ·
[M18 sessions and safety: Agent profile, grants, hard blocks, audit](features/m18-agent-safety.md) ·
[M18 Settings ▸ Agents, onboarding, credentials](features/m18-agent-settings.md) ·
[M18 bridge: socket, `aere` helper, MCP, CLI, one-click setup, real agents](features/m18-agent-bridge.md) ·
[Agents do more with fewer calls: names instead of refs, drag, hover, whole pages in answers](features/agent-reach.md) ·
[`aere script`: several browser steps in one call, only what the script prints comes back](features/agent-script.md) ·
[plugins and skills of each agent, for all of its chats](features/agent-plugins.md) ·
[a project's own tools (MCP servers only its chats load)](features/project-tools.md) ·
[a project's own skills](features/project-skills.md) ·
[a project's instructions](features/project-instructions.md) ·
[agents set up their own project](features/project-changes.md) ·
[the marketplace for a project's tools and skills](features/project-marketplace.md) ·
[signing in to a project's tool (OAuth)](features/project-sign-in.md) ·
[projects of another Mac, and the guide that sets it up](features/your-machines.md) ·
[terminals of this Mac and another one](features/terminal.md) ·
[the screen of another Mac](features/screen.md) ·
[a Linux machine as the home of projects](features/linux-host.md) ·
[Aere Agents for iPhone](features/iphone-app.md) ·
[signing an agent in again from it](features/agent-sign-in-from-iphone.md) ·
[your own API keys](features/own-api-keys.md) ·
[Aere Browser for iPhone](features/iphone-browser.md) ·
[the first runs of both iPhone apps](features/iphone-first-run.md) ·
[how both iPhone apps look and move](features/iphone-look.md) ·
[M18b agent monitor: live picture-in-picture of agent tabs, attention signals, real-site tests](features/m18-agent-monitor.md) ·
[pages: sign-in sheet, leave page, certificate details, connection lost](features/pages-2026-12-13.md)

**Agent chats and projects**
[agents redesign: Settings, chat box, projects, coordinator](features/agents-redesign.md) ·
[the chat pane and how agents are launched](features/m18-agent-pane.md) ·
[several chats, in real folders](features/agent-chats-and-folders.md) ·
[pictures, videos and sounds in chats](features/chat-media.md) ·
[the project page](features/agent-experience-page.md) ·
[coordinator inbox and decision cards](features/coordinator-inbox.md) ·
[projects and chats writing to each other](features/project-to-project.md) ·
[the person's own message in threads](features/forwarded-messages.md) ·
[queue, steer, interrupt](features/agent-queue-steer.md) ·
[one line for what an agent does](features/agent-step-line.md) ·
[artifacts](features/artifacts.md) ·
[designs: a canvas of frames, changed by hand and by agents](features/designs.md) ·
[project memory](features/project-memory.md) ·
[earlier chats and memory for every agent](features/earlier-chat-and-memory.md) ·
[project models](features/project-models.md) ·
[deleting a project or a thread](features/project-delete.md) ·
[threads don't overwrite each other](features/thread-safety.md) ·
[context budget and the prompt cache](features/context-budget.md) ·
[Inkwell: the usage meter](features/inkwell.md) ·
[what pays for a model](features/what-pays.md) ·
[agent sign-in without Terminal](features/agent-sign-in-sheet-2026-12-16.md) ·
[how long agent tools take](features/agent-tool-timing/README.md) ·
[old model: Spaces as projects](features/project-spaces.md) ·
[old model: the Lead](features/project-lead.md)

**Performance**
[performance: rules, how it works, how to measure](features/m17-performance.md) ·
[many-tab idle](features/many-tab-idle.md) ·
[benchmark against five browsers: plan](features/benchmark-2026-12-18-plan.md) ·
[its results](features/benchmark-2026-12-18-results/README.md) ·
[speed and power, 2026-12-22](features/speed-and-power-2026-12-22/README.md) ·
[speed and power, 2026-12-23](features/speed-and-power-2026-12-23/README.md) ·
[what a playing video costs](features/video-power.md) ·
[everyday workflows, measured every night](features/everyday-workflows.md)

**Building, testing, releasing**
[build flavors and parallel tests](features/build-flavors-and-parallel-testing.md) ·
[updates and releases](features/updates-and-releases.md) ·
[updating a Mac from the iPhone](features/update-from-iphone.md) ·
[unit tier](features/unit-tier.md) ·
[waiting without fixed sleeps](features/test-sleeps.md) ·
[test consolidation](features/test-consolidation.md) ·
[QA coverage](features/qa-coverage.md) ·
[README media](features/readme-media.md)

## Research (`research/`)

[agents in the browser](research/agents-in-the-browser-2026-12-10.md) ·
[mods, not built](research/mods-2026-12-10.md) ·
[Aere on Windows: is a Chromium fork feasible?](research/windows-chromium-fork-2026-12-16.md)

## Media (`media/`)

The README's banner and stills. The banner comes from `tools/make-readme-banner.py`; the stills from the opt-in `ReadmeMediaE2ETests` and `tools/make-readme-media.sh` (see [README media](features/readme-media.md)). The README has no recordings of the app: they go out of date with every change.
