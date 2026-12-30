# Protected conversation: interface contracts, draft 1

**Proposed behavior, not deployed endpoints.** This specifies observable inputs,
results and invariants, not a transport, operating system or provider. See the
[trust boundaries](owner-protection.md) and [verification status](readiness.md).
The ordinary desktop is local and non-sensitive. No service, credential, device
or worker can be enrolled through this document or the rehearsal.

## Shared rules

- `Domain` identifies one owner's independent authority. `Epoch` fences writers
  and devices after revocation or recovery. `Generation` strictly increases on
  each reservation in a domain; a newer epoch never permits generation reuse.
  `Revision` identifies an exact local commit, not an ordering or timestamp.
- `Request` is an opaque, stable submission ID scoped to a domain and method.
  `Operation` is an independently assigned, immutable ID for one possible
  effect. `ConflictKey` names a protected destination and resource or claim.
  None is a credential. Never embed request text, personal names or secrets in
  identifiers. A turn, claim, effect, receipt and witness generation are
  different identifiers.
- All calls carry protocol version, domain, epoch, method, request ID, and an
  authenticated peer binding. Derive identity and permissions from the channel,
  not from these fields. Mutations additionally bind the expected generation,
  revision, applicable policy version and validated arguments. Reject invalid
  lengths/types, duplicate fields, unknown versions and extra authority fields.
- Return exactly one of `recorded(receipt)`, `duplicate(receipt)`,
  `rejected(reason)`, `conflict(currentPosition)`, `unavailable` or
  `uncertain(operationOrReservation)`. Reads return a scoped result or an error.
  A transport failure is never a rejection receipt. After a missing answer,
  inspect status by ID, never automatically resend. No timed unlock, alternate
  provider, billing override or implicit creation of an authority.
- Same ID and same validated command: return the known receipt without a second
  effect. Different arguments: conflict. If erasure prevents comparison, keep
  the ID burned; do not retain a plaintext digest solely to compare it. A repeat
  one-way exclusion can report `already-excluded` without writing. Verify
  duplicates **before** applying new-work holds. Distinct IDs do not override a
  conflict on an unresolved destination or resource.

## 1. Owner identity and local IPC

| Interface | Caller → verifier | Required result |
| --- | --- | --- |
| `OpenSession(challenge, requestedScopes)` | Owner client → identity verifier | Authenticate OS peer and owner presence; return a short-lived, channel-bound session for the actual domain, epoch and permitted scopes. No reusable provider material. |
| `Inspect(position, selector)` | Owner session → conversation service | Authorize metadata, content and recovery separately. Default to non-content receipts. Reject stale epoch or freshness before showing protected data. |
| `Submit(command, expectedPosition)` | Owner session → conversation service | Require typed, allowlisted command and specific grant; read-only validation cannot authorize a mutation. Model output and restored history are never commands. |
| `Revoke(principal, expectedEpoch)` | Freshly verified owner → identity authority | Advance the fence, invalidate existing channels and unused permits, and obtain acknowledgement from enforcement points. Preserve evidence of work already started. |

Use distinct personal-service, runtime, connector and development identities.
Project workers receive only separately approved handoffs. No shared login,
inherited privileged handles, shared writable installation or worker access to
owner IPC. Require authenticated, confidential transport, ordered messages,
replay rejection and bounded frames. For local IPC, validate OS-provided peer
identity on an owner-restricted endpoint plus channel-bound owner proof; neither
file permissions nor a claimed username suffice. On reconnect obtain a new
binding. Enrollment, recovery and policy changes need fresh presence. Device
sync is a future consumer, not a bypass of this interface.

## 2. Runtime, connector and execution gate

- `ProjectContext(ownerTurn, policyVersion)` returns the validated current
  question plus bounded, presently eligible references. Exclude task evidence,
  rejected or revoked sources, credentials, file paths and mutable authorities.
  `Complete(context)` returns final untrusted text or a typed stop only. The
  runtime has no database, general network, shell, signing or dispatch access.
- `Permit(operation, reservation, destination, conflictKey, policyVersion,
  requestBinding, limits)` is issued at most once by the trusted gate after
  durable admission. The connector checks freshness independently of the
  desktop, consumes the permit atomically before I/O, and rejects changed
  parameters or a reused permit. A changed epoch fences every unused permit.
