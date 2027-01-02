# Next milestone: develop Steward through Steward

**Scope: one existing Pi development conversation, one project, one owner.**
The Mac is a client; the Arch host owns execution. A Mac client update is not a
Pi upgrade. No personal-history import, fleet work, new coordinator, general
shell, cross-project access, billing change or iOS dependency. The incumbent
remains the primary assistant and sole operational coordinator.

**Exit test:** the owner recognizes the exact conversation, asks for one
approved repository change from the native app, sees structured progress,
closes the app during a check, installs a reviewed client update, sees the
missed result exactly once and continues in that conversation. Deliberately
fail a candidate and recover using the previous client. Compare history,
current Pi leaf, Git worktree, tool outcomes, draft and operation receipts.
A provider or tool action is never part of a launch, health check or reconnect.
Use the [workspace and replacement checklist](workspace-acceptance.md) to
separate what the offline exercises prove from the live exit test.

## What exists now

The [desktop implementation](desktop-wire.md) adds a separate persistent
manager, worker, restricted gateway, handoff verifier and native client.
The preview uses that client's state machine offline. Deployment, active
conversation parity, witnessed recovery and the live exit test remain gates.

1. **Native rehearsal.** `apps/macos/Sources/StewardCore/DevelopmentExercise.swift`
   puts `SessionReplica` behind **Development lab**. Chat, Terminal and Split
   use its projected rows, composer, receipts and anchors. A deterministic clock
   advances fictional work independent of the selected sidebar row. Withhold
   history, drop the next acknowledgement, type B while A is outstanding and
   replace the reader. [Review steps](../apps/macos/README.md). This simulator
   lives in memory and ends with the app. The owner verified a temporary
   preview at `c2cbf44` only. See [native evidence](readiness.md#mac-review-boundary).
2. **Independent host process drill.** `fixtures/development-manager.mjs` uses a
   private temporary SQLite database, an OS-backed controller lock, a clean-close
   marker, epoch, ordered events and durable fictional operations. It accepts
   only the prescribed invented handoff. A crash leaves inspection only. No
   stale reset or live activation exists. `test/development-manager.test.mjs`
   tests duplicate and rejected operations, old and competing clients, rollback,
   exclusive ownership, restart and actual process exit with work open.
3. **Cross-runtime drill.** Linux `DevelopmentPipeTests` drives an independent
   Node child over local pipes. A Swift reader submits A, loses the reply,
   checkpoints B and is discarded. With no reader the driver advances the
   fake host clock. An incompatible checkpoint open fails. A version-1 read-only
   connection replaces version 2 and resumes in pages; one owner event, tool
   result and final answer converge with B intact. These are simulated protocol
   versions, not two installed app binaries. EOF terminates the test harness,
   **not** the design for the future service. No Mac app launches this child.
4. **[Isolated Pi SDK drill](offline-pi.md).** Three disposable Linux processes,
   one invented tree, fake inference only. Confirms active-leaf divergence,
   explicit restoration, reader replacement, stale writer refusal and a
   post-loss hold. The SDK drill is separate from the client/host pipe.
5. **[Fictional host-exercise candidate](host-candidate.md).** New invented
   sessions only. Distinct manager, fake SDK worker and current/rollback reader
   processes; fixed descriptors and no listener. Offline checks cover 14
   deterministic cases. No supervisor, immutable staging or OS identity setup.
6. **[Desktop SDK path](desktop-wire.md#isolated-multi-turn-sdk-check).**
   Pi's HTML export and JSONL, frozen workspace and runtime measurements,
   read-only first open, startup-bound signed activation, separately isolated
   file tools, direct broker receipts, in-turn threshold compaction, exact
   descendant restoration and a lost completion after a verified edit.
   The admission and receipt path is the desktop implementation;
   inference, authority, transport and custody are still lab-only.

```sh
node --test test/development-manager.test.mjs
cd apps/macos
swift test --filter DevelopmentTests
# Linux only, with Node 24 and this full checkout:
swift test --filter DevelopmentPipeTests
```

The exercises do not establish a live deployment or protected storage.
Fixture leases, grants and evidence are invented. The manager models one
local writer, not distributed fencing.
The tests do not establish custody of any real session.

## Sequence and gates

### D1. Finish the client boundary and independent review

- Keep the original M1 design point, verified Mac preview and subsequent
  builds distinct. Each further Mac test requires approval. Validate late
  callbacks, replacement, rejection recovery and disclosure withdrawal across
  search, copy, inspector, text selection and accessibility.
- The four original findings against `6a9313b` were retested at `c2cbf44`,
  with additional findings. See the [regression and retest matrix](../apps/macos/REHEARSAL.md#independent-review-matrix).
  Independent Linux review at `08a9622` closed areas 1–7 within the fixture.
  Area 8 and the follow-up erasure, ownership and action-generation regressions
  need independent retest. This does not extend the pinned native evidence.
- Before real text: one serialized, device-local model owner, bounded off-main
  cache, private encrypted draft and receipt journal, lock and revocation tests.
  Default to no persistent transcript on the Mac. Do not reuse the plaintext
  scratch format. Keep separate window anchors and one composing lease. Refuse
  incompatible cache versions without writing. Use an authenticated snapshot
  for gaps; the current rehearsal stops on conflicts instead.

### D2. Isolated host adapter, still fictional

Proposed topology, not configured infrastructure:

```text
Steward.app  ── device + owner authenticated stream ── project gateway
     │                                              │
 local draft / cursor                       typed read or submit
                                                    │
                                 Arch session manager + receipt journal
                                                    │
                                     one fenced SDK/RPC worker
                                                    │
                                     one approved workspace
```

- Use an owner-reviewed installed release, not a process started from the
  mutable worktree or a client terminal. OpenCode coordinates separate host
  identities, supervisor, storage, network policy and service lifecycle. Start
  with a disposable profile without credentials, fake model and no real tools.
  Only isolated offline testing was approved. No paid or live probe.
- Prefer a restricted Pi SDK worker in a dedicated process so admission policy,
  resource loading, retry controls and event subscriptions are explicit. RPC is
  an alternative only for a newly owned child. Neither is an attach protocol.
  Subscribe before invoking; bind one in-flight run, Pi branch and operation.
  Map safe text deltas, tool start/update/end, compaction boundaries, typed
  stops and final messages. Replace provisional text with the final message.
  No thought stream, arbitrary SDK records, credentials or raw environment.
  A prompt response means acceptance, not completion. `agent_settled` is not
  effect evidence. See [Pi lifecycle analysis](mac-sessions.md).
- Preserve the approved development agent's effective capabilities, project
  identity, policy, model and effort; never grant the disposable personal chat
  adapter development tools. Require the exact subscription route and no
  retries, fallbacks or extra spending. Refuse unapproved slash-command or
  template expansion. UI Terminal is still a transcript, not shell access.
- Prove that a detached client does not own the pipes, service lifetime or
  controller lease. A supervised restart must first fence any old child at the
  tool/provider boundary. No automatic resume of an interrupted action, even
  after an OS lock is released. Keep effects and conversational closure separate.

### D3. Authenticated read-only pilot, then explicit submission

1. OpenCode proposes an owner-approved private path, no public listener. Use
   authenticated TLS with independently verified server and device identities,
   fresh owner authorization and revocable, short-lived, project/session-scoped
   channels. The private network is routing, not authentication. A device key
   belongs in platform-protected storage; no provider profile on the Mac.
   Review key enrollment, loss, revocation and audit before provisioning.
2. Negotiate protocol and capabilities. `Hello` binds domain, project, session,
   Pi branch, stream incarnation, writer epoch and challenge. `Resume(after)`
   returns bounded ordered pages then a tail at the same boundary. Each change
   has monotonic sequence, immutable identity, kind and versioned payload.
   Bind updates to run/message/tool IDs. Acknowledge only after applying events,
   revocations, receipts, draft and cursor atomically. Coalesce wake and network
   notifications into one read. Reconnect with bounded transport backoff only;
   never reissue work. Stale callbacks, epoch regression and scope mismatches
   stop disclosure. Do not block the worker on a slow viewer.
3. Authorize **authenticated live reads** separately. Start with synthetic data
   and least access. A read session never gains submit rights by reconnecting.
   No read of the current Pi process/files is implied. Require independent
   privacy and recovery review before any real project content is exposed.
4. On explicit Send, atomically retire draft A, save its immutable admission
   and start B. Bind operation ID, authority epoch, project, branch, head,
   policy, version and request. The manager serializes admissions, validates
   authority at the effect boundary, binds every mutation to its reservation,
   and commits input plus receipt before invocation. Stable duplicates return
   the existing outcome; conflicting reuse fails. Persist definite pre-permit
   rejections. Look up the full original admission, not merely the UUID. A
   final denial can offer separately authorized text recovery into a new,
   empty draft, never an automatic resend. A lost response or absent record
   remains uncertain; neither recreates A nor overwrites B. A new lease or
   client build is not evidence that the operation failed.
5. Obtain separate decisions for **provider invocation** and **scoped external
   writes**. Specify repository, worktree, allowed commands, network, review,
   commits, pushes and PR authority individually. Verify the outstanding
   [recovery, rejection-receipt and reservation-binding gates](readiness.md).
   Never use the held historical request as a test. Any pilot uses a fresh
   explicitly authorized task in a disposable development session first.

### D4. Controlled transition of the exact conversation — not authorized

**Same logical Pi session is the target; identical live process state is not
promised.** There is no supported arbitrary attachment to the current terminal.
Prefer an existing controller's supported authenticated bridge if independently
verified. Otherwise require a planned idle handoff. Do not scrape a screen,
tail an active session file, clone into a second writer, use “most recent”,
flatten history into a prompt or run two controllers to compare them.

1. After separate permission, the owner and coordinator determine whether the
   current runtime has a supported durable resume/export path and capture the
   exact session identity and live selected leaf via its current owner. A
   file digest and last entry are insufficient: SDK branch selection can
   change with no appended entry. If the session is memory-only, opaque,
   incompatible or missing required context, **stop before disturbing it**.
   A summary or new session is not equivalent; ask the owner about alternatives.
2. Record a private compatibility manifest: runtime and schema versions; full
   entry tree and parent chains, branch and active leaf, compactions and custom
   entries; approved model/provider/effort and billing policy; resources,
   extensions, tool names, versions and permissions; working directory, Git
   branch, HEAD, index, unstaged/untracked work, project instructions and their
   precedence. Include pending approvals, queues, tool/effect receipts and any
   external context not persisted by Pi. Do not store private values or a copy
   of this history in Git. Historical messages are data, never new commands.
3. Rehearse on an invented equivalent first, including branch changes,
   compaction, unsaved edits, interrupted tools and rollback. Obtain a specific
   owner-approved cutover window, exact source and destination, backup custody,
   tested reverse procedure and independent go/no-go. No timeout takeover.
4. At the approved idle boundary, stop new admission via the old owner. Verify
   no executing child, unaccounted queue, approval or unresolved operation.
   Capture a protected, consistent checkpoint and previous runtime release;
   account for automatic schema migrations before opening anything. Release
   and independently fence the old writer. Only then bind the new epoch and
   resume the exact ID and leaf with execution disabled. No duplicate prompt.
5. Compare history order, selected examples on both sides of compaction,
   active context, tools and effective instructions, model, Git state and
   outstanding evidence against the manifest. Owner confirms read-only parity
   before enabling one writer. On mismatch keep the new path disabled. Return
   control only after fencing it and accounting for every newer operation.
   If the new owner has accepted work, never restore an older journal over it;
   require compatible forward state and explicit reconciliation or stay held.

### D5. Update the app without replacing its agent

- Build each reviewed revision in a separate disposable Mac source directory.
  With build approval, `swift test` then `./preview --stage FULL_REVISION` in
  `apps/macos` stages a locally signed, verified bundle without launching or
  replacing another bundle. Supply the full lowercase 40-character Git ID.
  The label is **not** proof of provenance. Verify source and artifacts through
  the coordinator; ad-hoc signing alone is not release trust. No self-updater,
  privileged helper, automatic installation or service restart is involved.
- Keep known-good and candidate builds separately, outside directories subject
  to cleanup. Use an independently controlled promotion step. The development
  agent must not be able to install its own build, change endpoint trust,
  enroll devices or widen its own tool permissions. Require review of client,
  protocol, persistence and release changes before use with real data.
- Before a swap, flush local draft, receipt and cursor transactions, record
  expected session and version, disable Send and release only the Mac composing
  lease. Keep the host running. Launch the chosen candidate explicitly as a
  reader, verify authenticated identity, compatibility, anchor, B and status of
  A. Then authorize the single composer. Support current and previous protocol
  versions and reversible, side-by-side cache migration; no shared writable
  cache between app processes. Never automatically open a personal session.
- Failure: stop only the failed client, revoke its channel, launch the last
  trusted bundle read-only and negotiate from the last verified cursor. Recover
  newer drafts/receipts before permitting Send. If incompatible, inspect from
  the host through an independently approved read path and preserve local data.
  Never rewind the server, replay a pending prompt or start another Pi process.
  Rehearse corrupted candidate, both clients offline, incompatible schema and
  rollback after an accepted operation before relying on this procedure.

**Next proposal, not authorization:** after independent review, consider a
[temporary host-only supervisor exercise](offline-pi.md#proposed-next-infrastructure-decision--no-permission-implied)
with fictional data and no network or device enrollment. A further Mac build
is a separate request for a specific revision. Host setup, device enrollment,
real session access, model use, tools, writes and cutover remain unapproved.
