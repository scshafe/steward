# Steward

A self-hosted personal chief of staff. Talk in one continuous conversation,
delegate to project teams and come back to decisions and evidence.

**Next goal: develop Steward from Steward.** [Implementation and transition plan](docs/development-session.md).
The first target is one development session, not a personal-assistant migration.
Try the **Development lab** with invented instructions only. It simulates a
lost reply, continued activity and client replacement; it does not attach to Pi.
A separate [offline Pi continuity drill](docs/offline-pi.md) uses invented
session trees and a fake model. The [fictional host candidate](docs/host-candidate.md)
tests interrupted work and reader rollback across separate processes. Neither
is a service, a live adapter or a Mac dependency.

**Mac first.** [View the three window studies](apps/macos/study.svg) ·
[Build the native prototype](apps/macos/README.md) · [Review the design](apps/macos/DESIGN.md).
The preview runs the desktop client state machine against invented data in
memory. [Desktop protocol and host candidate](docs/desktop-wire.md) covers
the separately gated SSH channel, durable journal and Pi handoff. No host,
device enrollment or access to an existing Pi session comes with the build.
The [desktop SDK drill](docs/desktop-wire.md#isolated-multi-turn-sdk-check)
exercises the actual Pi adapter, a separate file-tool process, automatic
compaction, restart and an interrupted completion on a disposable Git project.
The [workspace and recovery walkthrough](docs/workspace-acceptance.md) covers
search, a fictional personal objective, a reviewed chart change and a
standalone process-replacement test.

**Separate local terminal prototype.** One conversation persists across restarts. By
default a deterministic responder acknowledges messages and links memory IDs.
[Opt-in Pi chat](#opt-in-pi-chat) uses the ChatGPT subscription route. Neither
mode runs project tasks, imports history or replaces a running coordinator.

[Terminal pilot instructions](docs/terminal.md) · [Readiness checklist](docs/readiness.md) · [Phased roadmap](docs/roadmap.md)

## Try the offline conversation

Use Node.js 24 with SQLite FTS5 on a POSIX system. Give the terminal a new,
private directory outside the checkout. Use fictional data only. The database
is local and unencrypted; unlike the demo, it stays after exit.

```sh
node chat.mjs ~/steward-sandbox
```

In a fresh conversation, enter:

```text
/send note-1 The paper shop closes on Fridays.
/remember fact 1 The shop is closed on Fridays.
/delegate order-1 paper-shop Check free shipping at 50 credits.
What should we check before Fridays?
/changes
/quit
```

Run the same command again, or follow from a second, read-only terminal with
`node chat.mjs ~/steward-sandbox --view`. To [catch up after a disconnect](docs/terminal.md#companion-and-recovery),
append the last bookmark displayed by the viewer. Try `/turn 1`,
`/search Fridays`, `/memory`, `/task order-1` and `/context`. Resending
`/send` or `/delegate` with the original ID and text won't create another
turn or task. `/changes N` resumes after cursor N. `/history N` reads messages
after message N. Both return up to 100 items. `/help` lists the commands.
Only type trusted owner input; don't pipe in history or model output. Enter
`/compose` **before pasting**. Use the displayed numbered `/preview`, then the
new numbered `/submit` or `/cancel`. Fixed lines like `/end` are literal text.

## Opt-in Pi chat

Use a trusted installation of `@earendil-works/pi-coding-agent` (SDK 1.12.0)
and an already signed-in Pi profile. Set `PI_CODING_AGENT_DIR` to that
profile's absolute directory. `SDK` below is the absolute path to the
package's `dist/index.js`, **not** its CLI. Don't supply a key or copy credentials.
This preflight checks the subscription type and model catalog without a prompt:

```sh
node pi-check.mjs "$SDK"
```

**Owner check before live use:** In ChatGPT Settings → Usage, verify that
GPT-6.3 Astra is included, allowance remains, and paid credits, automatic
reload and workspace overages cannot be used. [Codex can use credits after
a limit](https://help.openai.com/en/articles/12642688). Pi cannot check those
billing controls. `--no-overage-confirmed` records your assertion for this
invocation; it is **not** a spending cap. If unsure, stay offline.

The optional `node pi-check.mjs "$SDK" --no-overage-confirmed` uses **two**
model requests on a disposable fictional store. It is not a startup step.
Once account controls are confirmed, start the [desktop pilot](docs/terminal.md)
in a separate, new private directory under a private parent (both mode 0700):

```sh
STORE="$HOME/.local/share/steward/owner"
node chat.mjs "$STORE" --live "$SDK" --no-overage-confirmed
```

Live questions send the current text and bounded prior context to ChatGPT.
Only completed live exchanges under the current policy and their cited memories
are eligible. Stops, unanswered inputs, older unclassified history and task data
stay out of later requests. Use one writer, a new store and non-sensitive data.
For later sessions, recheck the billing controls and use the existing-store-only
writer, which starts without history previews:

```sh
node chat.mjs "$STORE" --resume-live "$SDK" --no-overage-confirmed
```

Use `/recent` in private. `/unshare N` excludes an exchange and its cited
memories from future context without deleting the local text. This does not
retract earlier delivery or redact other copies. Live mode keeps a separate
checkpoint at `"$STORE.recovery"`; never copy, delete or roll it back with the
store. Earlier live stores without a checkpoint and live archives are for
local inspection only (`--view`).
Before resuming, `node chat.mjs "$STORE" --privacy` shows the mode, local
checkpoint, eligible counts, unanswered numbers and last receipt without
printing conversation text. A local match cannot rule out host rollback.
`Ctrl-C` requests cancellation; EOF lets submitted lines finish. After a stop,
`node chat.mjs "$STORE" --status` reports the latest local outcome without
printing text or contacting Pi. Use `node chat.mjs "$STORE" --sharing N` to
check future context eligibility and linked memory IDs. Neither check proves
provider delivery. Inspect `/turn N` before considering any new request. Erasing
an unanswered input does not release the hold. `/resolve N` explicitly marks an
abandoned input uncertain without resending it. This is not settlement of a
possible external effect. Inspect `node chat.mjs "$STORE" --effects` for
unresolved handoffs. Do not replay them. There is no fallback. See [backup and recovery](docs/terminal.md#backup-and-drill).

## Rehearse protected recovery offline

`node --test test/protected-recovery.test.mjs` simulates owner-only access,
loss or rollback of the desktop, independent freshness checks and encrypted
backup inspection. It uses fictional data and an ephemeral key. This is a
[design and drill](docs/owner-protection.md), **not protection for your store**.
The [draft interface contracts](docs/protection-contracts.md) include separate
admission, settlement and uncertain-effect drills.

## Run the delegation demo and tests

From the checkout:

```sh
node demo.mjs
node --test
```

The demo and tests need no network access or model account. On Linux, the
interactive shutdown tests use `script` from util-linux for a controlling PTY.
A fictional shop charges shipping on an order that should ship free. The project brain
assigns the bug, an implementer proposes a new threshold, and a reviewer
checks totals just below, at and above it. The owner declines the change
even though the checks passed.

The demo resends the same request after a process exit. Look for **one**
`[queued]` entry, one `[proposed]` entry and a final `[declined]`. The demo
removes its temporary database on exit. The tests also force compaction during
a handoff, resume two clients, exercise correction and deletion, and verify
that an interrupted turn isn't replayed.

Optional: with a trusted Pi JS CLI installed, `node pi-probe.mjs /absolute/path/to/pi`
checks an isolated offline RPC handshake. It sends no prompt. The normal test
suite uses a fixture and does not depend on Pi.

[Product brief](docs/brief.md) · [Architecture and milestones](docs/architecture.md) · [MIT license](LICENSE)
