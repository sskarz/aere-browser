# Your Machines: projects of another Mac (2026-12-22)

A project lives on one Mac, its home. The person's other Macs open it from there: they see its coordinator and threads, write
to them, answer what agents ask, and start new projects and chats there. The agents, files, sign-ins and chats stay at home; nothing
is copied or synced. There is no Aere account and no Aere server: two Macs talk to each other directly, encrypted, and Tailscale is
only a way to reach a Mac from elsewhere. Machines with Linux, servers, and Macs that were connected before beta 48 are reached over the person's SSH.

Both Macs run Aere, and Aere has to be open on the one that has the project (or closed with "Stay reachable" on). A machine
with Linux can be the home of projects too ([linux-host.md](linux-host.md); written, not offered yet). An iPhone opens it too, with
an app of its own and less it may do: [iphone-app.md](iphone-app.md). Not there yet: the list of machines in iCloud.

## What the person sees

| Where | What |
|---|---|
| Settings ▸ Your Machines | This Mac with **Stay reachable**; the machines that are connected; **Your other machines**, which Aere finds by itself, each with Connect |
| Sidebar, Agents side | Each machine by name, this Mac first, with its projects and then its chats under it, beside an ink line (below). What is wrong with a machine stands beside its name. **+** makes a project or a chat there |
| New Project | **Where**: a tile for each machine. On another one the person picks one of its folders (below) |
| A project's page | "On Mac mini", its coordinator chat (project title dropdown menu, context usage ring, terminal button, full agent/model/mode/thinking pickers, `/` commands, `+` files/images/folders, clickable image previews, held-message queue controls), and its panel beside it with **Threads** (always-visible search + filter button, empty-state **New thread**, `+` New thread card, expand/collapse, hide/show panel toggle, artifacts list, thread actions menu) and **Context** (instructions, models, folders, plugins/tools/skills, agent items, memory notes, allowed rules, agents-may-change + undo, artifacts, project actions). ⌘W closes it, Esc and ⌘[ go back from a thread |
| The terminal button beside a machine's name | Its terminals, once the person at that Mac allowed it ([terminal.md](terminal.md)) |
| **Agents may work on** | Whether agents may use a Mac by `ssh`: this one, and each other ([agents-on-other-machines.md](agents-on-other-machines.md)) |
| While that Mac can't be reached | Everything stays readable under a line that says how old it is. Nothing can be sent, and what was typed stays |

Every machine has a picture of its kind (`RemoteMachineKind`: MacBook, Mac mini, iMac, Studio, Pro, Linux, iPhone), read from the hardware there.

### What is on which machine (2026-12-24)

With another machine connected, everything on the Agents side stands under the machine it is on, this Mac's chats too. (One Mac alone
keeps PROJECTS and CHATS as they were.) The owner picked this from a playable mockup.

- **The line** (`MachineLineView`) goes from the machine's picture down to its last row; the rows stand 21 points in. Each row has its
  own piece of it, so it is as long as the rows are, also while they move. Dashed: that machine can't be reached now.
- **Four chats** of each machine show, then **Show 12 more** and **Show less** (`ProjectSectionModel.fewChats`), for each machine and window by itself.
  Another Mac sends up to 200 of its chats (`RemoteHostChats.maxChats`); a Mac with an older Aere sends 20.
- **A press on the name folds** what is under it. That is kept (`MachineFolds`), for every window. What is wrong with a machine is pressed beside the
  name, and is in the name's right-click menu.
- **What waits for the person** behind a fold or behind "Show more" is counted in red on that row.
- Opening a project, or starting something on a folded machine, unfolds it.
- **The arrow keys** go to this Mac's projects, chats and "Show more", not to machines' names or to what is on another machine.
- **Motion** (`MachineCurtain`): rows that go or come are a picture behind an opening whose lower edge moves with what stands under them, so
  nothing is drawn over anything else. Pressed again halfway, it turns round where it is. Of a list longer than the sidebar only
  what is in sight counts: the edge and what stands under it go that far, and what goes above it leaves the list where it is
  (`takeCutAbove`). Reduce Motion: they fade.

