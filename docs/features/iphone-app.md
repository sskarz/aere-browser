# Aere Agents, the iPhone app (2026-12-23)

The person reads, writes to and answers the agents that work in Aere on their Macs, from their iPhone. The work stays on the Mac. There is no Aere account and no Aere server: the phone opens the Mac over the same
line as another Mac does ([Your Machines](your-machines.md)), with Tailscale's own app for use away from home
and on a Wi-Fi that keeps devices apart.

**State:** on TestFlight for Sanskar, and sent to Apple's beta review for a public link (2026-12-26). Alerts reached a real iPhone from a Dev Mac (2026-12-29), not yet from a released Aere. Not there yet: an iPad layout.

## Two apps

Aere has two apps for iPhone, and **neither knows of the other** (Sanskar, 2026-12-23: "let the browser be the browser, let the agents be the agents"):
Aere Agents, which is this page, and [Aere Browser](iphone-browser.md). No link, no button and no shared data leads from one to the other, and none of them
names the other or needs it. (The keyboard app has the name Aere already.)

| | Aere Agents | Aere Browser |
|---|---|---|
| Project | `phone/Aere Agents.xcodeproj` | `phone/Aere Browser.xcodeproj` |
| Bundle id | `com.sanskarthapa.Aere-Agents` | `com.sanskarthapa.Aere-Browser-iPhone` |
| Package | `phone/Kit` | `phone/BrowserKit` |
| May ask for | camera (the setup code), Face ID, local network, notifications | camera, microphone, location and photos for a site, local network for a page there |

Both compile `phone/Shared`: the paper, ink and motion ([how they look](iphone-look.md)), the first runs' drawings, and how a page is laid out on an iPhone Duo. It may use neither package.
Both use the iCloud container of the Mac app, each a zone of its own.

## What the person sees

| Screen | What |
|---|---|
| The first page (`ChatsHome`) | How things stand, or what is wrong with a Mac, and the box for a new chat: which agent, on which Mac (`Composer`) |
| The sidebar (`Sidebar`) | All projects and chats, and a search over them and the threads |
| Projects, Needs you (`ProjectsScreen`, `NeedsScreen`) | The other two tabs. What needs them is answered right there where it is short |
| A project (`ProjectScreen`, `ThreadsScreen`) | Its coordinator's chat, and its threads in the Mac's groups. + starts a new one (`NewThreadScreen`), beside the project's chat where there is room |
| A chat (`ChatView`) | The newest 40 entries, "Show earlier", steps that open, a message box that takes photos and files. Stop asks first |
| A question (`AskStage`, `AskScreen`) | Over the page it was opened from: the exact command or change, where and why. Allow Once needs Face ID or the passcode, unless that is turned off in Settings. "Always allow" comes with a warning (`FreeMode`) |
| A terminal (`TerminalPage`) | The person's own shell on that Mac, in the folder of a project or chat ([more](terminal.md)). Face ID first |
| A Mac's screen (`ScreenPage`) | To look at and to use ([more](screen.md)). Face ID first |
| Settings (`SettingsScreen`, `MacScreen`, `AgentSettingsScreen`) | Face ID, for allowing and for screens and terminals, and notifications on this iPhone, and each Mac: its screen and terminal, projects that answer each other, and for each agent what its new chats begin with, its account and the person's keys |
| An alert (`Alerts`, `AlertService`) | On the locked phone: which agent, and roughly what it wants, or its question. Don't Allow is there too; a tap opens the question |
| The first run, and another Mac (`AgentsFirstRunView`, `SetUpScreen`) | The Mac shows up by itself; the same six digits on both; Allow on the Mac. Or its code ([more](iphone-first-run.md)) |

"Look Around First" shows a pretend Mac (`PhoneDemo`), for people without one at hand and for Apple's review.

## iPhone Duo

An iPhone Duo shows one page at a time while it is closed, and also while it is open and upright: a sidebar beside the page was too
cramped there (Sanskar, 2026-12-26), so it comes out from behind the page. Open and on its side, the sidebar stands beside the project or chat, or a project's threads do (`Shell`), and in Aere Browser the tabs beside the web page when the person asks for them. The rules, for every new page of both apps:

- **Layout follows the room there is** (`horizontalSizeClass`, and for a sidebar beside the page `Panes.leastWidth`, 700 pt: upright an open iPhone Duo has 669), never
  the device or its orientation. A large iPhone on its side gets the same two panes.
