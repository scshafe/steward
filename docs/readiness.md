# Migration readiness checklist

**Parallel chat is not a cutover.** The existing assistant is still primary,
including coordination, production and recurring work. Only the owner may
approve a change of responsibility. A successful chat, test suite or review
does not grant that approval.

The [native Mac prototype](../apps/macos/README.md) is a separate, fictional
UI study. Native evidence applies only to the pinned revision below. Neither a
reconnection service nor a deployment has been verified. Keep the known
recovery and identity requirements in force for protected integration.

### Mac review boundary

- [x] At `4c46bb8`, independent review agreed with the proposed distinction
  between a server-owned Pi runtime, a personal conversation and a reconnecting
  reader. Package and preview script review is not native execution evidence.
- [x] **Native `c2cbf4465656be88a50ba2c810140f240bf2e110` only.** The
  coordinator verified matching source archive checksums for `apps/macos`,
  temporary native compilation, 31/31 Swift tests, staging, arm64 bundle and
  strict ad-hoc signature verification. Launch succeeded; a later independent
  connection confirmed the app survived closure of the initiating SSH session.
  The owner verified lost acknowledgement, second draft, reader reload, mode
  changes, one recovered run and activity, history withdrawal and restoration.
  No installation, networking, later build or live session was approved by this.
- [x] Independent Linux verification of `c2cbf44`: 32/32 Swift tests, 109/109
  Node tests and clean `dev check .`. Nine additional Swift scenarios and
  independent manager probes identified remaining gaps. The four original
  reports concerned `6a9313b`; two narrowed on retest, none was fully closed.
