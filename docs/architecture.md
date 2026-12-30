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

- The first writer records `live` or `offline`, not the SDK path or spending
  confirmation. The terminal refuses to switch modes or adopt an unmarked
  nonempty transcript. A local `--view` client opens SQLite read-only, without
  schema setup or compaction. Its initial previews and cursor are one snapshot;
  it polls subsequent changes while idle. This is not remote device sync.
- `--status [owner-number]` returns only local sequence numbers and an outcome.
  An input can commit before its answer. An answer can commit before the terminal
  displays it. EOF during an asynchronous response must not redraw the closed
  input; finish submitted lines, but stop buffered work on cancellation or a
  typed stop. Never infer provider success from process exit or terminal text.
- `send(clientId, text, respond)` commits the owner's message before calling
  `respond` outside the transaction. It receives the bounded snapshot and
  complete current text. A live input over 32,000 UTF-16 units stays in local
  history with a permission stop instead of sending a truncated question.
  A reply references its input sequence, even if another client spoke first.
  A stable opaque ID with identical text returns the original exchange; any
  other reuse fails. A crash can leave an unanswered message. Reopening shows
  it, never replays it. `/resolve N` explicitly closes an unanswered input
  with an uncertain stop and fences late results. The adapter can return a
  typed stop (`permission`, `quota`, `authentication`, `uncertain`). Unexpected
  failures record only `uncertain`, never raw diagnostics. There is no provider
  fallback.
- `sync(cursor)` projects up to 100 changes in committed order, including
  events written by standalone journal processes. Start at zero, apply by
  message sequence, memory ID or event sequence and save the last cursor.
  Updates supersede earlier versions; cursors may have gaps. Apply message
  tombstones (`text: null`) and memory deletions (`deleted: true`) by ID.
- For reconnects, `syncPage(bookmark)` reads a page and its `more` indicator
  in one transaction. Save the **returned** bookmark only after applying the
  page. It names the last delivered cursor, not the head of the backlog.
  Unlike a bare cursor, it identifies the update stream. Each verified snapshot
  gets a new stream so an old position cannot silently skip changes on a
  restored branch. A bookmark is not authentication or a device credential.
  The terminal uses `resume()` for a fresh preview, or `--view BOOKMARK` to
  catch up before following. Neither path stores per-device state on disk.
- The task inbox always uses journal evidence, not transcript text.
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
snapshot. At turn time, up to eight literal query terms retrieve four ranked
excerpts outside the tail (up to 480 units each). Up to six of the 12 memory
slots favor related entries over recency. Recall reads the current FTS indexes;
it does not create another persistent copy. A single oversized message is
clipped only in the preview. These are deterministic excerpts, not a semantic
summary or a model token budget.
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
outside the store are not edited. Limit the [local pilot](terminal.md) to
non-sensitive conversations on a trusted account and protected disk.
`node snapshot.mjs` creates a verified copy, not an encrypted backup service.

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
data. The terminal defaults to a deterministic responder.

### Live conversational adapter

`src/pi.mjs` starts one disposable Node process per turn. Only the trusted
Pi SDK entry point and the assigned profile are configured. The child has a
temporary working directory and home, a minimal environment without API keys,
no terminal and no database handle. IPC carries the request and final response.
The Pi SDK handles the existing sign-in; Steward does not resolve credentials.
Use a trusted installation and profile. Like the probe, this is not a sandbox.

`src/pi-model.mjs` uses `ModelRuntime.complete`, not an agent loop. It selects
the built-in physical `openai-codex/gpt-6.3-astra` model, requires subscription
access and Max support, then checks the resolved ChatGPT endpoint, effort,
model, tools, persistence and service tier before sending. No custom catalogs,
agent tools, Pi session, automatic retry, WebSocket fallback or second provider.
Only completed text is committed. Hidden reasoning, diagnostics and partials
are discarded. Historical material is labeled reference data, never parsed as
commands. Neither a model reply nor an interrupted turn can enqueue work.

The child has a five-minute deadline. Cancellation, a lost process or an
ambiguous result stops the live terminal without consuming queued lines. A
restart loads only Steward data. `pi-check.mjs` is prompt-free by default;
its opt-in check uses a disposable database and two model requests separated
by offline compactions, closure and reopening, then checks two fictional IDs.
Normal tests exercise that path with a synthetic SDK, not a provider account.
The subscription check does **not** prove a remaining allowance or disabled
paid credits. The owner must verify those account controls before opting in.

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
first chat runtime. A project adapter will receive a scoped assignment, allowed tools,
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

See the [phased product roadmap](roadmap.md) and [adoption gates](readiness.md).
The first adoption target is the owner's daily conversation. Keep the existing
interface and coordinator running while testing in isolation. Before a switch,
verify a live turn, restart and recall, a scoped delegation and a declined
review end to end, with a rollback path. History import and recurring work
are separate opt-in decisions, never side effects of starting a chat.

1. **Offline delegation (implemented).** Exercise restart, duplicate request,
   quota hold, review and owner decision with fictional workers.
2. **Pi adapter (opt-in chat only).** Verify the subscription on a fictional
   fixture after checking account spending controls. Keep workers separate;
   exercise denied tools, quota stops and interruptions without fallback.
3. **Continuous chat (local slice implemented).** Tests force compaction
   mid-task and restart; two local clients see the same history and one pending
   decision. Verify live continuity on the desktop first. Authenticated device
   sync is a separate gate before remote use.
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
