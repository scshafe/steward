# One development stream · version 1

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
reads `~/Library/Application Support/Steward/connection.json` containing
`host`, `port`, `user`, `stream` (uppercase UUID), `purpose` (`development`
for the connected app, `rehearsal` only for the fixed check). The private folder (0700)
also holds `device` and `known_hosts` (0600; host alias `steward-desktop`).
The SSH child uses a fixed command, batch mode, no agent, multiplexing or
shared configuration. The device key's custody and loss plan need separate
review. `--offline-preview` always wins. A stream-exclusive file lock and
Keychain-protected AES-GCM bookmark hold draft, pending identity, recovery
text, anchor, highest observed epoch and head. A missing half, locked key or
unsupported bookmark stops access. The transcript stays in memory. Reconnect
rebuilds it from zero and checks the stored high-water marks. Disconnect,
sleep or a six-second response lapse withdraws history and composing rights.

One compact UTF-8 JSON value plus LF per frame, maximum 524288 bytes including
LF. No duplicate fields, trailing material or partial EOF. One request in
flight per client. Requests have exactly `v:1`, `stream`, fresh `request`
UUID, `action` and `after` (contiguous sequence applied on this channel).

- `read` may also contain `lookup`: `{id,epoch,base,digest}`. The digest is
  standard padded base64 SHA-256 of the exact UTF-8 owner text. No submission
  text or capability acquisition on a read.
- `claim` requires an explicit gesture at the current head. The lease belongs
  to that socket alone. A reconnect always starts with `read`.
- `submit` includes `lookup` and `text`. `base` equals `after`. Save A's
  identity and retire A before sending once. B is independent. A missing
  receipt remains uncertain. Only a definitive rejection can offer recovery
  into an empty draft. New text is limited to 32000 UTF-16 units.

Replies echo `v,stream,request` and include `epoch,head,rows,receipt,status,
composing,mayClaim,progress`. At most 96 contiguous `{seq,kind,body}` rows;
kinds `owner,answer,tool,notice`. Catch up to the first authenticated head
before display. Reads follow the tail at short intervals while running.
`progress` replaces the previous provisional text, never reasoning or raw tool
I/O. `status` is `offline,idle,running,held`; `receipt` is null or the lookup
plus `status:accepted|completed|rejected`. A completed conversation turn is
not proof that an external effect succeeded.

## Private operator inputs and cutover

1. Obtain an independent review and a specific idle window. Account for all
   pending work and prior interruptions. Never use an interrupted request as a
   test. The incumbent owner must supply its selected leaf and local Pi 1.12.0
   HTML export **from that session**, not a reconstructed last entry. Treat the
   export as sensitive as the database. Fence the old writer before capture.
2. Handoff config: `source` (frozen JSONL), `exported` (HTML), `custody`
   (empty private directory), `attestation` with `stream,session,cwd,leaf`,
   `scope` (`development` or a separate tool-free `model` pilot), `sdkHash`,
   ordered `instructions:[{path,sha256}]`, `worktree:{branch,head,index,
   unstaged,untracked}` and `external:{idle,fenced,queued,running,
   pendingApprovals,unresolved,receipts}`. Use the exact Git ID for head,
   independently captured SHA-256 hex for inventories, receipts and SDK entry.
   Record paths, modes and bytes including untracked content in the inventories.
   These are operator attestations, not facts inferred by the adapter. Require
   idle, fenced and zero outstanding counts. `seal` checks all tree entries
   including inactive forks, header, selected leaf, model, effort, tool names,
   instructions and last stop. It exclusively creates `original.jsonl`,
   `candidate.jsonl`, `manifest.json`. Record the manifest digest independently.
   Re-capture external evidence and run `verify` before admission. Never expose
   custody to the worker; stage only the manifest and candidate copy separately.
3. Manager config: `stream,directory,witness,client,worker,gatewayUid,workerUid,exercise,
   readUntil,sendUntil`. Use separate private 0700 store directories, the two
   socket paths, distinct positive UIDs and UTC epoch milliseconds. Read window
   at most 24 hours; start with `sendUntil:0`, `exercise:false`. Worker config: `stream,worker,
   managerUid,lock,manifest,manifestHash,worktreeHash,externalHash,file,scope,
   until`. `file` is the staged copy; start in the attested working directory.
   Recompute and check inventory hashes before starting. Authorize read-only
   parity first. The worker selects the exact leaf rather than the last entry.
4. Only after separate approval for billing, provider, isolation and tools:
   verify the entire SDK dependency closure, `sdk` entry, `profile`, scope,
   `parityApproved`, `oldWriterFenced`, `noOverageConfirmed` and aligned
   deadlines. Flags record operator decisions; they cannot enforce a spending
   limit. No key, router or paid fallback. Enforce tool filesystem, network
   and credential isolation **outside** Pi before granting development scope;
   unrestricted shell access under a credential-bearing account is unsuitable.
   Check a fresh disposable turn first. Require exact loaded prompt, context,
   tool schemas, model and effort, then a persisted descendant and matching
   answer before completion. Errors, quota, retries or lost workers hold.
5. Run the manager and worker in separate supervised control groups with
   `Restart=no`, `KillMode=control-group`, `NoNewPrivileges=yes`, read-only
   release, private scratch, explicit writable paths and denied network by
   default. For the first isolated rehearsal use the **fictional** worker
   [release](host-candidate.md) only, 30 minutes including removal, 512 MiB
   aggregate memory, 64 MiB scratch, no credentials, network or project mounts.
   Deliberately terminate each process at each approved barrier and independently
   verify the journal, peer isolation, resource use and absence of surviving
   children. Pipe loss alone does not count as supervised termination.

## Recovery and removal

The manager commits a single decision and any owner row before dispatch.
Every event and completion must match the active operation. The attached
watermark and separate receipt index advance atomically with the primary.
Rollback of just the primary fails. This **does not** cover rollback of both
stores, compromised manager credentials or loss of the machine. Independent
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
copy. `binding.json` identifies a fresh stream. Use a separate `exercise:true`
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
