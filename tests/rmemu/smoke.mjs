// Only for the disposable, offline 1620×2160 Paper Pro emulator in run.sh.
// These are device-pixel targets, not Qt test hooks or calls to the chat API.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdirSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

const [source, evidence, mode] = process.argv.slice(2);
assert(source && evidence && [undefined, '--stock', '--capture-only'].includes(mode),
  'usage: node smoke.mjs RMEMU_DIR EVIDENCE_DIR [--stock|--capture-only]');
const host = name => import(pathToFileURL(resolve(source, 'host', `${name}.mjs`)));
const { Device } = await host('device');
const { play } = await host('gestures');
const { encodePNG } = await host('png');
mkdirSync(evidence, { recursive: true, mode: 0o700 });
const dev = new Device();

function save(name) {
  const { png } = encodePNG(dev.fb, dev.width, dev.height);
  writeFileSync(resolve(evidence, `${name}.png`), png, { mode: 0o600 });
}

// Touch and Marker coordinates always span 1620×2160. Some emulator boots
// render a 1404×1872 UI in the top-left of that framebuffer instead.
let scale = 1;
function dark(x, y, w, h, before) {
  [x, y, w, h] = [x, y, w, h].map(n => Math.round(n * scale));
  let n = 0;
  for (let j = y; j < y + h; j++) {
    for (let i = x; i < x + w; i++) {
      const p = 4 * (j * dev.width + i);
      if (dev.fb[p] < 120 && (!before || before[p] > 180)) n++;
    }
  }
  return n;
}

const selected = (x, y) => dark(x - 60, y - 24, 120, 48) > 2900 * scale * scale;
const launcher = () => selected(1495, 408);
const api = path => fetch(`http://127.0.0.1:47831${path}`, {
  redirect: 'error', signal: AbortSignal.timeout(3000),
});

async function until(check, message) {
  const end = Date.now() + 10000;
  do {
    if (await check()) return;
    await delay(150);
  } while (Date.now() < end);
  throw Error(message);
}

async function gesture(g, min = 450) {
  assert(dev.connected, 'Lost rmemu connection');
  await play(dev, g);
  await dev.waitIdle(Math.min(min, 450), 8000, min);
}
const tap = (x, y) => gesture({ op: 'tap', x, y });

async function type(text) {
  for (const key of text) {
    const row = 'qwertyuiop'.includes(key) ? 0 : 1;
    const column = ['qwertyuiop', "asdfghjkl'"][row].indexOf(key);
    assert(column >= 0);
    await gesture({ op: 'tap', x: 778 + column * 86.4, y: 1834 + row * 87 }, 150);
  }
  assert(selected(1492, 1603), 'Typing did not enable Send');
}

async function draw(points, rect) {
  const before = Buffer.from(dev.fb);
  await gesture({ op: 'draw', points, ms: 580 });
  await until(() => dark(...rect, before) > 100, 'Pen stroke not visible');
}

let attempts = 0;
async function send(text, page, strokes = 0) {
  assert((await (await api('/health')).json()).demo === true, 'Lost the offline demo bridge');
  await tap(1492, strokes ? 1545 : 1603);
  await until(() => selected(1275, 2095), 'No reply: did not return to Read mode');
  if (mode === '--stock') return;
  const records = await (await api('/test/observations')).json();
  assert.equal(records.length, ++attempts, 'Expected one request per Send');
  const turn = records.at(-1);
  assert(turn?.status === 200 && turn.text === text, 'Expected typed demo request');
  assert.equal(turn.inkStrokes, strokes, 'Wrong pen input');
  if (strokes) {
    assert(turn.inkPoints >= 10 && turn.interiorPoints === turn.inkPoints,
      'Stroke samples were lost or clamped to the pad edges');
  }
  assert(turn.title?.startsWith('Notebook') && turn.title === records[0].title && turn.page === page && turn.pages >= page,
    'Missing or stale document context');
  assert(turn.viewport?.width > 0 && turn.viewport.height > 0, 'Missing viewport');
  assert(turn.reply.startsWith('Offline demo:') && turn.reply.includes('with context'), 'Not a demo reply');
  assert.equal(turn.image, null, 'Unexpected notebook screenshot');
  console.log(`Demo turn accepted: page ${page}/${turn.pages}, ${strokes} strokes, viewport width ${Math.round(turn.viewport.width)}`);
  return turn;
}

