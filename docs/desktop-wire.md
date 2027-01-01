# One development stream · client protocol 1, handoff 2

This is a review candidate. The supplied bundle and bare executable default
to a fictional in-memory peer. There is no installer, enrollment wizard,
credential material, automatic service start, session discovery or migration.
See [the exit test and approval boundaries](development-session.md).

## What runs where

| Component | Authority |
| --- | --- |
| Mac `DesktopSession`, `DevelopmentWindow`, `DesktopLink` | One reader, one optional composing lease. Render Markdown, Terminal or adjustable Split; never start a host or execute a project command. |
| `src/desktop/gateway.mjs CLIENT_SOCKET MANAGER_UID` | Dedicated SSH forced command. Require original command `steward-desktop-v1`. Relay one byte stream; no session file, SQLite or model access. |
| `src/desktop/service.mjs initialize\|serve CONFIG` | Independent foreground manager. `initialize` requires new stores; `serve` requires both existing stores. Own the journal lock, epoch, worker channel, admission and receipts. |
| `src/desktop/worker.mjs CONFIG` | One separately supervised process under the existing exclusive file lock, inherited via `flock --no-fork`. No discovery, replacement or automatic restart. `read` projects the sealed tree without importing Pi. Execution requires a new, explicitly authorized process and exact manifest scope. |
| `src/desktop/tools.mjs CONFIG` | Isolated tool broker. Private inherited pipes to the worker and a separate receipt channel to the manager. No credential, Pi history, client socket or network access. |
| `src/desktop/handoff.mjs seal\|verify CONFIG` | Offline operator only. No SDK. Consume private evidence, never parse the HTML as executable code. Never overwrite an original or restore a stale copy. |

Entry points run under Node 24 on Linux. `peer.py` requires the system Python
3 standard library. The manager verifies both peer UIDs and each peer verifies
the manager on the connected Unix socket (`SO_PEERCRED`, inherited fd 3).
Separate manager-owned mode 2710 directories with **different** groups,
mode 0660 sockets, no default ACLs, one role per group. No TCP listener.
Use root-controlled immutable binaries, dependencies, config and parents.
Config paths are canonical absolute paths; regular single-link files,
owner root or the service UID, mode 0600 or restricted 0640. Run with an
allowlisted environment, no inherited provider keys, preloaders or agents.

## Enrollment and message protocol

One reviewed stream UUID denotes exactly one project, owner, device,
Pi identity, starting checkpoint, branch lineage and policy. Never reassign
it. Change the stream when replacing, editing or withdrawing history. SSH
authentication with a separately pinned server key replaces the proposed
TLS layer. Private routing alone grants nothing. Restrict the account to the
forced command, public key only, no PTY, forwarding, user startup code or
extra keys. Revoke by disabling the key **and** closing existing channels.
The manager only allows access during a bounded operator-approved window.

Only a separately reviewed connected bundle with `StewardPreviewOnly=false`
reads `~/Library/Application Support/Steward/Development/connection.json` containing
`host`, `port`, `user`, `stream` (uppercase UUID), `purpose` (`development`
for the connected app), and `access` (`read`, `snapshot` or `compose`). A read-only
enrollment cannot claim or submit even if the server offers a lease. Changing
this setting requires a fresh launch and never grants server authority. The
rehearsal uses `purpose:rehearsal` in the parent folder and its own Keychain
service. Never move an old credential into the development directory.

`snapshot` is for an immutable, explicitly labelled export review while the
terminal retains ownership. Give it a distinct stream, epoch 1 and an
independently verified `snapshot` pin in the enrollment. The pin is base64
SHA-256 of UTF-8 `desktop-snapshot-v1:STREAM\n` (uppercase UUID and a single
LF) followed by each ordered `seq:kind:byteCount:body`, using decimal numbers
and the exact UTF-8 bytes. No normalization, separator or final newline.
The client checks the full projection before disclosure or cursor advance,
on every reconnect. Only idle read-only pages at one fixed head are accepted;
limit 10,000 rows and 8 MiB of text. A snapshot cannot become a live stream.
Compare the verification line to the expected pin and count, never count alone.
An export verifies a selection, not a frozen source, current writer or
recoverable checkpoint.

