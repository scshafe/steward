# Parallel conversation: operator guide

Run Steward in your own local terminal, alongside your existing assistant. Start
with a new store and ordinary, non-sensitive conversation. This is not a service
or a migration. There is no background work when you exit. Keep the existing
coordinator in charge of production, projects and schedules.

## First launch

Use a trusted POSIX desktop, Node.js 24 with SQLite FTS5, and a current checkout.
Use a private, encrypted local disk outside the checkout, not a network share or
cloud-synced folder. The SQLite file and snapshots are **not encrypted by
Steward**. Restrict terminal scrollback, screen sharing and backups accordingly.
Use an owner-controlled login, storage and sign-in, separate from development
and worker accounts. A private directory does not isolate processes running as
the same user. Owner identity, credential isolation and recovery remain unverified
for sensitive data. Keep this pilot non-sensitive even after the checks below.

Use your already approved, signed-in ChatGPT Pi profile. `PI_CODING_AGENT_DIR`
must be its absolute directory. Do not borrow another user's profile or put a
credential on the command line. `SDK` is the absolute path of the **trusted**
`@earendil-works/pi-coding-agent` SDK `dist/index.js` (tested with 1.12.0).
For a global npm installation, run this from the repository root:

```sh
SDK="$(npm root -g)/@earendil-works/pi-coding-agent/dist/index.js"
STORE="$HOME/.local/share/steward/owner"
node pi-check.mjs "$SDK"
```

For a private installation, change `SDK` to its existing absolute entry point.
Do not proceed if the profile is unset, the SDK is untrusted, or the check fails.
The check sends no model prompt. It verifies the catalog and subscription route,
**not** remaining capacity, account ownership, or billing settings.

Verify that Astra 6.3 Max is available on the assigned subscription, included
capacity remains and paid credits, auto-reload and overages cannot be used.
If unsure, do not start live mode. With those controls verified:

```sh
node chat.mjs "$STORE" --live "$SDK" --no-overage-confirmed
```

The flag confirms your account check for this invocation only. **Subscription
access is not proof of zero additional spending.** Neither the flag nor Steward
can enforce an account-level billing cap. The heading should say **live ChatGPT
· Astra 6.3 Max · chat only**. Type one message and press Enter.

A live request sends the current input plus eligible history, excerpts and
cited memories to ChatGPT. Only exchanges completed in live mode under the
current sharing policy qualify for future context. Erasing either half removes
that pair from future context. Earlier transcripts, offline turns, unanswered
inputs, stops (including uncertain ones) and memories citing excluded sources
stay local on subsequent requests. The task journal stays local. `/history`,
`/turn`, `/search` and `/memory` still inspect local material. Do not retype
excluded data into a new question or cite an unrelated source to share it.

Use `/quit` to exit. To resume, set the same paths and repeat the live command
with the same directory after checking the account controls. Do not launch
without `--live` in a fresh owner directory: that creates an offline store.
Live and offline stores cannot be silently switched. A nonempty store from
before mode tracking is view-only; no history is imported or converted.

Run **one writer**. A second writer refuses before reading input; use `--view`
instead. The empty `conversation.sqlite.writer` file can persist after exit.
Do not delete it. Closing the writer or process death releases its lock.
Do not run older versions alongside the current terminal.

## Daily use

**Before pasting**, type `/compose` and wait for the draft prompt. Outside a
composition, individual lines are still independent messages or commands.

1. Paste the text. `/end`, `/cancel`, `/quit` and command-like lines in it are
   ordinary draft text, not instructions.
2. On a new line type the exact `/preview` command shown when the draft began,
   including its draft number. Check the displayed lines before continuing.
3. Use the new `/submit` command shown **after** the preview to send one message,
   or the displayed numbered `/cancel` to discard. More text invalidates that
   preview and needs another review. Ctrl-C or EOF discards an unsubmitted draft.

| Intent | Terminal action |
| --- | --- |
| Review the last exchanges and open decisions | `/recent` shows six message previews, unanswered inputs and outstanding reviews. |
| Inspect a citation | `/turn 12` displays the full exchange, using either side's message number. |
| Check future context eligibility | `/sharing 12` checks either side of a turn and lists the IDs of memories currently citing it. Without a number, check the latest owner input. |
| Search beyond compaction | `/search paper lantern`, then `/search-before 120 paper lantern` for older hits. `/history 120` reads forward. |
| Inspect working context | `/context` shows recent excerpts, the tail, memory previews and task status. Question-specific matches are selected at send time. |
| Keep a fact | `/remember fact 1 Prefer morning updates` cites owner message 1. Use `inference` for an interpretation, including one based on an assistant reply. |
| Check or correct memory | `/memory morning`, `/correct 3 fact 7 Prefer weekly updates`, `/forget 3`. Memory IDs differ from message numbers. |
| Delete a source | `/erase 1` clears that message, its direct reply and their linked memories. Independent references, provider copies, scrollback and backups can remain. |