## Connecting two Macs

The page is the same on both, and it is the whole setup: **open Settings ▸ Your Machines on both, press Connect on one, then Allow on both.**
With both signed in to the same Tailscale account the page is needed on one only: Aere has to be open on the other, and the question comes up in its window.
Then each opens the other's projects. Nobody chooses a role, a network or an address, and Remote Login stays off.

1. While the page is on screen, a Mac looks for others and can be found (`RemoteNearbyFinder`): over Bonjour in the network, and by asking the
   person's own machines on Tailscale. It looks for none while the page is closed or agents are off, so macOS' question about the local
   network comes when it makes sense. What a Mac says over Bonjour has its Tailscale addresses in it, so Connect tries both ways at once,
   from the first press on. The ring beside "Looking for your other machines…" turns meanwhile; with Reduce Motion it fades in place.
   A Mac on Tailscale where Aere doesn't answer (closed, or older) is in the list too, with the picture its name suggests (`RemoteMachineKind(named:)`).
2. **Connect** (`RemotePairing`). Every Mac in the list has it. Where Aere doesn't answer yet, the page says to open it there and goes on by itself when it does (`RemotePairing.State.waits`). Both show the same six digits (`RemotePairingView`). A Mac that is allowed here already needs no digits.
3. **Allow on both.** One Allow would not be enough: a machine in between could pose as the other Mac to the one that isn't asked. Each Allow
   opens only the Mac it was pressed on, so that one's project list may be there before the other person's yes. Nothing is kept or switched
   on before both said yes, also when one of them crashes, sleeps or leaves halfway (`RemoteAllowedDevice.isUnconfirmed`).
4. Sharing and **Stay reachable** go on by themselves with the first machine (`RemoteReach`). Stay reachable is "keep agents working when Aere is
   closed", and on a Mac without a battery it keeps the Mac awake too. It is the only switch.

If the other Mac doesn't show up, **It Doesn't Show Up…** says what to check (Aere open there on this page, the same network, Tailscale from afar or on a Wi-Fi that keeps devices apart) and
has the ways for all else: **Use an Address…** for SSH, and **Connect an iPhone…**, a code for a phone that can't see this Mac (`RemotePhoneGuide`). The second one is hidden until Aere Agents is out
(`RemoteShareGuide.offersPhone`); on a Mac that should show it: `defaults write com.sanskarthapa.Aere-Browser aere.machines.offersPhone -bool YES`, then open Aere again.

Both press Connect at once: the request of the Mac with the lower key goes on. Removing a Mac disconnects both, and the other one is told; if it
can't be reached, the question says that it has to be removed there too.

### When something is wrong

`RemoteTroubleText` has words and one button for each case, the same in Settings, in the sidebar and on a project's page: asleep or off, Aere not
open there, another network, Tailscale off, this Mac offline, a newer Aere needed there or here, agents off, the page not open there, nobody
answered, Don't Allow, stopped halfway, the line dropped, removed there, another Mac at that address, macOS' local network switch off. What
Aere can find out it says; what it can't know it doesn't guess. While the words have Try Again or Ask Again, that Mac isn't in the list below as well.

**A Wi-Fi that keeps devices apart** (guest networks, offices, dorms) often lets Bonjour through and nothing else: the Mac is in the list and
doesn't answer. Then Tailscale on both is the only way, and needs nothing else done. Where it is off, the words say on which of the two
(`RemoteWhere.apart`): each Mac knows its own Tailscale addresses from the system (`RemoteWhere.ownTailscaleAddresses`), without Tailscale's command line tool.

## A project or a chat on another Mac

**New Project** shows a tile per machine. For another Mac, `RemoteFolderChoice` offers the folders used there lately, **Other Folder…** goes through all
its folders one level at a time (`RemoteFolderSheet`, New Folder too), and the project is made there (`RemoteRequest.project`, `RemoteHostProjects`).
Its agents are the ones signed in there. **New Chat** on a machine starts a chat outside projects in a folder there. Such chats
are listed under the machine, those that wait for the person first and then the one used last. One that isn't open there is opened when somebody
looks at it from here, so that its messages come back (`RemoteHostProjects.open`).