The private folder (0700)
also holds `device` and `known_hosts` (0600; host alias `steward-desktop`).
The SSH child uses a fixed command, batch mode, no agent, multiplexing or
shared configuration. The device key's custody and loss plan need separate
review. `--offline-preview` always wins. A stream-exclusive file lock and
Keychain-protected AES-GCM bookmark hold draft, pending identity, recovery
text, anchor, highest observed epoch and head. A missing half, locked key or
unsupported bookmark stops access. The transcript stays in memory. Reconnect
rebuilds it from zero and checks the stored high-water marks. Disconnect,
sleep or a six-second response lapse withdraws history and composing rights.
`--verify-development` makes this same client read-only for its whole lifetime.
It opens the window, catches up, withdraws history and reconnects, comparing
all rows without printing their contents. Only its success line is evidence.
The check requires an idle stream. Neither a preview nor a partial page passes.

One compact UTF-8 JSON value plus LF per frame, maximum 524288 bytes including
LF. No duplicate fields, trailing material or partial EOF. One request in
flight per client. Requests have exactly `v:1`, `stream`, fresh `request`
UUID, `action` and `after` (contiguous sequence applied on this channel).

- `read` may also contain `lookup`: `{id,epoch,base,digest}`. The digest is
  standard padded base64 SHA-256 of the exact UTF-8 owner text. No submission
  text or capability acquisition on a read.
- `claim` is the first step of **Send** (or ⌘Return) when the current
  connection lacks a composing lease. No separate toggle. Only the same
  uninterrupted connection, draft revision, epoch and head may proceed to
  `submit`, once. The lease ends on submission or disconnect; another
  client can claim when idle. A reconnect always starts with `read`.
  It never claims.
- `submit` includes `lookup` and `text`. `base` equals `after`. Save A's
  identity and retire A before sending once. B is independent. A missing
  receipt remains uncertain. Only a definitive rejection can offer recovery
  into an empty draft. New text is limited to 32000 UTF-16 units. A leading
  slash after whitespace is refused before dispatch, including a bare path.

Replies echo `v,stream,request` and include `epoch,head,rows,receipt,status,
composing,mayClaim,progress`. At most 96 contiguous `{seq,kind,body}` rows;
kinds `owner,answer,tool,notice`. Catch up to the first authenticated head
before display. Reads follow the tail at short intervals while running.
`progress` replaces the previous provisional text, never reasoning or raw tool
I/O. `status` is `offline,idle,running,held`; `receipt` is null or the lookup
plus `status:accepted|completed|rejected`, or, only after the offline procedure
below, `status:interrupted` with `end` (the final notice sequence). A completed
conversation turn is not proof that an external effect succeeded.

An interrupted receipt binds the original admission, never a new submission.
Only a later epoch may deliver it. An updated reader pins that lookup and
notice position even across restarts during pagination (bookmark version 2
or 3, as described below).
It retires the lookup only after verifying the matching owner bytes, activity
and interruption notice. It keeps the second draft and anchor and requires a
fresh Send gesture. Older clients cannot read the new receipt or a partial
verification. Update the enrolled reader first. After verification, version 1
fields have no pending or restorable request. Downgrading and resaving can
lose the optional local interruption indicator but not the journal notice.

The reader also understands two narrowly bounded legacy interruption receipts
without `settledThrough`. For `phase: "compaction"` the exact owner row is
followed by `Compacting context` and a compaction-specific terminal notice.
For `phase: "dispatch"` only the owner and the pre-dispatch notice are allowed.
Both require the authenticated lookup and exact endpoint. They retain bookmark
versions 4 and 5 respectively, including after validation, until a new send.
An idle status, a missing result or text alone cannot establish either outcome.

### Optional execution evidence

Witnessed development pages also carry `settledThrough`: zero, or the **owner
row sequence** of the latest terminal admission. This includes certified
interruptions. The manager serializes turns, so every earlier admission also
has a disposition. The watermark can advance on an empty page, without a new
row. It must never decrease on a connection. Other managers omit this field.
Snapshots cannot include execution evidence.

On these pages, managed rows may carry `evidence` in addition to the original
`seq,kind,body`. `turn` is the corresponding owner sequence. No provider ID,
operation UUID, argument, path, digest or raw result is part of this projection.

