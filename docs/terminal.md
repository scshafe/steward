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

Choose a new store under your own private parent (both mode 0700). The terminal
creates missing directories privately, but does not repair permissions. Allow
one live store per directory. Live mode also creates a **sibling** checkpoint
file `"$STORE.recovery"` (mode 0600), outside the conversation directory.
Leave it in place. Do not copy or restore it together with the conversation.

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

Use `/quit` to exit. **For daily resume**, set the same paths, check account
controls again and use the existing-store-only command:

```sh
node chat.mjs "$STORE" --resume-live "$SDK" --no-overage-confirmed
```

It refuses a missing conversation rather than silently starting a new one. It
opens with the content-free privacy report and any unanswered turn numbers,
not history or task previews. Use `/recent` in private to see those. This is
still live chat: a new line can be sent, and replies can reference eligible
history. It is not an incognito session. `--live` still allows creation and
shows previews. Launching without a mode in a fresh directory creates an
offline store.
Live and offline stores cannot be silently switched. **Upgrade boundary:** a
live store from before recovery checkpoints cannot be distinguished from an
old backup. It is now view-only, as are unclassified earlier transcripts. Use
`--view` to inspect them. Do not downgrade, import or copy old history to
resume live use. Choose a fresh directory for a separate pilot.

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
| Inspect local privacy and recovery | `/privacy` reports checkpoint state, eligible counts, unanswered turns, running tasks, unresolved effects, untracked turns and the last receipt. |
| Inspect possible effects | `/effects` lists open effects. `/effects 3` inspects **effect** 3, not message 3. |
| Check future context eligibility | `/sharing 12` checks either side of a turn and lists the IDs of memories currently citing it. Without a number, check the latest owner input. |
| Search beyond compaction | `/search paper lantern`, then `/search-before 120 paper lantern` for older hits. `/history 120` reads forward. |
| Inspect working context | `/context` shows recent excerpts, the tail, memory previews and task status. Question-specific matches are selected at send time. |
| Keep a fact | `/remember fact 1 Prefer morning updates` cites owner message 1. Use `inference` for an interpretation, including one based on an assistant reply. |
| Check or correct memory | `/memory morning`, `/correct 3 fact 7 Prefer weekly updates`, `/forget 3`. Memory IDs differ from message numbers. |
| Keep locally, stop sharing | In the live writer, `/unshare 12` removes future context eligibility for both halves and memories citing either. Check `/sharing 12`. There is no automatic re-grant. |
| Delete a source | `/erase 1` clears that message, its direct reply and their linked memories. Independent references, provider copies, scrollback and backups can remain. |

