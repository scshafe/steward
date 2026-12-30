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
  empty version and a content-free unknown receipt in one checkpoint. Only a
  successful save returns the transient submission. A failed save, including a
  lost acknowledgement after replacement, freezes that instance for reopening.
  The receipt matches stream, epoch at admission, expected head, draft version
  and operation ID. Unknown is not rejection. A status callback never writes
  the draft, and a completed answer never settles an operation by itself.
- **Reading:** window IDs index independent anchors in one projection. Use the
  stable insertion sequence, not row number or text offset. On erasure, choose
  the preceding surviving row, then the first successor, then no anchor. Do
  this per change, not per batch, so page boundaries don't decide where to land.
- **Replay:** acknowledge only the contiguous applied position, not the observed
  head. Persist changes, receipts and anchors together before requesting another
  page. Append provisional text, replace tool snapshots, replace final content
  in place and remove erased rows. Ignore only matching duplicates within a
  page or verifiable against a retained insertion. Unverifiable overlaps stop
  rather than retaining old payloads solely for comparison. Stop on
  gaps, wrong scope, contradictory identity, regressed epoch/head or invalid
  transitions. There is no automatic snapshot replacement on conflict yet.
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

### Deliberate limits

`Sources/StewardCore/FictionalHost.swift` is shared by the UI lab and model
tests. `Tests/StewardCoreTests/Rehearsal.swift` owns the test delivery pump
and scratch file. Tests use invented text, atomic file replacement in a private
temporary directory, and reconstruction of a new client from disk. The host
restart is an in-process fault, not real process or machine recovery. The
checkpoint is **unencrypted**, rewrites the full projection and is not proof
of power-loss durability, secure deletion, rollback resistance or host fencing.
The fixture models one serialized caller and uses synthetic grants and final
outcomes; it does not authenticate them. A presentation's local draft assumes
an unlocked device. Never use the fixture for private data or a real outbox.

Before live wiring: verify the native build and the fictional simulation. Bind all windows to one isolated model owner, use a
bounded store off the rendering path, coalesce provisional redraws, and test
expiry against an already visible window. Real cache scope, offline retention,
key custody, lock behavior and any automatic background activity require review.
These tests do not settle the outstanding protected-recovery, rejection-receipt
or reservation-bound mutation questions.