| Row | Evidence |
| --- | --- |
| Owner | `{turn,outcome:"admitted"}`. Admission alone says nothing about completion. |
| Tool reservation | `{turn,call,tool,outcome:"reserved"}`. `call` is this row's sequence. |
| Tool record | Same `turn,call,tool`; `outcome` is `recorded`, `declined`, `changed`, `unchanged`, `syntaxPassed`, `syntaxFailed` (plus `line`), `testsPassed`, `testsFailed` or `runnerSucceeded`. |
| Special notice | `{turn,outcome:"noReply"}` for the single empty-stop notice, or `{turn,outcome:"interrupted"}` at the signed interruption endpoint. |

The client checks each reservation/record pair, even across page boundaries.
It keeps both rows for protocol checks and shows one activity at the
reservation, remapping an anchor on the result to that position. The owner
status is a separate, neutral conversation receipt. An intermediate answer
cannot convert an interruption into a completion. A silent stop requires the
exact notice, no other activity and a covering watermark. A missing tool
result on a held turn remains unresolved. Text in a reply, a historical tool
row or provisional progress cannot attest execution.

On a paginated reconnect, keep the pending lookup until the exact owner
bytes and the completed turn have been checked. A partial completion or
typed interruption uses bookmark version 3, pinning any observed evidence
requirement across disconnects. A partial legacy interruption still uses
version 2. A client that does not recognize the version must stop. Return
to version 1 after verification, keeping the next draft and anchor. These
checks never submit or restore an interrupted or completed message.

## Private operator inputs and cutover

1. Obtain an independent review and a specific idle window. Account for all
   pending work and prior interruptions. Never use an interrupted request as a
   test. The incumbent owner must supply its selected leaf and local Pi 1.12.0
   HTML export **from that session**, not a reconstructed last entry. Treat the
   export as sensitive as the database. Fence the old writer before capture.
2. Handoff config: `source` (frozen JSONL), `exported` (HTML), `sdk` (absolute
   installed `@earendil-works/pi-coding-agent/dist/index.js`), `custody`
   (empty private directory), `attestation` with `stream,session,cwd,leaf`,
   `version:2`, `scope` (`development` or tool-free `model`), `sdkHash`,
   `runtimeHash`, `contextHash`, `policy`, ordered `instructions:[{path,sha256}]`,
   `worktree:{branch,head,index,files}` and `external:{idle,fenced,queued,
   running,pendingApprovals,unresolved,receipts,contextHash,policyHash}`.
   Use the incumbent's `buildSessionContext()` digest and independently
   observed effective permissions. Digests are lowercase SHA-256 of the
   original bytes or compact UTF-8 `JSON.stringify` in producer field order.
   Capture policy and receipts separately; a tool declaration does not
   establish authority. Require idle, fenced and zero outstanding counts.
   `seal` checks the runtime and workspace below and all tree entries
   including inactive forks, header, selected leaf, model, effort, tool names,
   instructions and last stop. It exclusively creates `original.jsonl`,
   `candidate.jsonl`, `manifest.json`. Record the manifest digest independently.
   Re-capture external evidence and run `verify` before admission. Never expose
   custody to the worker; stage only the manifest and candidate copy separately.