- Only names of folders travel, never of files, and only while a sheet asks (`RemoteFolderLook`). Hidden folders and what is inside a package are left out.
- macOS may ask on the other Mac whether Aere may look into Documents, Desktop or Downloads. After six seconds the sheet says that this is what it waits for.
- What was asked for while the line was down is sent when it is back, and done once.
- A Mac with beta 47 doesn't get these parts. A phone gets the chats, New Chat and the folders to pick one from, but no projects or folders to make.

## Working with Aere closed

Settings ▸ Your Machines ▸ **Stay reachable** (`KeepWorking`). Off at first, goes on with the first machine that is connected, and works without one too.

| The person | With agents at work, or with a device allowed | With neither |
|---|---|---|
| closes one of several windows | The window leaves the screen; it goes for good 3 minutes after its agents are done | It closes |
| closes the last window | It leaves the screen and comes back with the Dock icon | It closes |
| quits (⌘Q, the menu) | Every window leaves the screen, private ones close, Aere leaves the Dock. It quits for real 3 minutes after the last agent is done, and a notification says so. With a device allowed it stays | It quits |

- **Aere's mark in the menu bar** (`KeepWorkingMark`) is there only meanwhile: how many agents work, the chats that wait for an
  answer, Open Aere, Quit and Stop Agents. A question asked meanwhile comes as a
  notification too; a click on it opens the chat.
- **Put away, not closed.** A window owns its chats, so it stays alive off the screen (`BrowserWindowController.putAway`,
  `leaveScreen`, `returnToScreen`). It doesn't count as open: use `openBrowserControllers` for the windows the person has, and
  `browserControllers` for all of them. Its pages are unloaded as when the last window closes (they may ask first), except a page an
  agent works on. Whatever asks for the window (`makeKeyAndOrderFront`) brings it back as it was.
- **Three minutes**, so a project isn't cut off between two of its steps: its coordinator reads its threads' reports a little later (`ProjectInbox.maxHold`, 20 s), then may start the next one.
- **These quit for real:** the Dock's Quit, logging out, a restart, an update (each asks with an Apple event), Quit and Stop Agents,
  and the move to Applications.
- **After a restart of the Mac** macOS opens Aere when the person logs in (`OpensAtLogin`, a login item Aere asks for once while
  the switch is on and a device is allowed), put away, without a window (`KeepWorking.comesUpAway`). Turned off in System Settings ▸ Login Items, it stays off.
