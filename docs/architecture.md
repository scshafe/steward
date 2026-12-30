# One conversation, many projects

The owner should be able to say “fix the shipping bug”, close the phone and
ask about something else on a computer. The project gets the task, not a
copy of the owner's entire conversation. The owner can inspect the evidence
before deciding what happens to the proposed change.

## Implemented: local owner conversation

`chat.mjs` opens one `conversation.sqlite` in an owner-only directory. One
writer and local read-only companions can share it. `src/conversation.mjs` owns the transcript,
search and owner memory; the journal below owns the task lifecycle. The tables
share a database so a change and its notification commit together. This is a
trusted local prototype, **not** authentication or a shared filesystem protocol.
Don't give the database to a project, runtime or remote device.

- Before opening the conversation, a desktop writer acquires `BEGIN IMMEDIATE`
  on a separate empty `conversation.sqlite.writer` file. The OS releases the
  lock on close or death. File existence, age and process IDs never establish
  ownership. Never unlink an active lock. Read-only companions and status checks
  do not need that lock. This coordinates cooperating terminals on one local
  filesystem; it is neither identity verification nor a distributed lease.
- The first writer records `live` or `offline`, not the SDK path or spending
  confirmation. The terminal refuses to switch modes or adopt an unmarked
  nonempty transcript. A local `--view` client opens SQLite read-only, without
  schema setup or compaction. Its initial previews and cursor are one snapshot;
  it polls subsequent changes while idle. This is not remote device sync.
- `--status [owner-number]` returns local sequence numbers and non-content
  execution and erasure evidence. The owner row and unique `replyTo` edge
  survive text erasure. A known stop category is retained in `erased_stops`
  when its text is deleted; unknown legacy stops stay unspecified. A tombstone
  never releases a pending turn. Only an actual reply or explicit resolution
  does so.
  An input can commit before its answer. An answer can commit before the terminal
  displays it. EOF during an asynchronous response must not redraw the closed
  input; finish submitted lines, but stop buffered work on cancellation or a
  typed stop. Quit and stop paths close readline, pause input and clean up
  polling and signal handlers before closing the database and writer lock.
  Never infer provider success from process exit or terminal text.
- `--resume-live` is an existing-store-only live writer with the same profile,
  billing checks and turn policy as `--live`. It starts with `/privacy` data
  instead of transcript or journal previews. `--privacy` itself is read-only,
  credential-free, and never opens a live session. It reports local checkpoint
  agreement, not independent freshness or identity.
- `--sharing [message-number]` and `/sharing` check either side of a turn.
  The outcome, current eligibility and linked memory IDs are read together in
  one transaction using the same source view as model context. This is neither
  an authorization change nor evidence of past disclosure or future selection.
- `send(clientId, text, respond)` commits the owner's message before calling
  `respond` outside the transaction. It receives the bounded snapshot and
  complete current text. A live input over 32,000 UTF-16 units stays in local
  history with a permission stop instead of sending a truncated question.
  Stable IDs are checked before admission. An identical duplicate returns the
  original input and any reply; conflicting reuse fails. In that same short
  write transaction a new ID is refused if an unanswered input exists. No
  waiting queue is created. Future authenticated clients must submit through
  this check, not run independent runtimes or retry on disconnect. Reopening
  never replays work. `/resolve N` explicitly closes an unanswered input
  with an uncertain stop and fences late results. The adapter can return a
  typed stop (`permission`, `quota`, `authentication`, `uncertain`). Unexpected
  failures record only `uncertain`, never raw diagnostics. There is no provider
  fallback.
- A new live handoff inserts an `effects` row in the admission transaction,
  before calling the runtime. A local pre-dispatch size refusal has none.
  Trusted chat completion records separate `effect_evidence` only for that
  invocation. Post-handoff stops are conservatively unresolved. A claim in
  model text cannot settle a delegated effect. Erasure and `/resolve` change
  neither the admission nor its evidence. No past evidence is invented for
  older transcripts. `--privacy` separates open effects from unanswered turns,
  running claims and owner turns without a tracking record. `--effects [ID]`
  inspects non-content records. No terminal command clears an effect.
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
- `/compose` assigns a per-draft label for preview or cancellation. The preview
  issues a fresh submission label. Additional text invalidates that review.
  A confirmed draft goes directly to `send`, never through the command parser.
  EOF and cancellation discard any unconfirmed draft. This protects composition,
  not arbitrary input pasted at the normal command prompt.
