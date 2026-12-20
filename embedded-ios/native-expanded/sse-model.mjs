// Disposable loopback TLS fixture for a native application test. It is not
// installed in the product and never exposes a real provider credential.
import {createServer} from 'node:https';
import {appendFileSync, readFileSync} from 'node:fs';
import {join} from 'node:path';

const dir = process.argv[2];
if (!dir || process.argv.length !== 3) throw new Error('Usage: node sse-model.mjs <fixture certificate directory>');
const port = 4446;
const proof = 'fixture/sse-own';
const bearer = 'Bearer embedded-sse-model-fixture-key';
const controlBearer = 'Bearer embedded-sse-control-fixture-key';
const scenarios = new Map([
  ['Own SSE reply proof','reply'],
  ['Own SSE stop proof','stop'],
  ['Own SSE no downgrade','downgrade'],
  ['Own SSE no redirect','redirect'],
  ['Own reduced SSE proof','reduced'],
]);
const canonicalPrefix = 'root = Stack([title, body])\ntitle = TextContent("Progress", "large-heavy")\n';
const canonicalTable = 'body = Table([Col("Task", ["Build"])])';
const stoppedText = 'Only the real first chunk';
const states = new Map();
const plain = (res, status) => res.writeHead(status, {'Cache-Control':'no-store'}).end();
const entry = value => appendFileSync(join(dir,'sse-observed.jsonl'),JSON.stringify({synthetic:true,...value})+'\n',{mode:0o600});
const delta = (content, reason = null) => Buffer.from('data: ' + JSON.stringify({
  id:'sse-fixture-only',object:'chat.completion.chunk',model:proof,
  choices:[{index:0,delta:{content},finish_reason:reason}]
}) + '\r\n\r\n');

function sendFirst(s) {
  const frame = delta(s.scenario === 'stop' ? stoppedText : canonicalPrefix);
  // Multiple writes for one actual SSE event; no delta may be shown until
  // its blank-line delimiter reaches the app.
  for (let i = 0; i < frame.length; i += 23) s.output.write(frame.subarray(i,i+23));
}

const server = createServer({key:readFileSync(join(dir,'server.key')),
                             cert:readFileSync(join(dir,'server.crt')),minVersion:'TLSv1.2'}, async (req,res) => {
  if (req.socket.remoteAddress !== '::1') return plain(res,403);
  if (req.method === 'GET' && req.url === '/__native-sse/ready') return plain(res,204);
  if (req.url === '/__native-sse/must-not-follow') {
    entry({kind:'unexpected-redirect',authorizationPresent:Boolean(req.headers.authorization)});
    return plain(res,403);
  }
  const gate = /^\/__native-sse\/(reply|stop|reduced)\/(waiting|first|finish|closed)$/.exec(req.url??'');
  if (gate) {
    if (req.method !== 'POST') return plain(res,405);
    if (req.headers.authorization !== controlBearer) return plain(res,401);
    const [,scenario,phase] = gate;
    const s = states.get(scenario);
    if (!s) return plain(res,409);
    if (phase === 'waiting') return plain(res,s.phase === 'waiting' ? 204 : 409);
    if (phase === 'closed') return plain(res,s.phase === 'closed' ? 204 : 409);
    if (phase === 'first' && s.phase === 'waiting') {
      s.phase = 'first';
      entry({kind:'sse-phase',scenario,phase:'first'});
      sendFirst(s);
      return plain(res,204);
    }
    if (phase === 'finish' && scenario !== 'stop' && s.phase === 'first') {
      s.phase = 'finished';
      entry({kind:'sse-phase',scenario,phase:'finished'});
      s.output.write(delta(canonicalTable,'stop'));
      s.output.end('data: [DONE]\r\n\r\n');
      return plain(res,204);
    }
    return plain(res,409);
  }
  if (req.method !== 'POST' || req.url !== '/v1/chat/completions') return plain(res,404);
  if (req.headers.authorization !== bearer) return plain(res,401);
  if (req.headers.accept !== 'text/event-stream' || req.headers['content-type'] !== 'application/json' ||
      req.headers.cookie || req.headers.origin || req.headers['x-omh-csrf'] || req.headers['x-omh-attachments']) {
    entry({kind:'unexpected-custom-headers'});
    return plain(res,400);
  }
  let body;
  try {
    const chunks = [];
    let received = 0;
    for await (const chunk of req) {
      received += chunk.length;
      if (received > 65_536) return plain(res,413);
      chunks.push(chunk);
    }
    body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch { return plain(res,400); }
  if (!body || typeof body !== 'object' || Array.isArray(body) || !Array.isArray(body.messages)) {
    entry({kind:'unexpected-custom-body'});
    return plain(res,400);
  }
  const latest = body.messages.at(-1);
  const scenario = scenarios.get(latest?.content);
  if (body.model !== proof || body.stream !== true || latest?.role !== 'user' || !scenario ||
      Object.keys(body).some(key => !['model','messages','stream'].includes(key))) {
    entry({kind:'unexpected-custom-body'});
    return plain(res,400);
  }
  if (states.has(scenario)) {
    entry({kind:'unexpected-retry',scenario});
    return plain(res,409);
  }
  entry({kind:'authenticated-custom-sse',scenario,bearer:true,model:proof});

  if (scenario === 'downgrade') {
    states.set(scenario,{scenario,phase:'finished'});
    res.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'});
    return res.end(JSON.stringify({choices:[{message:{content:'Do not display a downgraded reply'}}]}));
  }
  if (scenario === 'redirect') {
    states.set(scenario,{scenario,phase:'finished'});
    return res.writeHead(307,{Location:'https://[::1]:'+port+'/__native-sse/must-not-follow','Cache-Control':'no-store'}).end();
  }

  const state = {scenario,phase:'waiting',output:res};
  states.set(scenario,state);
  res.once('close',() => {
    if (state.phase === 'finished') return;
    state.phase = 'closed';
    entry({kind:'sse-phase',scenario,phase:'closed'});
  });
  res.writeHead(200,{'Content-Type':'text/event-stream; charset=utf-8','Cache-Control':'no-store'});
  res.flushHeaders();
  res.write(': real provider is ready\r\n\r\n');
});
server.requestTimeout = 20_000;
server.headersTimeout = 10_000;
server.listen(port,'::1');
