# Separated fictional exercise · release specification 1

**Review candidate only. No service, supervisor, privileged launcher, accounts,
socket, enrollment, provider or project access.** The [historical continuity
drill](offline-pi.md) proves a different property: restoring an invented Pi
branch across processes. This exercise uses a new empty invented session per
case and asks whether a separate owner of admissions and receipts can identify
exactly where a fake turn stopped. Neither drill touches an incumbent.

## What to verify independently

Use the approved **full Git commit**, never a moving branch, an unverified
worktree or a filename as provenance. Record the Git object IDs for
`fixtures/host-candidate/`, `fixtures/host-candidate.json` and the verification
code. Review the code at that commit before invoking even the verifier.

- [Artifact lock](../fixtures/host-candidate.json): SHA-256 of the file itself
  `23414816a44a5720eb2dc0cc96174b54e4141488deeac125080ee727b6f82698`.
  The reproducible **logical release ID** (SHA-256 of the compact UTF-8 JSON
  manifest, in verifier field order, no LF) is
  `5e929c524beb697c12a69344640f5316496d6a043c05ba7eb46484a14a0c56c8`.
  These are content checks, not signatures or proof of who supplied the files.
- No build scripts or dependencies to install. The release consists of exactly
  the eight files named in `sources` under [host-candidate](../fixtures/host-candidate/),
  Linux x86-64 Node v24.24.0, seven loader/library files and an existing,
  dependency-only Pi 1.12.0 module tree. Use the **entire locked tree**, not
  a new package resolution, a home directory or a project install. No
  third-party binaries or package contents are published here. Retain all
  licenses. Version strings alone do not establish byte equality.
- Reproduce the module digest with [the verifier](../fixtures/candidate-release.mjs):
  depth-first traversal, names sorted by JS string order per directory, relative
  POSIX paths. Hash compact JSON arrays followed by LF, in order:
  `[path,"directory"]`, `[path,"file",executableBoolean,size,sha256Hex]`, or
  `[path,"link",relativeTarget]`. Links must resolve inside the tree; no special
  files. Expected: 16,299 files, 8 links, 125,238,348 regular-file bytes. This
  conservative dependency closure is **not** a minimal set of loaded scripts.
- Reconstitute each view only from the corresponding `programs` allowlist.
  Verify every byte and the absence of extras in the **final immutable view**
  before execution. Reject writable inputs, escaping aliases, unexpected mounts,
  path substitutions, a different loader, toolchain drift or missing provenance.
  A future operator must independently verify the immutable artifact outside the
  checkout, including the transport/packaging digest if packaged. No archive,
  immutable staging area or permission to prepare one is supplied here.

Default offline regression, **no SDK, profile or installed runtime required**:

```sh
node --test test/host-candidate.test.mjs
```

This checks the repository source manifest, the expected matrix, real SQLite
lock competition and process exit, duplicate denial, stale writers, transaction
rollback, immutable records, the two independent activation guards, framing,
reader scopes and delayed delivery. It does not run Pi. For an already
**separately authorized offline tester only**, the following require the
existing approved dependency directory and matching Linux environment:

```sh
node fixtures/candidate-release.mjs /absolute/path/to/approved/runtime/node_modules
node fixtures/check-candidate.mjs /absolute/path/to/approved/runtime/node_modules
```

The first hashes inputs offline without loading Pi. The second verifies the
same lock and runs the fixed matrix once, with fresh scratch for each case.
The unprivileged test drivers, bubblewrap, verification tools, tests and
historical SDK drill are **not** payloads for the future host. No unsandboxed
fallback, SDK auto-installation, arbitrary input, case command or session path.
These commands confer no authorization. Do not supply another identity's files.

## Required views and fixed channels

In the offline test each role is a separate namespace/process, not a provisioned
OS identity. Cleared environment; synthetic home, profile and cwd only. Each
sees read-only `/node`, the locked loader and libraries, `/runtime` with only
its program files, and its own `/lab`. All capabilities dropped; no host
network, checkout, devices, profile, child/worker creation, native add-on
permission or executable development tools. Node permissions restrict filesystem
access to the two named roots. This is defense in depth, not certification of
an adversarial sandbox.

| Role | Program and accepted arguments | Additional access | Inherited descriptors (direction from role) |
| --- | --- | --- | --- |
| Manager | `manager.mjs run CASE`, one literal ID from `cases.json` | Sole writable SQLite journal/lock in new private scratch; no Pi modules | Worker in/out 0/1; current reader out/in 3/4; barrier observer out/in 5/6; rollback reader out/in 7/8 |
| Manager inspection | `manager.mjs inspect CASE` | Existing manager scratch mounted **read-only** after processes end; no controller, worker or grant | Result out 1 only |
| Worker | `worker.mjs`, no arguments | Locked `/runtime/node_modules` read-only; private disposable Pi session directory writable, no manager files | Fake-call observer out 3; work in/out 4/5; standard I/O discarded |
| Reader | `reader.mjs current` or `reader.mjs legacy`, separate processes | Empty read-only scratch, no database, modules or project | Reader in/out 0/1 only |

