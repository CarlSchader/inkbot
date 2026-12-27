import assert from 'node:assert/strict';
import { test } from 'node:test';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PassThrough } from 'node:stream';
import { once } from 'node:events';
import { deflateSync } from 'node:zlib';
import { channel } from './channel.mjs';
import { checkQuestion } from './host.mjs';
import { question, circle } from './ink.mjs';
import { apply } from './render.mjs';

const health = {ok:true, session:'a'.repeat(32), requestId:'b'.repeat(32), provider:'custom'};
const request = {
  session: health.session, requestId:health.requestId, stream:true,
  messages: [{role:'user', text:'', ink:{width:1440,height:720,strokes:[[[15,20],[24,30]]]}}],
  context:{title:'Fox Hollow', page:1, pages:2},
  documents:{id:'b473265c-210e-4a56-a1c1-438bcff31f3a', library:false, images:false}
};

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
  assert.deepEqual(ok.stdout.trim().split('\n').slice(-4), ['-L', '127.0.0.1:47832:127.0.0.1:47832',
    'user@recorder', 'src/inkbot/tests/rmemu/record.sh login']);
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
  inbound.write('{"reply":"Pine Loop"}\n');
  assert.equal((await reply).reply,'Pine Loop');
  assert.equal((await fetch(url+'/v1/chat',q)).status,403);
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