- The terminal's explicit `/delegate ID project brief` submits just those three
  fields. Text in a reply, retrieved history, memory or summary is never parsed
  as a command. No automatic dispatch, policy change or deployment follows.

### Working context, search and memory

Local storage is not permission to include text in a model request. A live
request gets the current validated input and a projection of **eligible**
prior sources. `context_turns` records a scope only in the same transaction as
an accepted assistant reply. The `context_sources` view requires both halves
to remain intact. Historical rows predating this policy receive no implicit
grants. Offline grants cannot be used in a live snapshot.

- Oversized input stops locally before snapshot construction. Authentication,
  permission, capacity and uncertain stops get no grant. An unanswered input
  is visible to its own invocation only; resolution does not authorize sharing.
  This does not prove an interrupted request never reached the provider.
- Recent history, excerpt source rows, full-text matches and both relevant
  and recent memories use the same scope and source check. A memory follows
  its current citation. Erasing either half revokes eligibility for the pair.
  `/unshare N` deletes the live grant without erasing either message. It
  advances the recovery checkpoint and publishes a coalesced, content-free
  `sharingChanged: true` marker in `syncPage`. Its edit cursor fences in-flight
  replies based on the previous context. Companions should refresh `/privacy`
  or `/sharing N` rather than infer which sources changed. No stored material
  is re-sent to announce a grant change. Local inspection, search, recovery
  and owner-only sync are independent.
- A live snapshot excludes journal data. The worker also checks live scope and
  lists allowed reference fields explicitly. This is provenance filtering,
  not detection of material a user independently retypes as a new message.

`src/context.mjs` compacts on append. When the tail exceeds 16 messages or
8,000 UTF-16 units it records the older prefix as a disjoint range, leaving
about half the budget for new messages. At read time the last three ranges
produce eligible excerpts (up to 1,024 units each); old cached text is never
trusted. The snapshot also includes recent messages and up to 12 cited memory
previews. Only the local display and offline responder see task statuses.
At turn time, up to eight literal query terms retrieve four ranked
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

### Recovery without restoring consent

A live archive and its history cannot establish whether later erasures,
corrections, revocations, sends or decisions exist. `src/recovery.mjs` uses a
single, separately stored checkpoint instead of keeping a second history of
those changes. For directory `STORE`, the sibling SQLite file `STORE.recovery`
contains one random revision and two local file identities (device and inode).
There are no prompts, text hashes, memory contents or lists of deleted IDs in
that ledger. Both the store and its parent must be private. Offline stores
cannot switch to live and do not need a ledger.

- The primary records its matching revision and whether it is an archive.
  The live writer and standalone journal attach the ledger. Temporary triggers
  advance both revisions on every published update and context grant change,
  including the input **before** runtime invocation. Persistent guards reject
  ordinary writes without the attachment. Use on-disk SQLite rollback journals
  with `synchronous=FULL`, not WAL, for atomic [multi-file transactions](https://sqlite.org/lang_attach.html).
- Before live use, require a matching primary, revision and ledger. Check again
  in the admission transaction. Missing, copied or unmarked legacy live stores
  cannot silently initialize a new ledger. A new live store needs a new path.
- Snapshotting marks the copy as an archive, removes live grants and starts a
  fresh bookmark stream. No ledger is exported. Copies of archives stay closed.
  Only `snapshot.mjs --restore` under the writer lock can replace a **missing**
  primary from a grant-free archive matching the surviving ledger. Reject
  unresolved running task claims. Publish closed, then recheck and atomically
  bind the replacement to a new revision. An interruption cannot publish live
  grants. Unanswered turns, including erased ones, still block admission.
- This is a conservative local recovery rule, not a rollback-resistant trust
  service. There is no stale-copy override or automatic merge. A changed file
  identity can cause a safe refusal. File identities do not authenticate the
  owner or detect in-place rollback of **both** databases, a filesystem image
  rollback, malicious editing or every storage failure. Keep the ledger outside
  archive and restore sets. Independent encrypted recovery and an independently
  trusted freshness record remain prerequisites for sensitive use.

See the [owner isolation and protected recovery proposal](owner-protection.md)
for the separate trust domains, recovery objectives and executable fictional
rollback drill. No independent witness or encrypted backup mode is wired into
the terminal.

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
- The [fictional reconciliation drill](protection-contracts.md#4-durable-effect-reconciliation)
  admits at most one simulated action per claim. A task with an unresolved
  effect cannot advance on a worker report. A bound destination receipt can
  reconcile an effect, but cannot itself complete a role or authorize a retry.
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
