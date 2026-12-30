# Migration readiness checklist

**Parallel chat is not a cutover.** The existing assistant is still primary,
including coordination, production and recurring work. Only the owner may
approve a change of responsibility. A successful chat, test suite or review
does not grant that approval.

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
- [x] **Model and limits:** pin subscription provider, physical model and Max
  effort; no tools or automatic fallback. Simulate auth failure, quota,
  permission denial, process loss and cancellation without paying to test limits.
- [x] **Desktop:** one local writer and a SQLite read-only companion can see
  committed changes, unanswered inputs and the same pending decision. Resume
  from a bookmark across pages of edits and deletions. Reject a bookmark from
  the wrong store or the source of a restored copy.
- [x] **Backup and rollback:** verify a snapshot, open a restored copy, and
  preserve search, memory and decisions. Quitting does not affect other systems.
- [ ] **Owner privacy check:** trusted account, protected local storage,
  acceptable provider context sharing, private terminal and backup handling.
  Start a new store. No imports, shared database or sensitive material.
- [ ] **Owner subscription check:** verify the correct signed-in profile,
  included allowance and no usable paid overage or auto-reload before live use.
  The SDK cannot independently certify the billing controls.
- [ ] **Owner acceptance:** in the intended shell, try one non-sensitive turn,
  save a cited fact, reopen, search and inspect it from the viewer. Rehearse
  restore before relying on the store as the only copy of anything important.

No remote access, iOS app, historical import, real project dispatch, integration
credentials or scheduled jobs are required for this gate. Keep using the
existing system for anything requiring those capabilities.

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
- [ ] **Desktop and iOS:** authenticated sync across both, offline resend,
  decision inbox, evidence, accessibility, lost-device revocation and safe
  notifications. Test ordering and stale approvals after reconnection.
- [ ] **Owner approval:** review evidence, remaining risks, transition order,
  single accountable coordinator and stop conditions; record explicit approval
  per responsibility. Preserve the independent rollback path until released.

**Stop conditions:** unexplained missing or duplicate work, a privacy boundary
failure, billing uncertainty, a provider mismatch or unverified recovery blocks
advancement. Stop the affected path; do not transfer additional duties.
