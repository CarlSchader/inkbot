// Original single-line pen paths for this shot. Keep them as gestures, not
// a text overlay: InkBot and the selected model see only the actual pen input.
const paths = {
  S: [[[8,1],[6,0],[2,0],[0,2],[1,4],[7,6],[8,8],[6,10],[2,10],[0,9]]],
  U: [[[0,0],[0,8],[1,10],[4,10],[7,8],[7,0]]],
  a: [[[6,5],[4,3],[1,4],[0,7],[0,10],[3,10],[6,6],[6,3],[6,9],[7,10]]],
  b: [[[0,0],[0,10],[0,6],[3,3],[6,4],[6,7],[4,10],[0,10]]],
  d: [[[6,5],[4,3],[1,4],[0,7],[1,10],[3,10],[6,7],[6,0],[6,10]]],
  e: [[[0,7],[6,6],[5,3],[2,3],[0,5],[0,9],[3,10],[6,9]]],
  f: [[[6,1],[4,0],[2,2],[2,11]],[[0,5],[5,5]]],
  g: [[[6,5],[4,3],[1,4],[0,7],[1,10],[3,10],[6,6],[6,3],[6,11],[5,14],[2,15],[0,14]]],
  h: [[[0,0],[0,10],[0,6],[3,3],[5,3],[6,6],[6,10]]],
  i: [[[0,4],[0,10]],[[0,1],[0.3,1.3]]],
  l: [[[0,0],[0,9],[1,10]]],
  m: [[[0,3],[0,10],[0,5],[3,3],[5,5],[5,10],[5,5],[8,3],[10,5],[10,10]]],
  o: [[[4,3],[1,3],[0,6],[0,9],[3,10],[6,9],[6,5],[4,3],[3,3]]],
  p: [[[0,3],[0,14],[0,5],[4,3],[6,4],[6,7],[4,9],[0,9]]],
  r: [[[0,3],[0,10],[0,6],[2,3],[5,3]]],
  s: [[[5,4],[3,3],[0,4],[0,5],[5,7],[5,9],[2,10],[0,9]]],
  t: [[[2,0],[2,9],[3,10],[5,9]],[[0,4],[5,4]]],
  y: [[[0,3],[3,10]],[[6,3],[1,15]]],
  '?': [[[0,2],[2,0],[5,0],[7,2],[6,4],[3,5],[3,7]],[[3,10],[3.3,10.5]]],
  '.': [[[0,10],[0.4,10.4]]],
};

// Corner cutting rounds the turns without lifting the pen.
function smooth(p) {
  return [p[0], ...p.slice(1,-1).flatMap(([x,y],i) => [p[i],p[i+2]].map(([a,b]) =>
    [0.76*x+0.24*a, 0.76*y+0.24*b])), p.at(-1)];
}

// Portrait Side and Bottom controls in the emulator's 1620×2160 input grid.
export const footer = {tools:828, type:998, ink:1167, read:1336, send:1505, y:2082, edge:2124};
export const bottomFooter = {tools:905, type:1060, ink:1215, read:1370, send:1525, y:2101, edge:2138};

// Require a unique underline. A solid fill (e.g. Send once) is not a mode.
export function activeMode(dark, bar = footer) {
  const marked = ['type','ink','read'].filter(name => dark(bar[name]-46,bar.edge-13,92,15) > 200 &&
    dark(bar[name]-46,bar.edge-18,92,5) < 50);
  return marked.length === 1 ? marked[0] : null;
}

export function* question() {
  for (const [row, line] of ['Shortest trail', 'for my dog?', 'Use both pages.'].entries()) {
    let x = 794;
    const unit = [6.8,7.1,6.0][row];
    for (const ch of line) {
      if (ch === ' ') { x += unit*4; continue; }
      const y = 1632 + row*136 + 2.7*Math.sin(x/76);
      const strokes = paths[ch];
      for (const stroke of strokes) {
        const points = smooth(stroke).map(([a,b]) => [Math.round(x+(a+1.1-.11*b)*unit),Math.round(y+b*unit)]);
        yield {op:'draw', points, ms: Math.round(40 + 14*points.length)};
      }
      x += unit*(2.6+Math.max(...strokes.flat().map(([a]) => a)));
    }
  }
}

// Check the actual pad snapshot before sending it, not just the gestures we
// attempted. The tablet can coalesce input samples and miss a dot. The three
// lines of question() occupy separate thirds of the 1440 x 720 pad.
export function coversQuestion(ink) {
  if (ink?.width !== 1440 || ink.height !== 720 || !Array.isArray(ink.strokes)) return false;
  const rows = [17, 12, 14].map(expected => ({expected, count: 0, left: ink.width, right: 0, top: ink.height, bottom: 0}));
  let points = 0;
  for (const stroke of ink.strokes) {
    if (!Array.isArray(stroke) || !stroke.length || (points += stroke.length) > 16384) return false;
    let row;
    for (const p of stroke) {
      if (!Array.isArray(p) || p.length !== 2 || !p.every(Number.isInteger)) return false;
      const [x, y] = p;
      if (x < 0 || x > ink.width || y < 0 || y > ink.height) return false;
      row ??= rows[Math.min(2, Math.floor(3 * y / ink.height))];
      row.left = Math.min(x, row.left);
      row.right = Math.max(x, row.right);
      row.top = Math.min(y, row.top);
      row.bottom = Math.max(y, row.bottom);
    }
    row.count++;
  }
  return rows.every(r => Math.abs(r.count - r.expected) <= 2 &&
    r.left < ink.width * .2 && r.right > ink.width * .7 && r.bottom - r.top > ink.height * .08);
}

// The 96px Ink Chat mark sits below the 112px status strip. A right-side
// toolbar (or unknown placement) shifts it one slot left. Both drivers count
// pixels in 1620-grid coordinates, even on the 1404-wide logical display.
export function findLauncher(dark, width) {
  if (width !== 1404 && width !== 1620) return null;
  const scale = 1620 / width;
  const slot = 112, y = slot + 7 + 48;
  let target = null;
  for (const x of [width - slot / 2, width - 1.5 * slot]) {
    const ink = (dx, dy, w, h) => dark((x + dx) * scale, (y + dy) * scale, w * scale, h * scale);
    // Dark body and lower-left tail, with a contrasting stroke or dots.
    if (ink(-36, -26, 72, 48) < 2200 || ink(-28, 30, 6, 5) < 18) continue;
    const center = ink(-25, -18, 50, 29);
    if (center < 400 || center > 1300) continue;
    if (target) return null; // Ambiguous: never guess which target to tap.
    target = [Math.round(x * scale), Math.round(y * scale)];
  }
  return target;
}

export function circle() {
  const points = Array.from({length:85}, (_,i) => {
    const t = -1.17 - i*0.078;
    return [Math.round(311+244*Math.cos(t)+2*Math.sin(5*t)), Math.round(1136+114*Math.sin(t)-11*Math.cos(t))];
  });
  return {op:'draw',points,ms:930,pressure:0.86};
}
