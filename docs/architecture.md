# One conversation, many projects

The owner should be able to say “fix the shipping bug”, close the phone and
ask about something else on a computer. The project gets the task, not a
copy of the owner's entire conversation. The owner can inspect the evidence
before deciding what happens to the proposed change.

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

1. **Offline delegation (here).** Exercise restart, duplicate request, quota
   hold, review and owner decision with fictional workers.
2. **Pi adapter.** Prove an isolated handshake without credentials, then use
   an explicitly authorized subscription on a fixture. Verify that denied
   tools, quota stops and interrupted actions cannot silently fall back.
3. **Continuous chat.** Add authenticated device sync, independent transcript
   and task storage, and rolling summaries tied to source ranges. Force
   compaction mid-task and restart; confirm both clients see the same history
   and pending decision exactly once.
4. **Project pilot.** Add scoped worker identities, configurable role/model
   policies, receipts and recovery. Run a failing test in a disposable checkout,
   have another worker review the patch, and prove a decline prevents application.
5. **Native iOS.** Start with the same conversation, live task progress and
   decision inbox. Repeat the pilot from a phone, including offline resend.
   Then add voice, rich cards, direct project chat, sharing and widgets.
6. **Personal memory and initiative.** Index only authorized sources locally.
   Date and cite facts, label inferences, connect related entities, flag conflicts
   and propagate edits and deletions into summaries, graphs and search. Separate
   proactive suggestions from approved work. Expose memory and resource controls.
7. **Opt-in migration.** Compare results and costs in one real project first.
   Move projects individually with a rollback path. Keep exactly one active
   coordinator for any recurring work throughout a handoff.
