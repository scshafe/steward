# Owner isolation and protected recovery

See the [implementation-independent interface contracts and acceptance drills](protection-contracts.md).

**Proposal and fictional drill, not an operating mode.** The desktop terminal
still uses one local OS account and two local databases. It has neither a
separate owner service nor an external freshness check. Keep it non-sensitive
and parallel. Do not place real keys, profiles, backups or history in this
checkout. No service, account, scheduled work or device is being provisioned.

## What must be independent

A matching pair of local databases is not evidence that nothing happened later.
Rolling back both can revive deleted text and sharing grants. Losing the primary
and rolling back just the ledger can hide later unresolved work even when the
restored copy has no grants. Encryption and an authentic old backup do not say
which backup is current. The authority for that decision must survive loss or
rollback of the entire desktop, including its installed software and credentials.

### Proposed trust boundaries

| Principal | May do | Must not have |
| --- | --- | --- |
| Owner client | Authenticate locally, inspect history, submit a turn and make explicit decisions. Require fresh presence for enrollment, recovery and permission changes. | Direct database writes, provider credentials, raw backup keys. |
| Conversation service | Own one private encrypted data volume, order writes, enforce holds, prepare allowed context and request a witnessed operation. | Developer or worker login, provider profile, general network or shell access, authority to reset freshness. |
| Chat runtime | Receive one bounded request and return text or a typed stop over a fixed channel. Disposable workspace, no inherited environment or general tools. | Database, history directory, project mounts, keys, direct egress or a reusable authorization. |
| Subscription connector | Alone use the approved profile. Independently check current owner policy, one-use witnessed request, included allowance, model, endpoint, effort and no-retry rule. | Database or backup access, arbitrary endpoints, worker tools, permission to buy credits or switch provider. |
| Backup storage | Retain immutable, versioned encrypted objects in a different failure domain, with deletion controlled separately. | Decryption keys, owner credentials or permission to select a recovery point. |
| Recovery custodian | Release an authorized decryption operation only after independent owner verification and a fresh witness check. Hold recoverable keys outside the device and backup store. | Power to rewind the witness, approve its own recovery or dispatch work. |
| Freshness witness | Conditionally advance one owner domain, reject stale writers and retain outstanding holds across device loss. | Transcript, memory, model context, plaintext hashes, provider credentials or backup keys. |
| Development and project workers | Develop against fictional data or receive a separately approved, minimal project handoff in a later phase. | Owner identity, IPC endpoints, service directories, process inspection, profiles, archives, recovery controls and production dispatch. |

Use distinct OS identities, non-inheritable handles, restrictive directories,
protected logs and crash handling, and independently reviewed installed code
outside developer-writable paths. Authenticate local IPC peers from the OS and
an owner-bound session, not fields in a message. Enforce isolation at the OS
and egress boundaries; a new process, a role label or mode 0700 alone is not a
sandbox. The current Pi child uses a profile directly; separating the connector
from runtime code needs a verified adapter or a tightly isolated trusted
connector containing only the necessary SDK calls. No borrowed credentials.

A restored machine must not be able to bypass these checks using an old binary
or old credentials. The connector and custodian must verify the current epoch
**outside** that machine and refuse stale clients. For a threat model including
read access to a rolled-back disk, keep volume unlock authority outside the
image too. Fencing future operations cannot make already exposed plaintext
secret. Local root compromise, retained plaintext and simultaneous rollback of
all trust domains require separate incident handling.

## Proposed protocol

1. **Enroll once.** Bind an owner domain, permitted service identity and epoch
   to an independently administered, durable, strongly consistent witness.
   It must not be restorable by the desktop, development account or backup
   operator. No automatic enrollment on a missing device or witness. Revocation
   must fence old identities even after reinstall. Require a separate recovery
   ceremony for lost identity, keys or witness continuity.
2. **Check before opening, showing or sending.** Read a fresh authenticated
   witness response, not a cached receipt, timestamp or file counter. Compare
   the revision and writer epoch. Stop on any mismatch or unknown. A protected
   device must not silently downgrade to the local pilot.
3. **Reserve before a change.** Conditionally replace the expected generation
   with a durable reservation before admission, erasure, correction, forgetting,
   sharing changes, task transitions or reconciliation. A competing writer must
   lose. A reservation immediately bars older recovery points. Never clear it
   by timeout. Bind any external call to one operation, destination, policy and
   single-use admission. Commit local input first. Loss after a possible effect
   means unknown, **not** permission to send again.
4. **Publish before acknowledging.** Write a new logical image (or a complete
   verified base plus changes), excluding old grants, cached text, free pages,
   deleted memory and search indexes. Keep only necessary deduplication IDs,
   tombstones, reply edges, stop categories, claim evidence, current citations
   and independent journal records. Use opaque IDs, not meaningful content.
   Encrypt with a reviewed authenticated format and independently managed keys.
   Confirm immutable storage, verify the uploaded object, then conditionally
   settle the same reservation with its revision, authenticated artifact
   reference and unresolved counts. Only now acknowledge durability. A lost
   acknowledgement leads to receipt inspection, never blind replay.
5. **Recover into quarantine.** Fence the old writer, verify owner presence,
   then independently fetch the current generation. Authenticate the exact
   object before parsing. Rebuild from bound values against trusted schema,
   check integrity, citations, deletions, holds and counts, and recheck the
   witness before releasing anything. Restore no sharing grants, credentials,
   sessions, approvals to act or pending work queues. History is data only.
   An unsettled reservation, missing latest object or unknown revocation means
   **stop**, not “try an older copy”. No automatic merge. Require independent
   evidence and explicit owner reconciliation of uncertain work before any
   new live activation. Use a new writer epoch and bookmark stream.

