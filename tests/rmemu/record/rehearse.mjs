// Offline stand-in for the *model*, not the app. Exercise InkBot's ordinary
// tool calls, PDFium extraction, source labels and streamed reply rendering.
import { once } from 'node:events';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';

export async function rehearsal() {
  const server = createServer(async (req, res) => {
    try {
      if (req.method !== 'POST' || req.url !== '/v1/chat/completions' || +req.headers['content-length'] > 1 << 20)
        throw Error();
      let raw = '';
      req.setEncoding('utf8');
      for await (const part of req) {
        if (raw.length + part.length > 1 << 20) throw Error();
        raw += part;
      }
      const { messages, tools, stream, model } = JSON.parse(raw);
      if (!stream || model !== 'offline-rehearsal' || !tools?.some(t => t.function.name === 'read_document') ||
          !messages[1]?.content?.some(p => p.type === 'image_url')) throw Error();
      const results = messages.filter(m => m.role === 'tool');
      if (!results.length) {
        const calls = [1, 2].map(page => ({ id: `page_${page}`, type: 'function',
          function: {name: 'read_document', arguments: JSON.stringify({ref: 'current', page})} }));
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({choices: [{finish_reason: 'tool_calls', message: {role: 'assistant', tool_calls: calls}}]}));
        return;
      }
      if (results.length !== 2 || !results[0].content.includes('2.4 miles') || !results[1].content.includes('Leashed dogs allowed')) {
        console.error('Expected readable Fox Hollow pages 1 and 2. Check the PDF, page IDs and native inkbot-pdf helper.');
        throw Error();
      }
      res.setHeader('Content-Type', 'text/event-stream');
      const chunk = (delta, finish_reason) => res.write(`data: ${JSON.stringify({choices:[{delta, finish_reason}]})}\n\n`);
      for (const content of ['Sample answer: ', 'Pine Loop ', 'is the shortest ', 'dog-friendly trail ', 'at 2.4 miles. ',
        'Heron Loop is shorter ', 'but prohibits dogs. ', 'Use a leash ', 'no longer than 6 feet.']) {
        await delay(250);
        chunk({content});
      }
      chunk({}, 'stop');
      res.end('data: [DONE]\n\n');
    } catch { res.writeHead(400).end(); }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return server;
}
