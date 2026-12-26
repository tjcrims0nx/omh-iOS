// Isolated loopback upstream for deterministic lifecycle tests. The app still calls
// the pinned Harness through its normal authenticated TLS companion and CSRF flow.
import {createServer} from 'node:http';
import {once} from 'node:events';

// Only the harness arms this acknowledgement, after observing the first token.
const STAGE_MS = 90_000;
const STOP_CAP_MS = 165_000; // strictly below the pinned Ollama 180s request budget
const realClock = {
  now: () => performance.now(),
  after(ms, fn) { const id = setTimeout(fn, ms); id.unref(); return () => clearTimeout(id); }
};

export async function startNativeMotionFixture(record, stopClock = realClock) {
  let closing = false;
  const active = new Map(), seen = new Set(), cancelled = new Set(), terminal = new Map();
  const traceSeen = new Set();
  const started = stopClock.now();
  // A finite allowlisted ledger: report each case/operation/state transition
  // once, with monotonic timing, and never include request or response data.
  async function trace(event) {
    const fingerprint = JSON.stringify(event);
    if (traceSeen.has(fingerprint)) return;
    traceSeen.add(fingerprint);
    await record({kind:'native-motion-trace', ...event, elapsedMs:Math.round(stopClock.now()-started)});
  }
  const cases = new Map(['full','reduced'].flatMap(mode => [
    ['Motion proof ' + mode, mode + '-complete'], ['Stop proof ' + mode, mode + '-stop']
  ]));
  const server = createServer(async (req, res) => {
    // The journal records only a constant enum and numeric status, never model
    // input, credentials, headers, response content, or a thrown exception.
    const reject = async (status, reason) => {
      await record({kind:'native-upstream-rejected', status, reason});
      res.writeHead(status).end();
    };
    try {
      if (req.url !== '/v1/chat/completions' || req.method !== 'POST') {
        await reject(403, 'unexpected-route-or-method'); return;
      }
      if (req.headers.authorization) { await reject(403, 'unexpected-auth-header'); return; }
      const chunks = []; let length = 0;
      for await (const chunk of req) {
        if ((length += chunk.length) > 22000) { await reject(413, 'oversize-body'); return; }
        chunks.push(chunk);
      }
      const body = JSON.parse(Buffer.concat(chunks).toString());
      const prompt = body.messages?.at(-1)?.content;
      if (body.stream !== true) { await reject(400, 'not-streaming'); return; }
      if (body.model !== 'native-motion-fixture') { await reject(400, 'wrong-fixture-model'); return; }
      if (prompt === 'Native card proof') {
        if (seen.has('card')) { await reject(400, 'duplicate-fixture-case'); return; }
        seen.add('card');
        const prefix = 'root = Stack([title, body])\ntitle = TextContent("Progress", "large-heavy")\n';
        const entry = {res, phase:'accepting', deadline:stopClock.now()+STAGE_MS};
        active.set('card', entry);
        entry.leaseExpired = () => stopClock.now() >= entry.deadline;
        const disarm = stopClock.after(STAGE_MS, () => { entry.phase='expired'; res.destroy(); });
        res.once('close', () => {
          disarm();
          active.delete('card');
          const reason = closing ? 'shutdown' : (entry.phase === 'expired' || entry.leaseExpired()) ? 'expired' : 'closed';
          terminal.set('card', reason);
          if (!res.writableEnded) void record({kind:'native-card-progress', phase:reason});
          void trace({key:'card', event:'socket-close', phase:entry.phase, reason});
        });
        await trace({key:'card', event:'accepted', phase:'accepting'});
        await record({kind:'native-card-progress', phase:'prefix'});
        if (res.destroyed || entry.leaseExpired()) return;
        res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
        res.write(delta(prefix));
        entry.phase = 'first';
        await trace({key:'card', event:'ready', phase:'first'});
        return;
      }
      const key = cases.get(prompt);
      if (!key) { await reject(400, 'unexpected-fixture-prompt'); return; }
      if (seen.has(key)) { await reject(400, 'duplicate-fixture-case'); return; }
      seen.add(key);
      const entry = {res, phase:'accepting'};
      active.set(key, entry);
      const isStop = key.endsWith('-stop');
      const began = stopClock.now();
      let disarm = () => {};
      const expire = () => {
        entry.phase = 'expired'; // Set the cause *before* destroying the socket.
        res.destroy();
      };
      // Timer callbacks can be delayed behind a socket event on a busy runner.
      // The monotonic deadline, not callback ordering, determines expiry.
      entry.leaseExpired = () => stopClock.now() >= entry.deadline;
      entry.renew = () => {
        disarm();
        const now = stopClock.now();
        entry.deadline = Math.min(now + STAGE_MS, began + STOP_CAP_MS);
        const remaining = entry.deadline - now;
        if (remaining <= 0) { expire(); return false; }
        disarm = stopClock.after(remaining, expire);
        return true;
      };
      if (isStop) entry.renew();
      else { entry.deadline = began + STAGE_MS; disarm = stopClock.after(STAGE_MS, expire); }
      res.once('close', () => {
        disarm();
        active.delete(key);
        const step = closing ? 'shutdown' : (entry.phase === 'expired' || entry.leaseExpired()) ? 'expired'
          : res.writableEnded ? 'closed' : isStop ? (entry.phase === 'armed' ? 'cancelled' : 'unarmed-close') : 'closed';
        terminal.set(key, step === 'cancelled' ? 'pending' : step);
        void trace({key, event:'socket-close', phase:entry.phase, reason:step});
        if (res.writableEnded) return;
        // A "cancelled" receipt becomes observable only *after* journal persistence.
        void Promise.resolve(record({kind:'motion', key, step})).then(() => {
          if (step === 'cancelled') { cancelled.add(key); terminal.set(key, 'closed'); }
        });
      });
      await trace({key, event:'accepted', phase:'accepting'});
      await record({kind:'motion', key, step:'accepted'});
      // Never acknowledge a waiting stage before the upstream headers are sent.
      if (res.destroyed || entry.leaseExpired()) return;
      res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
      res.flushHeaders();
      entry.phase = 'waiting';
      await trace({key, event:'ready', phase:'waiting'});
    } catch {
      try { await record({kind:'native-upstream-rejected', status:0, reason:'network-or-json-exception'}); }
      finally { res.destroy(); }
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const delta = text => 'data: ' + JSON.stringify({choices:[{delta:{content:text}}]}) + '\n\n';
  const resEndCard = res => res.end(delta('body = Table([Col("Task", ["Build"])])') + 'data: [DONE]\n\n');
  const allowedKeys = new Set([...cases.values(), 'card']);
  const allowedOps = new Set(['waiting','first','arm','finish','cancelled']);
  function inspect(key, operation) {
    if (operation === 'cancelled' && cancelled.has(key)) return 'closed';
    const entry = active.get(key);
    if (!entry) return terminal.get(key) ?? 'missing';
    if (closing) return 'shutdown';
    if (entry.leaseExpired()) return 'expired';
    if (entry.res.destroyed) return 'closed';
    if (entry.phase === 'accepting') return 'accepting';
    if (entry.phase === 'sending-first' || entry.phase === 'arming') return 'pending';
    if (operation === 'cancelled' && entry.phase === 'armed') return 'pending';
    return 'unexpected-phase';
  }
  async function perform(key, operation) {
      if (operation === 'cancelled') return cancelled.has(key) ? 204 : 409;
      const entry = active.get(key);
      if (closing || !entry || entry.res.destroyed || entry.leaseExpired()) return 409;
      if (key === 'card') {
        if (entry.phase !== 'first' || operation !== 'finish') return 409;
        entry.phase = 'complete';
        await record({kind:'native-card-progress', phase:'released'});
        await record({kind:'native-card', format:'pinned-harness-table'});
        if (closing || entry.res.destroyed || entry.leaseExpired()) return 409;
        resEndCard(entry.res);
        return 204;
      }
      if (operation === 'waiting') return entry.phase === 'waiting' && entry.res.headersSent ? 204 : 409;
      if (operation === 'first' && entry.phase === 'waiting') {
        entry.phase = 'sending-first';
        await record({kind:'motion', key, step:'first'});
        if (closing || entry.res.destroyed || entry.leaseExpired()) return 409;
        entry.res.write(delta('ORBIT'));
        entry.phase = 'first';
        return 204;
      }
      if (operation === 'arm' && entry.phase === 'first' && key.endsWith('-stop')) {
        if (!entry.renew()) return 409;
        entry.phase = 'arming';
        await record({kind:'motion', key, step:'armed'});
        if (closing || entry.res.destroyed || entry.leaseExpired()) return 409;
        entry.phase = 'armed';
        return 204;
      }
      if (operation === 'finish' && entry.phase === 'first' && key.endsWith('-complete')) {
        entry.phase = 'complete';
        await record({kind:'motion', key, step:'finish'});
        if (closing || entry.res.destroyed || entry.leaseExpired()) return 409;
        entry.res.end(delta(' landed.')+'data: [DONE]\n\n');
        return 204;
      }
      return 409;
  }
  async function controlReceipt(key, operation) {
    if (!allowedKeys.has(key) || !allowedOps.has(operation)) return {status:409, reason:'unexpected-phase'};
    const status = await perform(key, operation);
    const reason = status === 204 ? 'ok' : inspect(key, operation);
    await trace({key, event:'control', operation, status, reason});
    // The control journal itself is asynchronous. Do not return a stale
    // live-stream acknowledgement if its socket/deadline changed meanwhile.
    if (status === 204 && ['waiting','first','arm'].includes(operation)) {
      const entry = active.get(key);
      if (closing || !entry || entry.res.destroyed || entry.leaseExpired()) {
        const lateReason = inspect(key, operation);
        await trace({key, event:'control-post-journal', operation, status:409, reason:lateReason});
        return {status:409, reason:lateReason};
      }
    }
    return {status, reason};
  }
  return {
    url: 'http://127.0.0.1:'+server.address().port+'/v1/chat/completions',
    controlReceipt,
    async control(key, operation) { return (await controlReceipt(key, operation)).status; },
    async close() {
      closing = true;
      const pending = once(server, 'close');
      server.close(); server.closeAllConnections();
      await pending;
    }
  };
}
