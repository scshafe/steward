import { randomUUID } from 'node:crypto';
import { clearLine, createInterface, cursorTo } from 'node:readline';
import { Conversation, PendingTurnError } from './src/conversation.mjs';
import { claimWriter, privateStore } from './src/private-store.mjs';
import { RecoveryHold } from './src/recovery.mjs';
import { liveFlag, piChat } from './src/pi.mjs';

const readHelp = `/recent   /turn message-number   /history [after-message]   /changes [cursor]
/search phrase   /search-before message-number phrase   /context   /privacy   /sharing [message-number]
/memory [phrase]   /effects [effect-number]   /tasks   /task ID   /help   /quit`;
const help = `Type a line to save it, or /send ID text to use a stable retry ID.
${readHelp}
/compose before pasting; use the displayed draft number to preview, then submit or cancel
/remember fact|inference message-number text    /resolve unanswered-message-number
/correct ID fact|inference message-number text  /forget ID   /erase message-number
/unshare message-number (live only; keep locally, exclude from future context)
/delegate ID project brief   /decide ID review-seq accept|decline`;

// A deliberately local stand-in, not a model. Store references, not copies of
// memory text that might later be corrected or forgotten.
function offlineReply({ recent, memories, tasks }) {
  const { seq, text } = recent.at(-1);
  const terms = new Set(text.toLowerCase().match(/[\p{L}\p{N}]{4,}/gu));
  const related = memories.filter(item => item.text.toLowerCase().split(/[^\p{L}\p{N}]/u)
    .some(word => terms.has(word)));
  const notes = [`Saved #${seq}.`];
  if (related.length) notes.push(`Related /memory IDs: ${related.map(m => m.id).join(', ')}.`);
  if (tasks.some(t => t.status === 'decision')) notes.push('Review pending in /tasks.');
  return notes.join(' ');
}

// Render stored text only as data, never as terminal escapes or more commands.
function show(text) {
  console.log(text.replace(/[\p{Cc}\p{Cf}]/gu, ' '));
}

