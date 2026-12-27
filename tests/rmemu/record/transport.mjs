// The recorder is a client of one local InkBot instance, never an HTTP
// proxy. Do not use fetch/globalAgent: Node can proxy even numeric loopback
// when NODE_USE_ENV_PROXY is set. No redirects or device-supplied headers.
import { Agent, request } from 'node:http';
import { createInterface } from 'node:readline';
import { json } from 'node:stream/consumers';

const direct = new Agent({proxyEnv: {}});

function local(port, path, {signal, headers, body}) {
  return new Promise((resolve, reject) => {
    const req = request({hostname: '127.0.0.1', port, path, agent: direct,
      method: body === undefined ? 'GET' : 'POST', signal, headers}, resolve);
    req.on('error', reject);
    req.end(body);
  });
}

// A plain probe detects *any* listener. Only ask the newly started bridge
// for a single-use request handle, never a pre-existing service.
export async function probe({prepare = false, port = 47831} = {}) {
  let response;
  try {
    response = await local(port, '/health', {signal: AbortSignal.timeout(1500),
      headers: prepare ? {'X-InkBot-Cancel': '1'} : {}});
  } catch (error) {
    if (error.code === 'ECONNREFUSED') return null;
    throw error;
  }
  if (!prepare || response.statusCode !== 200) {
    response.destroy();
    if (prepare) throw Error('Unexpected response from InkBot');
    return true;
  }
  return json(response);
}

// Read the device's single completion/cancellation marker concurrently with
// the response, including while waiting for the first provider byte. Closing
// the local HTTP request cancels the bridge's Go request context upstream.
export async function relayAnswer(q, input, lines, signal, port = 47831) {
  const pending = new AbortController();
  let sent = false;
  async function stream() {
    const response = await local(port, '/v1/chat', {
      signal: AbortSignal.any([signal, pending.signal]),
      headers: {'Content-Type': 'application/json'}, body: JSON.stringify(q)
    });
    if (response.statusCode !== 200) {
      response.destroy();
      throw Error(`InkBot rejected the question (${response.statusCode})`);
    }
    for await (const line of createInterface({input: response, crlfDelay: Infinity})) {
      const event = JSON.parse(line);
      if (event.error) throw Error(`InkBot: ${event.error}`);
      input.write(line + '\n');
      if (event.reply) {
        sent = true;
        if (![1, 2].every(n => event.sources?.includes(`Fox Hollow · page ${n}`)))
          console.error('Check this take: the reply did not cite both pages.');
      }
    }
    if (!sent) throw Error('No complete answer from InkBot');
  }
  async function confirmation() {
    const {value} = await lines.next();
    if (value !== 'answered' || !sent) throw Error('Recording stopped or device disconnected');
  }
  try {
    await Promise.all([stream(), confirmation()]);
  } finally {
    pending.abort();
  }
}
