// Isolated loopback upstream for deterministic lifecycle tests. The app still calls
// the pinned Harness through its normal authenticated TLS companion and CSRF flow.
import {createServer} from 'node:http';
import {once} from 'node:events';

export async function startNativeMotionFixture(record) {
  const active = new Map(), seen = new Set(), cancelled = new Set();
  const cases = new Map(['full','reduced'].flatMap(mode => [
    ['Motion proof ' + mode, mode + '-complete'], ['Stop proof ' + mode, mode + '-stop']
  ]));
  const server = createServer(async (req, res) => {
    try {
      if (req.url !== '/v1/chat/completions' || req.method !== 'POST' || req.headers.authorization) {
        res.writeHead(403).end(); return;
      }
      const chunks = []; let length = 0;
      for await (const chunk of req) {
        if ((length += chunk.length) > 22000) { res.writeHead(413).end(); return; }
        chunks.push(chunk);
      }
      const body = JSON.parse(Buffer.concat(chunks).toString());
      const prompt = body.messages?.at(-1)?.content;
      if (prompt === 'Native card proof' && !seen.has('card') && body.stream === true && body.model === 'native-motion-fixture') {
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
      if (!key || seen.has(key) || body.stream !== true || body.model !== 'native-motion-fixture') {
        res.writeHead(400).end(); return;
      }
      seen.add(key);
      const entry = {res, phase:'waiting'};
      active.set(key, entry);
      const timer = setTimeout(() => res.destroy(), 90_000);
      timer.unref();
      res.once('close', () => {
        clearTimeout(timer);
        active.delete(key);
        if (!res.writableEnded && entry.phase === 'first' && key.endsWith('-stop')) {
          cancelled.add(key);
          void record({kind:'motion', key, step:'cancelled'});
        }
      });
      await record({kind:'motion', key, step:'accepted'});
      res.writeHead(200, {'Content-Type':'text/event-stream','Cache-Control':'no-store'});
      res.flushHeaders();
    } catch { res.destroy(); }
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
      if (!entry || entry.res.destroyed) return 409;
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
      if (operation === 'finish' && entry.phase === 'first' && key.endsWith('-complete')) {
        entry.phase = 'complete';
        await record({kind:'motion', key, step:'finish'});
        entry.res.end(delta(' landed.')+'data: [DONE]\n\n');
        return 204;
      }
      return 409;
    },
    async close() {
      const pending = once(server, 'close');
      server.close(); server.closeAllConnections();
      await pending;
    }
  };
}
