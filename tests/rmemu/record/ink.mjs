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

export function* question() {
  for (const [row, line] of ['Shortest trail', 'for my dog?', 'Use both pages.'].entries()) {
    let x = 794;
    const unit = [6.8,7.1,6.0][row];
    for (const ch of line) {
      if (ch === ' ') { x += unit*4; continue; }
      const y = 1740 + row*136 + 2.7*Math.sin(x/76);
      const strokes = paths[ch];
      for (const stroke of strokes) {
        const points = smooth(stroke).map(([a,b]) => [Math.round(x+(a+1.1-.11*b)*unit),Math.round(y+b*unit)]);
        yield {op:'draw', points, ms: Math.round(40 + 14*points.length)};
      }
      x += unit*(2.6+Math.max(...strokes.flat().map(([a]) => a)));
    }
  }
}

export function circle() {
  const points = Array.from({length:85}, (_,i) => {
    const t = -1.17 - i*0.078;
    return [Math.round(311+244*Math.cos(t)+2*Math.sin(5*t)), Math.round(1136+114*Math.sin(t)-11*Math.cos(t))];
  });
  return {op:'draw',points,ms:930,pressure:0.86};
}
