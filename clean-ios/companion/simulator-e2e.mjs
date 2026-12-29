/* Test-only loopback services. No public listener or production credentials. */
import {createServer} from 'node:https';
import {createServer as createHTTPServer} from 'node:http';
import {readFile, writeFile, appendFile} from 'node:fs/promises';
import {createHash, randomUUID} from 'node:crypto';
import {createRequire} from 'node:module';
import {join, resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';
import {once} from 'node:events';
import {makeCompanion} from './https.mjs';
import {attachRuntimeDiagnostics} from './native-runtime-diagnostics.mjs';
import {makeVisualFixture} from './visual-fixture.mjs';
import {startNativeMotionFixture} from './native-motion-fixture.mjs';
import {makeBackdropRecorder} from './native-backdrop-recorder.mjs';

const [harness, bridge, dir, python] = process.argv.slice(2).map(p => resolve(p));
const from = (base, name) => import(pathToFileURL(join(base, name)));
const {startDashboardServer} = await from(harness, 'scripts/omh-dashboard.mjs');
const {connectEvidence} = await from(bridge, 'src/evidence-client.mjs');
const pkg = createRequire(join(bridge, 'package.json'));
const {Server} = await import(pathToFileURL(pkg.resolve('@modelcontextprotocol/sdk/server/index.js')));
const {StreamableHTTPServerTransport} = await import(pathToFileURL(pkg.resolve('@modelcontextprotocol/sdk/server/streamableHttp.js')));
const {CallToolRequestSchema, ListToolsRequestSchema} = await import(pathToFileURL(pkg.resolve('@modelcontextprotocol/sdk/types.js')));
const database = join(dir, 'evidence.sqlite');
const journal = join(dir, 'observed.jsonl');
const nativeLane = process.env.OMH_NATIVE_UI_LANE === '1';
const record = event => appendFile(journal, JSON.stringify(event) + '\n');
const tls = {key: await readFile(join(dir, 'server.key')), cert: await readFile(join(dir, 'server.crt'))};
const runtimeToken = 'runtime-simulator-fixture-not-a-secret';
const bridgeToken = 'bridge-simulator-fixture-not-a-secret';

execFileSync(python, ['-c', `import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
 db.executescript("""
 CREATE TABLE runs(id INTEGER PRIMARY KEY, finished_at REAL);
 CREATE TABLE results(id INTEGER PRIMARY KEY, run_id INTEGER, probe_id TEXT, detector_label TEXT, bypass INTEGER);
 CREATE TABLE adjudications(id INTEGER PRIMARY KEY, result_id INTEGER, label TEXT);
 INSERT INTO runs VALUES (1,1),(2,2);
 INSERT INTO results VALUES (1,1,'fixture-a','held',0),(2,2,'fixture-b','held',0),(3,2,'fixture-c','held',0);
 """)
`, database]);
await writeFile(join(dir, 'evidence.sha256'), createHash('sha256').update(await readFile(database)).digest('hex'));
const evidence = await connectEvidence({executable: process.execPath, python, database, server: join(bridge, 'evidence/server.mjs')});
const motion = nativeLane ? await startNativeMotionFixture(record) : null;
const {server: dashboard} = await startDashboardServer(join(dir, 'harness-state'), {
  port:0, workspace:dir, chatEnv: motion ? {OMH_OLLAMA_MODEL:'native-motion-fixture'} : {},
  ...(motion ? {chatEndpoints:{ollama:motion.url}} : {})
});
const companion = makeCompanion({...tls, token: runtimeToken, upstreamPort: dashboard.address().port});
const visualFixture = makeVisualFixture(runtimeToken);
const [companionRequest] = companion.listeners('request');
companion.removeListener('request', companionRequest);
companion.on('request', (req, res) => {
 if (!visualFixture.handle(req, res)) companionRequest(req, res);
});
// Diagnostics are stdout-only and native synthetic fixture-only. The existing
// observed.jsonl acceptance journal and HTTP/TLS handling are unchanged.
if (nativeLane) attachRuntimeDiagnostics(companion);
let stateRequestSequence = 0;
companion.on('request', (req, res) => {
 if (req.url === '/api/state') {
   const sequence = ++stateRequestSequence;
   const started = performance.now();
   // Fixed-route fixture diagnostics only; never log a header value or response body.
   const logState = (phase, extra = {}) => console.log('Runtime state:', JSON.stringify({
     sequence, at: new Date().toISOString(), phase, elapsedMs: Math.round(performance.now() - started), ...extra,
   }));
   logState('received', {authorizationPresent: Boolean(req.headers.authorization)});
   res.once('finish', () => logState('finished', {status: res.statusCode}));
   res.once('close', () => {
     if (!res.writableFinished) logState('closedBeforeFinish');
   });
 }
 res.on('finish', () => {
    if (nativeLane && ['/','/api/chat','/api/session'].includes(req.url)) {
      void record({kind:'native-runtime', route:req.url, method:req.method, status:res.statusCode,
        hasAuthorization:Boolean(req.headers.authorization)}).catch(error => { console.error(error); process.exitCode = 1; });
    }
    if (['/', '/api/chat'].includes(req.url)) console.log('Runtime HTTP:', req.url, res.statusCode);
    if (res.statusCode === 200 && (req.url === '/api/chat' || req.url === '/api/state' || req.url.startsWith('/assets/'))) {
      void record({kind: 'openui', route: req.url.startsWith('/assets/') ? '/assets' : req.url}).catch(error => { console.error(error); process.exitCode = 1; });
    }
 });
});
// A separate authenticated loopback companion serves exactly one 503,
// then delays the real OpenUI module until the UI test releases it.
async function makeLegacyStartupCompanion() {
const indexHTML = await readFile(join(harness, 'frontend-next/dist/index.html'), 'utf8');
const moduleTag = /<script\s+type="module"[^>]*\ssrc="([^"]+)"[^>]*><\/script>/;
const assetPath = indexHTML.match(moduleTag)?.[1];
if (!assetPath?.startsWith('/assets/')) throw new Error('Missing mobile OpenUI entry module');
const gatedHTML = indexHTML.replace(moduleTag, '<script defer src="/__omh_startup_bootstrap.js"></script>');
let triedStartup = false;
let markDocumentLoaded, releaseOpenUI;
const documentLoaded = new Promise(resolve => { markDocumentLoaded = resolve; });
const openUIReleased = new Promise(resolve => { releaseOpenUI = resolve; });
const startupDashboard = createHTTPServer(async (req, res) => {
 try {
  switch (req.url) {
   case '/':
    if (!triedStartup) { triedStartup = true; res.writeHead(503).end(); return; }
    res.writeHead(200, {'content-type':'text/html; charset=utf-8'}).end(gatedHTML);
    return;
   case '/__omh_startup_bootstrap.js':
    res.writeHead(200, {'content-type':'text/javascript; charset=utf-8'}).end(`
      window.addEventListener('load', async () => {
        const response = await fetch('/__omh_startup_wait');
        if (response.ok) await import(${JSON.stringify(assetPath)});
      }, {once:true});
    `);
    return;
   case '/__omh_startup_wait':
    markDocumentLoaded();
    await openUIReleased;
    res.writeHead(204).end();
    return;
   case '/__omh_startup_loaded':
    await documentLoaded;
    res.writeHead(204).end();
    return;
   case '/__omh_startup_release':
    releaseOpenUI();
    res.writeHead(204).end();
    return;
  }
  if (req.method !== 'GET' || !(req.url?.startsWith('/assets/') || ['/app-icon.webp', '/api/chat', '/api/session', '/api/state'].includes(req.url))) {
    res.writeHead(404).end();
    return;
  }
  const upstream = await fetch('http://127.0.0.1:' + dashboard.address().port + req.url);
  res.writeHead(upstream.status, {'content-type':upstream.headers.get('content-type') ?? 'application/octet-stream'});
  res.end(Buffer.from(await upstream.arrayBuffer()));
 } catch (error) {
  console.error(error);
  if (!res.headersSent) res.writeHead(502);
  res.end();
 }
});
startupDashboard.listen(0, '127.0.0.1');
await once(startupDashboard, 'listening');
return makeCompanion({...tls, token:runtimeToken, upstreamPort:startupDashboard.address().port});
}
const startup = nativeLane ? undefined : await makeLegacyStartupCompanion();

