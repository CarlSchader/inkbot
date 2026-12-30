// Only for the disposable, offline 1620×2160 Paper Pro emulator in run.sh.
// These are device-pixel targets, not Qt test hooks or calls to the chat API.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdirSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { findLauncher, footer, bottomFooter, activeMode } from './record/ink.mjs';

const [source, evidence, ...options] = process.argv.slice(2);
const stock = options.includes('--stock');
const views = options.includes('--rm-shot');
const longChat = options.includes('--long-chat');
assert(source && evidence && options.every(x => ['--stock', '--rm-shot', '--capture-only', '--long-chat'].includes(x)),
  'usage: node smoke.mjs RMEMU_DIR EVIDENCE_DIR [--stock] [--rm-shot] [--capture-only] [--long-chat]');
assert(!longChat || (stock && !views && !options.includes('--capture-only')),
  'Use --stock --long-chat after the normal stock smoke only');
const host = name => import(pathToFileURL(resolve(source, 'host', `${name}.mjs`)));
const { Device, record } = await host('device');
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
function dark(x, y, w, h, before, frame = dev.fb) {
  [x, y, w, h] = [x, y, w, h].map(n => Math.round(n * scale));
  let n = 0;
  for (let j = y; j < y + h; j++) {
    for (let i = x; i < x + w; i++) {
      const p = 4 * (j * dev.width + i);
      if (frame[p] < 120 && (!before || before[p] > 180)) n++;
    }
  }
  return n;
}

