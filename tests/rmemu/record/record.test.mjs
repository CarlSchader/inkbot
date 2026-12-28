import assert from 'node:assert/strict';
import { test } from 'node:test';
import { execFile, spawnSync } from 'node:child_process';
import { promisify } from 'node:util';
import { createServer } from 'node:http';
import { createInterface } from 'node:readline';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PassThrough } from 'node:stream';
import { once } from 'node:events';
import { deflateSync } from 'node:zlib';
import { channel } from './channel.mjs';
import { checkQuestion } from './host.mjs';
import { question, circle, findLauncher } from './ink.mjs';
import { apply } from './render.mjs';
import { relayAnswer } from './transport.mjs';

const health = {ok:true, session:'a'.repeat(32), requestId:'b'.repeat(32), provider:'custom'};
// Project the gesture coordinates into the same logical pad as InkPad.qml.
const strokes = Array.from(question(), g => g.points.map(([x,y]) =>
  [Math.round((x-740)*1440/850), Math.round((y-1710)*720/420)]));
const request = {
  session: health.session, requestId:health.requestId, stream:true,
  messages: [{role:'user', text:'', ink:{width:1440,height:720,strokes}}],
  context:{title:'Fox Hollow', page:1, pages:2},
  documents:{id:'b473265c-210e-4a56-a1c1-438bcff31f3a', library:false, images:false}
};

test('the actual recorder CLI rejects missing arguments, not a silent success', () => {
  const result = spawnSync('bash', [fileURLToPath(new URL('../record.sh', import.meta.url)), 'rehearse'],
    {encoding: 'utf8'});
  assert.equal(result.status, 1);
  assert.match(result.stderr, /usage: node host\.mjs/);
});

test('a failed seed cleans only its own fixture and can be retried', t => {
  const root = mkdtempSync(join(tmpdir(), 'record-seed-'));
  t.after(() => rmSync(root, {recursive: true, force: true}));
  const dir = join(root, 'library');
  const args = [fileURLToPath(new URL('seed.sh', import.meta.url)), dir];
  writeFileSync(join(root,'jq'), '#!/bin/sh\nexit 127\n', {mode:0o700});
  assert.equal(spawnSync('bash', args, {env:{PATH: root+':'+process.env.PATH}}).status, 127);
  assert(!existsSync(dir));
  assert.equal(spawnSync('bash', args).status, 0);
  const metadata = join(dir, request.documents.id+'.metadata');
  const pageId = JSON.parse(readFileSync(join(dir, request.documents.id+'.content'))).pages[0];
  checkQuestion({...request, documents: {...request.documents, pageId}}, health);
  writeFileSync(metadata, 'pre-existing');
  assert.notEqual(spawnSync('bash', args).status, 0);
  assert.equal(readFileSync(metadata,'utf8'), 'pre-existing');
});

test('failed recording boot removes only the container this take created',
  {skip: process.getuid() === 0 && 'runner requires a non-root user'}, t => {
    const dir = mkdtempSync(join(tmpdir(), 'record-boot-'));
    t.after(() => rmSync(dir, {recursive: true, force: true}));
    const state = join(dir, '.inkbot-rmemu');
    const fixture = join(state, 'opt/rmemu/fixture');
    mkdirSync(fixture, {recursive: true});
    writeFileSync(join(state, 'owner'), state);
    writeFileSync(join(fixture, 'guide.pdf'), 'test');
    writeFileSync(join(dir,'uname'), '#!/bin/sh\necho Linux aarch64\n', {mode:0o700});
    const cid = 'c'.repeat(64);
    writeFileSync(join(dir,'podman'), `#!/bin/sh
while [ "$#" -gt 0 ]; do
  case "$1" in
    info) echo "true $HOME/store"; exit 0 ;;
    container) exit 1 ;;
    create) echo '${cid}'; exit 0 ;;
    cp) exit 17 ;;
    rm) echo "$*" >> "$HOME/removed"; exit 0 ;;
  esac
  shift
done
exit 2\n`, {mode:0o700});
    const runner = fileURLToPath(new URL('../run.sh', import.meta.url));
    const result = spawnSync('bash', [runner, 'record', dir], {env:{PATH:dir+':'+process.env.PATH}});
    assert.equal(result.status, 17, result.stderr.toString());
    assert.equal(readFileSync(join(state,'removed'),'utf8'), `rm -fv ${cid}\n`);
});