- `Invoke(permit, boundedRequest)` is the only route to the pinned subscription.
  The connector alone may use the approved profile. Enforce the selected
  provider, physical model, effort, endpoint, no tools, no retry and included
  allowance. Unknown permission or spending controls stop before dispatch.
  No second request on a lost result. A typed conversational stop and the
  evidence for a possible effect are distinct outputs.
- `Lookup(operation)` is a read, never an invocation. Return a bound result,
  authoritative final non-application, pending, or unknown. A missing log,
  negative search or expired reservation is **not** final non-application.

The current terminal has a disposable SDK process, not this isolated connector.
The fixture uses an in-process data copy and a call counter, not OS isolation.

## 3. Witness reservation and settlement

The independent witness must be durable and linearizable. `ReadHead(domain,
freshChallenge)` binds its answer to that challenge, current epoch, generation,
phase, revision, encrypted artifact reference and separate counts of unanswered
turns, running claims and open effects. The witness gets no message text,
plaintext hashes, credentials, backup bytes or user-supplied IDs. `ready` means
**verified checkpoint**, not “all work settled”.

| Conditional operation | Precondition | Next state |
| --- | --- | --- |
| `Validate(command)` | Authorized session, current snapshot and exact argument schema | No state change. Invalid citation, ID conflict, missing target, completed resolution or denied permission cannot reserve. |
| `Reserve(expectedHead, intent)` | Revalidate under writer ownership; current head is ready and exactly matches | New generation, `prepared`, one bound reservation. Bar older recovery points immediately. |
| `Decide(reservation)` | Exact prepared reservation, trusted enforcement point, no permit issued | Atomically `executing` **or** `denied`. A definite pre-permit refusal permanently prevents any permit. Unknown leaves the hold. |
| `PublishRecorded(reservation, persistenceReceipt)` | Executing, changed local revision, exact new verified artifact and matching counts | Ready, disposition `recorded`. Open effects stay open; no inference from the method returning. |
| `PublishRejected(reservation, denialProof, persistenceReceipt)` | Denied, authenticated never-issued proof, identical local revision and hold counts, fresh verified artifact for this generation | Ready, disposition `rejected`. No prior generation is reinstated. |
| `Status(requestOrOperation)` | Authorized inspection | Exact current phase/receipt or unknown, without retrying, settling or granting authority. |

Settlement must bind domain, epoch, generation, reservation, operation scope,
policy, decision and storage acknowledgement. Only the authority controlling
permit issuance can attest that it never issued one. A client assertion,
exception class, unchanged database or elapsed time cannot prove no effects.
After an interruption retain the hold even if the intended command was invalid.
If proof or persistence is ambiguous, require independent investigation; the
fixture offers no orphan-clearing API. A successful status lookup is not an
instruction to replay. CAS losers discard their result, never overwrite a head.

## 4. Durable effect reconciliation

`AdmitEffect(operation, conflictKey, source, destination, policy, reservation)`
creates an immutable record before the boundary can perform I/O. The source is
an owner admission or exact running claim. Store minimal identifiers, admission
time and evidence references, never the payload. `EffectStatus(operation)` is
open until one matching, authenticated result is recorded. Conversation text,
reply existence, erasure, unsharing, role reports and acknowledgements cannot
remove the record. A stop closes the conversational exchange only.

`Reconcile(operation, destinationReceipt)` verifies independent issuer,
operation, domain, epoch at admission, destination, immutable request binding,
result and unique reference. Require `completed` or **final** `not-applied`
with delayed execution fenced. Append verified result, issuer, reference and
recording time. Retain the admission and original conversational receipt. The
same proof is idempotent; forged, conflicting, replayed or cross-operation
proofs do not change state. Unknown remains open. Reconciliation does not
redispatch, advance a task, restore sharing, grant permission or reuse the ID.
A separately authorized new operation is a different decision.

