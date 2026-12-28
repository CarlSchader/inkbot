import assert from 'node:assert/strict';
import { test } from 'node:test';
import { execFile, spawnSync } from 'node:child_process';
import { promisify } from 'node:util';
import { createServer } from 'node:http';
import { createInterface } from 'node:readline';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer as socketServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PassThrough } from 'node:stream';
import { once } from 'node:events';
import { deflateSync } from 'node:zlib';
import { channel } from './channel.mjs';
import { checkQuestion } from './host.mjs';
import { question, circle, findLauncher, activeMode, footer, bottomFooter } from './ink.mjs';
import { apply } from './render.mjs';
import { relayAnswer } from './transport.mjs';

const health = {ok:true, session:'a'.repeat(32), requestId:'b'.repeat(32), provider:'custom'};
// Project the gesture coordinates into the same logical pad as InkPad.qml.
const strokes = Array.from(question(), g => g.points.map(([x,y]) =>
  [Math.round((x-749)*1440/835), Math.round((y-1602)*720/418)]));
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

const nonroot = {skip: process.getuid() === 0 && 'runner requires a non-root user'};
const cid = 'c'.repeat(64);

// Run the real host script, relocating only its fixed user bus into the fixture.
// Stop at the first mocked download, then supply the files a prepared run needs.
function runner(t, manager) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'rmemu-')));
  t.after(() => rmSync(dir, {recursive:true, force:true}));
  const state = join(dir, '.inkbot-rmemu'), bus = join(dir, 'bus'), log = join(dir,'calls');
  const source = readFileSync(new URL('../run.sh', import.meta.url), 'utf8');
  const fixed = /^bus=\/run\/user\/\$UID\/bus$/m;
  assert.match(source, fixed);
  writeFileSync(join(dir,'run.sh'), source.replace(fixed, 'bus=$TEST_DIR/bus'));
  writeFileSync(join(dir,'smoke.mjs'), '');
  // No real Podman or download tool can be found even if a mock fails.
  const tools = ['bash','cp','dirname','env','flock','mkdir','realpath','rm','sha256sum','stat'];
  const paths = spawnSync('bash',['-c','type -P "$@"','tools',...tools], {encoding:'utf8',env:{PATH:process.env.PATH}});
  assert.equal(paths.status, 0, `runner tests need ${tools.join(', ')}`);
  paths.stdout.trim().split('\n').forEach((path,i) => symlinkSync(path, join(dir,tools[i])));
  const mock = (name, text) => writeFileSync(join(dir,name), text, {mode:0o700});
  mock('uname', '#!/bin/sh\necho Linux aarch64\n');
  mock('curl', '#!/bin/sh\nprintf %s "$DBUS_SESSION_BUS_ADDRESS" > "$TEST_DIR/fetch"\nexit 1\n');
  mock('podman', `#!${process.execPath}
const fs = require('node:fs'), e = process.env, argv = process.argv.slice(2);
fs.appendFileSync(e.LOG, JSON.stringify({argv, env:e})+'\\n');
const [op,...args] = argv.slice(7);
switch (op) {
  case 'info': console.log('true', e.HOME+'/store', e.HOME+'/run/storage', e.REPORTED); break;
  case 'container': process.exit(e.STALE ? 0 : 1);
  case 'create': console.log('${cid}'); break;
  case 'cp': if (e.FAIL_COPY) process.exit(17); break;
  case 'inspect': console.log(e.STALE ? 'd'.repeat(64) : '${cid} running none'); break;
  case 'run': if (args.includes('-i')) process.stdout.write(fs.readFileSync(0)); break;
  case 'ps': if (e.PS_FAIL) process.exit(125); break;
  case 'start': case 'exec': case 'rm': case 'unshare': break;
  default: process.exit(2);
}
`);
  async function listen() {
    const server = socketServer();
    server.listen(bus);
    await once(server, 'listening');
    t.after(() => server.close());
  }
  function call(command, status, options = {}) {
    writeFileSync(log, '');
    const args = ['run.sh',command,dir];
    if (command === 'start') args.push('run.sh'); // regular file; never opened
    const result = spawnSync('bash', args, {cwd:dir, encoding:'utf8', input:'private pipe\n', env:{
      PATH:dir, TEST_DIR:dir, LOG:log, REPORTED:manager, ...options,
      DBUS_SESSION_BUS_ADDRESS:'inherited', DBUS_SYSTEM_BUS_ADDRESS:'foreign', DBUS_STARTER_ADDRESS:'foreign',
      XDG_RUNTIME_DIR:'/outside', CONTAINER_HOST:'outside'
    }});
    assert.equal(result.status, status, result.stderr);
    const calls = readFileSync(log,'utf8').split('\n').filter(Boolean).map(line => {
      const {argv, env:e} = JSON.parse(line);
      assert.deepEqual([e.HOME,e.XDG_RUNTIME_DIR,e.XDG_CONFIG_HOME,e.XDG_CACHE_HOME,e.XDG_DATA_HOME,e.TMPDIR],
        [state,...['run','config','cache','data','tmp'].map(f => join(state,f))]);
      assert.equal(e.CONTAINER_HOST, undefined);
      assert.equal(e.DBUS_SYSTEM_BUS_ADDRESS, undefined);
      assert.equal(e.DBUS_STARTER_ADDRESS, undefined);
      assert.equal(e.DBUS_SESSION_BUS_ADDRESS, manager === 'systemd' ? 'unix:path='+bus : undefined);
      assert.deepEqual(argv.slice(0,7), ['--root',state+'/store','--runroot',state+'/run/storage',
        '--storage-driver=vfs','--cgroup-manager='+manager,'--events-backend=file']);
      assert(!argv.some(arg => arg.includes(bus) || arg.includes('DBUS_')));
      return argv.slice(7);
    });
    if (command === 'start') {
      assert.deepEqual(calls.map(args => args[0]), ['info']);
      assert.equal(readFileSync(join(dir,'fetch'),'utf8'), '');
      assert.equal(readFileSync(join(state,'cgroup-manager'),'utf8').trim(), manager);
    }
    if (command === 'record' && !status) assert.equal(result.stdout, 'private pipe\n');
    return calls;
  }
  return {dir,state,bus,listen,call};
}