test('remote login only forwards the loopback sign-in port for the one remote command', t => {
  const home = mkdtempSync(join(tmpdir(), 'record-ssh-'));
  t.after(() => rmSync(home, {recursive: true, force: true}));
  writeFileSync(join(home,'ssh'), '#!/bin/sh\nprintf "%s\\n" "$@"\n', {mode:0o700});
  const script = fileURLToPath(new URL('../record.sh', import.meta.url));
  const run = (...args) => spawnSync('bash', [script, 'login', '--host', ...args], {
    encoding:'utf8', env:{HOME:home, PATH:home+':'+process.env.PATH}
  });
  const ok = run('user@recorder','src/inkbot');
  assert.equal(ok.status, 0);
  const args = ok.stdout.trim().split('\n');
  assert.deepEqual(args.slice(-4), ['-L', '127.0.0.1:47832:127.0.0.1:47832',
    'user@recorder', 'src/inkbot/tests/rmemu/record.sh login']);
  // Evaluate real OpenSSH options, with a synthetic default config instead
  // of the user's own. -G never opens a connection.
  const config = join(home, 'config');
  writeFileSync(config, 'Host *\n  LocalForward 61001 localhost:60001\n  RemoteForward 61002 localhost:60002\n');
  const forwards = options => {
    const result = spawnSync('ssh', ['-G', ...options], {encoding:'utf8'});
    assert.equal(result.status, 0);
    return result.stdout.split('\n').filter(line => /^(local|remote|dynamic)forward /.test(line));
  };
  assert.equal(forwards(['-F', config, 'user@recorder']).length, 2);
  const effective = forwards(args.includes('-F') ? args : ['-F', config, ...args]);
  assert.equal(effective.length, 1);
  assert.match(effective[0].replace(/[\[\]]/g,''), /^localforward 127\.0\.0\.1:47832 127\.0\.0\.1:47832$/);
  assert.match(ok.stdout, /ExitOnForwardFailure=yes/);
  assert.doesNotMatch(ok.stdout, /47831|0\.0\.0\.0/);
  for (const args of [['-V','src'], ['recorder','two words'], ['0.0.0.0','src'], ['recorder']])
    assert.notEqual(run(...args).status, 0);
});

test('one new ink question, current fixture and text only', () => {
  checkQuestion(request,health);
  for (const change of [
    {session:''}, {requestId:'other'}, {stream:false}, {pageImage:'data:'},
    {messages:request.messages.concat(request.messages)}, {messages:[{...request.messages[0],text:'other'}]},
    {context:{...request.context,page:2}}, {documents:null},
    ...[{id:'other'}, {library:true}, {images:true}].map(x => ({documents:{...request.documents,...x}}))
  ]) assert.throws(() => checkQuestion({...request,...change},health));
});

test('validate the first page and all three lines before model submission', () => {
  const user = request.messages[0];
  const capture = ink => checkQuestion({...request, messages: [{...user, ink: {...user.ink, ...ink}}]}, health);
  const page = pageId => checkQuestion({...request, documents: {...request.documents, pageId}}, health);
  page('3d0044a2-e80d-4008-91b0-ce42e64898cf');
  assert.throws(() => page('68b6e304-94c8-438f-9d19-55ee3d6dc2bc'));
  assert.equal(strokes.length, 43);
  capture({strokes: strokes.slice(0,-1).map(s => [s[0],s.at(-1)])}); // sampling loss
  for (const change of [
    {width: 720}, {strokes: strokes.slice(0,29)}, {strokes: strokes.slice(17)},
    {strokes: strokes.map(s => s.map(([,y]) => [1,y]))},
    {strokes: strokes.map(s => s.map(([x]) => [x, 175]))},
    {strokes: [...strokes, [[0,721]]]}, {strokes: [...strokes, []]}
  ]) assert.throws(() => capture(change));
});