- **A chat goes along with its end until somebody moves it up** (`Seen.keepsEnd` in `ChatView`): new words, a question, a broken line or a message that failed never move a page further up. Sending, or the arrow, leads to the end again.
- **Opening, closing, folding and turning keep the page, what is written in it and how far it is scrolled** (a list starts at its top again, and a thread beside its project's chat at its newest line). `Shell` keeps the page the same view with and without the others, and the pages' path is one
  list for all. A view that exists only in one of the two forgets what was written in it.
- **Aere Agents' screens never read an object of ours by `@Environment(SomeModel.self)`.** They take the app's model from `AppModel.shared`, and get others handed
  over. SwiftUI ends the app when a page is laid out where such an object is missing ("No Observable object of type AppModel"). That was the crash of 2026-12-26: the report has no
  error text, but a small test app that lacks its model leaves the same registers and the same libraries in the same order. How the model went missing isn't known:
  opening and closing a simulated Duo about 1,900 times, on every page and in the background, didn't bring it back.
- **Aere Agents: the clock, Wi-Fi and battery stand in iOS's strip at the side**, one below the other, closed and open on its side (Sanskar on a real one, 2026-12-25).
  iOS keeps every screen clear of the strip (`clockStrip` in `Panes.swift` says on which side it is), so the app paints what is behind it and puts the page's buttons below the clock and the tabs at its end, closed and open alike (Sanskar's pick over Apple's own bars, 2026-12-26) (`ShellMarks`).
  Where exactly, iOS says: `UIView.layoutGuide(for: .bar(onEdge:extent:))`, Apple's way for a bar of an app's own (`StripBar`). It ends above the home
  bar, stands below the clock and in line with it, and moves down when a call or another Live Activity makes the clock's part longer (174 to 259 pt,
  closed and upright, iOS 27.3). iOS moves it in one step: the animation is the app's. Never work that place out from the safe area or the reserved regions.
  Open and upright there is no strip: the clock has a corner at the top (`clockCorner`).
- **Beside another app (Split View, only open and on its side, always half and half) the strip is at the outer edge**: on the left for the left app, which has no
  clock. There iOS says `toolbarVerticalEdge == .leading` but the scene's safe area is 0: only a `NavigationStack` keeps 84 pt clear, and only while it is at the edge
  of the screen (measured on iOS 27.3). `stripRoom` is what is missing. Whatever lies over the pages adds it (`AskStage`, `HoldCard`, `Lessons`), and every page adds
  it inside its stack (`KeepsStripFree`), or it would be laid out anew when the sidebar pushes it aside. `toolbarVerticalBehavior(.disabled)` is no way out: it takes
  `toolbarVerticalEdge` away from the whole app.
  In Aere Browser nothing is in that strip, so the pages of Settings use its room and start where their heading does (`StartsAtHeading`).
  Above before, below after: [as the left app](images/iphone-agents-layout/split-left.jpg), [as the right one](images/iphone-agents-layout/split-right.jpg).
- **Aere Browser: no strip, and no clock over a page.** All of the screen is the page's (`iphone-browser.md`; Sanskar, 2026-12-25). Turning the strip off alone
  (`toolbarVerticalBehavior(.disabled)`) isn't enough: iOS then lays the clock over the page, so it is hidden too.
- **Half open like a book, each pane gets one half and nothing stands in the bend** (`reservedRegions(kind: .division)`). Sheets, alerts and
  menus move by themselves. A single page or a list may run across it, so nothing to press stands alone in the middle of one.
- **On its side a closed phone is low**: `BottomBar` puts its buttons beside each other then.
- A page without a bar at the top loses iOS's swipe back. `SwipeBack` (Panes.swift) on every page of the stack turns it on again.
- The app turns with the phone: locked to portrait, iOS only scales it up on the inner display.

