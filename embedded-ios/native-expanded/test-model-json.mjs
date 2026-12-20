// Deterministic synthetic response for real TLS/Keychain/provider UX tests.
// Never enters the app build or Linux guest. Not a model-quality benchmark.
import {createServer} from 'node:https';
import {appendFile, readFile} from 'node:fs/promises';

const [directory] = process.argv.slice(2);
const credentials = 'Bearer embedded-provider-fixture-key';
let pending, completed = false, stopped = false;
const accepted = new Set();
const server = createServer({
  key: await readFile(directory + '/server.key'), cert: await readFile(directory + '/server.crt')
}, async (req, res) => {
  try {
    if (req.method !== 'POST') { res.writeHead(405).end(); return; }
    if (req.headers.authorization !== credentials) { res.writeHead(401).end(); return; }
    if (req.url === '/__embedded-test/awaiting') { res.writeHead(pending?.scenario === 'reply' ? 204 : 409).end(); return; }
    if (req.url === '/__embedded-test/awaiting-stop') { res.writeHead(pending?.scenario === 'stop' ? 204 : 409).end(); return; }
    if (req.url === '/__embedded-test/cancelled') { res.writeHead(stopped ? 204 : 409).end(); return; }
    if (req.url === '/__embedded-test/release') {
      if (pending?.scenario !== 'reply' || completed) { res.writeHead(409).end(); return; }
      const response = pending.response;
      pending = undefined; completed = true;
      response.writeHead(200, {'Content-Type':'application/json','Cache-Control':'no-store'});
      response.end(JSON.stringify({choices:[{message:{content:'Verified own HTTPS provider reply.'}}]}));
      res.writeHead(204).end(); return;
    }
    if (req.url !== '/v1/chat/completions' || pending) { res.writeHead(404).end(); return; }
    let size = 0;
    const chunks = [];
    for await (const part of req) {
      if ((size += part.length) > 4096) { res.writeHead(413).end(); return; }
      chunks.push(part);
    }
    const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    const prompt = body.messages?.[0]?.content;
    const scenario = prompt === 'Embedded provider proof' ? 'reply' : prompt === 'Embedded provider stop proof' ? 'stop' : undefined;
    if (body.model !== 'fixture/local' || body.stream !== false || body.messages?.length !== 1 ||
        !scenario || accepted.has(scenario) || (scenario === 'stop' && !completed)) {
      res.writeHead(400).end(); return;
    }
    accepted.add(scenario);
    await appendFile(directory + '/observed.jsonl', JSON.stringify({kind:'authenticated-own-provider', scenario, synthetic:true}) + '\n');
    pending = { response: res, scenario };
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; res.destroy(); }, 55_000);
    timer.unref();
    res.on('close', async () => {
      clearTimeout(timer);
      if (pending?.response === res) pending = undefined;
      if (scenario === 'stop' && !timedOut && !res.writableEnded) {
        await appendFile(directory + '/observed.jsonl',
          JSON.stringify({kind:'authenticated-own-provider-cancelled', scenario, synthetic:true}) + '\n');
        stopped = true;
      }
    });
  } catch { res.destroy(); }
});
server.listen(4445, '::1');
