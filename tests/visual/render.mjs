// Launched by run.sh in a new network namespace, never against a real bridge.
import assert from 'node:assert/strict';
import { execFile, execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { networkInterfaces } from 'node:os';
import { promisify } from 'node:util';

assert.deepEqual(Object.keys(networkInterfaces()), ['lo'], 'Run only through tests/visual/run.sh');
const nonce = `visual-${randomBytes(16).toString('hex')}`;
const session = 'a'.repeat(32), thread = 'b'.repeat(32), revision = '1'.repeat(32);
const health = {
    ok: true, session, provider: 'openrouter', openRouterModel: 'lab/atlas', demo: false,
    version: '0.12.0', updates: true, layout: { dock: 'side', side: 0, bottom: 0 },
    history: true, historyThreads: true, documents: true, documentActions: true,
    webEngine: 'exa', webSearch: true, webPending: false, // fixture already chose Exa
    documentAccess: { text: true, library: true, images: true },
};
const pairs = [
    ['Which lines indicate a ridge?', 'On either side of a ridge the ground falls away. Look for contours that point downhill.'],
    ['Where does rainwater collect?', 'Water collects in the **valley**. Follow the narrow bends where two slopes meet.'],
    ['How do contour lines work?', 'Each contour connects points of equal elevation. Close spacing often marks a steep slope.'],
    ['Explain the shaded slopes.', 'The diagonal shading indicates relief. It does not measure height directly.'],
];
const messages = Array.from({ length: 19 }, (_, i) => {
    const [question, reply] = pairs[i % pairs.length];
    return [{ role: 'user', text: question }, { role: 'assistant', text: reply }];
}).flat();
const answer = {
    reply: [
        '## Reading the pass',
        'The low point between the two peaks is a **saddle**. Notice how the route rises to it from the valley before dropping down the other side.',
        '### Compare the slopes',
        '- West: wide contour spacing means the elevation changes gradually.',
        '- East: tighter contours mark a shorter, steeper climb.',
        '### Check the sketch',
        'Trace one contour at a time. At the saddle the slope changes direction along the ridge, while the terrain falls away on both sides.',
        'The dashed trail in the field atlas follows the gentler western slope.',
    ].join('\n'),
    sources: ['Field atlas · p. 12', 'Web · Terrain glossary'], sourcePages: [12, 0],
};

const counts = { answered: 0, appended: 0, failed: 0, unexpected: 0 };
const server = createServer(async (req, res) => {
    const send = (body, status = 200) => {
        res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        res.end(JSON.stringify(body));
    };
    if (req.method === 'GET' && req.url === `/${nonce}`) return send({ nonce });
    if (req.method === 'GET' && req.url === '/health' && req.headers['x-inkbot-web'] === '2') return send(health);
    let raw = '';
    for await (const chunk of req) raw += chunk;
    const data = JSON.parse(raw || '{}');
    if (req.method === 'POST' && data.session === session) {
        if (req.url === '/v1/update' && ['open', 'status'].includes(data.action)) {
            return send({ state: 'idle', current: health.version, automatic: false, notify: false });
        }
        if (req.url === '/v1/history' && data.threads === true) {
            if (data.action === 'load') return send({ remember: true, thread, revision, messages });
            if (data.action === 'append' && data.thread === thread && data.revision === revision && data.page === 12) {
                ++counts.appended;
                return send({ remember: true, thread, revision: '2'.repeat(32) });
            }
        }
        if (req.url === '/v1/chat' && data.messages?.length === 11 && data.webSearch === true && data.webEngine === 'exa'
                && req.headers['x-inkbot-web-status'] === '1' && data.documents?.sourcePages
                && data.documents.library && data.documents.images) {
            const prompt = data.messages.at(-1).text;
            if (prompt === 'Show an unavailable reply') {
                ++counts.failed;
                return send({ error: 'Temporarily unavailable. Check the connection.' }, 502);
            }
            if (prompt === 'How do I recognize the saddle and compare the slopes?') {
                ++counts.answered;
                return send(answer);
            }
        }
    }
    ++counts.unexpected;
    send({ error: 'Unexpected visual fixture request' }, 400);
});

server.listen(47831, '127.0.0.1');
await once(server, 'listening');
let log;
try {
    const { stdout } = await promisify(execFile)(process.env.QMLTESTRUNNER,
        ['-input', 'source/tests/tst_Visual.qml', '-file-selector', nonce], { timeout: 120_000 });
    log = stdout;
} catch (error) {
    console.error(error.stdout, error.stderr);
    throw error;
} finally {
    server.close();
}
assert.deepEqual(counts, { answered: 12, appended: 12, failed: 12, unexpected: 0 });
const rows = log.split('\n').filter(line => line.includes('PROFILE {')).map(line => JSON.parse(line.split('PROFILE ')[1]));
assert.equal(rows.length, 36);
writeFileSync('review/measurements.json', JSON.stringify(rows, null, 2) + '\n', { flag: 'wx' });

// Keep the full native-sized frames as evidence. These labeled crops add
// a strip of exposed page, and the overviews show the entire document.
const font = execFileSync('fc-match', ['-f', '%{file}', 'DejaVu Sans:style=Bold'], { encoding: 'utf8' });
assert.match(font, /^\//);
const models = { shared: 'RM1 / RM2 / Pure', pro: 'Paper Pro', move: 'Paper Pro Move' };
function tile(tag, mode, overview) {
    const row = rows.find(r => r.tag === tag && r.mode === mode);
    assert(row, `Missing ${tag}/${mode}`);
    const [model, , dock] = tag.split('-');
    const title = `${models[model]}  •  ${row.w}×${row.h}  •  ${dock} / ${mode}`;
    const x = Math.max(0, row.x - 40), y = Math.max(0, row.y - 40);
    const width = row.w - x, height = row.h - y;
    const shape = overview ? ['-resize', '560x680', '-background', 'white', '-gravity', 'Center', '-extent', '570x690'] :
        ['-gravity', 'NorthWest', '-crop', `${width}x${height}+${x}+${y}`];
    return ['(', '(', '-size', overview ? '570x38' : `${width}x54`, 'xc:#303030', '-fill', 'white', '-font', font,
        '-pointsize', overview ? '17' : '23', '-gravity', 'Center', '-annotate', '+0+0', title, ')',
        '(', '+size', `frames/${tag}-${mode}.png`, ...shape, '+repage', ')', '-append', '-bordercolor', '#bdbdbd', '-border', '3', ')'];
}
for (const model of Object.keys(models)) {
    for (const orientation of ['portrait', 'landscape']) {
        const name = `${model}-${orientation}`;
        const overview = [];
        for (const dock of ['side', 'bottom']) {
            const tag = `${name}-${dock}`;
            const tiles = full => ['read', 'type', 'ink'].flatMap(mode => tile(tag, mode, full));
            execFileSync('magick', [...tiles(false), dock === 'side' ? '+append' : '-append', `review/${tag}.png`]);
            overview.push('(', ...tiles(true), '+append', ')');
        }
        execFileSync('magick', [...overview, '-append', `review/${name}-overview.png`]);
    }
}