test('device pipe only accepts one post and forwards the stream incrementally', async t => {
  const inbound = new PassThrough(), outbound = new PassThrough();
  inbound.write(JSON.stringify(health)+'\n');
  const {server,reply} = await channel('digest', inbound, outbound, 0);
  t.after(() => { server.close(); server.closeAllConnections(); inbound.end(); });
  assert.equal(outbound.read().toString(),'digest\n');
  const url = `http://127.0.0.1:${server.address().port}`;
  const info = await (await fetch(url+'/health')).json();
  assert(!('requestId' in info));
  const prep = await fetch(url+'/health', {headers:{'X-InkBot-Cancel':'1'}});
  assert.deepEqual(await prep.json(),health);
  const q = {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(request)};
  assert.equal((await fetch(url+'/v1/chat?other',q)).status,403);
  assert.equal((await fetch(url+'/v1/chat',{...q,headers:{...q.headers,Origin:'https://example.org'}})).status,403);
  const sent = once(outbound,'data');
  const pending = fetch(url+'/v1/chat',q);
  assert.deepEqual(JSON.parse((await sent)[0]),request);
  const reader = (await pending).body.getReader();
  inbound.write('{"delta":"Pine"}\n');
  assert.equal(new TextDecoder().decode((await reader.read()).value),'{"delta":"Pine"}\n');
  assert.equal((await fetch(url+'/v1/chat',q)).status,403);
  const confirmed = once(outbound, 'data');
  inbound.write('{"reply":"Pine Loop"}\n');
  assert.equal((await reply).reply,'Pine Loop');
  assert.equal((await confirmed)[0].toString(), 'answered\n');
  assert.equal((await fetch(url+'/v1/chat',q)).status,403);
});

async function listen(t, server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.close(); server.closeAllConnections(); });
  return server.address().port;
}

test('both health checks and the question bypass an enabled environment proxy', {timeout: 7000}, async t => {
  let hits = 0;
  const proxy = createServer();
  proxy.on('connect', (_, socket) => { hits++; socket.destroy(); });
  proxy.on('request', (_, res) => { hits++; res.writeHead(502).end(); });
  const proxyURL = `http://127.0.0.1:${await listen(t, proxy)}`;
  const seen = [];
  const port = await listen(t, createServer((req, res) => {
    seen.push([req.method, req.url, req.headers['x-inkbot-cancel']]);
    req.resume();
    res.end(req.url === '/health' ? '{"ok":true}' : '{"reply":"test","sources":["Fox Hollow · page 1","Fox Hollow · page 2"]}\n');
  }));
  // Proxy handling is selected at Node startup, not when the test sets env.
  const code = `
    import {probe, relayAnswer} from './transport.mjs';
    const port = ${port};
    if (!await probe({port}) || !(await probe({port, prepare:true})).ok) process.exit(1);
    const ack = Promise.withResolvers();
    const device = {write: () => ack.resolve({value:'answered'})};
    await relayAnswer({}, device, {next: () => ack.promise}, new AbortController().signal, port);
  `;
  await promisify(execFile)(process.execPath, ['--input-type=module','-e',code], {
    cwd: new URL('.', import.meta.url), env: {NODE_USE_ENV_PROXY:'1', HTTP_PROXY:proxyURL, NO_PROXY:''}
  });
  assert.equal(hits, 0);
  assert.deepEqual(seen, [['GET','/health',undefined], ['GET','/health','1'], ['POST','/v1/chat',undefined]]);
});

test('a Stop that beats the chat POST consumes the take without sending the question', async t => {
  const input = new PassThrough(), output = new PassThrough();
  input.write(JSON.stringify(health)+'\n');
  const {server, reply} = await channel('digest', input, output, 0);
  t.after(() => { server.close(); server.closeAllConnections(); input.end(); output.end(); });
  const failed = assert.rejects(reply, /stopped/);
  const url = `http://127.0.0.1:${server.address().port}/v1/chat`;
  const post = body => ({method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(body)});
  const stop = await fetch(url+'/cancel', post({session:health.session, requestId:health.requestId}));
  assert.equal(stop.status, 200);
  await failed;
  assert.equal((await fetch(url, post(request))).status, 403);
  assert.equal(output.read().toString(), 'digest\ncancel\n');
});

