// Trusted Linux workstation. The ordinary InkBot executable owns sign-in,
// document access, streaming and plan limits. Nothing reads its token file.
import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { linkSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { Readable } from 'node:stream';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { rehearsal } from './rehearse.mjs';
import { checkEncoder, render } from './render.mjs';

const local = 'http://127.0.0.1:47831';
const doc = 'b473265c-210e-4a56-a1c1-438bcff31f3a';

// One ink-only question on the seeded PDF. Never forward a destination, header,
// history, additional grant or typed prompt chosen by the device.
export function checkQuestion(q, health) {
  const user = q.messages?.[0];
  if (q.session !== health.session || q.requestId !== health.requestId || q.stream !== true ||
      q.messages?.length !== 1 || user?.role !== 'user' || user.text !== '' || !user.ink?.strokes?.length ||
      q.context?.title !== 'Fox Hollow' || q.context?.page !== 1 || q.context?.pages !== 2 ||
      q.documents?.id !== doc || q.documents.images !== false || q.documents.library !== false ||
      q.pageImage !== undefined) throw Error('Expected one ink question on Fox Hollow, page 1, saved text only');
  return {
    session: health.session, requestId: health.requestId, stream: true,
    messages: [{role: 'user', text: '', ink: user.ink}],
    context: {title: 'Fox Hollow', page: 1, pages: 2, viewport: q.context.viewport},
    documents: {id: doc, images: false, library: false, pageId: q.documents.pageId, region: q.documents.region}
  };
}

async function ready(bridge, provider) {
  for (let i = 0; i < 40; i++) {
    if (bridge.exitCode !== null || bridge.signalCode) break;
    const r = await fetch(local + '/health', {headers: {'X-InkBot-Cancel': '1'},
      redirect: 'error', signal: AbortSignal.timeout(1500)}).catch(() => null);
    if (!r) { await delay(100); continue; }
    const h = await r.json();
    if (!h.ok || h.demo || h.provider !== provider || !h.requestId || !h.session || !h.documents || !h.streaming)
      throw Error('Unexpected bridge capabilities');
    return h;
  }
  throw Error('InkBot did not start. Check the local profile and port 47831.');
}

async function answer(q, input, signal) {
  const r = await fetch(local + '/v1/chat', {method: 'POST', redirect: 'error', signal,
    headers: {'Content-Type': 'application/json'}, body: JSON.stringify(q)});
  if (!r.ok) throw Error(`InkBot rejected the question (${r.status})`);
  let done = false;
  for await (const line of createInterface({input: Readable.fromWeb(r.body), crlfDelay: Infinity})) {
    const event = JSON.parse(line);
    if (event.error) throw Error(`InkBot: ${event.error}`);
    input.write(line + '\n');
    if (event.reply) {
      done = true;
      if (![1, 2].every(n => event.sources?.includes(`Fox Hollow · page ${n}`)))
        console.error('Check this take: the reply did not cite both pages.');
    }
  }
  assert(done, 'No complete answer from InkBot');
}

// Start the host bridge only once the device is ready, and stop it before
// encoding. The only port it binds is InkBot's usual workstation loopback.
async function chat(binary, home, live, lines, device, signal) {
  const busy = await fetch(local + '/health', {redirect: 'manual', signal: AbortSignal.timeout(1500)}).catch(() => null);
  if (busy) throw Error('InkBot port already in use. Leave it running and use a different workstation.');
  const bridge = spawn(binary, live ? ['-chatgpt'] : ['-provider', 'custom'], {
    env: {HOME: home}, stdio: ['ignore', 'inherit', 'inherit']
  });
  try {
    await once(bridge, 'spawn');
    const health = await ready(bridge, live ? 'chatgpt' : 'custom');
    device.stdin.write(JSON.stringify(health) + '\n');
    const request = (await lines.next()).value;
    if (!request || request.length > 512 * 1024) throw Error('Missing or oversized device question');
    const q = checkQuestion(JSON.parse(request), health);
    assert(bridge.exitCode === null && !bridge.signalCode && !signal.aborted, 'Bridge or device disconnected');
    console.error(live ? 'Submitting one InkBot question using ChatGPT plan usage.' : 'Rehearsal: local test provider only.');
    await answer(q, device.stdin, signal);
  } finally {
    bridge.kill();
  }
}

// A local runner or SSH child, not a forwarded port. Protocol in order:
// PDF digest -> health -> question -> NDJSON reply -> timed display changes.
async function take(command, sha, output, binary, home, live, stop) {
  const device = spawn(command[0], command.slice(1), {stdio: ['pipe', 'pipe', 'inherit'], timeout: 360000});
  const exited = new Promise(resolve => {
    device.on('error', () => resolve(-1));
    device.on('close', code => { if (code !== 0) stop.abort(); resolve(code); });
  });
  const abort = () => device.kill();
  stop.signal.addEventListener('abort', abort, {once: true});
  device.stdin.on('error', () => stop.abort());
  try {
    const lines = createInterface({input: device.stdout, crlfDelay: Infinity})[Symbol.asyncIterator]();
    const hello = (await lines.next()).value;
    if (hello !== sha) throw Error('Device stopped or fixture does not match the host PDF');
    await chat(binary, home, live, lines, device, stop.signal);
    await render(lines, output, live, stop.signal);
    assert.equal(await exited, 0, 'Device recording failed');
  } finally {
    stop.signal.removeEventListener('abort', abort);
    device.stdin.end();
    if (device.exitCode === null) device.kill();
  }
}

async function main([mode, binary, target, ...command]) {
  assert(['rehearse', 'chatgpt'].includes(mode) && command.length && target?.endsWith('.mp4'),
    'usage: node host.mjs rehearse|chatgpt INKBOT NEW.mp4 COMMAND [ARG...]');
  process.umask(0o077);
  const live = mode === 'chatgpt';
  const output = resolve(target);
  assert(!lstatSync(output, {throwIfNoEntry: false}), 'Output already exists; choose a new filename');
  checkEncoder();
  const temp = mkdtempSync(join(dirname(output), '.inkbot-take-'));
  const movie = join(temp, 'take.mp4');
  const home = live ? join(process.env.HOME, '.local/share/inkbot-recording') : join(temp, 'rehearsal');
  const library = join(home, '.local/share/remarkable/xochitl');
  const stop = new AbortController();
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.once(signal, () => stop.abort());
  let mock, seeded = false;
  try {
    if (live) execFileSync(binary, ['chatgpt-status'], {env: {HOME: home}, stdio: 'inherit'});
    mkdirSync(dirname(library), {recursive: true});
    execFileSync('bash', [fileURLToPath(new URL('seed.sh', import.meta.url)), library]);
    seeded = true;
    const sha = createHash('sha256').update(readFileSync(join(library, doc + '.pdf'))).digest('hex');
    if (!live) {
      mock = await rehearsal();
      const config = join(home, '.config/inkbot-providers');
      mkdirSync(config, {recursive: true});
      writeFileSync(join(config, 'custom.json'), JSON.stringify({model: 'offline-rehearsal', tools: true,
        base_url: `http://127.0.0.1:${mock.address().port}/v1`, allow_http: true}));
    }
    await take(command, sha, movie, binary, home, live, stop);
    linkSync(movie, output); // No partial files and no overwriting another take.
  } finally {
    mock?.close();
    rmSync(temp, {recursive: true, force: true});
    if (live && seeded) {
      for (const ext of ['pdf', 'content', 'metadata']) rmSync(join(library, `${doc}.${ext}`));
      rmdirSync(library);
    }
  }
}

if (import.meta.main) main(process.argv.slice(2)).catch(e => { console.error(e.message); process.exitCode = 1; });
