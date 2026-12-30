import assert from 'node:assert/strict';
import test from 'node:test';
import {EventEmitter, once} from 'node:events';
import {createServer} from 'node:http';
import {request} from 'node:https';
import {createConnection} from 'node:net';
import {mkdtemp, readFile, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
import {makeCompanion} from './https.mjs';
import {attachRuntimeDiagnostics, RuntimeDiagnosticLimits as limits} from './native-runtime-diagnostics.mjs';

const token = 'native-fixture-diagnostics-not-a-secret';
const wrong = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const authorization = value => 'Basic ' + Buffer.from('omh:' + value).toString('base64');
const catalog = events => events.filter(e => e.kind === 'catalog');
const tls = events => events.filter(e => e.kind === 'tls');
const tcp = events => events.filter(e => e.kind === 'tcp');
const requestsOf = (events, kind) => events.filter(e => e.kind === kind);
const phases = events => events.map(e => e.phase);
async function listen(server, host) {
  server.listen(0, host);
  await once(server, 'listening');
  return server.address().port;
}
async function close(server) {
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
}
async function fixture(t, {hold = false, report} = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'omh-transport-diagnostic-'));
  t.after(() => rm(dir, {recursive:true, force:true}));
  const keyPath = join(dir, 'key.pem'), certPath = join(dir, 'cert.pem');
  execFileSync('openssl', ['req','-x509','-newkey','rsa:2048','-nodes','-sha256','-days','1',
    '-subj','/CN=localhost','-addext','subjectAltName=DNS:localhost,IP:::1',
    '-keyout',keyPath,'-out',certPath], {stdio:'ignore'});
  const key = await readFile(keyPath), cert = await readFile(certPath);
  const events = [];
  let calls = 0;
  let reached;
  const arrival = new Promise(resolve => reached = resolve);
  const upstream = createServer((req, res) => {
    calls++;
    reached();
    if (hold) return;
    res.writeHead(200, {'content-type':'application/json'});
    res.end('{"providers":[]}');
  });
  const upstreamPort = await listen(upstream, '127.0.0.1');
  t.after(() => close(upstream));
  const companion = makeCompanion({key, cert, token, upstreamPort});
  attachRuntimeDiagnostics(companion, {report:event => {events.push(event); report?.(event);}});
  const port = await listen(companion, '::1');
  t.after(() => close(companion));
  function open(path, auth, method='GET', extraHeaders={}) {
    return request({hostname:'::1', port, path, method, ca:cert, rejectUnauthorized:true,
      agent:false, headers:{...(auth === null ? {} : {authorization:auth}), ...extraHeaders}}, () => {});
  }
  function get(path, auth, method='GET') {
    return new Promise((resolve, reject) => {
      const req = open(path, auth, method);
      req.on('response', res => {
        res.resume(); res.once('end', () => resolve(res.statusCode));
      });
      req.once('error', reject);
      req.end();
    });
  }
  return {events, companion, port, arrival, open, get, count:() => calls};
}

test('real TLS GET: immediate wrong-token 401 observed before handler, no upstream or secret', {timeout:10000}, async t => {
  const x = await fixture(t);
  assert.equal(await x.get('/api/chat', authorization(wrong)), 401);
  assert.equal(x.count(), 0);
  assert.equal(await x.get('/api/chat', null), 401);
  assert.equal(x.count(), 0);
  assert.equal(await x.get('/api/chat', authorization(token)), 200);
  assert.equal(x.count(), 1);
  const requests = catalog(x.events);
  assert.deepEqual(phases(requests), ['received','finished','received','finished','received','finished']);
  assert.deepEqual(requests.filter(e => e.phase==='finished').map(e => e.status), [401,401,200]);
  assert.deepEqual(requests.filter(e => e.phase==='received').map(e => e.authorizationPresent), [true,false,true]);
  assert.ok(requests.every(e => Number.isInteger(e.connection) && e.elapsedMs >= 0));
  const text = JSON.stringify(x.events);
  for (const privateValue of [token, wrong, authorization(token), authorization(wrong), '127.0.0.1', '::1', '/api/chat']) {
    assert.ok(!text.includes(privateValue), 'diagnostic disclosed an input');
  }
});