- [x] Independent Linux retest of `08a9622f32390d52b9715bb423dc3c3add72ad4e`:
  111/111 Node tests, 44/44 portable Swift tests, green CI and additional
  probes. [Areas 1–7](../apps/macos/REHEARSAL.md#independent-review-matrix)
  resolved within the fictional boundary only. Area 8 remains open.
- [ ] Independently retest outstanding erasure promises, superseded reader
  ownership and delayed callbacks on current bindings after reauthorization.
  Verify the Mac-specific CryptoKit path and delayed native menus only after
  separate approval. Full keyboard,
  layout, reading-position, accessibility and performance review remains open.
- [ ] Before protected integration, retain the outstanding recovery checks below,
  independently establish durable, unambiguous rejection receipts and verify
  that each mutation is bound to the exact authorized reservation. A missing
  acknowledgement is not proof of rejection. The Mac rehearsal makes no change
  to these prerequisites.
- [x] Isolated offline SDK testing approved and [rehearsed](offline-pi.md)
  with invented sessions and a fake model only. Active-leaf restoration was
  necessary even with an unchanged file. No incumbent inspection or transfer.
- [x] Separate [offline candidate](host-candidate.md): 14 scripted cases,
  including manager and worker exits at distinct barriers, read-only recovery
  and replacement of a v2 reader with an independent v1 process. Not a service.
- [ ] Independently review isolation, artifact provenance, full prompt/effort,
  persisted ancestry, controller fencing, call accounting, holds and teardown.
  Provisioning, device enrollment, live reads, provider invocation, scoped
  external writes and cutover remain separate, unapproved decisions.

## Independent review and follow-up

Independent review of `3423b67` confirmed the 38 baseline tests and `dev check .`
but found three additional cases. Both the reviewer and the implementation
team reproduced them using fictional, offline inputs. Passing the original
suite did **not** cover these cases. Recommendation: **non-sensitive parallel
testing only**.

| Finding | Regression evidence in this revision |
| --- | --- |
| High: locally rejected text resurfaced in later requests | `test/context-policy.test.mjs` inspects snapshots and synthetic SDK requests across stops, restart, compaction, recall, memory and legacy caches. |
| High: two writers submitted overlapping turns | `test/terminal.test.mjs` races four processes, kills the winning writer mid-turn, checks read-only access and requires explicit recovery. `test/conversation.test.mjs` checks transactional admission and stable IDs. |
| Medium: pasted `/end` allowed subsequent commands to run | `test/pi-chat.test.mjs` checks a reviewed literal message, stale confirmation, cancellation and EOF, including deletion, delegation and approval lines. |

- [x] **Independent retest at `a35621c`:** OpenCode verified all three original
  `3423b67` findings were resolved, with **45/45 tests passing** and
  `dev check .` clean. This verifies those fixes only. It is **not** migration
  approval, sensitive-use clearance or verification of the next changes.

### Follow-up review of `a35621c`

The implementation team separately reproduced the following with fictional
stores, a synthetic SDK and controlling terminals. The evidence below is
**implementation-side**, not an independent retest.

| Finding | Reproduction and regression evidence |
| --- | --- |
| High: erasure bypassed pending-turn reconciliation | After writer death, erasing an unanswered input admitted a new request. `test/conversation.test.mjs`, `test/terminal.test.mjs` and `test/recovery.test.mjs` require the hold across erasure, restart and restore, explicit resolution, retained stop categories and rejection of late replies. |
| Medium: interactive shutdown leaked terminal resources | With input open, offline/live quit and a quota stop hung; viewer quit hit a poll error. `test/pty.test.mjs` keeps the PTY open, checks exit status and reopens immediately. It also covers authentication and worker loss. |
| High before sensitive use: restoration revived sharing | A pre-erasure copy supplied deleted text to a synthetic provider. `test/recovery.test.mjs` checks stale and nested copies, corrected and forgotten memories, lost ledger, legacy stores, outstanding work, exact restore and the actual synthetic SDK input after restore. |

- [x] **Independent retest of PR #8 at `3a75a8f`:** OpenCode verified all three
  findings resolved **within the local recovery boundary**. All 58 offline
  tests and `dev check .` passed. Erased pending turns stayed blocked through
  process death, restart and nested archive restore. Late results failed before
  and after resolution. Real controlling PTYs exited without EOF on offline,
  simulated-live and viewer quit and on quota stop.
- [x] OpenCode tested actual uncheckpointed `a35621c` history (read-only),
  stale and nested archives, consumed checkpoints, missing ledgers, single-file
  rollback, running task claims, correction, forgetting, erasure and eligibility.
  Fourteen post-restore synthetic SDK requests contained no old grants or
  excluded history. Fresh eligible context survived restart and compaction.

This supports **non-sensitive parallel testing only**. It does not authorize
sensitive use, migration or transfer of any responsibility.

### Residual recovery risks at `3a75a8f`

OpenCode and the implementation team independently reproduced both limits:

- In-place rollback of **both** databases restored erased material and old
  sharing grants and concealed later unresolved operations.
- With the primary lost, a reverted ledger admitted a matching stale archive.
  Old grants remained excluded, but later unresolved operations were missing.

A third issue was diagnostic: `--check` could approve a stale archive against
that reverted ledger even when a newer primary survived. The writer refused
that mismatch. The revised check compares the surviving primary too, and
labels a missing-primary match as local evidence only. OpenCode independently
verified the diagnostic fix at `fcf13b7`. No local agreement proves freshness
after rollback of every local source.

### Owner isolation and protected recovery — proposal only

- [x] Implementation-side [offline protocol drill](owner-protection.md#executable-offline-drill):
  reproduce both rollback cases, fence the simulated owner path using an
  independent in-memory witness, and inspect an authenticated, grant-free
  logical backup in quarantine. No integration with the desktop terminal.
- [x] **OpenCode independent review at `fcf13b7`:** 77/77 offline tests,
  12/12 protected-recovery tests, `dev check .` and 13 additional scenarios.
  The witnessed fixture rejected both rollback cases. Privacy reports,
  preview-free resume, revocation, content-free companion notifications and
  late-result fencing were verified. Fifteen post-restore synthetic SDK
  requests excluded prior material across compaction and retrieval.
- [x] Suitable for continued architecture planning, **not** operational
  clearance. Those checks do not protect the ordinary terminal against
  simultaneous rollback or authorize deployment, sensitive data or migration.
- [ ] Verify actual isolated owner, runtime and connector identities, off-host
  persistence, key custody, freshness after a whole-host restore, retention
  and recovery objectives. No real infrastructure is configured by the drill.

### Additional findings at `fcf13b7`

Both were independently reported by OpenCode and reproduced by the
implementation team. The checks below are separate from the verified baseline.

- **High — invalid commands stranded reservations.** Missing memory, invalid
  citation, conflicting client ID, resolving a completed turn and repeating an
  exclusion after a lost acknowledgement all blocked the witness. The revised
  fixture validates before reservation. Only an explicit pre-permit rejection
  can settle without mutation, with a new verified generation and no rollback.
  `test/admission.test.mjs` covers these cases, concurrency and interruptions.
  Independent retest pending.
- **High before delegation — incomplete effect accounting.** A simulated
  runtime exception produced an uncertain receipt but no outstanding witness
  count. A conversational stop is not proof of external settlement. The
  revised implementation records an effect before live handoff, preserves
  open effects and explicit evidence across erasure and recovery, and tracks
  their count separately in the witness. `test/effects.test.mjs` exercises
  unrelated chat, claim-scoped barriers and simulated destination receipts.
  Independent retest pending. Real delegation remains blocked.

### What remains unverified

The [draft interface contracts](protection-contracts.md) specify proposed
owner IPC, connector restrictions, conditional settlement, evidence, backup,
retention, key custody and acceptance criteria. Neither simulated peer handles
nor synthetic receipts authenticate a real principal or destination. The local
terminal has no independent witness or authenticated settlement authority.
There is no external backup, key-loss drill, host isolation proof, measured
30-minute recovery result or guarantee of zero loss. Those targets, custody,
retention and infrastructure choices await owner decisions. Non-sensitive
parallel testing only; no provisioning or operational handoff is implied.

## Gate A — independent, parallel desktop chat

Checked items are product capabilities exercised by the pilot. Unchecked items
need verification on the owner's machine or remain deliberately out of scope.
See the [operator guide](terminal.md) for the commands.

- [x] **Conversation reliability:** commit before calling the runtime; resume
  after restart, inspect either side of a turn, deduplicate stable IDs and
  distinguish EOF from cancellation. Never replay unanswered work on startup.
- [x] **Memory and retrieval:** dated, cited facts and labeled inferences;
  correction, forgetting, source erasure, phrase search and relevant recall.
- [x] **Context:** force multiple compactions, reopen the database in a fresh
  runtime, retrieve material outside the visible ranges and inspect sources.
  Check the current provider eligibility of a turn and its cited memory IDs
  using `--sharing` without a model profile or disclosing the text.
- [x] **Model and limits:** pin subscription provider, physical model and Max
  effort; no tools or automatic fallback. Simulate auth failure, quota,
  permission denial, process loss and cancellation without paying to test limits.
- [x] **Desktop:** one local writer and a SQLite read-only companion can see
  committed changes, unanswered inputs and the same pending decision. Resume
  from a bookmark across pages of edits and deletions. Reject a bookmark from
  the wrong store or the source of a restored copy.
- [x] **Local recovery drill:** verify an archive, inspect search, memory and
  decisions, reject stale copies and replace a missing primary only at the
  exact surviving checkpoint. Old sharing grants never transfer. Quitting
  does not affect other systems.
- [ ] **Owner privacy check:** owner-controlled OS identity, profile and
  protected storage separate from development accounts, acceptable provider
  context sharing, private terminal and backup handling.
  Start a new store. No imports, shared database or sensitive material.
- [ ] **Owner subscription check:** verify the correct signed-in profile,
  included allowance and no usable paid overage or auto-reload before live use.
  Subscription authentication does not prove zero additional spending. Neither
  the SDK nor a command-line assertion enforces the account billing controls.
- [ ] **Owner acceptance:** in the intended shell, try one non-sensitive turn,
  save a cited fact, reopen, search and inspect it from the viewer. Rehearse
  restore before relying on the store as the only copy of anything important.

No remote access, iOS app, historical import, real project dispatch, integration
credentials or scheduled jobs are required for this gate. Keep using the
existing system for anything requiring those capabilities.

**Do not handle sensitive material** until owner identity and credential
separation, storage encryption, audit, provider data flows and backup recovery
have been verified independently. Logical deletion does not securely erase disk
pages, scrollback, provider copies or old backups. The [local recovery gate](terminal.md#backup-and-drill)
rejects divergence rather than merging later edits. It cannot establish freshness
after loss or rollback of both the store and its separate ledger, hostile edits,
or a whole-host restore. Independent protected recovery remains a requirement.

## Gate B — before replacing the primary assistant

These are acceptance criteria, not implemented guarantees. Require evidence
for each enabled domain, an independent readiness assessment and an explicit
owner decision. Record remaining exclusions rather than assuming parity.

- [ ] **Conversation reliability and continuity:** a representative soak
  period across disconnects, process and host restarts, upgrades, concurrent
  clients and duplicate submissions. Compare receipt counts; reconcile every
  ambiguous outcome. Restore after a lost writer without executing old text.
- [ ] **Memory accuracy and retrieval:** review an owner-defined question set
  for source correctness, missed facts and conflicts. Exercise corrections and
  deletion across derived summaries, graph, indexes, replicas and retention.
  Verify project, personal and shared scopes cannot contaminate each other.
- [ ] **Context management:** measure size and latency on long conversations;
  preserve decisions, goals and unresolved work even if summarization fails.
  Compare answers to original sources across runtime replacement.
- [ ] **Authentication and privacy:** authenticated device enrollment,
  revocation, encrypted transport and storage, access audit, log redaction,
  least privilege and tested isolation from project workers. Review data flows.
- [ ] **Model and subscription:** check actual provider/model/effort, account
  spending controls, quota and reserved chat capacity. Demonstrate safe stops
  and deferral when capacity or authorization is unknown. No silent fallback.
- [ ] **Project delegation and permissions:** scoped identities, reviewed
  policies, expiring grants, independent review, owner-bound decisions and
  durable action receipts. Prove a decline prevents application and a crash
  does not repeat an effect. Pilot one disposable project before a real one.
- [ ] **Infrastructure integration:** inventory dependencies, failure owners,
  audit and alerts. Validate read-only connections first, then individually
  approved writes with rollback. No blanket access to the fleet.
- [ ] **Scheduling and oversight:** enumerate jobs, leases, receipts and
  escalation paths. Rehearse a handoff with the old writer fenced before the
  new writer starts. Verify missed-run handling and reversal without overlap.
- [ ] **History migration:** owner chooses no import, archive only, or selected
  sources. If approved, dry-run counts, provenance, redaction, deduplication,
  correction and rollback. Historical requests must never become live commands.
- [ ] **Backup, recovery and rollback:** agree loss and recovery targets;
  restore encrypted independent backups on a clean host, verify deletion
  policy and reconcile changes after the snapshot. Rehearse returning control
  to the prior coordinator before retiring any path.
- [ ] **Mac, then iOS:** authenticated sync, unsent draft recovery without replay,
  decision inbox, evidence, accessibility, lost-device revocation and safe
  notifications. Test ordering and stale approvals after reconnection.
- [ ] **Owner approval:** review evidence, remaining risks, transition order,
  single accountable coordinator and stop conditions; record explicit approval
  per responsibility. Keep one accountable production coordinator throughout.
  Preserve the independent rollback path until released.

**Stop conditions:** unexplained missing or duplicate work, a privacy boundary
failure, billing uncertainty, a provider mismatch or unverified recovery blocks
advancement. Stop the affected path; do not transfer additional duties.