test('runner: pinned systemd, no silent fallback, bounded recording and exact take cleanup', nonroot, async t => {
  const {state,bus,listen,call} = runner(t,'systemd');
  await listen();
  call('start',1);
  renameSync(bus,bus+'.moved');
  assert.deepEqual(call('stop',1), []);
  symlinkSync(bus+'.moved',bus);
  assert.deepEqual(call('stop',1), []);
  rmSync(bus);
  renameSync(bus+'.moved',bus);
  const fixture = join(state,'opt/rmemu/fixture');
  mkdirSync(fixture,{recursive:true});
  writeFileSync(join(fixture,'guide.pdf'), 'test');
  assert.deepEqual(call('record',1,{REPORTED:'cgroupfs'}).map(a => a[0]), ['info']);
  const removed = calls => calls.filter(a => a[0] === 'rm');
  assert.deepEqual(removed(call('record',17,{FAIL_COPY:'1'})), [['rm','-fv',cid]]);
  const calls = call('record',0);
  assert.deepEqual(removed(calls), [['rm','-fv',cid]]);
  const launches = calls.filter(a => ['create','run'].includes(a[0]));
  assert.deepEqual(launches.map(a => a[0]), ['create','run','run']);
  for (const args of launches) {
    const limits = ['--cgroupns=private','--security-opt=no-new-privileges','--cpus=3','--memory=3g','--pids-limit=384','--ulimit','core=0:0'];
    for (const flag of limits) assert(args.includes(flag), flag);
    const guest = args[0] === 'create';
    assert(args.includes(guest ? '--network=none' : '--network=container:inkbot-rmemu'));
    if (guest) assert.deepEqual(args.filter((_,i) => args[i-1] === '--volume'), ['/home','/data']);
    else assert(args.includes('--cap-drop=all'));
  }
  call('stop',0);
  assert(!existsSync(state));
});

test('runner: cgroupfs persists across bus changes and legacy stop refuses a different container', nonroot, async t => {
  const {dir,state,listen,call} = runner(t,'cgroupfs');
  call('start',1);
  await listen();
  writeFileSync(join(state,'cid'),cid);
  assert(call('smoke',0).some(args => args.includes('/work/smoke.mjs')));
  const marker = join(state,'cgroup-manager');
  rmSync(marker);
  writeFileSync(join(dir,'manager'), 'cgroupfs');
  symlinkSync(join(dir,'manager'),marker);
  assert.deepEqual(call('stop',1), []);
  rmSync(marker); // Workspaces created by older releases have no marker.
  assert.deepEqual(call('stop',1,{STALE:'1'}).map(a => a[0]), ['info','container','inspect']);
  assert(existsSync(state));
  // A failed container listing is not an empty store. Do not unshare or delete it.
  assert.deepEqual(call('stop',1,{PS_FAIL:'1'}).map(a => a[0]), ['info','container','container','ps']);
  assert(existsSync(state));
  call('stop',0);
  assert(!existsSync(state));
  assert(existsSync(join(dir,'evidence')));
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

test('both portrait footers need a unique active mode at either UI scale', () => {
  for (const scale of [1404/1620, 1]) {
    for (const [bar,type,ink,read,send,edge] of [[footer,998,1167,1336,1505,2124], [bottomFooter,1060,1215,1370,1525,2138]]) {
      const frame = marks => (x,y,w,h) => marks.reduce((total,cx) => {
        const cols = Math.max(0, Math.min(x+w,cx+50) - Math.max(x,cx-50));
        const rows = Math.max(0, Math.min(y+h,edge) - Math.max(y,edge-4));
        return total + Math.round(cols*scale)*Math.round(rows*scale);
      },0);
      assert.equal(activeMode(frame([type]), bar), 'type');
      assert.equal(activeMode(frame([ink]), bar), 'ink');
      assert.equal(activeMode(frame([read]), bar), 'read');
      assert.equal(activeMode(frame([read]), bar === footer ? bottomFooter : footer), null);
      const filled = (x,y,w,h) => x > 1200 ? w*h : 0;
      for (const dark of [frame([]), frame([type,ink]), frame([send]), filled, () => 1000])
        assert.equal(activeMode(dark, bar), null);
    }
  }
});

test('pen strokes stay in the prompt pad and circle stays on the document', () => {
  for (const g of question()) for (const [x,y] of g.points)
    assert(x>749 && x<1584 && y>1602 && y<2019);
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
