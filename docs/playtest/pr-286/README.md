# Connecting two Macs, tried by hand

23 December 2026, two virtual Macs (macOS 27) on a Mac mini, "Studio" and "MacBook", with a cable of their own between them and no internet.
A stand-in agent answered in the chats. Development copies of this branch; the last checks with `704d4b1f` and the two fixes after it.

| | |
|---|---|
| ![The page with the other Mac found](1-found.jpg) | ![The same digits on both](2-digits.jpg) |
| ![Connected](3-connected.jpg) | ![New project, on this Mac or the other](4-new-project.jpg) |
| ![The other Mac's folders](5-folders.jpg) | ![The other Mac's project in the sidebar](6-sidebar.jpg) |

All but picture 4 are from a build earlier that evening. Picture 4 was taken last: the empty strip that was below its buttons is gone.

## Connecting and working

| Tried | What happened |
|---|---|
| Turn On on both, allow macOS' network question | Each finds the other by itself |
| Connect, compare six digits, Allow on both, in either order | Connected both ways |
| Both press Connect at once | One request goes on, both ask, connected |
| New project on the other Mac, with one of its folders or a new one; chats, rename, remove | Works. A new chat first vanished on the Mac that asked for it: fixed in `baca4bf7` |
| A localhost link in a chat of the other Mac | Opens in a tab, address ":3000 on Studio" |
| Last window closed on Studio, Stay reachable on | MacBook still makes a project there and works in it |

## Trouble

| Tried | What it says | Back |
|---|---|---|
| Network cut, nothing passes | After 16 s "The connection to MacBook dropped. Aere is connecting again.", then "MacBook is asleep or off. … Wake it, and it connects again by itself." | By itself, 15 s after the network |
| Network switched off on one | The same words, after 29 s | After 1 to 2 s |
| Aere frozen, as in sleep | The same words, after 30 s | After 4 s |
| Aere quit there | After 12 s "Aere isn’t open on MacBook. The Mac answers, Aere there doesn’t. Open Aere on it." | Within 1 s of opening it |
| Both reopened | | Connected within 3 s, no press |
| Agents switched off there | "Agents are off on Studio. Turn them on there: Settings, AI Agents." | Within 1 s |
| Don’t Allow on the other Mac | "Studio said no. Someone pressed Don’t Allow there. Nothing was shared." | Ask Again |
| Taken back after the other's Allow | "MacBook stopped connecting. Nothing was shared. Press Connect to try again." | Connect |
| Aere killed in the middle of connecting | "The connection to Studio dropped. Nothing was shared. Try again." Nothing is kept on either | Connect |
| Removed while the other is on | There: "MacBook removed this Mac. Connect again if that was a mistake." | Connect |
| Removed while the other is off | It asked by itself when it came back: fixed in `15d29647`. Now: "MacBook doesn’t know this Mac any more. Connect again: open Settings, Your Machines on both." | Connect |
| Don’t Allow in macOS' network question | "macOS doesn’t let Aere look for your Macs. Switch on Aere Browser under Privacy & Security, Local Network." | |
| macOS' real network question comes at Connect | "Connecting to Studio…" with Cancel for as long as it is open. In two of three tries the other Mac's answer was there within 2 s of Allow. Once, after 46 s, the first try ended with "MacBook doesn’t answer any more", and Try Again worked at once: since then Aere dials every 2 s after the answer | |
| A stand-in for that question that nobody answers | The Local Network words after 63 s | |
| Nobody answers the digits | After 5 minutes "Nobody pressed Allow in time. The number was good for 5 minutes. Nothing was shared." | Ask Again |
| The asking Mac cancels | The other kept the number, with buttons that did nothing: fixed, now it is gone at once | Connect |
| Six times Connect within 5 minutes, without an Allow | The sixth: "MacBook can’t be asked right now. It is busy with another request, or it was asked too often. Try again in a few minutes." | Connect works again after 5 minutes |
| 100 connections to its port, and 40 more held open | Connect still shows the digits within 1 s | |

## Coming from beta 47

Connected one way with beta 47's setup link: MacBook opens Studio.

| Updated | The old connection | What the pages say |
|---|---|---|
| Only MacBook | Works | "Connected. 1 project". Studio isn’t offered with Connect. New Chat there: "Update Aere on Studio to start something there from here: Aere, Check for Updates." |
| Only Studio | Works | Studio: "Can open this Mac: MacBook. Connected now." Nothing to connect |
| Both | Works | Both offer the other: "Opens only one way until now. Connect opens both." After Connect and Allow: both ways, the project and its chat still there |

After removing it, the old SSH key line on Studio is gone too.

## Not shown

- Whether an installed Aere is listed under Local Network after Don’t Allow. In the virtual Mac the list was empty.
- macOS' question for the other Mac's Documents folder: it never came.
- Two real Macs, real Wi-Fi, a lid that is closed, Tailscale, real agents.
- That the key in the Keychain survives an update: for the beta 47 part the copies kept it in a file.
