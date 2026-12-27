// Serve the workstation InkBot's own health and streaming chat protocol in
// the isolated device namespace. Only fixed control markers travel upstream
// after the one question. Never forward a device-selected URL or headers.
import { once } from 'node:events';
import { createServer } from 'node:http';
import { createInterface } from 'node:readline';

async function readBody(req, limit) {
  let text = '';
  req.setEncoding('utf8');
  for await (const chunk of req) {
    if (text.length + chunk.length > limit) throw Error('Invalid request size');
    text += chunk;
  }
  return JSON.parse(text);
}

export async function channel(sha, input = process.stdin, output = process.stdout, port = 47831) {
  const reader = createInterface({input, crlfDelay: Infinity});
  const lines = reader[Symbol.asyncIterator]();
  output.write(sha + '\n');
  const health = JSON.parse((await lines.next()).value);
  const answer = Promise.withResolvers();
  let consumer, finished = false;

  function cancel(error) {
    if (finished) return;
    finished = true;
    reader.close();
    consumer?.destroy();
    output.write('cancel\n', () => answer.reject(error));
  }

  const server = createServer(async (req, res) => {
    if (req.headers.host !== `127.0.0.1:${server.address().port}` || req.headers.origin !== undefined ||
        req.headers['sec-fetch-site'] !== undefined) return res.writeHead(403).end();
    if (req.method === 'GET' && req.url === '/health') {
      const info = {...health};
      if (req.headers['x-inkbot-cancel'] !== '1') delete info.requestId;
      res.writeHead(200, {'Content-Type': 'application/json', 'Cache-Control': 'no-store'}).end(JSON.stringify(info));
      return;
    }
    if (req.method !== 'POST' || req.headers['content-type']?.split(';')[0] !== 'application/json')
      return res.writeHead(403).end();
    // Qt can drain an aborted XHR. Its separate Stop can even beat the POST.
    if (req.url === '/v1/chat/cancel') {
      const stop = await readBody(req, 512).catch(() => null);
      if (!health.session || !health.requestId || stop?.session !== health.session ||
          stop.requestId !== health.requestId || Object.keys(stop).length !== 2)
        return res.writeHead(403).end();
      res.writeHead(200, {'Content-Type': 'application/json'}).end('{"ok":true}');
      cancel(Error('Recording stopped by the panel'));
      return;
    }
    if (req.url !== '/v1/chat' || consumer || finished) return res.writeHead(403).end();
    consumer = res;
    res.once('close', () => {
      if (!res.writableFinished) cancel(Error('Panel disconnected before the reply'));
    });
    try {
      const q = await readBody(req, 512 * 1024);
      if (finished) return;
      output.write(JSON.stringify(q) + '\n');
      res.writeHead(200, {'Content-Type': 'application/x-ndjson; charset=utf-8', 'Cache-Control': 'no-store'});
      res.flushHeaders();
      for await (const line of lines) {
        if (finished) return;
        const event = JSON.parse(line);
        if (event.reply) {
          res.end(line + '\n', () => {
            if (finished || !res.writableFinished) return;
            finished = true;
            output.write('answered\n');
            answer.resolve(event);
          });
          return;
        }
        res.write(line + '\n');
      }
      cancel(Error('Host disconnected before the reply'));
    } catch (error) {
      cancel(error);
    }
  });
  server.listen(port, '127.0.0.1');
  await once(server, 'listening');
  return {server, reply: answer.promise};
}