function message(row) {
  const [first, ...rest] = (row.text ?? '[erased]').split('\n');
  show(`#${row.seq} ${row.role}${row.replyTo ? ` ↩ #${row.replyTo}` : ''}: ${first}`);
  for (const line of rest) show(`  ${line}`);
}

function event(row) {
  show(`task ${row.task} (${row.project}) @${row.seq} ${row.actor} [${row.status}] ${row.text}`);
}

function memory(row) {
  if (row.deleted) return show(`memory ${row.id} [forgotten]`);
  show(`memory ${row.id} [${row.kind}, #${row.source}, ${row.updatedAt}] ${row.text}`);
}

function number(value) {
  if (!/^\d+$/.test(value) || !Number.isSafeInteger(Number(value))) throw new Error('Expected a number');
  return Number(value);
}

// Split off fixed arguments without normalizing the remainder of a request.
function split(line) {
  const space = line.indexOf(' ');
  return space < 0 ? [line, ''] : [line.slice(0, space), line.slice(space + 1).trimStart()];
}

const advice = {
  quota: 'Subscription limit. Wait for included capacity; do not switch providers or buy credits.',
  authentication: 'Check the assigned Pi sign-in outside Steward before reopening.',
  permission: 'Check the pinned model, Max effort, chat-only policy and 32,000 UTF-16 unit input limit.',
  uncertain: 'The provider outcome is unknown. Check /effects and the saved turn; do not automatically resend.',
};

function displayResume({ recent, pending, unanswered }) {
  recent.forEach(message);
  const last = recent.at(-1);
  if (last?.role === 'stop' && Object.hasOwn(advice, last.text)) show(advice[last.text]);
  for (const seq of unanswered) show(`Unanswered #${seq}. Inspect /turn ${seq} before any new request. No automatic retry.`);
  for (const { task, project, seq } of pending) {
    show(`Review pending: /task ${task} (${project}) @${seq}`);
  }
  if (recent.length) show('Use /turn N for a full exchange or /context for working memory.');
}

function displayChanges(changes) {
  for (const row of changes) {
    if (row.message) message(row.message);
    if (row.event) event(row.event);
    if (row.memory) memory(row.memory);
    if (row.sharingChanged) show('Sharing changed. Check /privacy or /sharing N.');
  }
  if (changes.length) show(`Cursor: ${changes.at(-1).cursor}`);
}

function displaySharing({ ownerSeq, outcome, eligible, basis, memoryIds }) {
  if (!ownerSeq) return show(outcome === 'empty' ? 'No turns yet.' : 'Message not found.');
  const label = eligible ? 'eligible' : 'excluded';
  show(`Owner #${ownerSeq} and linked memories: ${label} for future provider context (${basis}).`);
  show(`Linked memory IDs: ${memoryIds.join(', ') || 'none'}. This is not a record of provider delivery.`);
}

function displayContext(chat) {
  const snapshot = chat.context();
  for (const { firstSeq, lastSeq, text } of snapshot.summaries) {
    show(`Summary #${firstSeq}–#${lastSeq}: ${text}`);
  }
  snapshot.recent.forEach(message);
  for (const seq of chat.unanswered()) show(`Unanswered #${seq}. No automatic retry. /resolve ${seq} to mark uncertain.`);
  snapshot.memories.forEach(memory);
  for (const { task, project, seq, status } of snapshot.tasks) {
    show(`task ${task} (${project}) @${seq} [${status}]`);
  }
}

// No fixed line in a paste can switch the terminal back to command mode.
// The review number is fresh *after* the preview; any edit invalidates it.
function draftPrompt(input, lines = [], review = false) {
  const id = randomUUID().slice(0, 8);
  if (review) {
    const text = lines.join('\n');
    show(`Preview: ${lines.length} lines, ${text.length} UTF-16 units. Nothing sent.`);
    for (const line of lines) show(`  | ${line}`);
    show(`Type /submit ${id} to send one message or /cancel ${id} to discard. More text cancels review.`);
  } else {
    show(`Draft: all lines are text. Type /preview ${id} to review or /cancel ${id} to discard.`);
  }
  input.setPrompt(review ? 'review> ' : '... ');
  return { id, lines, review };
}

async function submit(chat, id, text, respond) {
  const { message: owner, reply } = await chat.send(id, text, respond);
  message(owner);
  if (reply) message(reply);
  if (reply?.role === 'stop' && Object.hasOwn(advice, reply.text)) show(advice[reply.text]);
  if (!reply) show(`Unanswered. Inspect /turn ${owner.seq} before any new request.`);
  return !reply || reply.role === 'stop' ? 'stopped' : 'answered';
}

async function handle(chat, line, respond) {
  const [command, args] = split(line);
  const [id, rest] = split(args);
  const [key, body] = split(rest);
  switch (command) {
    case '/help': return console.log(respond ? help : readHelp);
    case '/recent': return displayResume(chat.resume());
    case '/turn': return chat.turn(number(args)).forEach(message);
    case '/history': return chat.history(number(args || '0')).forEach(message);
    case '/search': return chat.search(args).forEach(message);
    case '/search-before': return chat.search(rest, number(id)).forEach(message);
    case '/context': return displayContext(chat);
    case '/privacy': return show(JSON.stringify(chat.privacy()));
    case '/effects': return show(JSON.stringify(chat.effects(args ? number(args) : undefined)));
    case '/sharing': return displaySharing(chat.sharing(args ? number(args) : undefined));
    case '/changes': return displayChanges(chat.sync(number(args || '0')));
    case '/memory': return chat.memories(args || undefined).forEach(memory);
    case '/tasks': return chat.tasks().forEach(event);
    case '/task': return chat.task(args).forEach(event);
  }
  if (!respond) throw new Error('Read-only viewer. Try /help.');
  switch (command) {
    case '/resolve':
      message(chat.resolve(number(args)));
      return show('Conversation closed as uncertain. This does not settle any external effect. Check /effects.');
    case '/remember': return memory(chat.remember(id, number(key), body));
    case '/correct': {
      const [source, text] = split(body);
      return memory(chat.correct(number(id), key, number(source), text));
    }
    case '/forget':
      chat.forget(number(args));
      return show(`Forgot memory ${args}.`);
    case '/unshare': {
      const owner = chat.unshare(number(args));
      return show(`Owner #${owner}, its reply and cited memories excluded from future context. No deletion or retraction of past delivery.`);
    }
    case '/erase': {
      const seq = number(args);
      chat.erase(seq);
      show(`Erased #${seq}, any reply and linked memories.`);
      if (chat.receipt(seq).outcome === 'unanswered') {
        show(`Execution of #${seq} is still unresolved. Review before using /resolve ${seq}.`);
      }
      return;
    }
    case '/delegate': return event(chat.delegate(id, key, body));
    case '/decide': return event(chat.decide(id, number(key), body));
    case '/send': return submit(chat, id, rest, respond);
    default:
      if (line.startsWith('/')) throw new Error('Unknown command. Try /help.');
      return submit(chat, randomUUID(), line, respond);
  }
}

const [dir, mode, argument, confirmation] = process.argv.slice(2);
const view = mode === '--view';
const resumeLive = mode === '--resume-live';
const live = mode === '--live' || resumeLive;
const readOnly = view || ['--status', '--sharing', '--privacy', '--effects'].includes(mode);
const validMode = mode === undefined || (readOnly && confirmation === undefined &&
  (mode !== '--privacy' || argument === undefined)) ||
  (live && process.argv.length === 6 && confirmation === liveFlag);
if (!dir || dir.startsWith('-') || !validMode) {
  throw new Error(`Usage: node chat.mjs <private-directory> [--view [bookmark] | --privacy | --effects [effect-number] | --status [owner-number] | --sharing [message-number] | (--live | --resume-live) /absolute/path/to/pi-sdk/dist/index.js ${liveFlag}]`);
}
const pi = live ? piChat(argument, confirmation) : null;
process.umask(0o077);
const path = privateStore(dir, { create: !readOnly && !resumeLive });
const lock = readOnly ? null : claimWriter(path);
if (!readOnly && !lock) {
  console.error('Another writer owns this conversation. Use --view or close that writer. Nothing sent.');
  process.exitCode = 1;
} else {
  let chat;
  try {
    chat = new Conversation(path, readOnly ? { readOnly } : { terminalMode: pi ? 'live' : 'offline', existingOnly: resumeLive });
    if (mode === '--privacy') console.log(JSON.stringify(chat.privacy()));
    else if (readOnly && !view) {
      const seq = argument === undefined ? undefined : number(argument);
      const result = mode === '--sharing' ? chat.sharing(seq) : mode === '--effects' ? chat.effects(seq) : chat.receipt(seq);
      console.log(JSON.stringify(result));
    } else await runTerminal(chat);
  } catch (error) {
    if (!(error instanceof RecoveryHold)) throw error;
    console.error(error.message);
    process.exitCode = 1;
  } finally {
    try { chat?.close(); } finally { lock?.close(); }
  }
}

async function runTerminal(chat) {
  let follow;
  const label = view ? 'read-only viewer · no model'
    : pi ? 'live ChatGPT · Astra 6.3 Max · chat only' : 'local preview · no model or dispatch';
  console.log(`Steward · ${label} · /help for commands`);
  if (pi) show('Non-sensitive pilot only. Subscription access is not a billing cap. Use /compose before pasting.');
  // A reconnect starts at the supplied bookmark, not at today's previews.
  // Never emit previews from a different store before validating the mark.
  let opening;
  if (view && argument !== undefined) {
    try {
      opening = chat.syncPage(argument);
    } catch (error) {
      if (!(error instanceof RangeError)) throw error;
      console.error(error.message);
      process.exitCode = 1;
      return;
    }
    displayChanges(opening.changes);
  } else if (resumeLive) {
    const report = chat.privacy();
    if (report.checkpoint !== 'local-match') throw new RecoveryHold();
    show('Resumed without history previews. Use /recent in private. Local agreement cannot rule out rollback.');
    show(JSON.stringify(report));
    if (report.unresolvedEffects) show('Unverified effects remain. Check /effects; do not repeat uncertain actions.');
    if (Object.hasOwn(advice, report.last.outcome)) show(advice[report.last.outcome]);
    for (const seq of report.unanswered) show(`Unanswered #${seq}. Inspect /turn ${seq} before any new request.`);
  } else {
    opening = chat.resume();
    displayResume(opening);
  }
  const input = createInterface({ input: process.stdin, output: process.stdout, prompt: view ? 'view> ' : 'you> ' });
  const controller = new AbortController();
  // EOF can close readline while a model turn is pending. Finish accepted
  // lines without resuming a closed TTY. Ctrl-C, unlike EOF, cancels work.
  let closed = false;
  input.once('close', () => {
    closed = true;
    clearInterval(follow);
  });
  function prompt() {
    if (input.terminal && !closed) input.prompt();
  }
  function interrupt() {
    controller.abort();
    input.close();
  }
  function inputError() {
    process.exitCode = 1;
    interrupt();
  }
  input.once('error', inputError);
  input.once('SIGINT', interrupt);
  process.once('SIGINT', interrupt);
  process.once('SIGTERM', interrupt);
  try {
    if (view) follow = startFollowing();
    await interact(chat, input, controller, prompt);
  } finally {
    // Breaking readline's async iterator does not reliably close a controlling
    // TTY. Stop callbacks before closing SQLite or releasing writer ownership.
    clearInterval(follow);
    input.close();
    process.stdin.pause();
    input.off('error', inputError);
    input.off('SIGINT', interrupt);
    process.off('SIGINT', interrupt);
    process.off('SIGTERM', interrupt);
  }

  function startFollowing() {
    let after;
    function advance(page) {
      after = page.bookmark ?? page.cursor;
      if (page.bookmark) show(`Bookmark: ${page.bookmark}`);
      if (page.more) show('Catching up…');
    }
    show(`Following after cursor ${opening.cursor}.`);
    advance(opening);
    return setInterval(() => {
      // Avoid overwriting a partially typed command or its wrapped lines.
      if (input.line) return;
      try {
        const page = chat.syncPage(after);
        if (!page.changes.length) return;
        if (input.terminal) {
          clearLine(process.stdout, 0);
          cursorTo(process.stdout, 0);
        }
        displayChanges(page.changes);
        advance(page);
        prompt();
      } catch {
        show('Unable to follow this store. Reopen the viewer.');
        process.exitCode = 1;
        input.close();
      }
    }, 500);
  }
}

async function interact(chat, input, controller, prompt) {
  let requested = false;
  function respond(snapshot, text) {
    if (!pi) return offlineReply(snapshot);
    requested = true;
    show(`Saved owner #${snapshot.recent.at(-1).seq}. Steward is thinking… Ctrl-C to stop.`);
    return pi.respond(snapshot, text, controller.signal);
  }
  let draft;
  prompt();
  for await (const line of input) {
    if (controller.signal.aborted) break;
    const command = line.trim();
    let composed;
    if (draft) {
      if (draft.review && line === `/submit ${draft.id}`) {
        composed = draft.lines.join('\n');
        draft = undefined;
        input.setPrompt('you> ');
      } else {
        if (line === `/cancel ${draft.id}`) {
          draft = undefined;
          input.setPrompt('you> ');
          show('Draft discarded. Nothing sent.');
        } else if (!draft.review && line === `/preview ${draft.id}`) {
          draft = draftPrompt(input, draft.lines, true);
        } else {
          draft.lines.push(line);
          if (draft.review) draft = draftPrompt(input, draft.lines);
        }
        prompt();
        continue;
      }
    } else if (!view && command === '/compose') {
      draft = draftPrompt(input);
      prompt();
      continue;
    } else if (command === '/quit') break;
    requested = false;
    try {
      // Submit the reviewed text directly, never through the command parser.
      const result = composed !== undefined ? await submit(chat, randomUUID(), composed, respond)
        : command && await handle(chat, command, view ? null : respond);
      if (result === 'stopped' && pi) {
        show('Stopped. No retry or fallback. Review the turn before starting a new session.');
        process.exitCode = 1;
        break;
      }
    } catch (error) {
      show(`Error: ${error.message}`);
      if (requested || error instanceof PendingTurnError || error instanceof RecoveryHold) {
        process.exitCode = 1;
        break;
      }
    }
    prompt();
  }
  if (draft) show('Draft discarded. Nothing sent.');
}
