// The only allowed forced command on a dedicated, restricted SSH identity.
// Disconnecting this byte relay never owns or stops the service.
import { dial } from './transport.mjs';
import { check } from './journal.mjs';

async function run() {
  check(process.argv.length === 4 && process.getuid() !== 0 && process.env.SSH_ORIGINAL_COMMAND === 'steward-desktop-v1');
  const socket = await dial(process.argv[2], Number(process.argv[3]));
  const stop = () => process.exit(1);
  socket.on('error', stop);
  process.stdout.on('error', stop);
  process.stdin.on('error', stop);
  socket.once('close', () => process.stdin.destroy());
  process.stdin.once('end', () => socket.destroy());
  process.stdin.pipe(socket).pipe(process.stdout);
}
run().catch(() => { process.exitCode = 1; });