for (const cause of ['stop', 'disconnect', 'stop before headers']) {
  test(`${cause} interrupts the pending host request and rejects late replies`, {timeout: 5000}, async t => {
    const started = Promise.withResolvers(), closed = Promise.withResolvers();
    const port = await listen(t, createServer((req, res) => {
      req.resume();
      res.once('close', () => closed.resolve(res.writableFinished));
      started.resolve();
      if (cause !== 'stop before headers') res.write('{"delta":"Pine"}\n'); // never finish
    }));
    const input = new PassThrough(), output = new PassThrough();
    const lines = createInterface({input: output})[Symbol.asyncIterator]();
    input.write(JSON.stringify(health)+'\n');
    const {server, reply} = await channel('digest', input, output, 0);
    t.after(() => { server.close(); server.closeAllConnections(); input.end(); output.end(); });
    const failed = assert.rejects(reply, /stopped|disconnected/);
    assert.equal((await lines.next()).value, 'digest');
    const url = `http://127.0.0.1:${server.address().port}/v1/chat`;
    const post = body => ({method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(body)});
    const handle = {session:health.session, requestId:health.requestId};
    const pending = await fetch(url, post(request));
    const reader = pending.body.getReader();
    const q = checkQuestion(JSON.parse((await lines.next()).value), health);
    const aborted = assert.rejects(relayAnswer(q, input, lines, new AbortController().signal, port), /stopped/);
    await started.promise;
    if (cause !== 'stop before headers') assert.match(new TextDecoder().decode((await reader.read()).value), /Pine/);
    if (cause !== 'disconnect') {
      for (const change of [{session:'other'}, {requestId:'wrong'}, {url:'/health'}]) {
        assert.equal((await fetch(url+'/cancel', post({...handle,...change}))).status, 403);
      }
      assert.deepEqual(await (await fetch(url+'/cancel', post(handle))).json(), {ok:true});
    } else {
      await reader.cancel();
    }
    await Promise.all([failed, aborted]);
    assert.equal(await closed.promise, false, 'The host should stop before completion');
    input.write('{"reply":"too late"}\n');
    assert.equal((await fetch(url, post(request))).status, 403);
  });
}

test('only a unique Ink Chat mark yields a launcher tap in device coordinates', () => {
  for (const width of [1404, 1620]) {
    // Synthetic logical pixels: a dark bubble, a light stroke and a tail.
    const frame = (centers, tail = true) => (x, y, w, h) => {
      [x, y, w, h] = [x, y, w, h].map(v => Math.round(v * width / 1620));
      let count = 0;
      for (let j = y; j < y + h; j++) for (let i = x; i < x + w; i++) {
        for (const center of centers) {
          const dx = i - center, dy = j - 167;
          const body = Math.abs(dx) < 39 && dy >= -30 && dy <= 25;
          const mark = Math.abs(dx) < 20 && Math.abs(dy + 3) < 5;
          if ((body && !mark) || (tail && dx >= -30 && dx < -18 && dy >= 26 && dy <= 38)) count++;
        }
      }
      return count;
    };
    const [outer, inner] = width === 1404 ? [1348, 1236] : [1564, 1452];
    assert.deepEqual(findLauncher(frame([outer]), width), width === 1404 ? [1555, 193] : [1564, 167]);
    assert.deepEqual(findLauncher(frame([inner]), width), width === 1404 ? [1426, 193] : [1452, 167]);
    for (const dark of [frame([]), frame([outer], false), frame([outer, inner]), frame([1495]), () => 5000])
      assert.equal(findLauncher(dark, width), null);
  }
});

test('pen strokes stay in the prompt pad and circle stays on the document', () => {
  for (const g of question()) for (const [x,y] of g.points)
    assert(x>740 && x<1590 && y>1710 && y<2130);
  for (const [x,y] of circle().points) assert(x>0 && x<712 && y>963 && y<1289);
});

test('partial rmemu rectangles update rows only within the screen', () => {
  const raw = Buffer.from([1,2,3,4,5,6,7,8]);
  const frame = Buffer.alloc(1620*4*4,255);
  const header = Buffer.alloc(13);
  const data = deflateSync(raw);
  header[0]=70; header.writeUInt16LE(3,1); header.writeUInt16LE(1,3);
  header.writeUInt16LE(1,5); header.writeUInt16LE(2,7); header.writeUInt32LE(data.length,9);
  const patch = Buffer.concat([header,data]);
  assert.throws(() => apply(frame,patch,true));
  apply(frame,patch,false);
  assert.deepEqual(frame.subarray(6491,6497),Buffer.from([255,1,2,3,4,255]));
  assert.deepEqual(frame.subarray(12972,12976),raw.subarray(4));
  assert.throws(() => apply(frame,patch.subarray(0,-1),false));
  patch.writeUInt16LE(1620,1);
  assert.throws(() => apply(frame,patch,false));
});
