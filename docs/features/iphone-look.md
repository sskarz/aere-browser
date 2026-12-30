# How the two iPhone apps look and move (2026-12-25)

Aere Browser and Aere Agents are drawn with the same pen (`phone/Shared/Ink.swift`). Sanskar picked this design from a
[playable mockup](https://claude.ai/artifact/Vk9Z2mnMjPYGiCeJCA2fPB). It replaces the bare first version.

## Rules

- **No text that explains.** A word stays only if the person has to read it: what a command does, what is lost, what can't be undone. The rest is shown by motion, or left out because it is plain to see.
- **Everything comes from somewhere.** What opens grows out of what was pressed and goes back into it. Nothing pops in.
- **Whatever waits, moves.** iOS's grey wheel is used nowhere.
- **In a chat one thing moves: its own work**, the line at the end with Cue above the box. Steps and threads stand still; the lists show which threads work.

| Mark | For |
|---|---|
| `LoopMark` | a moment: a page of a chat, a press on its way |
| `InkTrail`, `WorkingLine` | as long as something works: an agent, a first run that looks for a Mac. It is the Mac's ink trail (`InkFeedLayer`, linked): the pen stays at the right, the paper slides left. Core Animation runs it, so it stays smooth while an answer comes in |
| `InkLine` | how far a web page or a file has come, as wide as that |
| the cord (`UntangledLine`, `HomeMac`) | the phone and the Mac |

- **Five springs** (`Feel`), those of the Mac's InkSettle ([smooth transitions](smooth-transitions.md)). Under a finger nothing is animated, and what follows goes on at the finger's speed (`followFinger`).
- **Reduce Motion**: things are where they belong at once and only fade. Marks that say "working" fade slowly, they never stand still.
- Cards lie on the paper with an ink outline and a shadow of small squares (`InkSurface`). Icons are one pen's (`PenIcon`, 24 by 24).

## Aere Browser

One stage (`BrowserStage`) has everything on it, and one number says how far the page is lifted. So a finger can stop anywhere between the page and the tabs.

- **The Space's color fills the screen.** The page is a card on it that takes the height the tabs leave, and grows to the whole screen when it is opened. It is drawn at full size and only scaled: WebKit lays nothing out while it moves.
- **The page's upper edge is a line** when it is pulled down (`PagePull`, the numbers in `PhonePull`; Sanskar picked it from [three playable ones](https://claude.ai/artifact/EehGv1vCoAyRcmxgMtwRVc)). It bends under the finger and curls into a loop there. The red begins in the loop and runs out to both ends: from then on letting go loads the page again, with a light tap, and pushing back takes it back.
  Loops run along the line while the page comes, then it snaps straight and the page goes home on it. It waits at most 1.7 s down there; the bar says the rest. With less motion the page only follows the finger, and the line turns red.
- **One bar** (`StageBar`) is the address, the row of Spaces, the search, the menu and what a Space looks like, one after the other. Pulled up, it brings the tabs. A drawn `Grip` on the bar and on the lifted page's lower edge says that they can be pulled, and moves a little until it was done once.
  What a page alone needs takes its place too, and ends by itself with that page: a link over a pinned tab, hiding a part, asking about it.
- **Every Space is a tile in its own color**, the one the person is in has an outline and its name. No button stands for "the next one" without saying so.
- **Over a page the bar has the Space's color** (`BarPaper`), from what testers said about a white pill on white pages (Sanskar picked it from [playable mockups](https://claude.ai/artifact/Y24QPoypA4HgkXe3ie4Nk2), 2026-12-26). Its ink edge has a thin line of the opposite around it, so one of the two is seen on any page, photos too, and nothing has to be asked of the page while it scrolls. A Space without a color would be white on white: there the bar is black on a light page and white on a dark one. What replaces the address for a moment (hiding a part, asking) stays a card.
- **Favorites are a tray** of one row above the thumb, not a grid. Up to six are all in sight. Of more, five and a half are, and the row slides. The one on screen comes into the middle.
- **Air** (`ListSize`, `StageLayout.gap`, `listEdges`): rows are 50 high with 6 between them, and every card is 16 from the edge of the screen. Between the page and the first heading is more than between rows. On screens lower than 800 points the page's card gives way, not the rows.
- **What scrolls goes out softly** where there is more of it (`SoftEnds`), and only there: tabs never run into the page's edge.
- **A new tab is a blank page** with the search over it (`NewTabPage`), not a search over the page before. That one goes on under it. A new Space's tick leads there too, and a Space with nothing open has a field on its card that does.
- **Two pages, or a page over a pinned tab, are cards** on the Space's color. A page keeps its card for as long as it is seen, so it slides and grows and is never drawn anew.
- What stands on the Space's color is dark or light with the Space (`SpaceInk`), the page's own boxes with the phone (`phoneScheme`).
- **iPhone Duo.** The page has the whole screen, without a clock ([the rules](iphone-browser.md)). Open and on its side, the tabs stand beside the page until the bar's first button puts them away. Open and upright it has one pane, as a closed one: a sidebar there left the page narrower than a phone's (Sanskar, 2026-12-26; `Panes.leastWidth`).
  The page is as wide as its card in every frame of that: WebKit gets the new width once, at the start, a picture of the old page covers it until it is drawn, and both are scaled with the card (`WebRoom.keepPicture`, `AsWideAs`).

### Settings

From a [playable mockup](https://claude.ai/artifact/Gj4sctq7Njt8X4WFn2eQvS) (2026-12-25). The pieces are in `SettingsPieces.swift`, for every page of it.

- **One page of cards** (`SettingsCard`): Sync, Look, Search, Tabs, Privacy. The stamps have the colors these things have in the Mac's Settings.
- **The picture on top** (`SettingsPicture`) acts out what was touched last, on or off as it is now. It plays once and stays as it ends, so nothing runs while nobody does anything; a tap plays it again.
  It is there instead of words below the rows. A new row brings its scene (`SettingsScene`), worked out from the time, on 340 by 140 points. It gives way to the keyboard and to the largest text.
- **The heading and the picture stay** while pages change below them (`SettingsSheet`, `SettingsPlace`). On an open iPhone Duo they are a column of their own with Sync below.
- **Privacy** has two switches, and two pages: Website Data, whose rows are swiped away, and Clear Data, where three things are ticked and the broom takes them along once Clear was said twice.
  Words below a row's name (`SettingsRow.note`) are only for what isn't as the switch says: "Not blocking yet".
- Search engines are told apart by marks the app draws itself (`EngineMark`). None of them is asked for its icon.

### The Library

From a [mockup](https://claude.ai/artifact/Y1BzbDKRh4JZEGbUpY12JQ) (2026-12-26). It is a sheet like Settings, with five places in one row (`LibraryTabs`), and opens at the one that was open last.

- **Marked words look marked** in the list too (`MarkedLines`): the marker's color runs along each line of them. They stand below the page they are from.
- **A note is only its words.** Dots, numbers and boxes are drawn (`NoteMarker`); what is ticked gets a tick and a line through it in red pen. The tools stand on the keyboard, and the picture of the sheet gives way to them.
- **The card for marked words** grows out of the bar, and the page moves only as far as the words need to stay in sight.

## Aere Agents

- **Three tabs** (`TabMarks`): Chats, Projects, Needs you. Each keeps the pages opened from it (`AppModel.path`), pages slide over each other, and tabs fade. A blot of ink runs to the one on screen. On a phone held upright their bar is as wide as the message box, with a name under each picture *(2026-12-29)*; an open iPhone Duo and a phone on its side have the pictures only.
- **The sidebar** (`Sidebar`) has everything on all Macs: projects, chats outside projects, a search over both and the threads. It comes out from behind the page, by its button or a finger. On an open iPhone Duo on its side it stands beside the page and gives way to a project's threads, which stand there then.
- **The buttons over a page** (`ShellMarks`) are drops of ink that grow and shrink with what a page has to offer (`AppModel.lead`, `acts`). They are in the row at the top, or in iOS's strip below the clock of an iPhone Duo, with the tabs at its end. A page only says its name, in a small card between them (`TopLine`), or in a row below where the clock and the buttons leave it no room. A list's large title goes into that card when it is scrolled away (`ListPage`).
- **The first page** (`ChatsHome`) says how things stand, "Two things need you" to "All quiet", under a drawn Mac with Cue behind it (`HomeCue`): up while something needs the person, reading while an agent works, asleep and pale when the Mac is away. A finger can tap him, hold him down, pull him out and throw him, as on the Mac ([cue-mascot.md](cue-mascot.md)); the page doesn't scroll from a touch on him. Loops run along the cord only while an agent works.
- **Something new is set up in its own box** (`Composer`): who does it is in the box, which Mac it runs on is the line below, and its folders are behind the +. What is pressed there opens one card over the box (`SetupCard`), and a press counts at once: there is nothing to save. What was picked last is there the next time.
- **What goes along** is behind the + in the box (`AddButton`), which turns into a cross while its card is open: in a chat the agent with its model first, then Images, Camera, Files, the chat's folders with how many there are ([what they do](agent-chats-and-folders.md#what-people-see)), and Commands. Each stands above the words as a tile from the moment it is picked, with its picture once that is copied (`FileTiles`).
- **How full a chat is and what an agent has left** is a small ring (`UsageRing`) at the end of the line below the box. It turns orange from 80% and red from 95%, and fills rather than jumps. Its card and the Usage page show the same bars (`MeterLine`, `AgentLimits`); [what they say](inkwell.md#on-the-iphone).
- **The keyboard and what stands on it are one movement** (Sanskar, 2026-12-25). Whether it is out is read from the room iOS leaves (`isOverKeyboard`), never from the focus, and what comes or goes with it has no motion of its own. A page or a card with a field puts the keyboard away before it goes itself (`Keyboard.putAway`): a field that leaves with the focus takes it back, and the keyboard comes up once more. It does so before the value changes that takes the page away, never in its `willSet`: iOS lays the page out in that moment.
- **A tap beside the field or a short pull down puts the keyboard away**, on every page that is written on (`putsKeyboardAway`, on what is in the scroll view; `SetupVeil` over a page whose own box is written in). Links, buttons and a finger that rests do what they do besides. The paper around a field belongs to it, so whoever makes a press there says so (`KeyboardFinger.wrote`). A note is all paper: it has a tick at the top instead. The Browser's Settings pages with fields and its new feed folder do the same.
- **Short questions are answered on their card** (`NeedsScreen`). Two or three choices with nothing more to say about them are buttons right there (`NeedCard.choices`). A press draws the tick once that Mac has it, then the card goes. `NeedDeck` keeps the card until then, whatever the Mac says meanwhile.
- **Anything to allow is looked at first.** Look at It opens the question out of its card (`AskStage`), over whatever page is on screen. The rules of [what a phone may do](iphone-app.md#what-a-phone-may-do) are as before: the exact command, and Face ID unless the person turned that off. Allow and Don't Allow are there at once, below it; what is longer than the card scrolls.
- **Threads** (`ThreadsScreen`) stand in the Mac's groups, each with its branch and pull requests on a twig below it.
- **Pressing and holding** (`HoldMenu.swift`) opens a card under the finger: on a thread or chat, in the lists and on the name over its page, Rename, Resolve or Close, and Delete; on a message or an answer, Copy and Share. Delete asks in the same card.
  A name is typed over where it stands (`NameField`). A message has this menu instead of iOS's own for text; the page of a question keeps iOS's (`BlocksView.acts`). Code has a word above it that copies it.
- **A chat reads as on the Mac** (from a [mockup](https://claude.ai/artifact/5pgAMb4tHYRbtzQd4q4MQD), 2026-12-27). `PhoneChatRow.rows` puts the entries on the page by the Mac's rules (`ProjectNoteLine`, `joinSteps`, `AgentPaneStyle.gap`); a change to those goes there too.
  - What goes between the coordinator and its threads is one quiet line (`NoteLine`): "Started Paint and Glue", never a card with a whole report. Lines that say the same share one, and the agent's steps around them fold into it, and so does what the coordinator writes while other threads still work (2026-12-29, "reply"). A press opens each thread's words and the steps, and from there the thread. Steps from before that Mac's Aere was started again ("Earlier: …") fold into it too. A step is said in the Mac's own words (`RemoteTool.line`), and what Aere's own tools handed to another agent stands under it instead of the tool's name.
  - In a thread's chat the coordinator's own messages don't show, only "Started by the coordinator" at its start. A message of the person's that it sent on is their bubble, and says so.
  - The person's words stand on the color of the project's stamp (`stampColor`), a long message is folded, headings are Aere's serif, and code has its language and Copy above it (`PhoneCode` colors it). There are no dots behind a chat: they made it hard to read.
  - At the end stands what the agent does and for how long, [in one line](agent-step-line.md) (`WorkLine`, `PhoneWork`). A press opens the steps above it. They stand still.
  - Cue looks over the message box while the agent works (`HomeCue.Place.box`), also over its to-do list. He goes down where somebody writes, under a card, on a phone on its side, and as soon as the page isn't at its end: there he would stand on words.
- **Agents have their own logos** (`AgentMark`), from the same lines as the Mac's (`AgentBrandMark`).

## First runs

See [their own page](iphone-first-run.md). A tangle becomes the app's mark, and a small drawn Mac shows what to press there (`MacFilm`: no video file, all of it is worked out from the time, so it stays sharp and follows the page). Afterwards `Coach` has the person try a few moves in the real app: one line, a finger that shows how, a tick. What nobody tries goes by itself after 45 seconds.
