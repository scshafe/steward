# One conversation, many projects

The owner should be able to say “fix the shipping bug”, close the phone and
ask about something else on a computer. The project gets the task, not a
copy of the owner's entire conversation. The owner can inspect the evidence
before deciding what happens to the proposed change.

## Implemented: local owner conversation

`chat.mjs` opens one `conversation.sqlite` in an owner-only directory. Two
local clients can share that file. `src/conversation.mjs` owns the transcript,
search and owner memory; the journal below owns the task lifecycle. The tables
share a database so a change and its notification commit together. This is a
trusted local prototype, **not** authentication or a shared filesystem protocol.
Don't give the database to a project, runtime or remote device.

- `send(clientId, text, respond)` commits the owner's message before calling
  `respond` outside the transaction. Only the bounded snapshot is passed in.
  A reply references its input sequence, even if another client spoke first.
  A stable opaque ID with identical text returns the original exchange; any
  other reuse fails. A crash can leave an unanswered message. Reopening shows
  it, never replays it. The adapter can return a typed stop (`permission`,
  `quota`, `authentication`, `uncertain`). Unexpected failures record only
  `uncertain`, never raw diagnostics. There is no provider fallback.
- `sync(cursor)` projects up to 100 changes in committed order, including
  events written by standalone journal processes. Start at zero, apply by
  message sequence, memory ID or event sequence and save the last cursor.
  Updates supersede earlier versions; cursors may have gaps. Apply message
  tombstones (`text: null`) and memory deletions (`deleted: true`) by ID.
  `/tasks` is the latest event per task; only `decision` needs a choice.
  `/task ID` shows the evidence. `/decide ID review-seq accept|decline` names
  the journal event, **not** a sync cursor or transcript sequence.
- The terminal's explicit `/delegate ID project brief` submits just those three
  fields. Text in a reply, retrieved history, memory or summary is never parsed
  as a command. No automatic dispatch, policy change or deployment follows.

### Working context, search and memory

`src/context.mjs` compacts on append. When the tail exceeds 16 messages or
8,000 UTF-16 units it rolls the older prefix into an extractive summary, leaving
about half the budget for new messages. Each summary cites a disjoint inclusive
source range. The last three (up to 1,024 units each), recent messages, up to
12 memory previews and 12 task statuses (decisions first) form the working
snapshot. A single oversized message is clipped only in that snapshot. These
are deterministic excerpts, not a semantic summary or a model token budget.
The transcript and journal remain authoritative across runtime changes.

`/search phrase` uses quoted FTS5 phrase search across the original messages,
not the excerpts. `/search-before N phrase` reads older matches.
`/memory [phrase]` searches a separate owner-only collection. Nothing is promoted
automatically. `/remember fact N text` cites an owner message; an `inference`
can also cite an assistant response. Records carry creation and update times.
`/correct ID kind N text` can replace the citation and wording. `/forget ID`
removes the memory, not its source. `/erase N` clears the message and its
direct reply, drops linked memories and search hits, and rebuilds affected
summaries. An in-flight reply based on pre-edit context is discarded.

This is logical deletion, not secure erasure of disk pages or backups. Opaque
IDs remain reserved. Independent messages, task records and any copies made
outside the store are not edited. Use fictional data until real access control,
retention and migration have been verified.

## Implemented: local task journal

`src/journal.mjs` stores events for one trusted local owner in SQLite. Each
event has a sequence, task ID, project, actor, resulting status and text.
The last event for a task determines what can happen next. A reader can
resume from a known sequence. Each transition reads and writes under one
short write transaction; the worker runs outside that transaction.

```text
owner submits → queued → brain → assigned → implementer → proposed → reviewer
                                                                     ├─ fail → rejected
                                                                     └─ pass → decision
                                                                               ├─ accepted
                                                                               └─ declined
```

- A retry with the same task ID, project and request returns existing progress.
  Changing the payload requires a new ID.
- Each role claims work before acting. Its `running` event sequence identifies
  the attempt. Only that attempt can finish. Missing capacity records a hold.
- A restart cannot tell whether a worker already performed an external action.
  A `running` task stays claimed. Do not reclaim it on a timer. A future
  reconciler must check the destination for a receipt or ask the owner if
  the outcome is uncertain. No automatic retry or claim of exactly-once delivery.
- The decision names the reviewed event. Acceptance is a record of intent,
  not an instruction to deploy. No external action is wired up.

This is an in-process interface. Role labels are not credentials, and the
journal is not a network API. The demo uses separate processes for the roles,
but does not establish a security boundary between them.

## Runtime boundary

`pi-probe.mjs` checks the [Pi RPC protocol](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc.md)
with a fresh working directory, home and agent directory, no inherited credentials,
offline startup, and tools, local resources and session persistence disabled.
It sends only `get_state`, checks the correlated response for an idle, empty
session and removes the temporary directory. This requires a trusted executable;
it is not an OS sandbox. It does **not** test a provider or send conversation
data. The terminal uses a deterministic responder in its place.

## Target architecture

```text
phone / desktop ── authenticated conversation service ── private history and decisions
                                │
                    policy and resource checks
                                │
                       scoped task handoff
                                │
                   project brain + project memory
                                │
                    isolated workers via adapters
```

Steward owns task identity, conversation history and permissions. Pi is the
first planned runtime. An adapter receives a scoped assignment, allowed tools,
role, model, effort and budget. It emits progress, evidence and a terminal
outcome or a typed stop (quota, authentication, permission or uncertain
execution). Model output may suggest a task but cannot create authority.

Project brains can split independent work among temporary specialists. A
reviewer should see the requirement, proposed change and test artifacts in
a fresh context. An independent policy check binds the reviewer to a different
worker identity. Cross-project requests must be authorized at both ends.

The main conversation has reserved capacity. Route new eligible work using
role preferences, priority, measured quality and conservative quota estimates.
Enforce a zero-additional-spend default. Defer a task rather than quietly
changing its assigned provider. Keep real routing tables outside this repository.

## Roadmap

The first adoption target is the owner's daily conversation. Keep the existing
interface and coordinator running while testing in isolation. Before a switch,
verify a live turn, restart and recall, a scoped delegation and a declined
review end to end, with a rollback path. History import and recurring work
are separate opt-in decisions, never side effects of starting a chat.

1. **Offline delegation (implemented).** Exercise restart, duplicate request,
   quota hold, review and owner decision with fictional workers.
2. **Pi adapter (handshake only).** Next, use an explicitly authorized
   subscription on a fictional fixture. Verify the assigned model, denied
   tools, quota stops and interrupted actions without retry or fallback.
3. **Continuous chat (local slice implemented).** Tests force compaction
   mid-task and restart; two local clients see the same history and one pending
   decision. Add authenticated device sync and verify live chat continuity
   across runtime changes before considering daily use.
4. **Project pilot.** Add scoped worker identities, configurable role/model
   policies, receipts and recovery. Run a failing test in a disposable checkout,
   have another worker review the patch, and prove a decline prevents application.
5. **Native iOS.** Start with the same conversation, live task progress and
   decision inbox. Repeat the pilot from a phone, including offline resend.
   Then add voice, rich cards, direct project chat, sharing and widgets.
6. **Personal memory and initiative.** Extend the explicit owner-only records
   to authorized sources and project scopes. Connect related entities, flag
   conflicts and propagate edits and deletions into derived records. Separate
   proactive suggestions from approved work. Expose memory and resource controls.
7. **Opt-in migration.** Compare results and costs in one real project first.
   Move projects individually with a rollback path. Keep exactly one active
   coordinator for any recurring work throughout a handoff.
