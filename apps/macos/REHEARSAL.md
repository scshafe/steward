# M2 · The window stays; the link comes and goes

This is a **fictional Swift client rehearsal**, not a change to the M1 app's
storage or networking. The [native preview](README.md) still uses only memory.
No timeouts, real credentials, Pi process, system network hooks or OS changes
are needed. The eventual service contract is in [Mac sessions](../../docs/mac-sessions.md).

## Run the exercise

In `apps/macos` with an existing Swift toolchain:

```sh
swift test --filter HandoffTests
swift test --filter ReplayTests
swift test --filter LinkTests
swift test --filter ControllerTests
swift test --filter DevelopmentTests
swift test --filter BoundaryTests
swift test --filter GenerationTests
```

`swift test` runs these plus the M1 tests. On Linux the additional
`DevelopmentPipeTests` uses Node 24 and the repository fixtures for an
[offline process-boundary drill](../../docs/development-session.md). The Mac app
and its tests need no Node runtime. Native builds and preview access are
separately coordinated.

## What a window would see

`SessionReplica` in `Sources/StewardCore` is the single serialized model for a
session. A presentation is a value for a **window**, not a queue of actions.
The [Development lab](README.md#first-test-one-development-conversation) now
uses the same `Event` type and Markdown renderer inputs as M1. It deliberately
allows offline display of its fictional rows until permission is withdrawn.
The other examples remain independent, static M1 sessions.

| Point in the drill | Conversation | Composer | Receipt / attention |
| --- | --- | --- | --- |
| Explicitly send draft A | Last confirmed rows | New empty version | A is unknown before the caller can dispatch |
| Lose the acknowledgement, type B | Withheld by default; permit offline display only by distinct grant | B remains editable | No Send for A; no automatic queue for B |
| Wi-Fi returns while the private route is down | Still offline | Keep B | No new writer or request |
| Last missing link returns | Reconnecting; read after the durable cursor | Keep B | Lookup by original admission, never by text |
| Status-only permission | Connected, history still hidden | Keep B | A can settle without acknowledging unseen events |
| Authorized catch-up completes | Show current rows and missed activity at each window's own anchor | B, unchanged | Only a **new explicit Send** may hand off B when eligible |
| Host reboot with possible execution | Read when allowed; attention remains | Editing allowed | No replacement writer until the old one is fenced and the orphan reconciled |

### Invariants under test

- **Handoff:** compare the displayed draft version, then replace it with a new
  empty version, a content-free unknown receipt and a local comparison digest
  in one checkpoint. Only a successful save returns the transient submission.
  A failed save, including a
  lost acknowledgement after replacement, freezes that instance for reopening.
  The receipt matches stream, epoch at admission, expected head, draft version
  and operation ID. Unknown is not rejection. A status callback never writes
  the draft, and a completed answer never settles an operation by itself.
  Only a correlated pre-start `rejected` permits text recovery. A status-only
  denial returns no body. On authorized read, verify the exact bytes against
  the digest, save them separately and offer explicit restoration into an
  empty draft at a new version. Never turn accepted into rejected. A new
  explicit Send creates a new operation; recovery alone cannot execute.
- **Reading:** window IDs index independent anchors in one projection. Use the
  stable insertion sequence, not row number or text offset. On erasure, choose
  the preceding surviving row, then the first successor, then no anchor. Do
  this per change, not per batch, so page boundaries don't decide where to land.
- **Replay:** acknowledge only the contiguous applied position, not the observed
  head. Persist changes, receipts and anchors together before requesting another
  page. Append provisional text, replace tool snapshots, replace final content
  in place and remove erased rows. Match each sequence to its UUID and SHA-256
  of the original sorted-key encoded change body, even after replacement or
  erasure. This is a local format check, not proof of origin. Stop on gaps,
  wrong scope, contradictory content or identity, regressed epoch/head or invalid
  transitions. There is no automatic snapshot replacement on conflict yet.
- **Progress:** freeze the first head of a catch-up. Subsequent publication
  cannot move that target in the same epoch. After reaching it, show the
  ordered prefix and tail from the same contiguous cursor. Require a current
  grant and the latest erasure sequence through each newly advertised head.
  Every outstanding promised position hides the prefix. A later watermark
  adds to the set; it cannot replace an earlier promise. The exact sequence
  must be an erasure. Missing marks do not clear the set; without a watermark
  wait for the whole advertised head. Withheld pages may add promises but
  never advance the cursor. Persist at most 64 distinct outstanding positions
  with the cursor in scratch format 3. Overflow durably blocks reads until a
  verified resynchronization (not implemented); never evict an older promise.
  Never send while lagging. Reconnect, expiry and a new epoch reset the barrier.
- **Visibility:** connection, attention, permission to display history and the
  current draft are distinct. Grant expiry invalidates pending callbacks. On
  relaunch no previous permission is restored. Withheld presentations have no
  rows, execution results, provisional IDs or anchor. A future view must also
  discard previously rendered values, selection, search and previews on expiry.
- **Ownership:** reconnect returns a read request only. The test host isolates
  controller claims from reader callbacks. It checks writer identity, epoch,
  session, expected head, duplicate IDs and running state at the simulated
  effect boundary. A lost controller is not permission to replace it. Old
  callbacks and a previous checkpoint writer cannot overwrite newer state.
  The Development lab shares a lock across value copies: check lease and turn,
  mutate the simulated host and checkpoint, then advance the turn under that
  lock. Only the current lease can replace itself. Every source action, including
  code-block Copy, requires the original stream, reader, disclosure generation,
  insertion and revision identities and current row bytes. Draft callbacks
  cannot cross a handoff, explicit restoration or replacement.

## Independent review matrix

Original M2 review: `6a9313b`. Retest and additional findings: `c2cbf44`.
Independent Linux review of `08a9622` closed **1–7 within the fictional fixture**,
not the new issues below. **8 remains open**, including native behavior.
Use the Swift suites above, Linux `DevelopmentPipeTests` and, from the repository
root, `node --test test/development-manager.test.mjs`.

| Finding | Retest at `c2cbf44` | Required regression result |
| --- | --- | --- |
| 1 · Moving head | Still starved | `BoundaryTests`: apply four and publish four 40 times. On page two display the prefix. At cursor 161/head 166 keep anchor and draft, no Send. A later erase or withdrawal still hides history. |
| 2 · Competing composers | Fresh reader fixed; stale idle reader stranded | `ControllerTests`, `BoundaryTests`, `DevelopmentTests`, `DevelopmentPipeTests`: one winner, exact durable loser denial, explicit recovery after reload, no overwrite of B, no implicit Send. Also test unknown, substituted body and accepted-to-rejected conflict. |
| 3 · Duplicate bodies | Conflict rejected; valid historical finish failed | `BoundaryTests`: unchanged insert, delta, replacement, finish and erase survive restart and erasure. Same UUID with changed content stops disclosure. No old plaintext for comparison. |
| 4 · Lookup scope | Swift leaked evidence; Node matched | `BoundaryTests`: correct outer stream and ID, wrong admission scope, epoch, head or draft version fail even on a status-only page. |
| 5 · UUID aliases | Casing reopened a refusal | Node and pipe: refuse lowercase at future head 6, advance another run to 6, retry the synthetic duplicate in uppercase; still refused. Validate changed body and restart. |
| 6 · Capability type | String `false` granted Send | Node: only an explicit Boolean true in protocol 2 may acquire a composing channel. Version 1 cannot request it. |
| 7 · Frame budget | 24,000 CJK characters overflowed reader | Node and pipe: preserve a large CJK owner row across rollback and a boundary-size emoji refusal. Page multiple worst-case escaped rows plus a refusal without truncation. |
| 8 · UI authority | Premature count, delayed Edit, missing status labels | `DevelopmentTests`: count confirmed receipts only, recheck the current row on Edit and Copy, fence the replaced replica and mark provisional vs final. Native delayed menus and rendering require an approved new preview. |

### Follow-up at `08a9622` · independent retest needed

Use `GenerationTests` plus the prior suites. These are implementation-side
regressions, not independent closure.

| Finding | Required result |
| --- | --- |
| High · a later erasure hid an unfulfilled earlier promise | Advertise 3, checkpoint at 2, reopen, advertise 4 and substitute an insertion at 3. Reject even with an actual erase at 4 or a missing mark. Repeat with withdrawal, duplicate/overlapping pages, several pending positions, honest delivery and a 65th distinct promise. Never disclose early or reset the overflow hold on reopen. |
| High · a superseded reader could reopen and displace its replacement | Copy the conversation before reload and during execution. Try reload, tick, revoke, reconnect, reject, recover, edit, pin and Send from the stale copy or delayed control. The current draft and next checkpoint remain writable; exactly one run, tool and answer appear. |
| Medium · captured actions revived on an identical row | Invoke old Edit, Copy source and code Copy on the **current** binding after reload or withdrawal/regrant. Identical ID and text are insufficient. Metadata-only actions, delayed editor mutations and stale send callbacks cannot cross generations. Fresh actions still work. |

**Fixture wire bounds:** valid Unicode only; reject blank input (Unicode
White_Space plus U+FEFF) and over 32,000 UTF-16 units before retiring the draft.
Both protocols cap each UTF-8 JSON frame **including LF** at 512 KiB. This fits
an owner row and a rejection even at six escaped bytes per unit each. Stop at
an event boundary before exceeding either byte or event limit. This is a
single-request test pipe, not a production transport. The old Swift scratch
format and pre-canonical Node databases are intentionally incompatible; do
not adopt, reset or overwrite either. The rollback drill changes the reader
protocol, not an installed binary or cache format.

### Deliberate limits

`Sources/StewardCore/FictionalHost.swift` is shared by the UI lab and model
tests. `Tests/StewardCoreTests/Rehearsal.swift` owns the test delivery pump
and scratch file. Tests use invented text, atomic file replacement in a private
temporary directory, and reconstruction of a new client from disk. The host
restart is an in-process fault, not real process or machine recovery. The
checkpoint is **unencrypted**, rewrites the full projection and is not proof
of power-loss durability, secure deletion, rollback resistance or host fencing.
Even retained fingerprints can disclose equality or admit guessing. Do not
use them as a confidentiality mechanism. The fixture models one serialized
caller and uses synthetic grants and final outcomes; it does not authenticate
them. A presentation's local draft assumes
an unlocked device. Never use the fixture for private data or a real outbox.

Before live wiring: independently review each new native build and the
fictional simulation. Bind all windows to one isolated model owner, use a
bounded store off the rendering path, coalesce provisional redraws, and test
expiry against an already visible window. Real cache scope, offline retention,
key custody, lock behavior and any automatic background activity require review.
These tests do not settle the outstanding protected-recovery, rejection-receipt
or reservation-bound mutation questions.