async function typedTurn(text, page) {
  await tap(840, 2095);
  await type(text);
  return send(text, page);
}

async function run() {
  await once(dev, 'rect', { signal: AbortSignal.timeout(15000) });
  assert(dev.width === 1620 && dev.height === 2160, 'Expected portrait Paper Pro');
  await dev.waitIdle(500, 8000);
  if (mode === '--capture-only') return save('state');
  const health = await (await api('/health')).json();
  assert(health.ok === true && health.demo === true, 'An offline demo bridge is required');
  const observer = await api('/test/observations');
  if (mode === '--stock') {
    if (!launcher()) scale = 1404 / dev.width;
    assert.equal(observer.status, 404, 'Stock run must not have an observer');
    assert(launcher(), 'Expected an open notebook with chat closed');
    await tap(1495, 408);
    await typedTurn('ok');
    save('10-stock-demo');
    await tap(1518, 66);
    await until(launcher, 'Stock demo did not close');
    return;
  }
  assert(observer.ok && (await observer.json()).length === 0, 'Start with a fresh test observer');
  save('00-library');
  const compact = dark(680, 1694, 44, 44) > 120;
  if (compact) scale = 1404 / dev.width;
  const plusY = compact ? 1980 : 2004;
  assert(dark(784, plusY - 26, 52, 52) > 120, 'Expected My files on an empty emulator');
  await tap(810, plusY);                  // My files → New
  await tap(750, compact ? 1523 : 1600);  // Notebook
  await tap(1530, 65);                    // Create
  await until(launcher, 'Missing InkBot launcher in new notebook');
  await tap(1395, 635);                   // First-visit writing-tools tip
  await tap(810, 1430);                   // Collapse the pen palette
  save('01-notebook');
  const notebook = Buffer.from(dev.fb);
  const pad = [900, 1780, 470, 260];
  await tap(1495, 408);
  assert(selected(840, 1603), 'InkBot did not open on Type');
  await type('hello');
  save('02-typed');
  await tap(1058, 1603);
  assert(selected(1058, 1545), 'Ink pad did not open');
  await gesture({ op: 'tap', tool: 'pen', x: 1020, y: 1810 });
  await draw([[925, 1900], [1040, 2010], [1340, 1810]], pad);
  save('03-ink');
  assert(dark(1004, 1794, 32, 32) > 1, 'Pen dot not visible');
  const first = await send('hello', 1, 2);
  await until(() => dark(980, 390, 540, 230) > 60, 'Sent handwriting preview is blank');
  save('04-reply');
  const pageOne = Buffer.from(dev.fb);
  await tap(1518, 66);
  await until(launcher, 'Panel did not close');
  save('05-pad-check');
  assert(dark(...pad, notebook) < 50, 'Possible ink bleed behind the handwriting pad');
  // The first swipe past the end can display a prompt instead of adding a page.
  for (let i = 0; i < 2; i++) {
    if (i) await tap(1518, 66);
    await gesture({ op: 'swipe', x0: 1350, x1: 320, y0: 1050, y1: 1050, ms: 300 }, 1200);
    await tap(1495, 408);
    await until(() => selected(1275, 2095), 'Panel did not reopen');
    if (dark(1200, 125, 130, 41, pageOne) > 20) break;
  }
  await gesture({ op: 'pinch', cx: 385, cy: 1170, r0: 110, r1: 245 }, 850);
  // Stock xochitl does not support Qt scene grabs. The default tablet view
  // control must stay inactive, without capturing or blocking normal chat.
  await tap(1469, 167);
  assert(!selected(1469, 167), 'Unexpected page capture on base firmware');
  save('06-page');
  const zoomed = await typedTurn('page', 2);
  assert(zoomed.viewport.width < first.viewport.width * 0.9, 'Pinch did not narrow the viewport');
  await draw([[265, 1080], [423, 820], [580, 1080]], [245, 795, 360, 310]);
  save('07-written');
  await tap(1518, 66);
  assert(launcher(), 'Closing the panel did not restore the launcher');
  save('08-closed');
  await draw([[945, 1135], [1100, 1300], [1320, 1020]], [920, 1000, 430, 330]);
  save('09-notebook-pen');
}

try {
  await run();
  process.exit(0); // Device reconnects indefinitely, including after socket.close().
} catch (error) {
  if (dev.frames) save('failure');
  console.error(error.message);
  process.exit(1);
}
