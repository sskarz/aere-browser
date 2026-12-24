# Aere Browser documentation

Start with these:

| Document | What it covers |
|---|---|
| [`development.md`](development.md) | Rules for every change, repository layout, build and test commands, test conventions, architecture milestone by milestone |
| [`current-state.md`](current-state.md) | Where the project stands: what is built and verified, benchmarks, settled decisions, open items |
| [`architecture.md`](architecture.md) | Why system WebKit, the AppKit / SwiftUI seam, the engine seam, the E2E harness |
| [`roadmap.md`](roadmap.md) | Milestones M12 onwards and what is still open (passkeys, sync, sharing) |
| [`bugs-and-lessons.md`](bugs-and-lessons.md) | Numbered root causes of real bugs, WebKit / SDK quirks and test lessons (code comments cite them as `#123`) |

## Feature notes (`features/`)

Each note says what was built, how it works in concrete terms, how it is tested and what was found in review.

**Shell and design**
[logo and design system](features/logo-and-design-system.md) ·
[browser shell](features/browser-shell.md) ·
[sidebar layout](features/ui-fixes-sidebar-layout.md) ·
[page fit](features/ui-fixes-page-fit.md) ·
[settings tabs](features/settings-tabs.md) ·
[Learn Aere and the five quick moves](features/learn-aere.md) ([design](design/teaching/README.md)) ·
[Tips from Cue](features/tips.md) ·
[smooth transitions (Ink spring)](features/smooth-transitions.md) ·
[outline corners](features/outline-corners.md)

**Spaces, profiles and the sidebar**
[persistence, profiles, Spaces](features/persistence-profiles-spaces.md) ·
[separate profiles](features/separate-profiles.md) ·
[Space colour](features/space-colour.md) ·
[Space colour fixes](features/ui-fixes-space-colour.md) ·
[sidebar and layout (M13a)](features/m13a-sidebar-and-layout.md) ·
[Space swipe](features/interactive-space-swipe.md) ·
[back / forward swipe (Ink Nudge)](features/history-swipe.md) ·
[Zen-style swipe](features/zen-space-swipe.md) ·
[instant Space switch](features/instant-space-switch.md)

