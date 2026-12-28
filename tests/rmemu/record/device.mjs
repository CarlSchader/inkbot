// This file runs only in the isolated Node client in run.sh. Nothing but the
// scoped InkBot conversation and compressed display updates goes over stdio.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { Device } from '/rmemu/host/device.mjs';
import { play } from '/rmemu/host/gestures.mjs';
import { channel } from './channel.mjs';
import { question, circle, findLauncher, footer, activeMode } from './ink.mjs';

const dev = new Device();
let width = 1620;
function dark(x,y,w,h) {
  const s = width / 1620;
  let n = 0;
  for (let j = Math.round(y*s); j < (y+h)*s; j++) {
    for (let i = Math.round(x*s); i < (x+w)*s; i++) {
      if (dev.fb[4*(j*dev.width+i)] < 115) n++;
    }
  }
  return n;
}
async function tap(x,y,ms=550) {
  assert(dev.connected, 'Disconnected');
  await play(dev,{op:'tap',x,y});
  await dev.waitIdle(350,8000,ms);
}
async function openGuide() {
  if (!dev.frames) await once(dev, 'rect', {signal:AbortSignal.timeout(15000)});
  await dev.waitIdle(500,8000);
  assert(dev.width === 1620 && dev.height === 2160, 'Not a portrait Paper Pro');
  if (dark(680,1694,44,44) > 120) width = 1404;
  assert(dark(784, width === 1404 ? 1954 : 1978,52,52) > 120, 'Expected My files');
  await tap(210,480,1400);
  if (dark(700,1620,210,42) > 4600) {
    await tap(810,1647); // First PDF: Better reading
    await tap(1400,645); // Writing tools tip
    await tap(810,1430); // Collapse initial palette
  }
  assert(findLauncher(dark, width) && dark(136,1030,395,225) > 1500, 'Guide is not open');
  await tap(64,190);   // Select thick red ballpoint for the final annotation
  await tap(230,285);
  await tap(490,795);
  await tap(354,1114);
  await tap(810,1430);
  await tap(64,64);    // Hide toolbar
}

async function ask() {
  await delay(3600);
  // The toolbar was hidden after openGuide's initial screen check.
  const target = findLauncher(dark, width);
  assert(target, 'Expected one Ink Chat launcher');
  await tap(...target, 2000);
  if (activeMode(dark) === 'type') await tap(footer.ink,footer.y,1050);
  assert.equal(activeMode(dark), 'ink', 'Expected Ink mode');
  for (const stroke of question()) {
    await play(dev,stroke);
    await delay(50);
  }
  await delay(1700);
  assert(dark(790,1622,735,385) > 1800, 'No visible handwritten prompt');
  assert(dark(footer.send-30,footer.y-20,60,40) > 1200, 'Send not enabled');
  await tap(footer.send,footer.y);
}

async function record() {
  await openGuide();
  const {reply} = await channel(process.argv[2]);
  const tape = [[0, dev.fullFrame()]];
  let bytes = 0;
  const start = performance.now();
  const clock = () => Math.round(performance.now() - start);
  const update = buf => {
    bytes += buf.length;
    if (bytes > 192*1024*1024) throw Error('Recording too large');
    tape.push([clock(),buf]);
  };
  dev.on('rect',update);
  // Observe Stop or a dropped consumer even during the submission gesture.
  const [event] = await Promise.race([
    Promise.all([reply, ask()]),
    delay(135000).then(() => { throw Error('No reply'); })
  ]);
  await delay(4750);
  assert.equal(activeMode(dark), 'read', 'Expected Read mode');
  if (/pine loop/i.test(event.reply) && event.sources?.length === 2) {
    await play(dev,circle());
  }
  await delay(5000);
  dev.off('rect',update);
  assert(dev.connected && bytes > 0, 'Incomplete capture');
  tape.push([clock(),null]);
  process.stdout.write(`${width}\n`);
  for (const [ms,buf] of tape) {
    if (!process.stdout.write(JSON.stringify([ms,buf?.toString('base64')])+'\n')) await once(process.stdout,'drain');
  }
  await new Promise(resolve => process.stdout.write('',resolve));
}

try {
  await record();
  process.exit(0);
} catch (e) {
  console.error(e.message);
  process.exit(1);
}