Use actual numbers from your store. Summaries are excerpts, not promises that
every detail remains in context. Save important facts explicitly. Never pipe
imported history or model output into the terminal. Only owner-entered commands
can change memory or record a task. `/delegate` and `/decide` update a local
journal only; they cannot assign a real agent or deploy anything.

## Companion and recovery

In a second terminal on the same machine, as the same user, from the same
checkout, use the same `STORE`. These commands do not need a Pi profile:

```sh
STORE="$HOME/.local/share/steward/owner"
node chat.mjs "$STORE" --status
node chat.mjs "$STORE" --sharing
node chat.mjs "$STORE" --view
```

`--sharing [message-number]` reports the current decision and cited memory IDs
without printing message or memory text. `eligible: true` permits possible use
in future reference data; it does not guarantee selection. `offline` and
`no-grant` exclude completed turns (including older transcripts without grants).
Pending, stopped and erased turns show their local outcome. Check again after a
reply, correction, deletion or restore. This is not a delivery log: even an
excluded input may already have reached a provider during its original request.

The viewer follows committed updates while idle. It can search and read, not
send, approve or edit. It is not a permission boundary against another program
running as the same user. `/changes N` reads the next page after sync cursor N.
Use `/quit` to exit the viewer.

**Catch up after a disconnect.** Copy the value after `Bookmark:` in the viewer
once you have read that page. To reconnect, set `BOOKMARK` to that value and
run:

```sh
node chat.mjs "$STORE" --view "$BOOKMARK"
```

Leave the viewer open while it catches up. It shows up to 100 changes at a time,
then follows new updates. An edit replaces the old version; an erasure appears
as a deletion, not the erased text. If you exit partway, keep the last bookmark
you read. An older one can repeat **display**, never requests or decisions.
Without a bookmark, the viewer starts with recent previews, not all missed
changes. Use `/recent` for the current overview at any time.

A bookmark contains a store identifier and cursor, not message content or access
rights. A different store, a snapshot or a restored copy rejects it. Check the
directory before starting a new view. Older stores without bookmarks can still
be read. Only opening a compatible writer initializes a new bookmark stream.

### Recover an interrupted turn

A live send prints the saved owner number before calling Pi. If the terminal
disappears, **check before resending**. `--status` reports the latest owner
message; `node chat.mjs "$STORE" --status 12` checks owner message 12. Output
contains only sequence numbers and the local outcome, not message text. Use
`/turn 12` in the viewer for the content. A process exit code or text printed
by a model is not a receipt.

- `answered`: the reply committed. Read it; no new request is needed.
- `unanswered`: the input committed. A new send is blocked. Check for an active
  writer. If the previous writer is gone, inspect `/turn 12` and only then use
  `/resolve 12` in the new writer to close the abandoned turn as uncertain.
  This fences late replies but does not cancel, repeat or authorize the input.
- `uncertain`: provider completion is unknown. Do not assume nothing happened.
- `authentication`: check the assigned sign-in separately. `quota`: wait for
  included allowance. `permission`: check model, effort and input limits. No
  provider switch, purchase or automatic retry.
- `empty`, `not-found` or `erased`: check your directory and number. These are
  not evidence of what the provider did.

EOF (including Ctrl-D) finishes already submitted lines without another prompt.
Ctrl-C requests cancellation and discards buffered work. A live stop exits;
reopening never replays an input. `/send ID text` deduplicates identical
submissions in this store when you supply the same opaque ID. A newly typed
line is a new request, even if its wording is identical.

## Backup and drill

Prefer an idle store. Choose new destination directories on private local storage
with hard-link support; their parents must exist. The tool refuses to overwrite.
To rehearse recovery:

```sh
SAVE="$HOME/.local/share/steward/backup-1"
CHECK="$HOME/.local/share/steward/restore-1"
node snapshot.mjs "$STORE" "$SAVE" &&
  node snapshot.mjs "$SAVE" "$CHECK" &&
  node chat.mjs "$CHECK" --view
```

The tool uses SQLite online backup and checks integrity and foreign keys before
publishing the copy. Compare recent turns, search, cited memory and the task
inbox. A snapshot includes the mode and journal, not Pi credentials or spending
consent. Each verified copy gets a new bookmark stream. A manual file copy
does not provide that protection. Retain a protected independent copy and
expire obsolete ones. Deletion is logical, not secure disk erasure. An older
backup can reintroduce deleted text **and its old sharing eligibility**. Inspect
it read-only first. Reconcile erasures, corrections, later submissions and
outstanding decisions before any live send; if unsure, keep it read-only.

Do not run two writers on divergent copies. If recovery is needed, stop writers,
keep the original, inspect the restored copy and reconcile later changes before
selecting it as the new `STORE`. For pilot rollback, quit Steward and use the
existing assistant. No routing, agent or schedule change is necessary.
