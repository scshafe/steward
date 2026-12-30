import { randomUUID } from 'node:crypto';
import { lstatSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { Conversation } from './src/conversation.mjs';

const help = `Type a line to save it, or /send ID text to use a stable retry ID.
/history [after-message]   /search phrase       /search-before message-number phrase
/context                   /changes [cursor]
/remember fact|inference message-number text    /memory [phrase]
/correct ID fact|inference message-number text  /forget ID   /erase message-number
/delegate ID project brief    /tasks    /task ID    /decide ID review-seq accept|decline
/help   /quit`;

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
  show(`#${row.seq} ${row.role}${row.replyTo ? ` ↩ #${row.replyTo}` : ''}: ${row.text ?? '[erased]'}`);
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

function displayContext(chat) {
  const snapshot = chat.context();
  for (const { firstSeq, lastSeq, text } of snapshot.summaries) {
    show(`Summary #${firstSeq}–#${lastSeq}: ${text}`);
  }
  snapshot.recent.forEach(message);
  for (const seq of chat.unanswered()) show(`Unanswered #${seq}. No automatic retry.`);
  snapshot.memories.forEach(memory);
  for (const { task, project, seq, status } of snapshot.tasks) {
    show(`task ${task} (${project}) @${seq} [${status}]`);
  }
}

async function handle(chat, line) {
  const [command, args] = split(line);
  const [id, rest] = split(args);
  const [key, body] = split(rest);
  switch (command) {
    case '/help': return console.log(help);
    case '/history': return chat.history(number(args || '0')).forEach(message);
    case '/search': return chat.search(args).forEach(message);
    case '/search-before': return chat.search(rest, number(id)).forEach(message);
    case '/context': return displayContext(chat);
    case '/changes': {
      const changes = chat.sync(number(args || '0'));
      for (const row of changes) {
        if (row.message) message(row.message);
        if (row.event) event(row.event);
        if (row.memory) memory(row.memory);
      }
      if (changes.length) show(`Cursor: ${changes.at(-1).cursor}`);
      return;
    }
    case '/memory': return chat.memories(args || undefined).forEach(memory);
    case '/remember': return memory(chat.remember(id, number(key), body));
    case '/correct': {
      const [source, text] = split(body);
      return memory(chat.correct(number(id), key, number(source), text));
    }
    case '/forget':
      chat.forget(number(args));
      return show(`Forgot memory ${args}.`);
    case '/erase':
      chat.erase(number(args));
      return show(`Erased #${args}, its reply and linked memories.`);
    case '/delegate': return event(chat.delegate(id, key, body));
    case '/tasks': return chat.tasks().forEach(event);
    case '/task': return chat.task(args).forEach(event);
    case '/decide': return event(chat.decide(id, number(key), body));
    default: {
      if (line.startsWith('/') && command !== '/send') throw new Error('Unknown command. Try /help.');
      const { message: owner, reply } = command === '/send'
        ? await chat.send(id, rest, offlineReply)
        : await chat.send(randomUUID(), line, offlineReply);
      message(owner);
      if (reply) message(reply);
      else show('Unanswered. No automatic retry.');
    }
  }
}

const dir = process.argv[2];
if (!dir || process.argv.length !== 3) throw new Error('Usage: node chat.mjs <private-directory>');
process.umask(0o077);
mkdirSync(dir, { recursive: true, mode: 0o700 });
const info = lstatSync(dir);
if (!info.isDirectory() || (info.mode & 0o077) || info.uid !== process.getuid()) {
  throw new Error('Choose your own private directory (mode 0700)');
}
const path = join(dir, 'conversation.sqlite');
const file = lstatSync(path, { throwIfNoEntry: false });
if (file && (!file.isFile() || (file.mode & 0o077) || file.uid !== process.getuid())) {
  throw new Error('Expected a private, regular database file');
}
const chat = new Conversation(path);
try {
  console.log('Steward · local preview · no model or dispatch · /help for commands');
  displayContext(chat);
  const input = createInterface({ input: process.stdin, output: process.stdout, prompt: 'you> ' });
  if (input.terminal) input.prompt();
  for await (const line of input) {
    if (line.trim() === '/quit') break;
    try {
      if (line.trim()) await handle(chat, line.trim());
    } catch (error) {
      show(`Error: ${error.message}`);
    }
    if (input.terminal) input.prompt();
  }
} finally {
  chat.close();
}
