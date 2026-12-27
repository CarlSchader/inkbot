// Replay rmemu's timestamped, zlib-compressed RGBA updates after the take.
// No sampling while the pen is moving, no browser chrome, no saved raw tape.
import assert from 'node:assert/strict';
import { spawn, execFileSync } from 'node:child_process';
import { inflateSync } from 'node:zlib';

const W = 1620, H = 2160, fps = 24;

export function apply(frame, buf, first) {
  assert(buf.length >= 13 && buf[0] === 70 && buf.readUInt32LE(9) === buf.length - 13, 'Invalid display update');
  const [x,y,w,h] = [1,3,5,7].map(i => buf.readUInt16LE(i));
  assert(w && h && x+w <= W && y+h <= H && (!first || (w === W && h === H)), 'Bad display bounds');
  const raw = inflateSync(buf.subarray(13), {maxOutputLength: w*h*4});
  assert(raw.length === w*h*4, 'Incomplete rectangle');
  for (let j = 0; j < h; j++) raw.copy(frame, 4*((y+j)*W+x), j*w*4, (j+1)*w*4);
}

// Discover missing x264, font or drawtext support before a live request.
export function checkEncoder() {
  execFileSync('ffmpeg', ['-nostdin', '-loglevel', 'error', '-f', 'lavfi', '-i', 'color=s=64x64',
    '-frames:v', '1', '-vf', 'drawtext=text=test', '-threads', '1', '-c:v', 'libx264', '-f', 'null', '-']);
}

export async function render(lines, output, live, signal) {
  const width = Number((await lines.next()).value);
  assert(width === 1404 || width === W, 'Missing or unknown Paper Pro layout');
  const label = live ? 'InkBot  /  Paper Pro emulator' : 'REHEARSAL  /  Simulated answer  /  Paper Pro emulator';
  const filter = `crop=${width}:${width*4/3}:0:0,pad=iw:ih+76:0:0:black,` +
    `drawtext=text='${label}':fontsize=30:fontcolor=white:x=(w-tw)/2:y=h-49`;
  const encoder = spawn('ffmpeg', ['-loglevel','error','-nostdin','-n','-filter_threads','2',
    '-f','rawvideo','-pix_fmt','rgba','-s',`${W}x${H}`,'-framerate',String(fps),'-i','pipe:0',
    '-vf',filter,'-an','-threads','4','-c:v','libx264','-pix_fmt','yuv420p','-crf','15',
    '-preset','veryfast','-movflags','+faststart',output], {stdio:['pipe','ignore','inherit']});
  const ended = new Promise(resolve => {
    encoder.on('error', () => resolve(-1));
    encoder.on('close', resolve);
  });
  encoder.stdin.on('error', () => {}); // write callback reports encoder errors
  const frame = Buffer.alloc(W*H*4);
  let previous = -1, next = 0, finished = false;
  try {
    for await (const line of lines) {
      signal?.throwIfAborted();
      const [ms, data] = JSON.parse(line);
      assert(Number.isInteger(ms) && ms >= previous && ms <= 150000 && (previous !== -1 || ms === 0), 'Bad frame time');
      while (next * 1000 < ms * fps) {
        await new Promise((ok, fail) => encoder.stdin.write(frame, e => e ? fail(e) : ok()));
        next++;
      }
      if (data === null) { finished = true; break; }
      apply(frame, Buffer.from(data,'base64'), previous === -1);
      previous = ms;
    }
    assert(finished && previous >= 0 && next > 0, 'Truncated recording');
    encoder.stdin.end();
    assert.equal(await ended, 0, 'FFmpeg failed');
    console.error(`Encoded ${next} frames at ${fps} fps`);
  } finally {
    if (!encoder.stdin.writableEnded) encoder.kill();
  }
}