const selected = (x, y) => dark(x - 60, y - 24, 120, 48) > 2900 * scale * scale;
const launcher = () => findLauncher(dark, Math.round(dev.width * scale));
const mode = () => activeMode(dark);
const bottomMode = () => activeMode(dark, bottomFooter);
// Compare the Tools + label with the initial unarmed state on this firmware.
// A disabled/pressed button or a sheet is not evidence of an attachment.
const toolsRect = [762, 2055, 134, 50];
let disarmed;
const toolsVisible = () => dark(...toolsRect) > 150 * scale * scale;
const viewArmed = () => dark(...toolsRect, disarmed) > 150 * scale * scale;
const api = (path, headers) => fetch(`http://127.0.0.1:47831${path}`, {
  headers, redirect: 'error', signal: AbortSignal.timeout(3000),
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

async function openPanel() {
  const target = launcher();
  assert(target, 'Expected one Ink Chat launcher');
  await tap(...target);
}

async function openTools() {
  await tap(footer.tools, footer.y);
  await until(() => !mode() && dark(760, 295, 360, 97) > 700, 'Tools did not show the view action');
}

async function openMenu(bottom = false) {
  if (bottom) await tap(605, 1499);
  else await tap(1373, 78);
  await until(() => bottom ? !bottomMode() && dark(35, 1564, 315, 95) > 700 :
    !mode() && dark(760, 156, 334, 92) > 700, 'Menu did not show New chat');
}

async function type(text) {
  for (const key of text) {
    const row = 'qwertyuiop'.includes(key) ? 0 : 1;
    const column = ['qwertyuiop', "asdfghjkl'"][row].indexOf(key);
    assert(column >= 0);
    await gesture({ op: 'tap', x: 788 + column * 84.2, y: 1718 + row * 87 }, 150);
  }
  await until(() => selected(footer.send, footer.y), 'Typing did not enable Send');
}

async function draw(points, rect) {
  const before = Buffer.from(dev.fb);
  await gesture({ op: 'draw', points, ms: 580 });
  await until(() => dark(...rect, before) > 100, 'Pen stroke not visible');
}

let attempts = 0;
const observations = async () => (await api('/test/observations')).json();
const noSubmission = async () => assert.equal((await observations()).length, attempts, 'Premature submission');

async function send(text, page, strokes = 0, reviewed = false) {
  assert((await (await api('/health')).json()).demo === true, 'Lost the offline demo bridge');
  if (reviewed) await tap(1386, 2094); // Send once, separate from opening the preview
  else await tap(footer.send, footer.y);
  await until(() => mode() === 'read' && !selected(footer.send, footer.y), 'No reply: did not return to Read mode');
  await until(() => mode() === 'read' && toolsVisible() && !viewArmed(), 'View stayed armed');
  if (stock) return;
  const records = await observations();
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
  assert.equal(!!turn.image, reviewed, 'Only confirmed turns should include a page image');
  if (reviewed) {
    const { width, height, dark } = turn.image;
    assert(width === 507 && height === 1536 && dark > 100, 'Expected a scaled 618×1872 page crop');
    assert(turn.reply.includes('page image'), 'Demo did not acknowledge the attachment');
  }
  console.log(`Demo: page ${page}/${turn.pages}, ${strokes} strokes, viewport width ${Math.round(turn.viewport.width)}, image=${reviewed}`);
  return turn;
}

async function openType() {
  await tap(footer.type, footer.y);
  await until(() => mode() === 'type', 'Type mode did not open');
}

async function typedTurn(text, page) {
  await openType();
  await type(text);
  return send(text, page);
}

async function review() {
  if (!viewArmed()) {
    await openTools();
    await tap(1167, 340); // Attach view
  }
  await until(() => mode() === 'type' && viewArmed() && selected(footer.send, footer.y), 'Attachment unavailable');
  await tap(footer.send, footer.y); // Review
  await until(() => selected(1386, 2094) && !mode(), 'Preview not ready');
  await dev.waitIdle(450, 8000);
  assert(selected(1386, 2094) && !mode(), 'Preview not ready');
  if (!stock) await noSubmission();
}

async function checkViews(zoomed) {
  await openType();
  await type('look');
  await review();
  save('review-blank');
  const blank = Buffer.from(dev.fb);
  await tap(947, 2094); // Cancel
  await until(() => mode() === 'type' && viewArmed() && selected(footer.send, footer.y), 'Cancel did not restore editor');
  await noSubmission();

  // Compare the same central preview region to exclude static toolbar pixels.
  await writeOnPage();
  await review();
  await until(() => dark(1040, 800, 355, 440, blank) > 60, 'New writing missing from preview');
  save('review-marked');
  await send('look', 2, 0, true);
  save('review-sent');
  await typedTurn('ok', 2); // One-shot; no image

  await openType();
  await type('see');
  await review();
  await gesture({ op: 'pinch', cx: 385, cy: 1170, r0: 245, r1: 65 }, 850);
  await until(() => mode() === 'type' && viewArmed() && selected(footer.send, footer.y), 'Stale preview was not dismissed');
  await noSubmission();
  save('review-stale');
  await review(); // Retained draft, but a fresh capture is required
  const fresh = await send('see', 2, 0, true);
  assert(fresh.viewport.width > zoomed.viewport.width * 1.1, 'Stale viewport sent');
}

async function writeOnPage() {
  await draw([[265, 1080], [423, 820], [580, 1080]], [245, 795, 360, 310]);
  save('07-written');
}

// In portrait the 2:1 sheet turns sideways. This vertical pen stroke should
// return as a horizontal line below the two original inline marks.
const expandedStroke = [325, 320, 35, 1020];
async function checkFullInk() {
  const compact = Buffer.from(dev.fb);
  await tap(1105, 1540); // Expand
  await until(() => !mode() && selected(1350, 1945), 'Expected the full ink sheet');
  await noSubmission();
  await draw([[342, 340], [342, 820], [342, 1320]], expandedStroke);
  save('03-expanded-ink');
  await tap(1350, 1945); // Done, not Send
  const extra = [858, 1948, 425, 28];
  await until(() => mode() === 'ink' && selected(footer.send, footer.y) && dark(...extra, compact) > 100,
    'Expanded stroke did not return to the inline draft');
  await noSubmission();
  await tap(1321, 1540); // Undo only the expanded stroke
  await until(() => mode() === 'ink' && dark(...extra, compact) < 40, 'Expanded stroke did not undo');
  await noSubmission();
}

// A drag can move the page of replies perfectly, then snap back on release.
// Use the pinned rmemu finger protocol so we can sample *before* the lift.
async function checkReadScroll(dock, whileAway) {
  const bottom = dock === 'Bottom';
  // At full resolution 1110px can align three repeated demo answers almost
  // exactly. Aim between repeats instead; keep both text and thumb gates.
  const [x, y, distance, ms] = bottom ? [680, 1730, 230, 600] : [1050, 680, scale === 1 ? 925 : 1110, 850];
  const [sx, top, end] = bottom ? [1590, 1602, 2049] : [1575, 294, 2020];
  const body = bottom ? [110, 1650, 1390, 390] : [800, 510, 740, 1420];
  const prefix = bottom ? '12-bottom' : '13-side';
  function thumb(held = false) {
    assert.equal(bottom ? bottomMode() : mode(), 'read', `Lost ${dock} Read`);
    let first = end, last = top, rows = 0;
    for (let j = top; j < end; j++) {
      if (dark(sx, j, 12, 1) < 2) continue;
      first = Math.min(first, j);
      last = j;
      rows++;
    }
    // During contact the old trailing edge can still be on screen. Only
    // accept a single, fully repainted thumb for all settled comparisons.
    assert(rows >= 40 && (held || (rows < (end - top) * 0.8 && last - first + 1 <= rows + 3)),
      `Missing or partially repainted ${dock} scrollbar`);
    return { first, last, rows };
  }
  const latest = thumb();
  assert(end - latest.last <= 8 && dark(...body) > 1000, `Expected ${dock} at the latest reply`);
  const before = Buffer.from(dev.fb);
  function earlier(phase) {
    const held = phase === 'held';
    const now = thumb(held);
    // Require both newly drawn and erased text. A blank or a second copy
    // of the old frame must not look like a successful scroll.
    const text = Math.min(dark(...body, before), dark(...body, dev.fb, before));
    const displacement = latest.first - now.first;
    console.log(`${dock} ${phase}: thumb moved ${displacement}px, ${text} contrasting text pixels`);
    // Healthy movement on the 1620 grid was over 40px Bottom / 500px Side.
    assert((held || Math.abs(now.rows - latest.rows) <= 10) && displacement >= (bottom ? 12 : 80)
      && text > 750 * scale * scale, `${dock} Read did not stay on older replies (${phase})`);
  }
  save(`${prefix}-latest`);
  const steps = Math.ceil(distance / 7);
  dev.send(record('T', 16, x, y));
  try {
    for (let i = 1; i <= steps; i++) {
      await delay(Math.round(ms / steps));
      dev.send(record('T', 16, x, y + Math.round(distance * i / steps)));
    }
    await delay(400);
    earlier('held');
    save(`${prefix}-held`);
  } finally {
    dev.send(record('T', 0, x, y + distance));
  }
  await dev.waitIdle(450, 8000, 1300);
  await delay(1650);
  earlier('settled');
  save(bottom ? '12-bottom-earlier' : '13-long-read');
  if (whileAway) {
    await whileAway();
    earlier('after keyboard');
  }
  const [y0, y1] = bottom ? [2010, 1684] : [1810, 600];
  await gesture({ op: 'swipe', x0: x, x1: x, y0, y1, ms: 310 }, 1300);
  await delay(1650);
  const back = thumb();
  assert(Math.abs(back.first - latest.first) <= 5 && end - back.last <= 8 &&
    dark(...body, before) < 150 && dark(...body, dev.fb, before) < 150, `${dock} did not return to latest`);
  save(`${prefix}-returned`);
}

// Start from the single stock reply. Never populate the conversation via
// history writes: the native scroller, pen routing and keyboard must all run.
async function checkLongChat() {
  async function dock(expected) {
    await until(async () => {
      const info = await (await api('/health', {'X-InkBot-Layout': '1'})).json();
      assert(info.ok && info.demo && info.provider === 'demo', 'Lost offline demo');
      return info.layout?.dock === expected && info.layout.side === 0 && info.layout.bottom === 0;
    }, `Expected the default ${expected} dock`);
  }
  const keyGrid = [751, 1674, 831, 346]; // keys and gaps, not the blinking editor
  const actions = [751, 2021, 831, 106]; // footer below the keyboard
  const fieldGap = [751, 1532, 831, 12]; // between the transcript and the draft
  async function showKeyboard() {
    await tap(footer.type, footer.y);
    await until(() => mode() === 'type' && !selected(footer.send, footer.y), 'Expected an empty Side draft');
    await delay(650); // a partial repaint can still show the old Read surface
    assert(dark(...keyGrid) > 3000, 'Missing keyboard');
  }
  await dock('side');
  await until(() => mode() === 'read', 'Reopen immediately after stock smoke');
  const thumb = [1575, 294, 12, 1726];
  assert(dark(...thumb) < 40, 'Expected a short stock conversation, not an existing long chat');
  await showKeyboard();
  const blank = Buffer.from(dev.fb);
  save('11-short-keyboard');
  await openMenu();
  await tap(1167, 340); // Bottom
  await dock('bottom');
  for (let i = 0; i < 8; i++) {
    if (i) await tap(bottomFooter.type, bottomFooter.y);
    await until(() => bottomMode() === 'type' && !selected(bottomFooter.send, bottomFooter.y), 'Expected an empty Bottom draft');
    await tap(868 + i * 77, 1787); // q, w, e, r, t, y, u, i
    assert(selected(bottomFooter.send, bottomFooter.y), 'Expected a typed question');
    await dock('bottom');
    await tap(bottomFooter.send, bottomFooter.y);
    await until(() => bottomMode() === 'read' && !selected(bottomFooter.send, bottomFooter.y), 'No Bottom reply');
  }
  await delay(650);
  assert(dark(1590, 1974, 12, 75) > 60, 'Missing Bottom scrollbar at latest reply');
  // On 0.11.0 these exposed areas lined up with offscreen chat bubbles.
  // Count newly dark pixels only, not ink from the original smoke test.
  for (const [x, y] of [[910, 545], [199, 1275], [620, 955], [1100, 522]]) {
    const before = Buffer.from(dev.fb);
    await gesture({ op: 'draw', points: [[x, y], [x + 32, y + 66], [x + 72, y + 12]], ms: 470 }, 720);
    await delay(375);
    assert(bottomMode() === 'read' && dark(x - 12, y - 11, 102, 105, before) > 250 * scale * scale,
      `Incomplete pen stroke above Bottom Read at ${x},${y}`);
  }
  save('12-bottom-ink');
  await checkReadScroll('Bottom');
  await tap(bottomFooter.type, bottomFooter.y);
  await until(() => bottomMode() === 'type', 'Expected Bottom Type');
  await openMenu(true);
  await tap(810, 1727); // Side
  await dock('side');
  await until(() => mode() === 'type', 'Expected Side Type');
  await tap(footer.read, footer.y);
  await until(() => mode() === 'read', 'Expected Side Read');
  await delay(650);
  assert(dark(...thumb) > 100, 'Expected a scrollable Side transcript');
  await checkReadScroll('Side', async () => {
    await showKeyboard();
    save('14-long-keyboard');
    assert(dark(...actions, blank) < 40 && dark(...fieldGap, blank) < 40 && dark(...keyGrid, blank) < 40,
      'Reply visible through Side composer');
    await type('q');
    await delay(650);
    assert(dark(...keyGrid, blank) < 40 && dark(...fieldGap, blank) < 40, 'Reply visible through Side keys after typing');
    await tap(1525, 1892); // Backspace; never send this draft
    await until(() => mode() === 'type' && !selected(footer.send, footer.y), 'Backspace did not clear test draft');
    await tap(footer.read, footer.y);
    await until(() => mode() === 'read', 'Expected Side Read after typing');
    await delay(750);
  });
  await tap(1508, 76);
  await until(launcher, 'Long chat did not close');
}

async function run() {
  await once(dev, 'rect', { signal: AbortSignal.timeout(15000) });
  assert(dev.width === 1620 && dev.height === 2160, 'Expected portrait Paper Pro');
  await dev.waitIdle(500, 8000);
  if (options.includes('--capture-only')) return save('state');
  const health = await (await api('/health')).json();
  assert(health.ok === true && health.demo === true && health.provider === 'demo',
    'An offline demo bridge is required');
  assert.equal(health.rmShot === true, views, 'Unexpected rm-shot capability');
  const observer = await api('/test/observations');
  if (stock) {
    if (!launcher()) scale = 1404 / dev.width;
    assert.equal(observer.status, 404, 'Stock run must not have an observer');
    await openPanel();
    if (longChat) return checkLongChat();
    // Changing from the observer to the release bridge invalidates the
    // previous chat, even though both were deliberately in demo mode.
    await openMenu();
    await tap(1167, 207); // New chat
    await tap(1167, 207); // Clear this stale panel
    await until(() => mode() === 'type' && toolsVisible(), 'New chat did not restore the editor');
    await dev.waitIdle(450, 8000);
    disarmed = Buffer.from(dev.fb);
    await type('ok');
    if (views) {
      await review();
      save('stock-review');
    }
    await send('ok', 2, 0, views);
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
  const pad = [900, 1672, 470, 260];
  await openPanel();
  await until(() => mode() === 'type' && toolsVisible(), 'InkBot did not open on Type');
  await dev.waitIdle(450, 8000);
  disarmed = Buffer.from(dev.fb);
  await type('hello');
  save('02-typed');
  await tap(footer.ink, footer.y);
  await until(() => mode() === 'ink', 'Ink pad did not open');
  await gesture({ op: 'tap', tool: 'pen', x: 1020, y: 1702 });
  await draw([[925, 1792], [1040, 1902], [1340, 1702]], pad);
  await checkFullInk();
  save('03-ink');
  assert(dark(1004, 1686, 32, 32) > 1, 'Pen dot not visible');
  const first = await send('hello', 1, 2);
  await until(() => dark(980, 390, 540, 230) > 60, 'Sent handwriting preview is blank');
  save('04-reply');
  const pageOne = Buffer.from(dev.fb);
  await tap(1518, 66);
  await until(launcher, 'Panel did not close');
  save('05-pad-check');
  assert(dark(...pad, notebook) < 50 && dark(...expandedStroke, notebook) < 50, 'Possible ink bleed behind the handwriting pad');
  // The first swipe past the end can display a prompt instead of adding a page.
  for (let i = 0; i < 2; i++) {
    if (i) await tap(1518, 66);
    await gesture({ op: 'swipe', x0: 1350, x1: 320, y0: 1050, y1: 1050, ms: 300 }, 1200);
    await openPanel();
    await until(() => mode() === 'read', 'Panel did not reopen');
    if (dark(1260, 134, 135, 55, pageOne) > 20) break;
  }
  await gesture({ op: 'pinch', cx: 385, cy: 1170, r0: 110, r1: 245 }, 850);
  // Without the optional plugins a tap must leave page capture disabled.
  if (!views) {
    await openTools();
    await tap(1167, 340); // View unavailable must leave Tools open.
    assert(!mode(), 'Unavailable view action dismissed Tools');
    await tap(1504, 78); // Back
  }
  await until(() => mode() === 'read' && toolsVisible(), 'Panel did not return to Read');
  assert(!viewArmed(), 'Unexpectedly armed page capture');
  save('06-page');
  const zoomed = await typedTurn('page', 2);
  assert(zoomed.viewport.width < first.viewport.width * 0.9, 'Pinch did not narrow the viewport');
  if (views) await checkViews(zoomed);
  else await writeOnPage();
  await tap(1518, 66);
  await until(launcher, 'Closing the panel did not restore the launcher');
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
