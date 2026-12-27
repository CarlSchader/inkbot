// Inside the device network namespace, impersonate no provider: serve the
// workstation InkBot's own health and streaming chat protocol on loopback.
// No port publishing, credentials, proxy URLs, SSH daemon or Internet access.
import { once } from 'node:events';
import { createServer } from 'node:http';
import { createInterface } from 'node:readline';

export async function channel(sha, input = process.stdin, output = process.stdout, port = 47831) {
  const lines = createInterface({input, crlfDelay: Infinity})[Symbol.asyncIterator]();
  output.write(sha + '\n');
  const health = JSON.parse((await lines.next()).value);
  let submitted = false;
  const answer = Promise.withResolvers();
  const server = createServer(async (req, res) => {
    if (req.headers.host !== `127.0.0.1:${server.address().port}` || req.headers.origin !== undefined ||
        req.headers['sec-fetch-site'] !== undefined) return res.writeHead(403).end();
    if (req.method === 'GET' && req.url === '/health') {
      const info = {...health};
      if (req.headers['x-inkbot-cancel'] !== '1') delete info.requestId;
      res.writeHead(200, {'Content-Type':'application/json', 'Cache-Control':'no-store'}).end(JSON.stringify(info));
      return;
    }
    if (req.method !== 'POST' || req.url !== '/v1/chat' || submitted ||
        req.headers['content-type']?.split(';')[0] !== 'application/json') return res.writeHead(403).end();
    submitted = true;
    try {
      let text = '';
      req.setEncoding('utf8');
      for await (const chunk of req) {
        if (text.length + chunk.length > 512 * 1024) throw Error('Invalid request size');
        text += chunk;
      }
      const q = JSON.parse(text);
      output.write(JSON.stringify(q) + '\n');
      res.writeHead(200, {'Content-Type':'application/x-ndjson; charset=utf-8', 'Cache-Control':'no-store'});
      res.flushHeaders();
      for await (const line of lines) {
        const event = JSON.parse(line);
        res.write(line + '\n');
        if (event.reply) {
          res.end();
          answer.resolve(event);
          return;
        }
      }
      throw Error('Host disconnected before the reply');
    } catch (err) {
      res.destroy();
      answer.reject(err);
    }
  });
  server.listen(port, '127.0.0.1');
  await once(server, 'listening');
  return {server, reply:answer.promise};
}