Only fixed, canonical JSON + LF, at most **4,096 bytes including LF**. Reject
invalid UTF-8, duplicate keys, partial, oversized or unexpected frames. Blocking
one-frame exchanges and fixed callbacks create exact test barriers. The
worker accepts one retirement or one fixed operation under the manager epoch;
it chooses its own constant invented input, inert tool declaration and scripted
faux reply. There is no prompt, model, filesystem path, tool or shell field.
Deltas and final carry the operation and epoch. The worker blocks in the SDK
callback after each delta and waits again after the final. It cannot advance
past a fault boundary merely because the supervisor was slow.

The manager commits an immutable admission **before** dispatch. Only the first
successful insertion permits dispatch. Rejection, replay, changed scope, stale
writer, final response, idle or lock release cannot mint a permit. Two separate
delta rows precede an atomic final row and completion receipt. Dirty and pending
are independent holds; an already completed operation can still have a dirty
controller. Each case is one-shot: the program refuses any existing journal for
`run`, even after a clean exit. Uncertainty permits inspection only. No restart,
controller takeover, automatic grant renewal, resend, manual settlement or
rollback of the database is implemented.

A v2 reader uses scoped objects with a stream, epoch, opaque grant and bounded
page. A different v1 process uses compact tuples, one record or an empty result;
its private channel and handle bind the same scope. Only the manager issues a
grant. Check authority and the exact cursor again on delivery. Reject stale
callbacks, gaps, bad versions and wrong grants. Expiry uses a monotonic deadline
with an injected advance for the expiry test. Both readers are read-only.
They neither supervise the worker nor possess its descriptors. The **test**
pauses to verify the controlled reader exchange; it is not an asynchronous
service or proof that any arbitrary broken reader cannot stall a live worker.

## Frozen interruption matrix

[Machine-readable cases](../fixtures/host-candidate/cases.json). A separate
observer checks the exact sequence `ready → admitted → delta → final → committed`
up to the specified cut. `ready` follows acquisition, before admission;
`admitted` precedes delivery; `delta` follows the first committed delta;
`final` follows receipt of the full answer but **precedes** completion;
`committed` precedes clean release. No timing sleeps or process polling.
Rows count only journaled deltas and final; `none` means no operation.

| Cases | Fake calls each | Expected durable outcome | Rows | Controller |
| --- | ---: | --- | ---: | --- |
| Worker unavailable | 0 | rejected | 0 | clean |
| Manager lost before admission | 0 | none | 0 | dirty |
| Manager or worker lost at admitted (two cases) | 0 | admitted, unresolved | 0 | dirty |
| Manager or worker lost at first delta (two cases) | 1 | admitted, unresolved | 1 | dirty |
| Manager or worker lost at final (two cases) | 1 | admitted, unresolved | 2 | dirty |
| Manager lost after commit | 1 | completed | 3 | dirty |
| Stale controller; rejected duplicate (two cases) | 0 | rejected | 0 | clean |
| Replace v2 with v1 during streaming; expire and replace (two cases) | 1 | completed | 3 | clean |
| Roll back reader after commit, before reading final | 1 | completed | 3 | clean |

**Previous offline result (PR #18; rerun required for the new lock):**
all 14 cases passed, 8 counted fake invocations, zero real
model or tool calls. The observer counts notifications emitted at the faux
provider callback on a separate descriptor, correlated by operation and epoch,
not by manager assertions, deltas or final status. It verifies all process exits
and a fresh read-only journal inspection. This is independent of manager state,
not a trusted witness against a dishonest worker. Missing, extra or inconsistent
observations fail the case; they never imply permission to retry. The observer
stores no transcript. The worker and manager never share writable storage.

The offline harness triggers actual process exits by closing the designated
channel, **not** by externally killing a supervised process. A manager cut closes
its barrier input; a worker cut closes only worker input and waits for worker
exit before reporting loss to the manager. These unclean exits do not model
host power failure. A future **separately approved** operator would stop the
specified process at the same barrier, independently confirm process-group
state, inspect the surviving evidence and compare against this matrix. A
missing peer, unexpected exit or observer failure outside a scripted case
means stop and preserve uncertainty, not substitution or recovery by replay.

## Unapproved operational work

OpenCode remains the sole coordinator. Before requesting any host run, review
provenance, directory ownership, three distinct restricted temporary identities,
an independent observer, private OS-peer-checked reader socket/bridge, supervisor
lifetime independent of SSH, enforced limits and teardown. These are **not** in
the candidate. The proposed ceiling is one manual exercise, 30 minutes including
cleanup, 512 MiB aggregate memory, 64 MiB writable scratch, zero network,
credentials or spend, no boot activation or restart. Those limits have **not**
been enforced or measured here. Do not relax them silently. Confirm removal of
all temporary identities, channels, processes, units and scratch independently.
Do not destroy unexpected evidence or promote the candidate on failure.

An approved host test would not authorize any device, Mac preview, incumbent
read, live provider, tool access, external write, real transfer or change of
operational responsibility. See [approval gates](development-session.md).
