# One invented Pi conversation across restarts

**Result: a byte-identical session file can reopen on the wrong branch.** The
isolated SDK 1.12.0 drill switched to an earlier leaf without appending. On
restart the SDK selected the last physically stored entry, with **low** effort
and different context. Selecting the separately recorded leaf recovered the
expected **high** effort, context, tool declaration and complete tree. The next
fresh invented turn descended from that selected leaf. Nothing here establishes
that the incumbent can export all of this evidence or be safely transferred.

## Scope and reproduction

This is an opt-in, offline test, not an access path. Use only an approved,
existing, dependency-only runtime with `@earendil-works/pi-coding-agent` 1.12.0
and `@earendil-works/pi-ai`, on x86-64 Linux with the [locked runtime and
libraries](host-candidate.md#what-to-verify-independently), Node v24.24.0
and bubblewrap with unprivileged namespaces. No package installation,
account, credential, profile, repository mount, model endpoint or service is
needed. Review the launcher and worker first. Never point it at an agent home,
project dependencies or private data. It is **not** in default CI.

```sh
node fixtures/pi-lab.mjs /absolute/path/to/approved/runtime/node_modules
```

Only the authorized offline tester should run it. `fixtures/pi-lab.mjs` starts
by verifying the offline artifact lock, then runs three processes in order,
requires `seed`, `resume` and `inspect` to pass, and
removes its new private scratch directory on exit. Failure stops the sequence.
There is no startup fallback outside the sandbox. No argument for session data,
prompt text, shell commands, tools or a provider exists. Never use a production
conversation or an interrupted request as a test.

- Each worker has a separate mount, PID, user and network namespace, dropped
  capabilities, no inherited home, no credential environment and no host
  network. Only Node, required shared libraries, the installed modules and
  fixed reviewed scripts are available read-only. The sandbox sees no checkout
  or host session directory. Only disposable `/lab` is writable during seed and
  resume. The original checkpoint is read-only after seed; the entire volume
  is read-only for inspection. Node permissions
  further restrict file access, subprocesses, workers and native add-ons.
- `fixtures/pi-lab-worker.mjs` uses real SDK `createAgentSession`,
  `SessionManager`, event subscription, persistence, context projection and
  `pi-ai`'s `createFauxCore`. Explicit in-memory settings, a fixed resource
  loader and an injected local model runtime replace discovery and credential
  handling. One inert tool declaration, no active built-ins or extensions.
  A tool invocation fails the drill. No cache warming, automatic compaction,
  provider retries, prompt expansion, alternate route or queue. Only a new
  scripted admission may consume a one-use fake request. The launcher never
  forwards SDK diagnostics or transcript content.

## Assertions, not operating guarantees

| Phase | Evidence required |
| --- | --- |
| Seed | Hold one OS-backed SQLite writer lock; refuse a second writer, a stale epoch and concurrent work. Admit a fresh synthetic turn before fake execution. Subscribe before prompting. Journal only text deltas, final assistant status/content and idle markers. Read the first delta with a scoped v2 object request, replace it with a v1 tuple reader **during streaming**, read the second live delta and verify the contiguous suffix against the final message. Reject bad scope, version, cursor, stale delivery and expired grant. Check identical manager and runtime objects and one call. |
| Checkpoint | Add a manually authored compaction with system checkpoint, replacement and omission edits, abandoned branch with inert command-like text, branch summary and custom entry. Persist a different fork with different effort, then select the earlier path **without writing another entry**. Save the active leaf separately with session, SDK, file, full ordered entries, tree, branch path, projection, context, effective configuration and event-journal fingerprints. Only clean release allows a new epoch. |
| Resume | Reject missing, malformed, truncated, changed, legacy v1/v2 (auto-migrating), future schema, wrong SDK or absent leaf before SDK open. Open **only a copy** of matching v3 data. Demonstrate the wrong default selection; reject an alternative valid leaf with inconsistent evidence. Explicitly branch and require parity before any fake call. Compare the full effective prompt (including model and working directory) with a fixed expectation and the persisted checkpoint, not a prefix. Verify the selected model, actual outgoing `reasoning: high`, zero retries, exact tool schema and current input at the fake request boundary. Require included edits, compaction and branch summary; exclude original, omitted and inactive text including `/fictional-command`. Verify a new operation extends the selected leaf and that the source stays unchanged. |
| Loss and inspection | Refuse duplicate operation IDs, including after epoch change. A separate synthetic 503 yields one error and idle, not a success receipt. Exit without clean release. A third, read-only process checks two completed and one unresolved admission and reopens the candidate tree without constructing an agent or model. Verify original bytes as a prefix, exact new user/answer fingerprint, roles, content, IDs, parent chain from the selected leaf and subsequent stopped turn. Apply the real activation predicate to in-memory shadows: dirty alone, pending alone and both block, only clean plus settled permits activation. The [separate manager tests](host-candidate.md) cover OS lock release after actual exit. |

**Limits:** three scripted fake requests, zero real invocations or tool calls.
This is not a Git continuity test, real compaction generation, unattended
supervisor, cross-device stream, hostile-runtime sandbox certification, power
loss test or authenticated backup. The manager/SDK and simulated readers share
a process within each phase. The separate Swift-to-Node drill exercises a pipe
with an invented controller, not this Pi runtime. The checkpoint and journal
share disposable storage; a local digest cannot prove independent freshness.
The original file, manifest, effective resources, active leaf and every open
operation would need an authenticated, consistent checkpoint from the current
owner. Missing evidence means no cutover. Keep the [protection gates](readiness.md).

A **separate [fictional release candidate](host-candidate.md)** now isolates
manager, fake-only SDK worker and two synthetic reader processes. Its 14 fixed
cases exercise interrupted admission, streaming, completion and reader rollback
over bounded pipes with a separate fake-call observer. Neither the historical
drill nor the candidate provides supervised execution or host infrastructure.

## Proposed next infrastructure decision — no permission implied

**Recommend a temporary, host-only, fictional supervisor rehearsal first.**
No remote listener, device enrollment, permanent install or connection to the
existing development session is needed for this decision. Before any change,
the coordinator should present the owner with an exact reviewed release and
artifact provenance, identity and directory ownership, service restrictions,
resource/time budget, named operator, teardown plan and stop criteria.

1. Stage an immutable, independently verified release outside the worktree.
   Use separate unprivileged manager, worker and reader identities, no login or ambient
   credentials, an empty project namespace, read-only runtime and private
   scratch. No live repository, home, provider, tool, public or private network
   access. Have the supervisor own the process group and lifetime, not SSH.
   Propose a single manually started run, at most 30 minutes including teardown, 512 MiB memory,
   64 MiB scratch, zero spend, no boot activation or automatic restarts.
2. Keep the manager's SQLite journal and lock inaccessible to its worker.
   Use inherited framed pipes for that one child and a private local Unix
   socket with OS peer checks for a test reader. No general command interface.
   Bind session, epoch, operation, grant and cursor to the connection. Start
   with read-only synthetic replay; only the fixed harness injects work.
   No automatic resend, takeover or grant renewal. No content in service logs.
3. Verify lost reader, replacement, process death before/after admission and
   completion, unavailable worker, stale authority and rollback. Require one
   writer, gap-free authorized replay and no duplicate call. On disagreement
   or uncertain effect, stop admission and retain the hold for review. Confirm
   old process-group termination independently before any new writer. Shut
   down the test and remove only its approved temporary resources; verify no
   listener, unit, child or enabled startup remains. Preserve content-free
   results. Require separate owner review for any unexpected surviving state.

Only after that drill should a **separate** proposal name a private gateway,
mutually authenticated transport, device key custody and revocation, owner
re-authentication, per-session read grants, expiry, cache policy and rollback.
No real session reads, provider access, project tools/writes, newer Mac build,
installation, spending or [conversation handoff](development-session.md) follows
from the offline drill or the above proposal.