What is new in iOS 27.1 is behind `#available`, and needs Xcode 27.1 to build. Apple's own pages:
[design](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo),
[code](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo),
[bars](https://developer.apple.com/documentation/technologyoverviews/adjusting-bar-behavior-on-iphone-duo).

## A real keyboard

By Bluetooth or a cable (`Shared/RealKeyboard.swift`, `Shortcuts`). None of it is meant for the keyboard on the screen: its Return makes a line.

| Keys | |
|---|---|
| Return | sends. With nothing being written: into the page's message box |
| ⇧Return, ⌥Return | a new line |
| ↑ ↓, Tab, Return, Esc in the "/" list | as on the Mac: Return takes the one the arrows are on and sends without one, Tab takes that one or the first |
| ⌘N, ⇧⌘N | a new chat; a new thread, in a project |
| ⌘F, ⌘K | search the page; search everything |
| ⌘1, ⌘2, ⌘3, ⌘[ | Chats, Projects, Needs you; back |
| ⌘. | Stop, which asks first |
| ⌘, | Settings |
| ⌘+, ⌘−, ⌘0 | larger words, smaller, as iOS has them (`zoom.md`) |
| Esc | closes what lies over the page, then ends the writing |
| In a question: 1 to 9, Return | picks an answer, sends it |
| In what wants to be allowed: ⌘Return | Allow. Return alone does nothing there |

## What a phone may do

The Mac holds it to this, whatever the app shows (`RemotePhoneLimits`, `RemoteHostActions`):

- It reads and writes in every chat, also outside projects, starts new ones there in any folder or none, and new threads of a project where that project's threads work (`RemoteRequest.newChat`), picks their model, thinking and mode, stops a turn, answers questions, starts what a plan proposes, and allows something **once**.
- It sends files with a message, which only that message's chat gets ([limits](chat-media.md#from-the-iphone)). It can't say where on the Mac they go.
- It renames, resolves, reopens and deletes a project's threads, and renames, closes and deletes chats outside projects (`RemoteHostEdits`). A project's own chat goes with its project, or starts over.
- It renames, mutes, archives, brings back and deletes projects, and sets them up (`RemoteHostProjectSettings`): icon, instructions, models, folders, which of its tools, skills and plugins are on or gone, and it takes back what its threads may do without asking. It can add only a folder that the Mac's own list shows it, and make a new one only beside those (`RemoteFolderLook.mayMake`).
- It switches, updates and removes what each agent has for all of its chats, and leaves one out of a project (`RemoteHostPlugins`). It adds nothing. An update that would run something new is done only once the person was told what ([more](agent-plugins.md#on-the-iphone)).
- It reads, writes, deletes and puts back the notes chats outside projects share, and turns them on and off ([more](earlier-chat-and-memory.md#aere-agents-on-iphone)), and those of each open project.
- It says when a newer Aere that the Mac found itself goes in, and updates that Mac's Codex and OpenCode with their own updaters. It may start an update, not choose one ([more](update-from-iphone.md)).
- It says yes or no to a tool, skill, instructions or models an agent asks for, from a page that shows all of it, types the keys of such a tool, undoes such a change, and says whether agents may make them ([more](project-changes.md)).
- It allows something for good ("Always allow"), and picks a mode in which an agent doesn't ask (`RemoteOption.Choice.onlyThere`); such a mode only when it says that the person was warned (`isSure`). Sanskar's choice, 2026-12-29: "with a warning and Face ID".
- It changes what that Mac's Settings say of its agents (`RemoteAgentSettings`, `RemoteHostSettings`): the model, thinking and mode new chats begin with, whether projects may answer each other. And it gives an agent a key of the person's, another one or none ([more](own-api-keys.md)). It never gets one back.
- Any other option of an agent's, a new tool, skill or plugin that no agent asked for, a folder anywhere else and letting devices in: only at the Mac.
- Sign-ins too, with one exception: it may **start, not choose**. An agent that was signed in on that Mac before can be signed in again, on the agent's own page and with the same account ([how, and what holds it to that](agent-sign-in-from-iphone.md)).
- A device says in the handshake what it is (`RemoteDeviceKind`), under its signature. Once let in as a phone it stays one.
- It uses a terminal of that Mac, or sees its screen, only after somebody at the Mac allowed exactly that for this phone, and until they take it back ([terminals](terminal.md#who-may), [the screen](screen.md#who-may)).
- It gets no sites of the Mac (`RemoteProjects.opensPorts` is nil for it).
- It is no browser for the Mac's agents (`RemoteHostBrowsers.macs`), also when it offers one.

And in the app:

- **Nothing cut is allowed.** The Mac shortens long inputs and changes, and says so where it does (`RemoteTool.isCut`; `input` has
  what `detail` left out). When something isn't there, or a command is only in the title, which has no line breaks, the page
  says so and has no Allow (`PhoneAsk.isCut`). Codex `item/permissions/requestApproval` requests show all requested `fileSystem` / `network` grant paths in full (never hidden behind `reason`), and every usable reject option (`decline`/`cancel`, `reject_once`/`reject_always`) stays visible.
- **What is on screen is what is answered.** When the agent asks something else meanwhile, the card says so and doesn't change under
  the finger. A press counts half a second after the page came, and is looked at again after Face ID.
- **Allow and Don't Allow are there at once** (Sanskar, 2026-12-28; until then a long command had to be paged to its end first). All of the command is above
  them and scrolls. With very large letters the buttons come after the text.
- **The phone's owner allows.** Face ID, Touch ID or the passcode is asked for before anything is allowed. "Ask for Face ID to allow" at the top of Settings
  turns that off (`OwnerSwitch`, `Owner.isAsked`), and asks for it once more to do so: without a passcode it stays on. It is on until then. Signing in to an agent always asks.
- **What one line or page can't show isn't left out silently.** A plan is drawn like an answer, but with everything in it: a
  link's address, a table's extra cells, a comment (`PhoneBlock.read(showsAll:)`). A plan that didn't come whole can't be approved there. A change of line ends is said in words. Codex sends a finished `diff -u` instead of two texts, and its client marks
  it (`isPatch`). That is never guessed from the text: a new file can look like a patch and hide lines that way.
- **"Needs you" leads to what waits.** A question the phone can answer opens its page. Something only the Mac can settle (MCP servers of a
  folder, a site for the browser) opens the chat, which says so (`PhoneText.waitsAtTheMac`).
- **An agent that failed.** A turn that ended with an error (`AgentPaneChat.turnProblem`) is under "Needs you" with its reason until somebody looks at it or writes again. After a crash the
  chat takes a message as always, and that message starts the agent again (`AgentPaneController.startAgain(forRemote:)`): the same chat, its messages and settings. The Mac shows it where it showed the old one.
- **The tick** comes only once that Mac said that it has the answer. Presses carry an id and are done once.
- Letters that hide or reorder text in a command are shown as their codes (`PhoneText.visible`).

## How it works

    iPhone: Aere Agents ─ its own SSH ─▶ Mac: sshd ─ aere attach ─▶ Aere

- **SSH** is `swift-nio-ssh` (`PhoneSSHPipe`): iOS has no `ssh`. All addresses are tried at once. The first whose host key is the
  Mac's gets the phone's key; any other machine at such an address never does.
- **Keys** are in the iPhone's keychain, on this device only, never in a backup of another (`KeychainPhoneKeys`).
- **One Mac is a `PhoneLink`**, all of them `PhoneMacs`. iOS stops an app that isn't on screen, so the line is there only while it is:
  open it and it connects and asks for what it missed; leave it and presses under way get up to 20 seconds.
- **Only the end of a chat travels** (`RemoteRequest.watch(most:)`, `RemoteTranscript.ending`), "Show earlier" asks for more. A project's
  picture travels once per connection.
- **Chats outside projects** come with the project list, the one used last first, 200 at most (`RemoteProjects.chats`). After the first time only what
  changed travels (`changedChats`). `PhoneLink.plainChats` is nil for a Mac whose Aere says none to a phone (beta 50 and before). A chat that isn't
  open on the Mac has its messages with its agent: looking at it opens it there, as a press on its row would, with nothing coming forward
  (`RemoteHostProjects.open`): only in a window that is there, two at a time, and one that can't be opened says why and leaves no chat behind.
  A look isn't a use: it never starts a new session and doesn't change which agent a new chat starts with (`AgentPaneChat.isOnlyRead`).
  Nor does it start OpenCode where Aere has a key saved for it: reading that asks for Touch ID on the Mac. The chat says so, and a message opens it, also one that goes on from it with another agent.
  While that question is up, the chat's line reads "Starting · confirm it on your Mac…" on both (`AgentSecretQuestion`).
  A new chat gets its id from the phone and is in the list at once (`startChat`). If its first message doesn't arrive, it stays there as "Not sent"
  (also while the message is changed, `PhoneMac.unstarted`), and the next message to it starts it. The chat in the Mac's list means that the first
  message did arrive: it isn't sent again.
  One whose agent fails before that message goes is in the list too, under "Needs you", with the message as waiting (`AgentPaneChat.unsentFromAfar`). The next
  one starts the agent again and takes it along, in the mode and on the model picked for the first.
  The same goes for any message from there that waits when a chat's agent fails; what was typed at the Mac stays in the Mac's box.
- **Changing a thread or chat** (`RemoteRequest.edit`, `RemoteChatEdit`) does what its menu on the Mac does, through the same code. It shows on the phone at once and goes
  back if the Mac refuses (`PhoneLink.edit`). Deleting is asked on the phone, not on the Mac: nobody may be there, so a thread's own copy with work nobody committed is always
  kept, and there is no Undo. A Mac says that it takes such changes (`RemoteProjects.takesEdits`); for one that doesn't, an older Aere or a Linux machine, the phone offers none.
- **What can be picked** is each agent's own list, never one of Aere's (`RemoteHostOptions`): for a new chat the one the agent sent last, with the
  person's defaults applied (`AgentPaneOptionsMemory.predicted`), for a chat that is there what its chips show on the Mac. All options the host sends are exposed,
  including boolean toggles (`RemoteOption.isBoolean`, rendered as switches) and extra harness categories such as Codex `Speed`. It travels apart from the
  chat (`RemoteEvent.options`) and only when it changed, since some agents list hundreds of models. A pick shows at once and goes back if the Mac
  refuses (`PhoneLink.pick`). The Mac answers when the agent has taken it, and a message to that chat waits for it (`RemoteHost.picks`). As on the
  Mac, model and thinking become the agent's next default, a coordinator's model becomes its project's, and the mode is each chat's own. The Mac
  and the folder a chat began in stay. More folders come and go in any chat, behind + in the box *(2026-12-29,
  `RemoteRequest.chatFolder`, `RemoteChatState.folders`, [what they do](agent-chats-and-folders.md))*: only those the Mac's own list shows a phone. [Another agent can go on](earlier-chat-and-memory.md#aere-agents-on-iphone), in a project's threads and with its coordinator too.
  The mode's chip opens a list of its own, "What Codex may do", with the symbols and words the Mac has; those only the Mac may pick stand there too, dimmed.
  In the message box the thinking level stands beside the model by its own name, never as bars: those were read as the phone's signal. The agent's own
  default isn't named. Where it's narrow the arrows go first, then the level, and the model's name last.
  An agent nobody chatted with on that Mac yet has sent no list. When a phone connects, Aere starts each of those once, out of sight, two at a
  time, and closes it with nothing said (`RemoteHostOptions.askAgents`). Meanwhile the phone hears that the list is coming
  (`RemoteOptions.isComing`, `PhoneLink.looksForOptions`). One that turns out to be signed out stays in the list without one
  (`RemoteAgent.isSignedOut`): Settings ▸ AI Agents says so, the phone's chip reads "Sign in to Codex", and it is asked again once it is signed
  in. Where [that can be done from the phone](agent-sign-in-from-iphone.md), a message waits for it. Elsewhere it can be out of date, so Send stays on. OpenCode isn't asked where a key for it is saved in Aere: reading that would put macOS'
  Touch ID question on a Mac where nobody may be. A chat never starts with another agent than the one picked.
- **What waits in line** can be sent now, changed or removed from the phone too (`RemoteRequest.queue`), as with its row above the Mac's box. Only what the Mac still
  holds (`RemoteChatState.held`): the agent may have read the rest. Edit puts it in the phone's box at once, so that it is never nowhere, and takes it out again if the Mac says
  that it is too late (`PhoneLink.change`). One with files, or with something of a page, that only the Mac has can't be changed from here.
- **A new project** (`RemoteProjectChange.add`, + in Projects): a name, the agent that leads it and, if there is one, a folder. The Mac
  decides about the folder: one its own list shows a phone (`RemoteFolderLook.isOffered`: in the home folder wherever links lead, nothing hidden, no app's own), or one used there
  already. The phone picks the project's id, so that one asked for twice is made once.
- **New Folder** stands in the lists of folders, for a new project, a project's Settings and a new chat: a name, and the Mac makes it (`RemoteProjectChange.makeFolder`, `RemoteProjects.makesFolders`),
  in the home folder itself or in a folder it shows a phone, one level at a time and never over something that is there.
- **Bringing a thread's work in** (`RemoteThread.merge`, `RemoteChatEdit.bringIn`): once git says that a thread's branch fits, its menu has Bring In, as on the Mac. The phone says how
  many commits go into which branch, and the Mac merges only that: the folder is still on the branch, and the thread did nothing since (`ProjectThreadMerge`). Where it doesn't fit, Fix Conflicts puts the words
  that ask for it into the thread's box; the person sends them.
- **A project's menu** (press and hold it, or its name over its chat): Rename, Mute, Settings, Archive, Delete (`RemoteProjectChange`, `RemoteHostProjectSettings`). Deleting is
  asked on the phone, never touches the project's folders, and always keeps copies with work nobody committed. Archived projects stand folded below the others (`RemoteProjects.archived`), with
  Bring Back.
- **A project's Settings** have what a project's settings have on the Mac (`RemoteProjectSettings`): icon, instructions, models, folders, plugins and skills with what the agents bring (`ProjectKitScreen`), memory (`MemorySheet`), what is
  allowed without asking, and a new coordinator chat. A change shows at once and goes back if the Mac refuses. The Mac says each change to the project a phone looked at last, whoever made it
  (`RemoteEvent.projectSetup`). Instructions that were changed on the Mac meanwhile aren't written over: the phone says so, and a second Save does it. An Aere without
  `RemoteProjects.setsUpProjects` is offered instructions and models only.
- **Threads** can be searched by what their rows say, by "t3" and by "#41", and filtered as on the Mac (`PhoneThreadFilter`). A row shows how its pull requests stand (`RemoteThread.pullStates`) and
  what the thread made.
- **What an answer names can be pressed** (`PhoneRefs`, found by the Mac's own `AereInlineRefs`): a thread of the project ("t3", `[Fix export](thread:t3)`), and a pull request whose number one of its
  threads has. Anything else stays words.
- **While you were away** (`AwaySummary`, the Mac's own card): a wavy line across the coordinator's chat and what the threads did, each opening its thread.
- **The agent's to-do list** (`RemoteChatState.steps`, what the pane on the Mac shows as Plan): the step it is at stands above the box, and a press opens all of them. It stays
  until the next turn, and not over the keyboard.
- **"/" commands and skills** (`RemoteEvent.commands`, `RemoteHostCommands`) are what the Mac lists for a chat, also skills that came since. For a new chat: what its
  agent listed last in a chat without a folder (`AgentPaneCommandsMemory`), since a folder can have skills of its own; one of those still works when it is typed.
  A command of the agent's terminal that is [Aere's control](m18-agent-pane.md) on the Mac travels with what it does (`RemoteAgentCommand.Act`), and the phone does it
  itself (`AppModel.runsCommand`): sent, it would reach the model as a message. What only the Mac can do, `/login` or Tools & skills, isn't listed, and says so when typed.
- **Usage and limits** are the Mac's Inkwell on the phone: [how it works](inkwell.md#on-the-iphone).
- **Only what Aere understands of modes can be picked from a phone**: model, thinking, extra categories (such as Codex `Speed`), boolean toggles, and modes. Of the modes, those whose name says that they ask, and the one new
  chats start in anyway (`mayBePickedFromAfar`); one Aere doesn't know stays at the Mac, and so does "Your Codex config", which may say never.
  The first message goes in the mode picked for it or not at all: also when the agent has dropped that mode since (`problem`, `mustStart`).
- **What the person wrote isn't lost.** Half-written messages (`drafts`) and messages that didn't arrive (`undelivered`) are kept with the Mac in
  the app's own file, also when that Mac is set up again. Offline design changes (`PhoneLink.keptChanges`) are persisted atomically alongside it (bounded by count and total bytes) until acknowledged by the Mac. (Two Aeres of one account on one Mac, a released and a Dev one, count as the same: the
  newer setup takes the other's place.) Half-given answers are
  kept for as long as the question may come back, but never in the file, and none that must not be seen again (`hidesAnswer`).
  What is written in the box of the first page isn't any one Mac's: the app keeps it (`AppModel.message`), also when iOS ends it, until it is sent or deleted.
  What is written to the pretend Mac is kept nowhere.
- **Addresses change.** After each start the Mac says where it is now (`RemoteProjects.addresses`), so Tailscale turned on later, or another
  network, needs no new setup. A Mac without Tailscale just then doesn't take its Tailscale names away.
- **What is wrong is said by its cause** (`PhoneTroubleText`): no network, iOS's Local Network switch off for this app, Remote Login probably off
  (the Mac refuses at once), another machine at the address, Aere closed. For notifications (`AlertSwitch`), a current Mac built without iCloud says so instead of asking for a newer Aere.
- **A long file's change** travels as the lines that change with three around them (`AgentChatDiff.fitting`), so it isn't cut and can be allowed.
- **Links in a chat** (web and mail) open the way iOS opens any, those to a thread open it, and any other address stays words. The app takes no links itself, so nothing from outside can put something into it.
- **What the agents made** opens from its card in the chat, beside a project's chat where there is room (`ArtifactScreen`): [how](artifacts.md#on-the-iphone).
- **Aere's cards** come as JSON of the Mac app's own type; `RemoteCard` reads the kinds a phone draws, and the words stand in for
  any other.

## What stays on the Mac

Compared feature by feature on 2026-12-26.

- **New tools, skills and plugins**, with the marketplace, those tools' keys and sign-ins: they put programs and secrets on the Mac. Switching and removing works from the phone, a project's and an agent's own.
- **Tabs**: lending one to an agent, watching one work in the browser and taking over. The phone app shows no pages of the Mac.
- **Comments pinned to an artifact**: they need the page's own elements under a pointer. On the phone the chat that made it takes the words ("Open Its Chat").
- **Folders**: one outside the home folder or in a hidden one, "Locate…" for one that moved, Show in Finder.
- **An agent's first sign-in**, or one with another account: a phone only signs in again who was signed in.
- **A picture as a project's icon** (the stamps can be picked), windows, tabs and Quick Look.
- **An agent's own full history**, with its Terminal chats: the phone lists the chats open in Aere and the last ones.

## Alerts

    Mac: an agent waits ─▶ sealed record in the person's own iCloud ─▶ Apple's push ─▶ the phone's extension opens it

- **When** (`RemoteAlertPlan`): a question, in a project or outside, waited 10 seconds; 2 minutes when the person is at that Mac or has the chat open on
  another device. Once for each question, at most 40 an hour, none from a muted project. One that doesn't get out is tried again each minute.
- **What travels** (`RemoteAlert`): the thread, what it wants, the ids to answer it with. It is sealed for each phone with a key that phone got
  over its own line (`RemoteAlertKey`). iCloud holds sealed bytes, and sees from their labels which
  alerts come from the same Mac and how many phones each is for. The push itself only says "An agent needs you"; the
  extension puts the words in, and without them those stay. They say who and roughly what for ("Codex needs your approval", "It wants to run a
  command in “New grid”."), the Mac's own notifications too; the command itself stands on the card a tap opens. Only a question is shown itself.
- **Several iPhones**: iCloud's subscriptions belong to the person, and it pushes to all their devices. So a question is one record for all phones
  that want alerts (`RemoteAlertPost`), and there is one pair of subscriptions for all of them. A record per phone would ring every phone once for each.
  A phone that a record isn't for (alerts on for another Mac only) puts it into the list without a sound.
  One that turns alerts on while a question is out hears of the next one.
- **From whom**: the key that opened an alert says which Mac it is from, not the alert.
- **Over**: the Mac deletes the record when the question is answered. The phone hears that quietly, when iOS lets it, and takes the alert
  away; opening the app does the same. At its next start Aere deletes what a quit left behind.
- **Don't Allow** works from the lock screen: the app gets about 20 seconds in the background to reach the Mac, and says so when it
  couldn't. Allow never does: it opens the app, which shows all of it and asks for Face ID, unless that is turned off.
- **Both must use the same Apple Account.** They compare a word made from it before alerts are turned on, since otherwise none would
  ever arrive.
- **On**: "Notifications" in Settings on the phone, for each Mac, with "Try It"; the Mac says so under Settings, Your Machines. The phone gets its address from Apple first, and the first try goes out 45 seconds
  after they were turned on: on a real iPhone (2026-12-29) one sent after 24 got lost.
  A question that waits in that first minute may get lost the same way.
- The keys for alerts are in a keychain group of their own. The extension can read those, not the keys to the Macs.

It uses Sync's iCloud container (`iCloud.com.sanskarthapa.Aere-Browser`, a zone `Alerts`), because that one is set up and its entitlement is
in the Mac app already; Sync passes over that zone. A build without it (docs/development.md, "Sync") tells the phone that it can't send any.

Before a release:

1. The App IDs `com.sanskarthapa.Aere-Agents` and `com.sanskarthapa.Aere-Agents.Alert` get iCloud with that container; the first one Push Notifications too.
2. A Dev Mac and a phone built from Xcode turn alerts on once, and "Try It" arrives. That makes the record type `AereAlert` and both subscriptions in Development.
   Production refuses subscriptions that were never in Development.
3. Look what the person's other Macs show: an app that uses the same container and takes pushes
   [is reported](https://developer.apple.com/forums/thread/853420) to get them too, for good. The owner chose Sync's container all the same (2026-12-27), so
   other Macs with Sync on most likely say "An agent needs you" as well. Aere Browser on the iPhone never asks to show notifications, so it shows none.
4. Look that Development's `AereAlert` has one field, `sealed` (a `to` is from a build before 2026-12-27: delete it there first), then deploy the schema,
   also if the console lists no changes: the [subscriptions](https://developer.apple.com/forums/thread/853177) go with it. It can't be taken back. This is a deploy of its own after Sync's
   first one: each deploy adds what is new in Development.

All four are done (2026-12-29: `AereAlert` with `sealed` is in Production). A new field or record type needs another deploy, and the owner's yes.

Development and Production share nothing: from step 4 on, a TestFlight phone gets alerts only from a released Aere, one built from Xcode only from a Dev one.
The app doesn't say so: with the wrong pair the switch turns on and nothing comes. That can only happen to who builds Aere.
Apple promises neither that a push arrives nor when, and iOS 26.4.0 is reported to lose this kind. If that is too poor in use, a small
relay can carry the same sealed bytes: only `RemoteAlertCarrier` and the way in on the phone change.

## TestFlight

`tools/phone-testflight.sh` archives both apps and uploads them for the team's own testers (`--dry-run` stops at the signed `.ipa`; `browser` or `agents`
for one of them). A build for outside testers and a public link needs `--outside`: Apple never gives the others to anyone but the team. It runs on the build Mac with the account signed in to Xcode, or an App Store Connect key, and looks at what came out: a TestFlight
build is on iCloud's Production side, so it shares Spaces with a released Aere that has Sync, never with Aere Browser Dev.

Once, by the owner:

1. App Store Connect ▸ Apps ▸ + ▸ New App, for each app. No API can do this. The App IDs have to exist first: the script's first run makes them, with iCloud and push.
2. In each app, TestFlight ▸ Internal Testing ▸ +, with automatic distribution on and oneself as the tester. Such a build needs no review by Apple.
3. What Apple asks about encryption is the owner's statement, and both apps' Info say it now (Sanskar, 2026-12-24), so no build is asked again.
   Aere Browser uses only what is in iOS. Aere Agents uses Apple's CryptoKit for every algorithm, but brings an SSH library of its own (swift-nio-ssh), and the
   direct connection (`RemoteSecureLine`) is a protocol of Aere's. The answers given for it: "Standard encryption algorithms instead of, or in addition to, using or
   accessing the encryption within Apple's operating system", and not available in France. **Before an App Store release both have to be looked at again**: with France
   among the countries, Apple wants a French declaration.

On the Mac, Aere's own code for a phone (*Connect an iPhone…* under Your Machines) is hidden until the app is out. A phone on the same Wi-Fi finds the Mac without it. For a tester whose
Wi-Fi keeps devices apart: `defaults write com.sanskarthapa.Aere-Browser aere.machines.offersPhone -bool YES`, then start Aere again.

`PrivacyInfo.xcprivacy` in each app says why it uses the kinds of iOS call that Apple wants a reason for: its own settings, the dates of its own files (downloads in Aere Browser, picked photos in Aere Agents), and in Aere Browser the time since the start of the phone, to measure how long something took.

## Code

| Part | Where |
|---|---|
| The screens | `phone/Aere Agents/`, project `phone/Aere Agents.xcodeproj` |
| What both apps look like | `phone/Shared/` |
| The words of an alert | `phone/Aere Alert/` (an extension), `phone/Kit/Sources/AereAlertKit/` |
| Sending alerts, on the Mac | `RemoteHostAlerts`, `RemoteAlertCloud` in `Aere Browser/Agents/Remote/Host/` |
| The line, the state, the texts (no screens; builds on Linux) | `phone/Kit/Sources/AerePhoneKit/` |
| Protocol and handshake, shared with the Mac | `Aere AgentKit/Remote/` and `AgentChatQuestion.swift`, linked into `phone/Kit/Sources/AereAgentKit/` |
| Pictures, videos and sounds of a chat ([how](chat-media.md#on-the-iphone)) | `Chat/MediaView.swift`, `PhoneMedia`; on the Mac `RemoteHostMedia` |
| Photos and files with a message ([how](chat-media.md#from-the-iphone)) | `Chat/MessageFiles.swift`, `PhoneFiles`; on the Mac `RemoteHostFiles` |
| "/" in a message box: the agent's commands and skills | `Chat/Commands.swift`, `PhoneCommands`; on the Mac `RemoteHostCommands` |
| Markdown of a chat, shared | `Aere Browser/Agents/Pane/UI/AgentPaneMarkdownParser.swift`, linked too |

A file is shared by a relative link in `phone/Kit/Sources`, never by a copy. A shared file may import only Foundation and
CryptoKit (`Crypto` on Linux).

## Tests

    cd phone/Kit && swift test          # Mac or Linux: the protocol, the link, questions, the pretend Mac
    phone/SSHTest/run.sh                # only in a throwaway Linux container, as root: a real OpenSSH server
    xcodebuild -project "phone/Aere Agents.xcodeproj" -scheme "Aere Agents" -destination 'generic/platform=iOS Simulator' build

`SSHTest` sets a phone up against real `sshd` with Aere's own kinds of key lines and a stand-in for `aere attach`: setup and
digits, a wrong machine at the Mac's address, large chats, new session keys in the middle, broken and silent lines, used and expired
setup keys. The Mac's side: `RemoteHostUnitTests`, `RemoteKitUnitTests`, `RemoteSetupUnitTests`, `RemoteCardUnitTests`.

Pictures of one page without touching the screen (Debug builds): `xcrun simctl launch <device> com.sanskarthapa.Aere-Agents -demo YES -page
ask`; also `projects`, `needs`, `side`, `search`, `add`, `who`, `mac`, `folder`, `project`, `threads`, `newThread`, `thread`, `chat`, `media` (a chat with every picture, video and sound there can be, `PhoneDemoKinds`), `question`, `write`, `usage`, `setUp`, `macs` (with `-update YES` a newer Aere waits there). With `-talks YES` an answer in a chat that is there takes half a minute to come, with steps between its words, for whatever happens meanwhile.
