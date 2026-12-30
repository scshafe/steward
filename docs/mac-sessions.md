# A Mac window is not a session lease

**Design, not a service or integration.** [M1](../apps/macos/README.md) has
only invented events in memory. The [M2 Swift rehearsal](../apps/macos/REHEARSAL.md)
now drives the Development lab in that window. The [one-session plan](development-session.md)
separates this from a process-isolated Linux drill and a future approved handoff.
No network dependency, SSH, account discovery, Tailscale configuration, change
to a running terminal or permission for a live adapter follows from this design.

```text
Mac: one session projection + unsent draft, independent of any window
     Chat       Terminal transcript       Split + activity
            ↕ authenticated reads/subscription; separate typed submissions
Host: session manager → ordered event journal + submission/effect receipts
       ├─ personal: Steward history, decisions and policy → replaceable runtime
       └─ project: per-project authority → one owned Pi session and event adapter
```

The laptop draws, edits, caches within policy and resumes. No model, worker,
provider credential, background server or always-on terminal belongs there.
Losing a subscriber must never close an agent’s stdin, terminate work, reset
policy, grant another writer or acknowledge a decision. Work can continue
without a client only within its original budget and scope. If it requires a
new decision, hold it. Power loss on the host is **not** a guarantee that a
process keeps running.

## What the installed Pi interfaces support

Reviewed `@earendil-works/pi-coding-agent` **1.12.0** documentation and examples
without starting, probing, attaching to or reading a real session. Relevant
package files: `docs/sdk.md`, `examples/sdk/11-sessions.ts`, `docs/session-format.md`,
`docs/rpc.md`, `docs/rpc-commands.md`, `docs/json.md`, `examples/rpc-client.ts`.
Recheck the selected release before integration.

- SDK: `createAgentSession` creates a runtime. `session.subscribe` must be
  installed before prompting and rebound after replacement. `SessionManager`
  owns a persistent entry tree and current leaf, or can be in memory. Opening
  a session **file** is not joining the current process. Older files can be
  migrated when opened. Do not open live stores even as an inspection shortcut.
  The [offline 1.12.0 reproduction](offline-pi.md) confirmed that `branch()`
  can change the active leaf without appending anything. Reopening selected
  the final stored entry instead. Require an independently bound active leaf,
  explicit selection and full projected-context parity before any handoff.
  Resource discovery, extensions, tools and automatic behavior require explicit
  restriction. The SDK is not itself an isolation boundary.
- RPC: a manager may own a **new** long-lived child, draining UTF-8 stdout on
  LF boundaries (optional CR before LF, not Unicode line separators), honoring
  backpressure and keeping diagnostics separate. `RpcClient` is an available
  Node-side wrapper. Closing stdin begins shutdown. The Mac should never own
  these pipes. `get_state`, `get_messages`, `get_entries` and `get_tree` inspect
  that controlled session, not every terminal on a host. No documented RPC
  command attaches a new controller to an arbitrary interactive Pi process.
- Command IDs correlate responses, **not** durable submission receipts. Prompt
  dispositions `started`, `queued` and `handled` do not prove completion.
  A handled command need not start a run. Events generally lack command IDs;
  serialize admission per session, subscribe first and bind server-side run
  IDs. `message_update` text deltas are provisional, keyed by message and
  content index. `message_end.message` replaces the provisional rendering.
  `tool_execution_start/update/end` share a `toolCallId`; partial output is not
  always append-only. Final outcome, errors and aborts must be checked.
  `agent_end` can precede follow-up work; `agent_settled` indicates quiescence,
  **not** execution success or independent evidence of an external effect.
- Pi may expand slash commands and templates or retry after failure or overflow.
  A bare `prompt` and `set_auto_retry(false)` are insufficient safety controls.
  Deny unapproved extensions, command expansion, tool access, compaction retry,
  alternate models, payment and queued work outside the adapter too. Typed
  stops stay stopped. Do not forward private reasoning, raw child records,
  arbitrary HTML, local paths, environment, secrets or unrestricted tool output
  to a screen, log or cache. Map only authorized, size-bounded fields.

## Who owns the writer?

| Source | Authority | Reconnect or restart |
| --- | --- | --- |
| Personal | Steward's journal, grants, receipts and recovery controls. Pi is replaceable. | Resume the Steward stream. Rebuild allowed runtime context, never replay an interrupted prompt or overwrite Steward history with a Pi file. |
| New managed project | A separately isolated project manager owns exactly one allowlisted Pi runtime, the project session tree and an event projection. Prefer a restricted SDK worker; evaluate RPC as a child boundary when its controls suffice. | Rejoin the manager's journal. On restart prove prior ownership ended, recover the exact session ID and branch and reconcile in-flight work before any new invocation. |
| Existing interactive Pi or another manager | Its existing controller. No assumption of public discovery, authentication or compatible policy. | Leave it alone. A future owner-approved read-only export or controller-published mirror is distinct from control. No file tailing, terminal injection, `continueRecent`, relaunch, copied profile or automatic takeover. |

Only after explicit independent coordination could a project switch controllers:
quiesce via the old owner, identify the exact branch and outstanding effects,
verify closure and revoke old access at the enforcement boundary, transfer a
fenced epoch, then admit a new writer. No proof means no activation. A timeout,
PID check or lockfile on one machine is not a distributed fence. A stale or
orphaned child must be unable to act, not merely unable to insert new events.
One durable admission lane per session, conditional head/version and unique
operation IDs; many readers, one active composing lease per session/device,
view-local selection and coordinated drafts for future windows. Serialize
conflicting resource effects across sessions, not just writes in one tab.

