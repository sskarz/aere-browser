# Aere Agents: the iPhone app (2026-12-23)

The person reads, writes to and answers the agents that work in Aere on their Macs, from their iPhone. Only the agents: no
browser, no tabs. The work stays on the Mac. There is no Aere account and no Aere server: the phone opens the Mac over the same
line as another Mac does ([Your Machines](your-machines.md)), with Tailscale's own app for use away from home.

**State:** written, not released. The Mac shows the QR code only with `defaults write <bundle id> aere.machines.offersPhone -bool YES`
until the app is on TestFlight. Not there yet: alerts, photos and files, chats outside projects, an iPad layout.

## What the person sees

| Screen | What |
|---|---|
| Agents (`HomeScreen`) | What needs them first, then each Mac with its projects, or what is wrong and how old this is |
| A project (`ProjectScreen`) | Its coordinator's chat, and its threads in the Mac's groups |
| A chat (`ChatView`) | The newest 40 entries, "Show earlier", steps that open, a message box. Stop asks first |
| A question (`AskScreen`) | The exact command or change, who asks and why. Allow Once needs Face ID or the passcode |
| Set up (`SetUpScreen`) | Scan the code on the Mac, or paste its setup link; six digits; Allow on the Mac |

"Look Around First" shows a pretend Mac (`PhoneDemo`), for people without one at hand and for Apple's review.

## What a phone may do

The Mac holds it to this, whatever the app shows (`RemotePhoneLimits`, `RemoteHostActions`):

- It reads and writes in project chats, stops a turn, answers questions, starts what a plan proposes, and allows something **once**.
- "Always allow", a rule for a whole project, tools an agent didn't have, sign-ins and letting devices in: only at the Mac.
- A device says in the handshake what it is (`RemoteDeviceKind`), under its signature. Once let in as a phone it stays one.
- It gets no sites of the Mac (`RemoteProjects.opensPorts` is nil for it).

And in the app:

- **Nothing cut is allowed.** The Mac shortens long inputs and changes, and says so where it does (`RemoteTool.isCut`; `input` has
  what `detail` left out). When something isn't there, or a command is only in the title, which has no line breaks, the page
  says so and has no Allow (`PhoneAsk.isCut`).
- **What is on screen is what is answered.** When the agent asks something else meanwhile, the page says so and doesn't change under
  the finger. A press counts half a second after the page came, and is looked at again after Face ID.
- **All of it was on screen.** Until the end of a long command was, the button says Show the Rest. With very large letters the buttons
  come after the text.
- **"Mac mini has it"** comes only once that Mac said so. Presses carry an id and are done once.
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
- **Aere's cards** come as JSON of the Mac app's own type; `RemoteCard` reads the kinds a phone draws, and the words stand in for
  any other.

## Code

| Part | Where |
|---|---|
| The screens | `phone/Aere Agents/`, project `phone/Aere Agents.xcodeproj` |
| The line, the state, the texts (no screens; builds on Linux) | `phone/Kit/Sources/AerePhoneKit/` |
| Protocol and handshake, shared with the Mac | `Aere AgentKit/Remote/` and `AgentChatQuestion.swift`, linked into `phone/Kit/Sources/AereAgentKit/` |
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
ask`; also `project`, `chat`, `question`, `write`, `setUp`, `macs`.