test('real TLS session GET and chat POST are separately classified without content', {timeout:10000}, async t => {
  const x = await fixture(t);
  assert.equal(await x.get('/api/session', authorization(wrong)), 401);
  assert.equal(await x.get('/api/session', authorization(token)), 200);
  const postStatus = await new Promise((resolve,reject) => {
    const req = x.open('/api/chat', authorization(token), 'POST', {
      origin: 'https://[::1]:' + x.port, 'content-type':'application/json',
      'x-omh-csrf':'fixture-csrf-sensitive-marker'
    });
    req.on('response', res => { res.resume(); res.once('end', () => resolve(res.statusCode)); });
    req.once('error', reject);
    req.end('{"fixture":"body-sensitive-marker"}');
  });
  assert.equal(postStatus,200);
  assert.equal(x.count(),2);
  assert.deepEqual(phases(requestsOf(x.events,'session')), ['received','finished','received','finished']);
  assert.deepEqual(requestsOf(x.events,'session').filter(e=>e.phase==='finished').map(e=>e.status),[401,200]);
  assert.deepEqual(phases(requestsOf(x.events,'chat')), ['received','finished']);
  assert.deepEqual(requestsOf(x.events,'chat').map(e=>e.sequence), [1,1]);
  assert.ok(requestsOf(x.events,'chat').every(e=>e.authorizationPresent && Number.isInteger(e.connection)));
  assert.equal(catalog(x.events).length,0);
  assert.equal(tcp(x.events).filter(e=>e.phase==='accepted').length,3);
  const text=JSON.stringify(x.events);
  for (const forbidden of [token, wrong, authorization(token), authorization(wrong),
      'fixture-csrf-sensitive-marker','body-sensitive-marker','/api/session','/api/chat','[::1]','127.0.0.1']) {
    assert.ok(!text.includes(forbidden), 'diagnostic disclosed an input');
  }
});

test('fixed path only: no query/reflection or unrelated request observation', {timeout:10000}, async t => {
  const x = await fixture(t);
  assert.equal(await x.get('/api/chat?private=query-secret', authorization(wrong)), 401);
  assert.equal(await x.get('/', null), 401);
  assert.equal(await x.get('/api/chat', authorization(wrong), 'POST'), 401);
  assert.equal(await x.get('/api/chat', authorization(wrong), 'HEAD'), 401);
  assert.equal(await x.get('/api/session?private=query-secret', authorization(wrong)), 401);
  assert.equal(await x.get('/api/session', authorization(wrong), 'POST'), 401);
  assert.equal(await x.get('/api/chat?private=query-secret', authorization(wrong), 'POST'), 401);
  assert.equal(catalog(x.events).length, 0);
  assert.equal(requestsOf(x.events,'session').length,0);
  // The exact POST was deliberately rejected, but its fixed route class is observed.
  assert.deepEqual(phases(requestsOf(x.events,'chat')), ['received','finished']);
  assert.equal(requestsOf(x.events,'chat')[1].status,401);
  assert.equal(x.count(), 0);
  assert.ok(!JSON.stringify(x.events).includes('query-secret'));
});

test('real HTTPS response closed before finish stays a distinct terminal phase', {timeout:10000}, async t => {
  let resolveClose;
  const closed = new Promise(resolve => resolveClose = resolve);
  const x = await fixture(t, {hold:true, report:event => {
    if (event.kind==='catalog' && event.phase==='closed-before-finish') resolveClose(event);
  }});
  const req = x.open('/api/chat', authorization(token));
  req.on('error', () => {}); // Deliberate client-side abort.
  req.end();
  await x.arrival;
  req.destroy();
  const terminal = await closed;
  assert.equal(terminal.sequence, 1);
  assert.deepEqual(phases(catalog(x.events)), ['received','closed-before-finish']);
  assert.ok(!('status' in terminal));
});