## M2: a deterministic link and restart rehearsal

**The following is the proposed client contract, not Pi wire protocol.**
The rehearsal covers versioned handoff, read recovery, provisional content,
per-window anchors, separate history grants and simulated controller loss.
It does not implement authentication, encrypted storage, full snapshot recovery,
network monitoring, timers, OS window restoration or a persistent host.

1. Locally restore the window, scoped draft, reading anchor, permitted cache,
   and separate pending receipts. Display last confirmed sync, not a false
   connected state. Connection, writer authority, execution and receipt status
   are independent. Hide content when authority or freshness cannot be verified.
2. Bind identity, owner/project domain, session, branch, stream incarnation and
   epoch. Use a fresh challenge and authenticated channel. Exchange capabilities
   and a bounded high-water mark. Never use bookmarks as credentials. A wake,
   path change or timer can start **one** read reconnection with bounded,
   jittered backoff; cancel stale connections and ignore late callbacks. These
   are transport reads only, never model calls or submission retries. Denial,
   wrong identity or conflicting freshness stops automatic recovery.
3. `Resume(after: lastApplied)` pages ordered envelopes with monotonically
   increasing per-stream `seq`, stable `eventID`, type, version and safe payload.
   Include text deltas and replacements, complete messages, tool lifecycle,
   redactions, sharing changes, proposals, decisions, stops and effect updates.
   Freeze the initial authorized head so continuous publication cannot starve
   the window. Apply every page contiguously into the tail, requiring fresh
   grants and a current revocation watermark covering the advertised head.
   Withhold history until every promised erasure sequence is verified; a later
   mark does not excuse an earlier one. Persist the bounded set across status
   reads and restart. Overflow requires verified resynchronization, not eviction.
   A lagging viewer cannot submit. Backpressure slow clients independently of the child. Batch
   provisional deltas; preserve authoritative final records and gap detection.
4. Atomically commit the new projection, tombstones and **last contiguous
   applied sequence** before acknowledging. Ignore known duplicate deliveries;
   on conflicting IDs, gaps, reset or lost retention window, pause and obtain
   a verified current snapshot with a matching boundary, then replay forward.
   Never advance to an advertised head without applying it. Invalidate stale
   cached excerpts, notifications and search results before revealing content.
   Preserve unsent drafts and unmatched receipts independently. A newly
   authenticated view must not turn a fork or restore into an implicit resume.
5. Before explicit Send, persist a stable submission ID, session scope, expected
   head and immutable draft version. Retire that version and create a new
   editable draft atomically with the receipt, before transport. A callback
   for submission A cannot read, overwrite or resend later draft B. Separate
   `unsent`, `submitting`, `accepted`,
   `settled`, `rejected` and `unknown`. Once dispatch is possible, never return
   that draft to an automatic outbox. On disconnect, loss of response or crash,
   inspect `Status(id)` read-only. A missing result is not proof of non-delivery.
   Show attention and block repeat/conflicting actions until reconciled. Keep
   `/resolve`, erasure, sharing changes, chat completion and independent effect
   settlement distinct. No implicit steer, follow-up or resend on wake.
6. Host restart: re-establish independent freshness, fence stale authorities,
   recover the event journal and receipt index before admitting work. If work
   may have escaped the boundary, record uncertainty. Inspect the destination
   for authoritative evidence, not model text. Preserve unrelated safe chat
   where policy allows. Never reconstruct tools by executing historical text.

**Privacy decision still needed:** propose per-domain authenticated local
encryption, device-bound keys, short bounded cache or no history cache,
separate draft lifetime, no synced backups or content notifications by default,
lock-screen concealment and verified purge on revocation. Offline revocation
cannot be instantaneous; default to withholding protected cached history without
current proof. Local draft-only access still needs an owner-approved lock and
expiry policy. M2 uses disposable invented data only, not actual key provisioning.

**Acceptance:** simulate Wi-Fi loss, sleep/wake, private-network disappearance,
closed window, full client relaunch, host restart while disconnected, two
windows, lease loss, old-epoch traffic, duplicate and missing pages, interrupted
snapshot, deleted content, lost acknowledgement and streaming tool updates.
Require final projection equality to authorized replay, no dropped drafts, no
stale disclosure, one active writer, zero automatic submissions and zero repeat
effects. Keep the Mac responsive throughout. These are targets, not results.

## A real terminal is a different feature

M1 Terminal is a selectable structured log, not a PTY. For an eventual shell,
compare an audited native terminal emulator with launching a separate system
terminal for an explicitly authorized console. A persistent PTY needs its own
host supervisor, authenticated viewer/input lease, dimensions, flow control,
scrollback and escape-sequence policy (including clipboard, file transfer and
links). Never replay keystrokes after a gap. Screen state is neither an event
ledger nor a conversation. Do not multiplex shell input onto Pi RPC or screen-
scrape the incumbent. **Recommendation:** defer until a concrete interactive
workflow cannot be met by the structured transcript.

[Protection contracts](protection-contracts.md), [known recovery limits](readiness.md),
owner isolation, account controls, budget enforcement and explicit owner and
coordinator review remain prerequisites for protected live use. This proposal
neither starts a backend nor modifies the terminal pilot or the coordinator.