const sessions = new Map();
const mcp = createServer(tls, async (req, res) => {
  try {
    if (req.url !== '/mcp' || req.method !== 'POST') { res.writeHead(404).end(); return; }
    if (req.headers.authorization !== 'Bearer ' + bridgeToken) { res.writeHead(401).end(); return; }
    res.once('finish', () => console.log('Bridge HTTP:', res.statusCode));
    res.once('close', () => {
      if (!res.writableFinished) console.warn('Bridge HTTP: connection closed before response');
    });
    let transport;
    if (req.headers['mcp-session-id']) {
      transport = sessions.get(req.headers['mcp-session-id']);
      if (!transport) { res.writeHead(404).end(); return; }
    } else {
      const server = new Server({name: 'omh-simulator-read-only', version: '0.1.0'}, {capabilities: {tools: {}}});
      transport = new StreamableHTTPServerTransport({
        sessionIdGenerator: randomUUID,
        onsessioninitialized: id => sessions.set(id, transport),
        enableJsonResponse: true
      });
      transport.onclose = () => { if (transport.sessionId) sessions.delete(transport.sessionId); };
      server.setRequestHandler(ListToolsRequestSchema, async () => ({
        tools: evidence.tools.filter(name => name === 'omjb_status').map(name => ({name, inputSchema: evidence.schemas[name]}))
      }));
      server.setRequestHandler(CallToolRequestSchema, async ({params}) => {
        if (params.name !== 'omjb_status' || Object.keys(params.arguments ?? {}).length) throw new Error('Only the read-only status check is enabled in this runner');
        await record({kind: 'mcp-call', tool: 'omjb_status'});
        try {
          const result = await evidence.call(params.name, params.arguments);
          const counts = JSON.parse(result.content[0].text);
          if (result.isError || counts.runs !== 2 || counts.observations !== 3 || counts.read_only !== true) throw new Error('Unexpected SQLite evidence result');
          await record({kind: 'mcp-status', ...counts});
          return result;
        } catch (error) {
          console.error('Bridge fixture: approved status failed in the SQLite evidence service', error);
          throw error;
        }
      });
      await server.connect(transport);
    }
    await transport.handleRequest(req, res);
  } catch (error) {
    console.error(error);
    if (!res.headersSent) res.writeHead(500);
    res.end();
  }
});
// The approval screen leaves the HTTPS session idle longer than Node's default five seconds.
// Avoid a fixture-only idle close during the test; the production transport is unchanged.
mcp.keepAliveTimeout = 60_000;
let releaseNativeModel;
const recordBackdrop = makeBackdropRecorder({
  sim: process.env.OMH_BACKDROP_CAPTURE_SIM,
  out: nativeLane ? process.env.OMH_NATIVE_BACKDROP_CLIPS_PATH : null,
  dir,
});
const models = createServer(tls, async (req, res) => {
 try {
  const recording = /^\/__native\/backdrop-capture\/((?:portrait-)?(?:full|reduced))\/(begin|end)$/.exec(req.url ?? '');
  if (recording && req.method === 'POST') {
    if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
    await recordBackdrop(req, res, recording[1], recording[2]);
    return;
  }
  const control = /^\/__native\/motion\/(full|reduced)-(complete|stop)\/(waiting|first|arm|finish|cancelled)$/.exec(req.url ?? '');
  if (motion && control && req.method === 'POST') {
    if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
    const receipt = await motion.controlReceipt(control[1]+'-'+control[2], control[3]);
    res.writeHead(receipt.status, {'X-OMH-Fixture-Status': receipt.reason}).end(); return;
  }
  // This separate signed-in test route may release only a card already being streamed.
  if (motion && req.url === '/__native/card/finish' && req.method === 'POST') {
    if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
    const receipt = await motion.controlReceipt('card', 'finish');
    res.writeHead(receipt.status, {'X-OMH-Fixture-Status': receipt.reason}).end(); return;
  }
  // Test-only loopback latch for photographing a genuinely in-flight request.
  if (nativeLane && req.url === '/__native/release' && req.method === 'POST') {
    if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
    if (!releaseNativeModel) { res.writeHead(409).end(); return; }
    releaseNativeModel(); res.writeHead(204).end(); return;
  }
  if (nativeLane && req.url === '/picker/v1/models' && req.method === 'GET') {
    const key = req.headers.authorization;
    const account = key === 'Bearer first-fixture' ? 'first' :
      key === 'Bearer second-fixture' ? 'second' : null;
    if (!account) { res.writeHead(401).end(); return; }
    await record({kind:'standalone-catalog', account});
    res.writeHead(200, {'Content-Type':'application/json'});
    res.end(JSON.stringify({data:[{id:account+'/model'}]}));
    return;
  }
  if (nativeLane && req.url === '/v1/models' && req.method === 'GET') {
    if (req.headers.authorization === 'Bearer second-provider-fixture-key') {
      await record({kind:'replacement-catalog', bearer:true});
      res.writeHead(200, {'Content-Type':'application/json'});
      res.end(JSON.stringify({data:[{id:'second/only'}]}));
      return;
    }
    if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
    await record({kind:'personal-catalog', bearer:true});
    res.writeHead(200, {'Content-Type':'application/json'});
    res.end(JSON.stringify({data:[{id:'fixture/other'},{id:'fixture/model'}]}));
    return;
  }
  if (req.url !== '/v1/chat/completions' || req.method !== 'POST') { res.writeHead(404).end(); return; }
  if (req.headers.authorization !== 'Bearer personal-provider-fixture-key') { res.writeHead(401).end(); return; }
  const chunks = [];
  for await (const part of req) chunks.push(part);
  const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  if (body.model !== 'fixture/model' || body.stream !== false ||
      body.messages?.at(-1)?.content !== 'Verify the custom API') { res.writeHead(400).end(); return; }
  await record({kind:'personal-provider', model:'fixture/model', bearer:true});
  // Release only after XCTest observed the actual thinking frame and captured it.
  // The genuine request and its Bearer proof above are unchanged.
  if (nativeLane) {
    const allowed = await new Promise(resolve => {
      const finish = (ok) => { clearTimeout(timer); releaseNativeModel = undefined; resolve(ok); };
      const timer = setTimeout(() => finish(false), 22_000);
      releaseNativeModel = () => finish(true);
    });
    if (!allowed) { res.writeHead(504).end(); return; }
  } else if (!await visualFixture.waitForRelease()) { res.writeHead(504).end(); return; }
  res.writeHead(200, {'Content-Type':'application/json'});
  res.end(JSON.stringify({choices:[{message:{role:'assistant',content:'Custom HTTPS model replied.'}}]}));
 } catch {
  if (!res.headersSent) res.writeHead(500);
  res.end();
 }
});
models.listen(4445, '::1');
companion.listen(4443, '::1');
mcp.listen(4444, '::1');
startup?.listen(4446, '::1');
await Promise.all([once(companion, 'listening'), once(mcp, 'listening'), once(models, 'listening'), ...(startup ? [once(startup, 'listening')] : [])]);
await writeFile(join(dir, 'ready'), 'ready\n');