- **Updates.** A Mac where ⌘Q only puts Aere away would never get one, so Aere restarts for a downloaded update by itself when nobody
  would notice: [how](updates-and-releases.md#a-mac-that-stays-reachable).
- **Limits.** Until somebody has logged in after a restart nothing works. The Mac may sleep as always, unless Stay reachable
  is on and it has no battery. A device that asks to be let in for the first time waits until a window is open.

## Pages from the other Mac

An agent on the mini starts a site and writes "It runs on http://localhost:3000". On the MacBook that address would be the
MacBook's own. Pressed in a chat of the mini, the link opens the mini's site here, and the address field says
**localhost:3000 on Mac mini** (":3000 on Mac mini" where that is too long). Settings ▸ Your Machines ▸ a machine's Options ▸ **Its Local Sites Work Here** (`RemotePages`, on at first) switches it off.

    page ─▶ 127.0.0.1:43000 here (`RemotePages`) ─ the line that is there anyway ─▶ mini: localhost:3000 (`RemoteHostPorts`)

- **Which links.** http and https to localhost, 127.0.0.1, 0.0.0.0 and ::1 (`RemotePort.local`). Every other link opens as before.
- **A port of its own.** Each site of each Mac gets a port from 43000 up on this Mac's loopback address and keeps it, so its tab
  works again after a relaunch. It is never the site's own number: that one stays free for a server of the person's here. A
  site that wasn't opened from a chat for a month, or whose Mac was removed, isn't listened for any more. A Mac
  has 20 at most: its oldest that no tab shows goes for a new one. New sites take the ports in turn, so an old tab doesn't show another site.
- **On from there.** A link, a redirect or a new window in such a page to another "localhost" port means the same Mac
  (`RemotePages.follow`, asked by `WebKitTab`). Still going to this Mac: a script, a frame or a form that uses a fixed
  `http://localhost:8000`, and a sign-in at another site that comes back to "localhost".
- **A fixed address.** The server sees "localhost:43000" as the name it was asked by. One that takes visits only at its own fixed address
  (WordPress) sends the page back again and again: after a few times the tab says that this site doesn't open from here.
- **Beside the chats.** The bytes travel as `RemotePortMessage` lines, 64 KB each. A stream stops at 512 KB that weren't taken yet, so
  a big file fills no memory, and all streams of a line together at 1 MB, so at 10 Mbit/s a chat waits about a second at
  most. 96 connections at once.
- **When it can't.** Nothing runs there, or that Mac is away: the tab gets a short page that says so (`RemotePageAnswer`), for http; an https
  site gives WebKit's own error. It waits up to 12 seconds for the connection first, and a reload asks a Mac that was away again at once
  (`RemotePages.visits`). With the switch off, a tab from before says so.
- **Who can reach what.** Only an allowed device, only the home Mac's own loopback address, only ports from 1024 up and never 43000 to
  43999, where a third Mac's sites would be. That is any server there, a database too. The Allow question says it. On this
  Mac the port is open to every program here, like that of any server for development.
- **Cookies.** The page is in the person's ordinary profile, and browsers share the cookies of "localhost" among all its ports: such
  a site and one that runs on this Mac see each other's.

## The other Mac's agents in this browser

An agent on the mini wants to show the person a page, and the person sits at the MacBook. In a project's chat its browser tools have
one more argument, `on: "MacBook Pro"`: that step is done in the MacBook's Aere. The first time, a card there asks **Let Mac mini's
agents use this browser?** with the agent and the page it wants to open.

| Answer | What it means |
|---|---|
| Allow | This chat, until it ends, and this site. Another site gets the usual question |
| Always allow | Every agent of that Mac. They still ask about each site that isn't allowed yet |
| Deny | No, and for a minute no chat of that Mac asks again (twice as long after each further no, an hour at most). The agent goes on in its own browser |

Nobody there to answer isn't a no: the agent hears that, and may ask again later. One question about a Mac is up at a time; its other
chats wait for the answer. This Mac's own agents ask first.

A machine's Options ▸ Its Agents May Use This Browser has the same choice: Ask each time (at first), Always, Never (`RemoteGuests.Use`,
`RemoteMachine.browserUse`). Never ends at once what is open.

    mini: agent ─ `browser_act … on` ─▶ `RemoteHostBrowsers` ─ `RemoteEvent.browse` ─▶ MacBook: `RemoteGuests` ─▶ an `AgentSession`
                                                              ◀─ `RemoteRequest.browsed` ─

- **Everything is decided here.** The other Mac only asks. Each of its chats gets an ordinary agent session on this Mac
  (`AgentSession.isGuest`): the site questions, the hard blocks, the checkout question, the activity log ("Claude Code on Mac mini") are this Mac's own.
- **Never the person's own things.** The tabs are marked and have cookies of their own, in memory, which go when the chat ends
  (`TabProfile.guest`): neither the person's sign-ins nor the ones this Mac's own agents use. What the person always allows those doesn't
  count either. What the person has open or visited (`browser`, `page`, `history`) is refused, and no tab can be lent.
  No file can be uploaded: a path the agent knows is one of its own Mac, and nothing is said about the files here.
- **"localhost" is the mini's.** Its page comes over as above ("Pages from the other Mac"), and the agent reads the address it knows.
  No site gets a port here before the person let that Mac's agents in. A link or a redirect from there to "localhost" is moved to the
  port that site has here before the permission gate looks at it. A new window to a site that isn't allowed yet is refused, as for any agent.
