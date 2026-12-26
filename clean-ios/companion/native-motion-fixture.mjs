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
  const active = new Map(), seen = new Set(), cancelled = new Set();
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
      const entry = {res, phase:'waiting'};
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
      entry.leaseExpired = () => isStop && stopClock.now() >= entry.deadline;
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
      else { const id = setTimeout(expire, STAGE_MS); id.unref(); disarm = () => clearTimeout(id); }
      res.once('close', () => {
        disarm();
        active.delete(key);
        if (!isStop || res.writableEnded) return;
        const step = closing ? 'shutdown' : (entry.phase === 'expired' || entry.leaseExpired()) ? 'expired'
          : entry.phase === 'armed' ? 'cancelled' : 'unarmed-close';
        // A "cancelled" receipt becomes observable only *after* journal persistence.
        void Promise.resolve(record({kind:'motion', key, step})).then(() => {
          if (step === 'cancelled') cancelled.add(key);
        });
      });
      await record({kind:'motion', key, step:'accepted'});
      res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
      res.flushHeaders();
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
      const entry = active.get(key);
      if (!entry || entry.res.destroyed || entry.leaseExpired?.()) return 409;
      if (key === 'card') {
        if (entry.phase !== 'first' || operation !== 'finish') return 409;
        entry.phase = 'complete';
        await record({kind:'native-card-progress', phase:'released'});
        await record({kind:'native-card', format:'pinned-harness-table'});
        resEndCard(entry.res);
        return 204;
      }
      if (operation === 'waiting') return entry.phase === 'waiting' ? 204 : 409;
      if (operation === 'first' && entry.phase === 'waiting') {
        entry.phase = 'first';
        await record({kind:'motion', key, step:'first'});
        entry.res.write(delta('ORBIT'));
        return 204;
      }
      if (operation === 'arm' && entry.phase === 'first' && key.endsWith('-stop')) {
        if (!entry.renew()) return 409;
        entry.phase = 'armed';
        await record({kind:'motion', key, step:'armed'});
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
      closing = true;
      const pending = once(server, 'close');
      server.close(); server.closeAllConnections();
      await pending;
    }
  };
}