`/unshare` does not recall an already sent request, remove independent copies
or redact the same material in other messages. Local search and memory still
show it. Repeating the exclusion on either half does not create another edit.
A memory follows its current citation. Take a fresh snapshot after
revocation; the previous one is stale. As with erasure, rolling back **all**
local evidence can undo this protection.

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
node chat.mjs "$STORE" --privacy
node chat.mjs "$STORE" --status
node chat.mjs "$STORE" --effects
node chat.mjs "$STORE" --sharing
node chat.mjs "$STORE" --view
```

**Before resuming**, use `--privacy` to check the mode and last receipt without
printing conversation text or starting Pi. Check `unanswered` before any new
request. `local-match` means the private primary and ledger agree **locally**;
it does not prove freshness, owner identity or billing safety. `archive` and
`unverified` are not live starting points. `not-applicable` is offline. An
ordinary `--live` terminal or viewer will show previews; `--resume-live`
starts without them. Use only in private.

`--sharing [message-number]` reports the current decision and cited memory IDs
without printing message or memory text. `eligible: true` permits possible use
in future reference data; it does not guarantee selection. `offline` and
`no-grant` exclude completed turns (including older transcripts without grants).
`recovery-hold` excludes an otherwise granted turn without a verified current
store. Pending, stopped and erased turns show their local outcome. Check again after a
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

### Distinguish a turn from a possible effect

`--effects` reports unresolved live handoffs. `--effects 3` checks one effect
and its evidence, if present. These are local identifiers, not provider
receipts or proof of cost. A recorded answer confirms only the completed chat
invocation, not any action claimed by its text. An interruption or stop after
handoff can leave a possible effect open. `/resolve` closes an abandoned turn
**only**. Neither that command, erasure nor unsharing settles its effect.

Do not repeat an uncertain request. A distinct, unrelated chat-only question
can proceed once there is no unanswered turn. Keep the effect under review;
there is no authenticated provider reconciliation or manual settlement command
in the pilot. `untrackedOwnerTurns` counts turns without a handoff record,
including older history, offline input and local size refusals. A legacy store
without the ledger reports `null` counts, not zero. Do not infer past safety.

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
  `/erase 12` removes content, **not** execution uncertainty: `--status 12`
  still says `unanswered` with `erased: true`. The same hold applies after
  recovery. Never resolve an operation just to get past the prompt.
- `uncertain`: provider completion is unknown. Do not assume nothing happened.
- `authentication`: check the assigned sign-in separately. `quota`: wait for
  included allowance. `permission`: check model, effort and input limits. No
  provider switch, purchase or automatic retry.
- `erased`: content is gone from local history. `execution` preserves the
  committed answer or stop category, not the text. `stopped` means the exact
  category is unavailable. `empty` or `not-found`: check directory and number.
  None of these is evidence of what the provider did.

EOF (including Ctrl-D) finishes already submitted lines without another prompt.
Ctrl-C requests cancellation and discards buffered work. A live stop exits;
reopening never replays an input. `/send ID text` deduplicates identical
submissions in this store when you supply the same opaque ID. A newly typed
line is a new request, even if its wording is identical.

## Backup and drill

**Live archives are for inspection, not conversation.** An old copy can still
contain erased text. Making a snapshot strips all live sharing grants, including
eligibility for memories citing old turns. Copying an archive again does not
activate it. Neither Pi credentials, spending consent nor the separate recovery
ledger are exported. Protect copies and expire obsolete ones. Deletion is
logical, not secure erasure.

Prefer an idle store. Pick a new directory on private storage supporting hard
links, with an existing parent. The tool uses SQLite online backup, verifies
integrity and foreign keys, and assigns a new bookmark stream. For a live
store, rehearse the checks **without** replacing anything or contacting Pi:

```sh
SAVE="$HOME/.local/share/steward/backup-1"
node snapshot.mjs "$STORE" "$SAVE" &&
  node snapshot.mjs --check "$SAVE" "$STORE" &&
  node chat.mjs "$SAVE" --view
```

Compare `/recent`, `/turn`, `/search`, `/memory`, `/sharing` and `/tasks`.
`--check` compares the saved revision to the ledger **and** any existing
primary. On divergence, preserve both and stop. With the primary missing, a
match is weaker evidence: the ledger itself may have been rolled back. Neither
result proves independent freshness or that every operation completed. **Every** later message, reply,
edit, deletion, sharing change or task event makes that archive stale. Take
a fresh snapshot after changes. The ledger holds one current revision and
file identities, not enough data to merge changes into an old copy.

### Lost live primary only

If the primary database is already missing but the original directory and
its separate ledger survive, stop all clients. Check the archive as above.
Stop if ledger rollback is possible or later operations cannot be accounted
for. Only after reviewing the evidence, explicitly restore into the original
directory. **Never delete or move a database or journal to make this work.**

```sh
node snapshot.mjs --restore "$SAVE" "$STORE" &&
  node chat.mjs "$STORE" --status &&
  node chat.mjs "$STORE" --view
```

Restore refuses an active writer, an existing database or transaction journal,
a running task claim, stale data, or an absent or mismatched ledger. A successful
restore consumes the checkpoint. It keeps the local history but **no prior live
grants**. Review any unanswered input and follow the interrupted-turn procedure
before a new send. Only new completed live turns can qualify for future context.
Save a fresh archive. Older bookmarks are invalid.

If any check fails, keep the evidence read-only; do not roll back the ledger,
force a restore or start another writer on a copy. Losing or rolling back both
databases, including through a whole-host restore, is outside this local
protection. It is not disaster recovery or a defense against hostile edits.
For pilot rollback, quit Steward and use the existing assistant. No routing,
agent or schedule change is necessary.
