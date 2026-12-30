# Steward

A self-hosted personal chief of staff. Talk in one continuous conversation,
delegate to project teams and come back to decisions and evidence.

**Offline prototype.** Try one persistent owner conversation in two terminals
and a separate four-process delegation demo. The terminal acknowledges messages,
links related memory IDs and flags pending reviews. **It is not a live model**,
does not run tasks and is not ready to replace a daily assistant.

## Try the conversation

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

Run the same command again, or open a second terminal on the same directory.
Try `/search Fridays`, `/memory`, `/task order-1` and `/context`. Resending
`/send` or `/delegate` with the original ID and text won't create another
turn or task. `/changes N` resumes after cursor N. `/history N` reads messages
after message N. Both return up to 100 items. `/help` lists the commands.
Only type trusted owner input; don't pipe in history or model output.

## Run the delegation demo and tests

From the checkout:

```sh
node demo.mjs
node --test
```

No package install, network access or model account is needed. A fictional
shop charges shipping on an order that should ship free. The project brain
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