- **It stays in its session.** What would open in a Peek (⇧-click, "Open Link in a Fold") becomes one more tab of the chat's, because a
  Peek has the person's sign-ins. No link previews.
- **This Mac's own servers are out of reach**, by every spelling (`RemotePort.isLoopback`) and in every way a page can ask: an address,
  a redirect, a frame, a form (`AgentSafety.guestRefusal`), and what a script or a picture loads (`RemoteGuestShield`, a content rule list
  that leaves only the ports of that Mac's sites). A frame of a device in the network, such as a router, needs an OK for its address first.
  Not caught: a public name whose DNS answer is 127.0.0.1, and what a page loads from the network here without showing it in a frame.
  Not checked: whether the rule list also holds for a page's service worker.
- **Waiting.** While the person reads a card, the agent's time limit stands still (`browseWaits`).
- **The end.** The tabs close with the chat there. When the connection drops, what was under way fails with words that say so, the card
  goes, and the tabs wait ten minutes. Connected again, the mini says which chats still have something open (`browsingOpen`); the tabs of
  all others close. The mini notices a MacBook that went silent after 75 seconds.
- **Who gets it.** Chats of a project, on a Mac that let a device in; all others don't see the argument. A chat keeps the tools it
  got first, so a device that was added later shows up in new chats.
- **Limits.** An answer over 8 MB is refused; 16 steps at once and 8 chats of a Mac; 10 tabs and 8 servers of a chat. `browser_script` takes `on` for the whole script.

## Over SSH

**It Doesn't Show Up… ▸ Use an Address…** (`RemoteJoinGuide`) is for a server, a machine with Linux once that is offered, and a Mac that only SSH
reaches. The person picks one from `~/.ssh/config` or Tailscale, or types its address; their own key and config are used, and on Linux the guide puts Aere there first.
This opens one way: that machine doesn't open this one. A Mac's row says so ("Connected one way. It can't open this Mac.", `RemoteSettingsView.isOneWay`), also if
one that was connected both ways isn't allowed here any more. While that Mac answers, Connect below makes it both.

Macs connected before beta 48 go on as they were. Once both have it, they show up on the page as "Opens only one way", and one Connect makes it both ways; the
SSH address stays as a second way to reach it.

**Set Up This Mac** (`RemoteShareGuide`) now serves only the iPhone, with the code below: it looks every two seconds and ticks off by itself Remote Login, stay
awake, an agent that is signed in (can wait), Tailscale (only for use away from home).

Over SSH too both show the same six digits, and the person presses **Allow** on the other Mac: in the guide, on the card in its window,
in Settings, or with `aere devices allow` in Terminal over SSH when it has no screen. A device is asked about once.

### The setup link

`aere-setup:` and base64url JSON (`RemoteSetupLink`): the Mac's name and key, the account, its addresses, its SSH host key and
a one-time SSH key. That key's line in `~/.ssh/authorized_keys` there is

    restrict,expiry-time="…Z",command="'…/Helpers/aere' attach" ssh-ed25519 … aere-setup

so it opens Aere's own question and nothing else (no Terminal, files or tunnels), for ten minutes. After Allow the MacBook sends
its own lasting key, which gets the same kind of line (`aere-device-…`), and the link's line goes. Removing the device in
Settings takes its line out. All other lines of the file stay byte for byte (`RemoteAuthorizedKeys`, `RemoteSetupHost`).

The iPhone app reads this link too, as a QR code (`RemoteGuideQR`), but nothing offers it (`RemoteShareGuide.offersPhone`, for play-tests): it needs Remote Login.
**Connect an iPhone…** shows another code (`RemoteDirectInvite`, "aere-mac:…"): the Mac's name, the mark of its key and its addresses. Nothing in it
is a secret and it lets nobody in. The phone goes straight to those addresses, and both people still compare the number.

The lasting key is in the login keychain, never synced. It is written to a private temporary file only while a connection is
made.

## How it works

    MacBook: Aere ─ a direct, encrypted line, used both ways ─▶ mini: Aere
    MacBook: Aere ─ ssh ─▶ server: aere attach ─ agent socket ─▶ Aere

### The direct connection

- **The line** (`RemoteDirectLine`, `RemoteSecureLine`) is TCP on the first free port of 47370 to 47373. New X25519 keys for each line, HKDF,
  ChaCha20-Poly1305 with a counter: a byte that was changed, left out or sent again ends it. One line carries both directions: what this Mac
  asks and what the other one asks; it goes 20 seconds after neither does.
- **Who it is** is decided by the handshake inside it (`RemoteHandshake`), whose signatures and six digits include the line's own `binding`. So
  a machine in between, which has a line of its own with each side, gives different digits, and can't pass a known Mac's signature on.
- **It says little to strangers.** Bonjour carries a short mark of the key, and the name, kind, port and Tailscale numbers only while the page is open. Of what others say there only
  Tailscale's own numbers are dialed. A Mac that is known
  proves that it is there (`RemoteDirectWord.itsMe`) before this one says anything about itself. Only a Mac whose person pressed Connect is asked
  about (`.connects`): one that was removed here while it was off comes back by itself, and hears that it isn't known any more. Whoever doesn't say who they are is let go
  after 20 seconds. There is room for 32, and for one more another goes, a silent one first. Until it is known who they are, each may ask eight things. Connections from this very Mac are refused: a chat's agent can't raise the question.
- **The digits can't be tried out.** The Mac that asks can work them out as soon as it has the other's random bytes, before anybody is asked. A
  machine in between could begin again and again until they are the ones the other Mac shows, or do so with both. So every beginning by a Mac that isn't known
  counts (`RemoteHost.mayTry`, on Linux `HostDevices.mayTry`): five in five minutes on direct lines, over all lines and keys, and five over SSH, counted by themselves. With both Macs that is 25 pairs each way, one chance in 40,000. Over SSH one that comes while nobody could be asked is told nothing and doesn't count: Macs try again by themselves. After that the answer is "can't be asked right now", also for the
  person's own new Mac. Known Macs aren't counted, and an Allow clears the count.
- **What a device is stays.** A phone in the list stays one until it is removed: it can't be connected as a Mac (`RemoteHost.isPhone`). An Allow is for one kind of device: another kind is asked about again. A Mac doesn't take itself for another one; one with the same key (set up from its backup)
  stays connected if it was before.
- **A No counts, a Cancel doesn't.** Don't Allow for a device that asks and was allowed before takes it off the list; when nobody answers it stays. Cancel on the way to a Mac that is known here
  already leaves both as they were (`RemotePairing.leave`). So does a Connect that ends before the question is up: only a line whose person pressed Connect is
  asked about again, and the Mac comes in by itself as before.
- **It listens** (`RemoteDirectCenter`) to the network only while the page is open, or once a Mac is connected this way.
  Bonjour can be refused (macOS' question about the local network is open, or was answered with Don't Allow), and that ends the whole listener. Then
  Aere listens again without Bonjour, so Tailscale still works, and tries Bonjour later: after half a minute, then twice as long each time up to half
  an hour, or as soon as the page is opened or macOS allows it (`listenWithoutBonjour`).
- **Without the page, over Tailscale.** With agents and Tailscale on, Aere listens at this Mac's Tailscale number, and nowhere else: no port is open to
  the Wi-Fi, and nothing goes out over Bonjour. A connection there is held, unread, until Tailscale itself has said whose machine it comes from
  (`tailscale status`, `RemoteSSH.tailscaleOwn`). One of the same person hears this Mac's name, and its Connect raises the question here. Every
  other one is let go without a byte: colleagues on a company's network, machines somebody shared, and all with a tag, which belong to no person.
  - The connection has to have come to this Mac's Tailscale address. When Aere listens everywhere, somebody on the Wi-Fi could write another machine's number on theirs.
  - The card says that Connect was pressed elsewhere, on which machine by Tailscale's name for it, and to say no if that wasn't you.
  - After three such questions without a yes (Don't Allow, no answer, or it hung up) the page has to be open. The six digits, Allow on both, five tries in five minutes and the pause after Don't Allow stay.
  - Four connections of one machine and 32 of all are held at once, and they take no place among the lines. Tailscale is asked at most twice a minute.
  - **What it can't tell:** it proves the machine, not the person at it. A program or an agent on another of the person's own machines can raise the question too and
    show the matching digits there. Before, that took this Mac's page being open. So the card has to be read.
  - **It costs nothing while nobody comes.** The system wakes Aere for a connection, and when a tunnel gets or loses its address (`watchTunnels`). There is no timer, and
    `tailscale` is run only when somebody knocks. A Mac of yours whose Your Machines page is open does so every 6 seconds. Without Tailscale's command line tool, which comes with its app, the page is needed as before. `RemoteDirectCenter.answersOwnMachines` is the one place that switches all of this off.
- **Finding it again** (`RemoteDialer`): by its mark over Bonjour, and at every address it said it has, Tailscale's too, all at once; the first
  that proves to be that Mac counts. Over Tailscale all four ports are tried, since Aere there may have another one since it was opened anew.
  A Mac that says where it is with Tailscale off just then keeps its Tailscale addresses here (`RemoteDirectRoute.keepingTailscale`). Then, if it had one, by its SSH address.
- **A line that went silent** (sleep, another network) is noticed within seconds of a network change, otherwise with the next beat, and is let go for both directions.

### The rest is the same for both

- **`aere attach`** (`HelperAttach`) passes lines between SSH and the running Aere's own socket. No port is opened for that.
- **Two locks.** The line or SSH lets the Mac in; then Aere there wants this Mac's own key (`RemoteIdentity`, Ed25519), allowed once by the
  person. The handshake (`RemoteHandshake`) binds both keys and gives the six digits. Each side fixes its random part before it
  sees the other's, so someone in between can't choose one that makes both numbers match. The list of allowed devices is signed with this
  Mac's key: an entry written into the settings by another program is asked about like a new device.
- **Agents can't use it.** `attach` from a program under one of Aere's chats is refused, and `aere devices allow` works only in a
  Terminal that came in over SSH from another machine (`RemoteLoginOrigin` reads the other end from `sshd`'s own connection).
  A login over Tailscale SSH has no `sshd`, so it can't answer there: use the card, Settings, or ordinary SSH.
- **Messages** are JSON lines with numbers (`RemoteWire`). A chat is sent whole, then as numbered
  changes, the same ones to every device that shows it (`RemoteTranscript`, `RemoteStream`). A device that lost its connection
  says how far it was and gets only what it missed; after ten minutes, or many changes, it gets the whole chat. A press
  carries an id: sent again after a broken line, it is done once. A phone asks only for a chat's newest entries (`watch(most:)`).
- **What a device may do** (`RemoteHostActions`): write to a project's chats, stop a turn, answer questions, press Aere's cards, open
  sites that run there, look through its folders, make, rename, mute, archive and remove projects, start chats and threads, pick models/modes/thinking and all other live harness options (`RemoteHostOptions` forwards boolean options with `isBoolean: true`/`line` and every category, keeping secondary `mode` options distinct from the primary permission mode), attach files/images, view clickable image previews (`aere-file:<uuid>` served in chunks by `RemoteHostMedia` as `.small` thumbnails and `.whole` files for Quick Look, with the same contract for Mac and iPhone clients), edit project settings and memory notes, view/edit artifacts, and manage threads and waiting messages. The same rules as at home apply. Desktop hosts advertise `RemoteProjects.macSharesAll` so newer Macs know options, commands, usage, project settings, notes, artifacts, media and files are answered (older hosts gracefully fall back). Phone-only features (iCloud push alerts, self-update, agent sign-in, API keys, global plugins/settings) stay phone-only. A phone may do less (`RemotePhoneLimits`). For the follow-up iPhone client update (`phone/`), `RemoteHost` already serves options, commands, usage, project settings, memory notes, artifacts, file uploads, and `aere-file:` sent-image `.small`/`.whole` previews to paired iPhones identically.
- **Ids of questions** never come twice (`perm-<run>-<number>`): a late answer from afar can't meet another question.
- **Questions.** A question that holds up the agent's turn takes the message box's place, as at home. One it doesn't wait for
  (`RemoteAsk.holdsTurn` is false: `ask_person`, Codex outside its Plan mode) leaves the box, and its text shows only on the card. What is written in the box answers it (`coordinator-inbox.md`, Cards).
- **Seen.** A turn that ended while nobody looked is new on every Mac (`RemoteChatState.isUnseen`) until the person looks at the
  chat on one of them. Another Mac says so (`RemoteRequest.seen`) only while its window is in front and the person did something
  there since it connected: a connection that comes back by itself marks nothing. It holds for a thread that sleeps since the home
  Mac's Aere restarted too.
- **Pull requests.** While a device is connected, the home Mac asks for the states of the threads' pull requests again now and then
  (`RemoteHost.followPullStates`), so Ready for review is right there too with no project open at home.
- **Names of tools.** Only the home Mac knows its projects' tools: it sends its words along (`RemoteTool.words`).
- **Reconnecting** (`RemoteMachineLink`): by itself after a drop and after sleep, waiting 2 s, 4 s, … up to 5 minutes. Not after a
  No or a removal. A changed host key is tried again only for a Mac that was open before: on another network a stranger may have
  its address. SSH refuses it each time until the right Mac answers.
- **Setting a Mac up again** replaces its entry (`RemoteMachines.add`). Its open project page (`successors`) and its sites
  (`RemotePages.hand`) go on with the new one.
- With an empty list and sharing off, nothing runs.

Limits: one message is at most 100,000 characters; a permission question over 1 MB is answered on its own Mac; sent files are at most 50 MB each (10 per message); a chat outside
projects can't be renamed or deleted from afar; a project has its folders on one machine; a laptop still sleeps when its lid is closed. Not yet mirrored in the remote Mac page: header **Needs you** pill, double-click inline rename on the project title, panel drag-resize handle, artifact shelf/grid view (currently a list of up to 8 buttons in the panel), and "Show more · N" group folding.

## Code

| Part | Where |
|---|---|
| Protocol, handshake, SSH arguments, link and key formats (no AppKit) | `Aere AgentKit/Remote/` |
| `aere attach`, `aere devices` | `aere/HelperAttach.swift` |
| The Mac that is opened | `Aere Browser/Agents/Remote/Host/` |
| The Mac that opens | `Aere Browser/Agents/Remote/Client/` |
| The direct line, finding, connecting | `Aere Browser/Agents/Remote/Direct/` |
| Settings page, the guides over SSH and for the iPhone | `Aere Browser/Agents/Remote/Setup/` |
| Terminals | `Aere Browser/Agents/Terminal/`, `Aere AgentKit/Remote/Terminal*.swift` ([terminal.md](terminal.md)) |
| Agents on another Mac | `Aere Browser/Agents/Remote/Work/`, `Aere AgentKit/Remote/RemoteWork*.swift` ([agents-on-other-machines.md](agents-on-other-machines.md)) |
| Working with Aere closed | `Aere Browser/Agents/Background/` |
| The program for a machine with Linux | `linux/` |

Tests: `RemoteKitUnitTests`, `RemoteSetupUnitTests`, `RemoteHostUnitTests`, `RemoteSecureLineUnitTests`, `RemoteConnectUnitTests`,
`AgentPaneE2ETests+ConnectMachines` (another Mac with a key of its own behind a wire that can be cut, go silent or change a byte), `AgentPaneE2ETests+YourMachines` (one app plays both Macs, without `ssh`), `AgentPaneE2ETests+KeepWorking`. By hand:
two Macs or two virtual ones (`tools/playtest/space`), or one Mac over `ssh localhost` with two Dev copies.