| Situation | Allowed | Blocked |
| --- | --- | --- |
| Unanswered owner turn | Inspect, erase content, explicitly close abandoned input as uncertain | New turn until closure; automatic replay |
| Ready with open effect or running claim | Safe, unrelated, chat-only turn; inspect and reconcile | Repeated invocation, conflicting action or affected task progression |
| Prepared, executing without durable publication, disputed or offline witness | Preserve non-content incident evidence | Protected resume, data release, new requests, automatic restore or unlock |
| Quarantine | Authorized, verified read-only inspection | Recovered grants, runtime access, dispatch, adoption as live |

The implementation distinguishes a completed trusted chat-adapter invocation
from a model claim about external work. The former settles only its own chat
operation. The latter is never evidence. The offline destination uses a
per-domain receipt registry and one operation per simulated claim. Production
would need independently authenticated destination receipts and resource
conflicts spanning different tasks, not merely per-claim uniqueness. There is
no real delegation or manual live settlement command.

## 5. Backup, retention and key custody

1. `Stage(generation, logicalImage)` exports current rows, tombstones, minimal
   execution evidence and current citations. Omit free pages, caches, deleted
   memory, keys, sessions and previous grants. Authenticate the canonical
   manifest, format, domain, epoch, generation, revision, disposition, counts
   and artifact identity using a reviewed envelope format. Never use a
   plaintext hash as freshness evidence.
2. `PutImmutable(ciphertext)` and `VerifyReadback(artifact)` require independent
   durable storage, an immutable version, successful authenticated readback and
   a custody attestation bound to the exact candidate. No overwrite or latest-by-
   timestamp selection. A failed upload or unverified object cannot be published.
3. `ReleaseForInspection(ownerPresence, recoveryFactor, currentHead)` requires
   independent owner-controlled custody and fresh verification of the witness.
   Authorize a narrow decrypt operation, not raw key export to a runtime. Refuse
   missing factors, unknown keys, revoked devices or disputed heads. A separate
   offline recovery factor, custodians, rotation and loss ceremony require owner
   decisions. Maintain key and recovery-factor backups outside both data and
   witness rollback domains. Test recovery after rotation before key retirement.
4. `Quarantine(artifact)` authenticates before parsing, validates schema,
   citations, holds and evidence, rebuilds search from current rows and checks
   the head again before releasing a read-only result. No fallback to an older
   object. Activation would require independent review, a new writer epoch,
   fresh device sessions, new bookmark stream and explicit owner approval.
5. `Expire(version, policy)` requires separate retention authority and proof
   that the sole current recoverable version is not being discarded. Account
   for replicas, staging copies, device caches and keys. Block stale release
   immediately on revocation. Report retained copies until expiry is verified;
   logical deletion is not secure erasure. Archive age, legal holds, expiry
   windows, audit retention and destruction approvals remain owner decisions.

The test key, object, witness and receipt registry are ephemeral. Their loss
cannot be recovered by the rehearsal. There is no remote object store, trusted
time service, credential enrollment, production key rotation or expiry job.

## 6. Measurable acceptance and drills

Run from a clean checkout without a profile or network:

```sh
node --test test/admission.test.mjs test/effects.test.mjs
node --test test/protected-recovery.test.mjs test/recovery.test.mjs
node --test
dev check .
```

Require zero reservations or runtime calls for invalid commands; zero repeated
calls for duplicate effects; zero grants after recovery; exact agreement on
all three hold counts; zero stale releases, silent losses or automatic retries.
Inject failure before and after validation, reservation, policy decision,
admission, possible effect, local commit, upload, readback, publication and
acknowledgement. Check actual call counts and independent evidence, not exit
status alone. Test concurrent edits, lost acknowledgements, changed permissions,
wrong proofs, rollback of both local files, witness outage and full device loss.

**Proposed independent equipment drill, not executed:** use 1,000 fictional
turns with pre-counted edits, revocations, resolved and unresolved operations.
Fence the old device, simulate host loss, start the clock at incident declaration,
include identity and key recovery, and stop only at verified read-only inspection.
Target ≤30 minutes and zero acknowledged changes or reservations silently lost.
Compare source and recovery counts, sampled citations, withheld records, evidence
IDs and denial of stale devices. Repeat with missing factors, stale backups and
an unavailable witness: **safe refusal is required**, not a fast recovery.
Record elapsed times, operator steps, counts and failure classes without storing
conversation text or credentials. Stop on any discrepancy. No live activation,
provisioning or responsibility transfer follows from passing a drill.