3. Manager config: `stream,origin,directory,witness,client,worker,gatewayUid,workerUid,exercise,
   readUntil,sendUntil`. Use separate private 0700 store directories, the two
   socket paths, distinct positive UIDs and UTC epoch milliseconds. Read window
   at most 24 hours; `initialize` requires `sendUntil:0` for a sealed stream.
   Use `exercise:false`. Pin
   `originFor(manifest, publicKey)` from the independently checked manifest
   and operator's base64 DER Ed25519 public key. Worker config: `stream,worker,
   managerUid,lock,manifest,manifestHash,publicKey,externalHash,file,scope,
   until`. `file` is the staged copy; start in the attested working directory.
   Recompute and check inventory hashes before starting. Authorize read-only
   parity first. The worker selects the exact leaf rather than the last entry.
4. Only after separate approval for billing, provider, isolation and tools,
   start `serve` on the verified stores. For development, give the manager and
   broker opposite ends of a new private Unix stream socket pair as descriptor
   **3** before starting them. Only those two processes inherit this pair.
   The manager writes an exclusive private `activation-EPOCH.json` in its
   store directory. Independently verify this opening and the latest receipts
   before signing. Provide `sdk`, `profile` and a fresh `grant` (below) to
   a new worker. A missing grant, lost channel or expired window is a stop,
   never an instruction to restart with an old authorization.
   Align its `until` with `sendUntil` (read-only: `readUntil`). The manager
   drains two seconds early: stop accepting, finish accounted work, retire
   an idle worker at its exact checkpoint, serve reads until expiry. Ambiguous
   loss remains held. A signature cannot enforce a spending limit. No API
   key, router or paid fallback. Enforce filesystem, network and credential
   isolation **outside** Pi before granting development scope.
   Check a fresh disposable turn first. Require exact loaded prompt, context,
   tool schemas, model and effort, then a persisted descendant and matching
   final response before completion. Errors, quota, retries or lost workers hold.
5. Run the manager and worker in separate supervised control groups with
   `Restart=no`, `KillMode=control-group`, `NoNewPrivileges=yes`, read-only
   release, private scratch, explicit writable paths and denied network by
   default. For the first isolated rehearsal use the **fictional** worker
   [release](host-candidate.md) only, 30 minutes including removal, 512 MiB
   aggregate memory, 64 MiB scratch, no credentials, network or project mounts.
   Deliberately terminate each process at each approved barrier and independently
   verify the journal, peer isolation, resource use and absence of surviving
   children. Pipe loss alone does not count as supervised termination.

### Evidence and activation

- `inventory.mjs` measures a frozen, canonical standalone checkout, symbolic
  local branch, loose or packed ref and self-contained v2 Git index. It
  includes directories, names, modes and every file outside top-level `.git`,
  including ignored, unstaged and untracked files. No Git subprocess. Reject
  links, special files, recognized secret paths, nested repositories, split
  indexes and in-progress operations. This is not secret discovery or a way
  to freeze an active checkout. Use an independently reviewed clean room.
- `measureRuntime` covers Node, seven Linux libraries and the full installed
  module tree including internal links, modes and bytes. Verify the application
  release separately. Require immutable mounts, clean parents and environment,
  no additional module paths, plugins or dynamically discovered dependencies.
- Pin the original checkpoint, context, workspace, manifest, permission scope,
  policy, projected history and verification key for the lifetime of a stream.
  The manager checks the initial ordered `{kind,body}` rows against the sealed
  projection before disclosure. Restore by verifying the original byte
  prefix and exact append path, including when the original leaf was not the
  last file entry. Older rehearsal stores or manifests without the projection
  and effect evidence are incompatible. Never synthesize missing receipts.
- `grant:{observation,signature}`: independent offline authority verifies the
  writer fence, tool policy, queues, unresolved outcomes and latest receipt
  evidence. Sign `activationBytes({stream,epoch,origin,state,scope,until,challenge},
  observation)` from `authority.mjs`, Ed25519, signature in standard base64.
  `state` is `{checkpoint,contextHash,workspaceHash}` from the last verified
  completion, initially `origin.initial`. `observation` includes `issued`
  (UTC ms), `receipts`, `idle:true`, `fenced:true`, zero `queued,running,
  pendingApprovals,unresolved`, `policyHash`, `noOverageConfirmed:true`,
  `parityApproved:true`. `challenge` binds a fresh random `nonce` and `receipts`
  to the exact manager launch. `receipts` must match the independently observed
  SHA-256 of the compact array of `{id,epoch,base,status,request,proof}` in
  ascending ID order. Include refusals. `request` is the original base64 body
  digest; `proof` is the SHA-256 hex of the worker proof or null for a refusal.
  Do not copy a claimed digest from the opening into an approval. The manager,
  worker and (for development) broker each verify the signature before use.
  Maximum age five minutes, maximum lifetime one day. No signing key in any
  role. A previous signature fails even after rollback of both stores; a new
  signature cannot establish freshness without independent current evidence.
- The baseline `policy` contains `read,grep,find,ls,edit,write,bash`, each an
  array of approved existing relative file names. Empty means disabled, all
  empty for `model`. Only active names may be declared; ordered schemas,
  prompt and context must match. No widening or silently narrowing permissions
  to pass parity. The broker accepts UTF-8 text up to 1 MiB, stages edits
  before writing and syncs the existing file. `ls` and simple `find` globs
  operate on the approved view; `grep` requires `literal:true`. `bash` is
  restricted to the exact string `node --check PATH` for an approved `.mjs`
  file. The broker gives the pinned Node parser the bytes on stdin. No shell,
  arbitrary execution, directory creation or general build/test permission.
  A broader incumbent configuration is **incompatible** with this release.
- A separately approved development policy may also sign
  `project:{sourceDirs,nodeTest}`. `sourceDirs` explicitly grants access to
  **all** direct `.js`, `.mjs` and `.swift` source children with safe
  names, present or future, of listed existing relative directories.
  Individually listed files retain their exact narrower grants. Creation is
  exclusive, with file and parent-directory sync. Do not grant a directory
  containing withheld source. No nested creation. With `nodeTest:true`, the
  sole extra command is `node --test`, via a separate inherited descriptor 4
  from the broker to the supervisor. No raw command or arguments cross it.
  The supervisor must check the stream, epoch, admission, call and current
  workspace against the independently recorded reservation. Run the fixed
  tests on an isolated read-only copy without credentials, communication
  descriptors or network, with resource and time limits. Return a bounded
  `{request,passed,summary}` where `request` fingerprints the exact frame;
  a failed test is reported as a failed test, not a lost operation. Do not
  enable this policy without that runner. It never permits a general shell.
  With this explicit project policy the broker can return a witnessed
  `declined · no action` result for known pre-execution refusals such as an
  unapproved command or file. Its tool result describes the restriction to
  Pi and must bind an unchanged workspace. A normal syntax error reports
  a line number without echoing source text. This is distinct from a refusal
  of the owner's message. Missing results, exceptions and uncertain effects
  still stop execution. A completed reply does not imply an edit was made.
- The supervisor must give the model worker an empty directory at the same
  `cwd`, with only a staged candidate, instructions, isolated profile and
  required runtime. Cross-connect its stdin/stdout to the broker's stdout/stdin.
  The independently configured broker receives `stream,epoch,manifestHash,
  publicKey,until,cwd,sdk,runtimeHash,policy`, immutable dependencies and an
  isolated checkout writable only at the approved edit/write targets. No
  other writers. No broker or receipt descriptor for `model` or `read`.
  The host, not a model, terminates both groups on expiry or loss.

### Independent file effects

The broker sends the activation fingerprint to the manager over descriptor 3,
then requests `begin` for the one durably admitted operation and its current
workspace. For each serialized call:

1. The broker sends `reserve` with the call ID digest, tool name, argument
   digest and pre-operation workspace hash. The manager commits the reservation,
   witness and corresponding tool activity before acknowledging. No execution
   without the matching acknowledgement.
2. The broker runs the scoped operation, verifies the checkout and returns
   `record` with the call ID digest, result digest and post-operation workspace
   hash. The result goes to Pi only after the manager commits this evidence.
   The manager accepts no tool activity rows from the model worker.
3. `finish` closes that operation's broker channel state. Completion also
   requires the *worker's* independently observed, persisted call sequence,
   arguments, results and final workspace to agree with the broker ledger.
   The worker compares the exact Pi start events to the saved declarations.
   Only for comparison with the broker, it accounts for Pi 1.12 dropping
   explicit `null` at known optional top-level fields (such as `bash.timeout`)
   before execution. Required, unknown and nested keys and non-null values
   stay intact. A matching call count alone cannot settle a turn.

The manager stores no raw tool arguments or outputs. Each broker request waits
for an acknowledgement of that exact frame. A lone reservation means an
unknown outcome. A recorded edit with a missing conversational completion
is still held. Inspect the two records independently; neither permits replay.

For a scoped syntax or test command, the broker's `record` also carries
`check:{kind,passed}` with optional `counts` for tests or `line` for a parser
failure. The manager verifies the call, arguments, unchanged workspace and
**exact** result digest reconstructed from these fields. It writes the check
as a private `{v:1,check}` tool event in the same witnessed transaction as
the ordinary effect. This preserves the worker trace and proof format.
Reopen repeats the check, including on pending and interrupted turns.
Untyped historical checks remain `recorded` with no inferred verdict.
A typed rehearsal result containing extra diagnostics or differently
formatted counts fails verification unless its bytes were already canonical.
Preserve the rejected pair for inspection; never strip the verdict or
reinterpret a mismatch as a legacy record.

The isolated runner's correlated exit verdict is authoritative. Only a
recognized, consistent summary trailer can add `tests,pass,fail,skipped,
durationMs,scope` to `counts`. `noPty` and `noPtyOrPeer` identify the excluded
checks. The broker returns a canonical summary to the worker, omitting
diagnostic text and test names. Success without usable counters, including
zero executed tests, is a neutral `runnerSucceeded`, not proof of passing
tests. A failed runner still reports failure even without counters. These
subset checks do not replace full independent verification.

## Recovery and removal

The manager commits a single decision and any owner row before dispatch.
Every event and completion must match the active operation. The attached
watermark and separate receipt index advance atomically with the primary.
V2 witnesses the original request digest, including refusals, every projected
row with its sequence and admission, and the ordered broker records. Completion
requires the exact persisted descendant, ordered successful tool calls and
results matching observed IDs, names, arguments, content, details and usage,
plus matching answer and event hashes. The candidate is synced before
acknowledgement. Each transition stores before/after state and proof hashes;
reopen rechecks the chain, rows, requests, effects and witnessed proof digests.
This does not make file effects and journal commits a single transaction:
a cut in between keeps the admission open for inspection.

A simple user/assistant exchange can end in an explicit empty text block.
Only a matching, settled `stop` with that persisted block, no other activity
and no tools can close with zero answer rows. The manager verifies the empty
text digest and a single `Model stopped without a text reply.` notice. This
means the exchange ended; it claims neither an answer nor task success.
Missing output, reasoning alone and lost completion still hold.

### Operator-certified interruption after recorded tools

If a provider attempt is unconfirmed, never infer a reply or issue the
request again. A separately authorized offline operator can preserve a
fully accounted tool prefix in a **fresh pair** with an `interrupted`
disposition. There is no online transition to this status. Retain the held
pair, its reservation, the exact Pi bytes and the failed attempt. Fence all
writers, prove the connector and descendants have exited, independently
restore the prior generation and verify the suffix, branch, model, context,
ordered declarations, validated arguments, tool results and final checkout.
An unmatched tool reservation, unexplained mutation, missing result or
unverified context still blocks recovery. Never construct a final message.

Copy the original decisions, requests, effects, events and proofs, preserving
the admission ID, epoch, base and body. For that one interrupted admission,
append exactly the `interrupted` notice from `journal.mjs`, with its witness,
and store `{record,signature}` as the witnessed proof instead of a completion.
The offline signature over `interruptionBytes` binds the stream, origin,
workspace boundary, lookup, before/after state, full ordered effects and
projected operation rows including the notice, tool trace, unknown request
digest and incident commitment. The latter must bind the held descriptor,
independent prior generation, backup, fault, exact relay inventory, offline
verification and fence evidence. An intermediate answer remains intermediate.

Reopen only with a separately verified `expected` descriptor. The challenge
and independent observation then also include `sealed`: the fingerprint of
the ordered `[id,{end,proof}]` entries for all interruptions, where `proof`
is the fingerprint of the signed proof. `unresolved:0` means no outstanding
executable work; it does not erase these permanently unknown provider outcomes.
The interruption signature grants no execution. Require independent backup
verification, new authority and an explicit new owner submission.

For a fenced, closed v2 pair, `journal(dir, stream, false, witness, origin,
{inspect:true})` acquires the same exclusive lock and validates the pair
without advancing its epoch. It returns a descriptor including the receipt,
row and effect digests, revision, pending operation, current state and holds.
Use a fresh quarantine for restore inspection; never open an untrusted SQLite
file. The supervisor can require `expected` in the manager config, the
fingerprint of this exact descriptor obtained independently. A mismatch stops
before epoch advance or opening sockets. Never compute this expectation solely
from the files being checked. A protected launcher must require it on every
reopen, reserve the launch outside both rollback domains and keep that hold
until all writers have verifiably stopped and a new backup is verified.
The descriptor is not a backup, and a launch reservation alone does not
protect the contents of work since the last checkpoint.

A supervisor can also inspect a **new, offline copy** with a signed `boundary`
in the journal options. Its witness must pin the new `{origin,boundary}` pair.
The signature binds the stream, prior origin digest, last old epoch, exact
completed operation and proof, new workspace digest and new origin (including
the policy). The original history seed and initial workspace stay in the
origin. Replay checks all old effects against the old checkout, changes only
the workspace digest after the identified proof, then checks later epochs
against the new checkout. The supervisor must independently verify the old
pair, both inventories, the authorization and the exported successor before
signing or admitting a writer. No live migration or client action is provided.

Rollback of just the primary fails. An opening challenge prevents reusing
an old execution grant. It **does not** detect rollback of both stores on
its own, protect a compromised manager or recover a lost machine. Independent
freshness, protected backups, recoverable key custody and authenticated effect
evidence remain deployment gates. A dirty start permits inspection only.

For a client update keep the host running, close the old lease, open the new
reader and inspect A and B before composing. On failure use a compatible
previous reader; the old fictional-only preview is not a live rollback client.
To stop the host, disable new access, wait for accounted idle, stop the manager
first, then fence the worker and all descendants. Verify process groups,
lock, sockets and permissions. Preserve both journals, current candidate and
all outstanding evidence. Only before new admission, after independent parity
and fencing, may the old owner resume its original checkpoint and leaf. After
admission, reconcile forward; do not rewind. Remove only approved disposable
resources after inspection. No automatic repair or stale lock deletion.

Offline checks: `node --test`, `dev check .`, and in `apps/macos`, `swift test`.
`DesktopSessionTests` drives the actual manager over pipes on Linux. It does
not test SSH, Keychain, service installation, a live SDK or a real worktree.

### Isolated multi-turn SDK check

On a matching Linux x64 [locked offline runtime](host-candidate.md), run
`node fixtures/desktop-sdk.mjs /absolute/dependency-only/node_modules` as a
non-root user with Git and Bubblewrap. This explicit drill is separate from
`node --test`. It accepts no session, project, credential or prompt. Run
only against a verified, immutable dependency tree. The worker fixture
substitutes Pi's local faux inference and a synthetic subscription status
inside its offline process. The host creates a disposable Git checkout, one
ephemeral signing identity and fresh stores. No private host directories or
project tree are mounted in the model worker. The broker has no profile or
session mount. Its only writable project file is the fictional sample.

The drill exports from the real SDK, seals a non-final leaf, opens a separate
reader with no SDK, submits three turns (including a silent stop), replaces
readers, checks all seven scoped tool names and duplicate receipts, restarts,
forces SDK threshold compaction during another turn and opens a new worker
on the compacted context. It withholds the final completion after another
file edit, then checks both the broker's recorded effect and the held admission
without replay. A separate pipe counts simulated
requests. This tests the desktop controller, worker protocol, adapter and
broker; it uses a fixture fence, local pipes and no SSH, real provider,
installed supervisor or physical crash. Do not deploy either fixture.

### Separate synthetic Mac link check

Use only a new `exercise:true` manager (30-minute maximum), separately
isolated `fixtures/desktop-link-worker.mjs` with `stream,worker,managerUid,until`
and a distinct `purpose:rehearsal` device enrollment. Never mount the SDK or
worktree. The manager accepts one fixed sample, even on the rejection path.
Build `Checks/LinkCheck.swift` with the same `DesktopLink.swift` and
`StewardCore` as the app. `prepare` creates the encrypted bookmark without
connecting. `read` requires two small responses on the same still-open SSH
channel. `send-sample` explicitly submits once and exits while streaming.
Launch `inspect` in a new process after completion to check the original receipt
and draft. Never repeat `send-sample` on an interrupted check. This test does
not exercise the separate Pi fault matrix or grant live access.

### Read-only SwiftUI check

`node fixtures/desktop-window.mjs NEW_PRIVATE_DIRECTORY` creates an invented
tree and matching HTML, seals the selected (non-final) leaf and verifies the
copy. This legacy v1 manifest is restricted to reading; provide the original
`worktreeHash` to its worker. `binding.json` identifies a fresh stream. Use a separate `exercise:true`
manager with `sendUntil:0` and the actual desktop worker in `scope:read` with
only the read-only manifest, candidate and a dedicated lock. No SDK, home,
profile, instruction files, real workspace or original custody mount.
Use an empty `/example` as the worker's working directory. Verify the
originals again with `handoff.mjs verify` after stopping the worker.

For an independently approved Mac test, build `swift build --product Steward
-Xswiftc -DSTEWARD_WINDOW_CHECK` in a fresh staging directory. Use a distinct
bundle ID, `StewardPreviewOnly=false` and a fresh `purpose:rehearsal` enrollment.
This diagnostic only issues reads. It checks the selected path across the
compaction, disconnects, checks that history disappears and waits for the
window to reconnect before exiting. Only an explicit pass on stdout counts.
Do not promote this diagnostic or its device key into a development release.
