// Isolated loopback upstream for deterministic lifecycle tests. The app still calls
// the pinned Harness through its normal authenticated TLS companion and CSRF flow.
import {createServer} from 'node:http';
import {once} from 'node:events';

export async function startNativeMotionFixture(record) {
  const active = new Map(), seen = new Set(), cancelled = new Set();
  const lifecycle = new Set(), readinessWaiters = new Map();
  // Only fixed case names, operation names, and state enums; no model text,
  // tokens, headers, addresses, or exception details enter the CI journal.
  const diagnostic = (key, operation, state) => {
    const id = key + '/' + operation + '/' + state;
    if (lifecycle.has(id)) return;
    lifecycle.add(id);
    void record({kind:'native-motion-diagnostic', key, operation, state,
      elapsedMs: Math.round(performance.now())}).catch(() => {
      console.error('Native motion fixture could not write its stage diagnostic');
      process.exitCode = 1;
    });
  };
  const cases = new Map(['full','reduced'].flatMap(mode => [
    ['Motion proof ' + mode, mode + '-complete'], ['Stop proof ' + mode, mode + '-stop']
  ]));
  const checkWaiting = key => {
    const entry = active.get(key);
    if (!entry || entry.res.destroyed) {
      const closed = Boolean(entry?.res.destroyed || seen.has(key));
      diagnostic(key, 'waiting', closed ? 'not-live-after-acceptance' : 'not-yet-accepted');
      return closed ? 410 : 409;
    }
    if (entry.phase !== 'waiting') {
      diagnostic(key, 'waiting', 'different-live-phase');
      return 409;
    }
    if (!entry.headersReady) return 409;
    diagnostic(key, 'waiting', 'observed-live-waiting');
    return 204;
  };
  const waitForHeaders = key => {
    const status = checkWaiting(key);
    if (status !== 409 || active.get(key)?.phase === 'first' ||
       active.get(key)?.phase === 'complete' || readinessWaiters.has(key)) return status;
    // Park only readiness observations. There is at most one subscriber per
    // real case; it cannot release a delta or declare success on accepted-only
    // or closed transport. Finish within the existing XCTest polling deadline.
    return new Promise(resolve => {
      const finish = () => {
        clearTimeout(timer);
        readinessWaiters.delete(key);
        resolve(checkWaiting(key));
      };
      const timer = setTimeout(finish, 8_000);
      timer.unref();
      readinessWaiters.set(key, finish);
    });
  };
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
        active.set('card', {res, phase:'first'});
        const timer = setTimeout(() => res.destroy(), 90_000);
        timer.unref();
        res.once('close', () => { clearTimeout(timer); active.delete('card'); });
        await record({kind:'native-card-progress', phase:'prefix'});
        res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
        res.write(delta(prefix));
        return;
      }
      const key = cases.get(prompt);
      if (!key) { await reject(400, 'unexpected-fixture-prompt'); return; }
      if (seen.has(key)) { await reject(400, 'duplicate-fixture-case'); return; }
      seen.add(key);
      const entry = {res, phase:'waiting', headersReady:false};
      active.set(key, entry);
      let timedOut = false;
      const timer = setTimeout(() => { timedOut = true; res.destroy(); }, 90_000);
      timer.unref();
      res.once('close', () => {
        clearTimeout(timer);
        active.delete(key);
        readinessWaiters.get(key)?.();
        diagnostic(key, 'transport', timedOut ? 'fixture-hold-expired' :
          res.writableEnded ? 'ended' : entry.phase === 'waiting' ? 'peer-closed-before-first' : 'peer-closed-after-first');
        if (!res.writableEnded && entry.phase === 'first' && key.endsWith('-stop')) {
          cancelled.add(key);
          void record({kind:'motion', key, step:'cancelled'});
        }
      });
      await record({kind:'motion', key, step:'accepted'});
      res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
      res.flushHeaders();
      entry.headersReady = true;
      diagnostic(key, 'transport', 'headers-flushed');
      readinessWaiters.get(key)?.();
    } catch {
      try { await record({kind:'native-upstream-rejected', status:0, reason:'network-or-json-exception'}); }
      finally { res.destroy(); }
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const delta = text => 'data: ' + JSON.stringify({choices:[{delta:{content:text}}]}) + '\n\n';
  const resEndCard = res => res.end(delta('body = Table([Col("Task", ["Build"])])') + 'data: [DONE]\n\n');
  return {
    url: 'http://127.0.0.1:'+server.address().port+'/v1/chat/completions',
    async control(key, operation) {
      if (operation === 'cancelled') return cancelled.has(key) ? 204 : 409;
      if (operation === 'waiting' && key !== 'card') return waitForHeaders(key);
      const entry = active.get(key);
      if (!entry || entry.res.destroyed) {
        if (key !== 'card') diagnostic(key, operation,
          entry?.res.destroyed || seen.has(key) ? 'not-live-after-acceptance' : 'not-yet-accepted');
        return 409;
      }
      if (key === 'card') {
        if (entry.phase !== 'first' || operation !== 'finish') return 409;
        entry.phase = 'complete';
        await record({kind:'native-card-progress', phase:'released'});
        await record({kind:'native-card', format:'pinned-harness-table'});
        resEndCard(entry.res);
        return 204;
      }
      if (operation === 'first' && entry.phase === 'waiting') {
        entry.phase = 'first';
        await record({kind:'motion', key, step:'first'});
        entry.res.write(delta('ORBIT'));
        return 204;
      }
      if (operation === 'finish' && entry.phase === 'first' && key.endsWith('-complete')) {
        entry.phase = 'complete';
        await record({kind:'motion', key, step:'finish'});
        entry.res.end(delta(' landed.')+'data: [DONE]\n\n');
        return 204;
      }
      return 409;
    },
    async close() {
      for (const fulfill of readinessWaiters.values()) fulfill();
      const pending = once(server, 'close');
      server.close(); server.closeAllConnections();
      await pending;
    }
  };
}