for (const [kind,path,method] of [['session','/api/session','GET'],['chat','/api/chat','POST']]) {
  test('real HTTPS ' + kind + ' abort before finish is not counted as response completion',
       {timeout:10000}, async t => {
    let resolveClose;
    const closed = new Promise(resolve => resolveClose = resolve);
    const x = await fixture(t,{hold:true,report:event=>{
      if (event.kind===kind && event.phase==='closed-before-finish') resolveClose(event);
    }});
    const extra = method==='POST' ? {origin:'https://[::1]:' + x.port,
      'content-type':'application/json','x-omh-csrf':'fixture-only-placeholder'} : {};
    const req = x.open(path,authorization(token),method,extra);
    req.on('error',()=>{});
    req.end(method==='POST' ? '{"fixture":"held"}' : undefined);
    await x.arrival;
    req.destroy();
    const terminal=await closed;
    assert.equal(terminal.sequence,1);
    assert.deepEqual(phases(requestsOf(x.events,kind)),['received','closed-before-finish']);
    assert.ok(!('status' in terminal));
  });
}

test('actual invalid TLS connection exposes only a fixed error category', {timeout:10000}, async t => {
  const x = await fixture(t);
  const failed = once(x.companion, 'tlsClientError');
  const socket = createConnection({host:'::1',port:x.port});
  socket.on('error', () => {});
  await once(socket,'connect');
  socket.end('GET / HTTP/1.0\r\n\r\n');
  await failed;
  const event = tls(x.events).find(e => e.phase==='error');
  assert.ok(event);
  assert.ok(['handshake-timeout','peer-closed','certificate-alert','protocol','other'].includes(event.category));
  assert.deepEqual(Object.keys(event).sort(), ['at','category','kind','phase','sequence']);
  assert.equal(catalog(x.events).length, 0);
  assert.equal(tcp(x.events).filter(e=>e.phase==='accepted').length,1);
  assert.deepEqual(Object.keys(tcp(x.events)[0]).sort(),['at','kind','phase','sequence']);
  socket.destroy();
});

test('observer caps independently and never reflects raw error, body or headers', () => {
  const server = new EventEmitter(), events=[];
  attachRuntimeDiagnostics(server, {report:event=>events.push(event)});
  for (let i=0;i<limits.tcpEvents+10;i++) server.emit('connection',{remoteAddress:'private-address'});
  for (let i=0;i<limits.tlsEvents+10;i++) server.emit('tlsClientError', {code:'unknown-private-code',message:'private-error'});
  for (const [kind,method,url,limit] of [['catalog','GET','/api/chat',limits.catalogRequests],
      ['session','GET','/api/session',limits.sessionRequests],['chat','POST','/api/chat',limits.chatRequests]]) {
    for (let i=0;i<limit+10;i++) {
      const res = new EventEmitter();
      res.statusCode = 401;
      res.writableFinished = true;
      server.emit('request', {method,url,socket:{},headers:{authorization:'private-header'},body:'private-body'}, res);
      res.emit('finish'); res.emit('close');
    }
    assert.equal(requestsOf(events,kind).length,limit*2+1);
    assert.equal(requestsOf(events,kind).filter(e=>e.phase==='limit-reached').length,1);
  }
  assert.equal(tcp(events).length,limits.tcpEvents+1);
  assert.equal(tcp(events).filter(e=>e.phase==='limit-reached').length,1);
  assert.equal(tls(events).length, limits.tlsEvents+1);
  assert.equal(tls(events).filter(e=>e.phase==='limit-reached').length,1);
  assert.ok(!JSON.stringify(events).includes('private-'));
});

test('diagnostic sink failure cannot alter a real auth response', {timeout:10000}, async t => {
  const x = await fixture(t, {report:() => { throw new Error('sink unavailable'); }});
  assert.equal(await x.get('/api/chat', authorization(wrong)), 401);
  assert.equal(x.count(), 0);
});