**Browsing features**
[Split View, Peek, Little Arc, page tools, media](features/split-peek-littlearc-chrome-media.md) ·
[Split View layouts, drag and drop (M15a)](features/m15a-split-dnd-colour-littlearc.md) ·
[Split tabs stapled in the sidebar](features/split-staples.md) ·
[ATC, blocking, Boosts, extensions, Easels](features/atc-blocking-boosts-extensions-easels.md) ·
[extensions, Easels, ATC (M15b)](features/m15b-extensions-easels-atc.md) ·
[Easel canvas](features/easel-canvas.md) ·
[Easels in the sidebar](features/ui-fixes-easels-sidebar.md) ·
[deferred features (M9)](features/deferred-features.md) ·
[daily-driver basics (M12)](features/daily-driver-basics.md) ·
[shortcuts, site search, PiP (M13b)](features/m13b-shortcuts-search-pip.md) ·
[Notes](features/m14-notes.md) ·
[Live Folders](features/m14-live-folders.md) ·
[Capture](features/m14-capture.md) ·
[Library](features/m14-library.md) ·
[onboarding and import](features/onboarding.md) ·
[importers on real data](features/importers-real-data.md) ·
[Sign-in Slip: other apps' sign-ins](features/sign-in-slip-2026-12-14.md)

**Ad blocking, media, extensions**
[2026-12-08 round](features/adblock-miniplayer-extensions.md) ·
[ad block fixes](features/fixround-2026-12-08-adblock.md) ·
[miniplayer fixes](features/fixround-2026-12-08-miniplayer.md) ·
[extension fixes](features/fixround-2026-12-08-extensions.md) ·
[floating sidebar hide](features/fixround-2026-12-08-sidebar.md) ·
[Zen-style PiP](features/pip-zen-2026-12-08.md) ·
[media controls: skip, scrub, tracks, system PiP](features/media-controls-2026-12-13.md) ·
[miniplayer gestures, removing extensions, address pill](features/miniplayer-extensions-pill-2026-12-09.md) ·
[download activity + tooltips](features/download-activity-2026-12-10.md) ·
[download pause, resume, try again](features/download-pause-retry-2026-12-13.md)

**On-device AI**
[design](features/m16-ai-draft.md) ·
[foundation](features/m16-ai-foundation.md) ·
[Tidy Tabs](features/m16-tidy-tabs.md) ·
[Summarise and Ask](features/m16-summarise-ask.md) ·
[previews, Ask rows, History search](features/m16-previews-ask-history.md) ·
[AI extras](features/m16-ai-extras.md) ·
[Cue voice control (experimental)](features/cue-voice.md)

**Motion**
[smooth sidebar collapse](features/smooth-sidebar-collapse.md) ·
[page edge on collapse](features/page-edge-collapse.md) ·
[state blending](features/state-blending-transitions.md) ·
[faster motion](features/faster-motion.md) ·
[smoothness demo video](features/smoothness-demo-video.md)

**Gap rounds (2026-12-10)**
[shell](features/shell-2026-12-10.md) ·
[privacy](features/privacy-2026-12-10.md) ·
[system](features/system-2026-12-10.md) ·
[sync between Macs](features/sync-design.md) ·
[security: pop-ups, Privacy Report, password checks, CSV import](features/security-2026-12-10.md) ·
[Report Bug (crash reports to GitHub issues)](features/bug-reports.md) ·
[reading: Listen to Page, Reading List, Highlights](features/reading-2026-12-10.md) ·
[apps: web apps, search suggestions, private window lock](features/apps-2026-12-10.md) ·
[M18 agent groundwork: hooks, identity, schema v29](features/m18-agents-groundwork.md) ·
[M18 plan](features/m18-agents-plan.md) ·
[M18 agent driver: snapshots, refs, actions, waits](features/m18-agent-driver.md) ·
[M18 sessions and safety: Agent profile, grants, hard blocks, audit](features/m18-agent-safety.md) ·
[M18 Settings ▸ Agents, onboarding, credentials](features/m18-agent-settings.md) ·
[M18 bridge: socket, `aere` helper, MCP, CLI, one-click setup, real agents](features/m18-agent-bridge.md) ·
[Agents do more with fewer calls: names instead of refs, drag, hover, whole pages in answers](features/agent-reach.md) ·
[`aere script`: several browser steps in one call, only what the script prints comes back](features/agent-script.md) ·
[a project's own tools (MCP servers only its chats load)](features/project-tools.md) ·
[a project's own skills](features/project-skills.md) ·
[a project's instructions](features/project-instructions.md) ·
[the marketplace for a project's tools and skills](features/project-marketplace.md) ·
[signing in to a project's tool (OAuth)](features/project-sign-in.md) ·
[projects of another Mac, and the guide that sets it up](features/your-machines.md) ·
[a Linux machine as the home of projects](features/linux-host.md) ·
[Aere Agents for iPhone](features/iphone-app.md) ·
[Aere Browser for iPhone](features/iphone-browser.md) ·
[the first runs of both iPhone apps](features/iphone-first-run.md) ·
[M18b agent monitor: live picture-in-picture of agent tabs, attention signals, real-site tests](features/m18-agent-monitor.md) ·
[pages: sign-in sheet, leave page, certificate details, connection lost](features/pages-2026-12-13.md)

**Performance**
[benchmarks vs Safari / Chrome / Zen](features/m17-performance.md) ·
[many-tab idle](features/many-tab-idle.md) ·
[perf and dead code](features/perf-and-dead-code-2026-12-06.md) ·
[core](features/overnight-perf-core.md) ·
[shell](features/overnight-perf-shell.md) ·
[features](features/overnight-perf-features.md)

**Building, testing, releasing**
[build flavors and parallel tests](features/build-flavors-and-parallel-testing.md) ·
[updates and releases](features/updates-and-releases.md) ·
[E2E suite and hardening](features/e2e-suite-and-hardening.md) ·
[test consolidation](features/test-consolidation.md) ·
[QA coverage](features/qa-coverage.md) ·
[README media](features/readme-media.md)

## Research (`research/`)

[agents in the browser](research/agents-in-the-browser-2026-12-10.md) ·
[agents plan assessment](research/agents-plan-assessment-2026-12-10.md) ·
[Aere on Windows: is a Chromium fork feasible?](research/windows-chromium-fork-2026-12-16.md)

## Media (`media/`)

The README's banner and stills. The banner comes from `tools/make-readme-banner.py`; the stills from the opt-in `ReadmeMediaE2ETests` and `tools/make-readme-media.sh` (see [README media](features/readme-media.md)). The README has no recordings of the app: they go out of date with every change.
