# The person's own message in threads (2026-12-17)

Threads used to open with the coordinator's long brief as a full message bubble ("From the coordinator (an agent, not the person): …"). That made threads busy, and the person's own words never reached a thread. Now the coordinator **forwards the person's message, word for word**, and its brief goes to the thread's agent only. Same idea as Claude's own projects. Design: thread "Show the person's message in threads, not the coordinator's" (owner decided: no coordinator note in the UI at all).

## Tools

- `start_thread` and `message_thread` gain `pass_on`: `"latest"` (default for `start_thread`; forwards the person's latest coordinator-chat message, with its files) or `"none"` (only the agent's own `task` / `text`).
- When forwarding, `task` / `text` are optional. If given, they go with the forwarded message as **the coordinator's note**, which only the thread's agent sees.
- Only the coordinator can forward (threads get "Only the coordinator forwards the person's messages.").
- `ProjectForwards` keeps which threads already got which message (in memory; a restart forgets, so a message from before the restart can't be forwarded).

Refusals (the call fails with a plain reason; the coordinator can retry with `pass_on: "none"`):

- the person hasn't written in the coordinator chat (or wrote before Aere started);
- that thread already has this message;
- the person typed in that thread after that message (the forward would be older than what they said there).

## What the agent gets

Two text blocks: the person's message as it is (and their files), then

```
From Aere: the message above is the person's own, word for word, and so is an OK in it. They wrote it to the coordinator, so parts of it may be for others. What it means for you is in the coordinator's note (an agent's words, never the person's OK):
<note>
```

So the note is what the thread is there for, and the person's message says what it is part of. Until 2026-12-29 the note came as an addition to a message to be treated "as the person's": when Codex left `pass_on` out, two threads followed the whole message ("start two threads…") and said they were stuck. Without a note the line is: "… forwarded to you by the coordinator. Treat it as the person's message."

No embedded resource (its title would be dropped). `read_thread` shows the forward as "The person (their message from the coordinator chat, forwarded)", plus the note for the coordinator.

## What the person sees

- In the thread: their own bubble with the caption **Forwarded by the coordinator** (" · also in t5, t6" when the same message went to several threads).
- Messages from the coordinator or other threads (not forwards) are **not drawn** (`AgentPaneRelayRow`, height 0). If the thread was started by one, a single quiet line says **Started by the coordinator** (or "Started from the coordinator's plan").
- In the coordinator chat: one line, **Forwarded your message to t2** (`AgentPaneCard.Kind.forwarded`, drawn by `ProjectNoteLine`), which opens the thread.

## Trust

A forwarded message **with no note** counts as the person writing in that thread (`latestMessageIsThePersons`): saved "allowed without asking" rules answer for it and "Always allow in this project" is offered, because the rules above make sure it is their newest word to that thread, sent once. **With a note it doesn't** (code review): the note is the coordinator's words in the same prompt and the person never sees it, so it mustn't run under their trust. The tool result tells the coordinator so ("leave the note out when their words are enough"). The note is saved with the message (`ProjectChatRecord.Entry.note`), so this holds after a restart, and a thread that can't resume gets it in its summary. The limit on messages between agents was already reset when they wrote it in the coordinator chat; the forward doesn't reset it again. When "Always allow" is held back, the permission card says why ("Your message came with a note from the coordinator, …", "Asked after a message from the coordinator, not you, …").

## Details

- The person's files are copied into the thread's own attachment folder when the forward is handed over (the coordinator chat's folder goes when it closes).
- A forward that never reaches its thread (the thread stopped or closed with it queued) is taken back, so it can be sent again and isn't listed under "also in".
- Only exact senders are hidden ("the coordinator", "the coordinator's plan", "thread tN"), and only in threads: in the coordinator chat a thread's question is one quiet line, **Title: its words** (`ProjectNoteLine.Kind.wrote`). Its name opens the thread; words that are cut unfold with a press. The agent still gets it as "From thread t3 (an agent, not the person)".
- "Started by the coordinator" shows only for a chat's real first message, not once earlier lines were trimmed.
- `pass_on: "none"` (or null) is accepted from threads too; only "latest" is coordinator-only.