For a larger store, assign separate protection to backup generations, plan key
rotation, retention and independently verified expiry. Older ciphertext can
still contain deleted material. A restricted recovery interface is not secure
erasure; do not claim deletion until replicas, retained keys, device caches,
logs and independent copies meet an agreed policy.

### Effect-free rejection in the updated fixture

Validate shape, source references, stable IDs and applicable state on a
read-only snapshot before reserving. Duplicates return existing evidence and
repeat exclusion returns the desired state. Recheck the exact revision and
witness generation under the writer lock. A reservation starts **prepared**.
The witness may issue exactly one decision: **executing**, or **denied** if
its independent policy definitively refused before any permit was issued.

Only the latter may publish `rejected`, with unchanged local revision and hold
counts, a newly sealed generation and a verified readback from the enrolled
custodian. It never reinstates an older generation. `recorded` requires an
execution permit and a changed revision. Exceptions, interrupted preparation,
unknown policy, lost persistence evidence and post-permit failures are not
rejections. Keep the reservation; no timeout, generic abort or automatic replay.
Run `node --test test/admission.test.mjs` to exercise these distinctions.

## Recovery objectives and stop conditions

These are proposed acceptance targets, not observed service guarantees.

- **Safety:** zero acknowledged operations, revocations or unresolved holds
  silently lost. If a current image cannot be established, prefer indefinite
  unavailability to stale disclosure or duplicate execution. Zero recovered
  grants, automatic retries or effects during inspection.
- **Durability:** target zero loss of acknowledged changes by waiting for
  verified independent persistence. A change not yet acknowledged may lack
  recoverable content, but its reservation must remain visible. An owner must
  never interpret a stalled deletion as complete.
- **Time:** proposed drill target of 30 minutes to a verified read-only view
  of a fictional 1,000-turn pilot after loss of the host, counting identity and
  key recovery. Measure time and manual steps on independent equipment before
  adoption. No deadline overrides a hold; no automatic live restart.
- **Stop:** denial, unavailable or conflicting evidence, unconfirmed cost,
  missing keys, integrity failure or role overlap stops the affected path.
  Preserve minimal receipts; involve the owner and existing coordinator. Do
  not run a second coordinator or use fallback credentials.

## Executable offline drill

From the repository root, without a profile, key file or external service:

```sh
node --test test/protected-recovery.test.mjs test/admission.test.mjs
node --test test/effects.test.mjs test/recovery.test.mjs test/pty.test.mjs
```

`fixtures/owner-lab.mjs` creates a disposable real SQLite conversation. A mock
peer handle gates entry, and a deterministic responder receives only a copy of
selected data. `fixtures/protected-backup.mjs` models the remote witness in
memory outside the disposable filesystem. It encrypts logical records with
Node Web Crypto AES-256-GCM, a fresh random 96-bit IV, 128-bit tag and an
ephemeral non-exportable key. Expected domain, format, generation, revision,
disposition and all three hold counts are authenticated as additional data. The witness binds the exact
ciphertext by its SHA-256 digest. The small fixture rechecks the prior object
before proceeding, not a production strategy for large stores. Only authenticated rows enter
a new in-memory database for inspection. No reusable backup is produced.

Independent checks:

1. Supply invented roles or a copied peer handle. Require rejection before a
   read, write, recovery or runtime call. Inspect runtime fields and witness
   metadata for excessive disclosure.
2. Roll back both local files in place. Separately, lose the primary and roll
   back its ledger, then exercise local restore. Demonstrate local agreement
   can be misleading, but witnessed resume and new sends fail in both cases.
3. Delete the entire fixture directory. With the other simulated domains still
   present, inspect only the latest encrypted object. Confirm tombstones,
   corrections, forgetting, explicit resolution, running claims and zero grants.
4. Interrupt before local change, after commit, after upload and after witness
   publication. Lose the witness during a potential runtime effect. Check
   durable holds versus inspectable acknowledgements and count runtime calls.
5. Throw during a simulated runtime call. Confirm an uncertain conversational
   stop can coexist with a ready checkpoint and a nonzero open-effect count.
   Check that explicit orphan closure, erasure and role reports cannot settle
   an effect. Require an independently bound fictional receipt, never a new
   invocation. Verify safe unrelated chat does not release the barrier.
6. Swap generations, corrupt or truncate a blob, substitute a key, disconnect
   the witness or race an inspection with a reservation. Expect no partial
   disclosure, stale publication, implicit reset or retry.

**Limits:** all simulated domains share a test process. Test controls can
inject failures; peer handles are not OS authentication. The encrypted object
and key disappear on exit. The drill does not prove process or host isolation,
power-loss durability, external attestation, key custody, deletion from old
copies, availability or restoration onto a clean machine. It cannot guard the
ordinary terminal. A real lost-host trial must independently verify these
properties and validate restore and rollback time with the prior writer fenced.

## Before infrastructure or cross-device work

Coordinate with the existing operational coordinator and obtain the necessary
owner decisions **before** account creation, credential changes, provisioning,
external storage, witness, connector or service integration. Agree on the threat
model, custody and recovery factors, retention, cost and availability tradeoffs.
Then test denied access from development and worker accounts and a complete
host rollback with independent trust domains. Only after those gates, design
authenticated device enrollment, revocation, encrypted transport, replay-safe
submission IDs and ordered deletion propagation. No network listener or phone
client is part of this milestone.
