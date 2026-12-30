// Preflight is prompt-free. The optional live check spends two requests from
// the included allowance, never opens the owner's DB and never prints replies.
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Conversation } from './src/conversation.mjs';
import { liveFlag, piChat } from './src/pi.mjs';

const [sdk, confirmation] = process.argv.slice(2);
if (!sdk || process.argv.length > 4 || (confirmation !== undefined && confirmation !== liveFlag)) {
  throw new Error(`Usage: node pi-check.mjs /absolute/path/to/pi-sdk/dist/index.js [${liveFlag}]`);
}
const pi = piChat(sdk, confirmation);
const check = await pi.check();
if (!check.ready) throw new Error(`Pi preflight stopped: ${check.stop}. No prompt sent.`);
console.log('Pi reports ChatGPT subscription access and Astra 6.3 Max support. No prompt sent.');
console.log('Allowance and spending controls are unverified. Subscription access is not a billing cap.');

async function verifyContinuity(path) {
  const locker = randomUUID().slice(0, 8);
  const beacon = randomUUID().slice(0, 8);
  const open = () => new Conversation(path, { terminalMode: 'live', maxMessages: 4 });
  let chat = open();
  try {
    const note = await chat.send('note', `The box identifier is ${locker}.`, () => 'Recorded.');
    chat.remember('fact', note.message.seq, `Pilot locker: ${locker}`);
    const first = await chat.send('first', `The fictional Elmbridge beacon is ${beacon}. Reply only: noted.`, pi.respond);
    if (first.reply.role !== 'assistant') throw new Error(`First turn stopped: ${first.reply.text}`);
    // Force several compactions without making extra model calls.
    for (let i = 0; i < 9; i++) await chat.send(`local-${i}`, `Packing list ${i}`, () => 'Saved.');
    chat.close();
    chat = open();
    const { summaries } = chat.context();
    if (!summaries.length || summaries[0].firstSeq <= first.reply.seq || !chat.search('Elmbridge').length) {
      throw new Error('History check failed');
    }
    const second = await chat.send('second',
      'Return just the Elmbridge beacon and pilot locker identifiers, in that order.', pi.respond);
    if (second.reply.role !== 'assistant') throw new Error(`Second turn stopped: ${second.reply.text}`);
    if (!second.reply.text.includes(beacon) || second.reply.text.indexOf(locker) < second.reply.text.indexOf(beacon)) {
      throw new Error('Continuity answer did not contain both fictional identifiers');
    }
    console.log('Two live turns passed: restart, compaction, memory and historical recall.');
  } finally {
    chat.close();
  }
}

if (confirmation === liveFlag) {
  const dir = mkdtempSync(join(tmpdir(), 'steward-live-check-'));
  try {
    await verifyContinuity(join(mkdtempSync(join(dir, 'store-')), 'conversation.sqlite'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
