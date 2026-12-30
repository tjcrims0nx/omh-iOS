// Test-fixture-only observation. Never grant trust, replay requests, change a
// response, or write diagnostic events into the acceptance journal.
export const RuntimeDiagnosticLimits = Object.freeze({tcpEvents: 64, tlsEvents: 64, catalogRequests: 32, sessionRequests: 16, chatRequests: 16});

function tlsCategory(error) {
  switch (error?.code) {
    case 'ERR_TLS_HANDSHAKE_TIMEOUT': return 'handshake-timeout';
    case 'ECONNRESET': case 'EPIPE': return 'peer-closed';
    case 'ERR_SSL_TLSV1_ALERT_UNKNOWN_CA':
    case 'ERR_SSL_SSLV3_ALERT_BAD_CERTIFICATE':
    case 'ERR_SSL_SSLV3_ALERT_CERTIFICATE_UNKNOWN': return 'certificate-alert';
    case 'ERR_SSL_WRONG_VERSION_NUMBER':
    case 'ERR_SSL_UNSUPPORTED_PROTOCOL': return 'protocol';
    default: return 'other';
  }
}

export function attachRuntimeDiagnostics(server, {
  report = event => console.log('Runtime transport:', JSON.stringify(event)),
} = {}) {
  let tcpEvents = 0, tlsEvents = 0, tcpCapped = false, tlsCapped = false;
  const requestCounts = {catalog: 0, session: 0, chat: 0};
  const requestCapped = new Set();
  const requestLimits = {catalog: RuntimeDiagnosticLimits.catalogRequests,
    session: RuntimeDiagnosticLimits.sessionRequests, chat: RuntimeDiagnosticLimits.chatRequests};
  const connectionIDs = new WeakMap();
  // Fixed generated fields only. Diagnostics must not affect server behavior
  // if the report sink itself fails (e.g. a broken log consumer).
  function emit(fields) {
    try { report({at: new Date().toISOString(), ...fields}); } catch { /* diagnostic only */ }
  }
  function nextTLS() {
    if (tlsEvents < RuntimeDiagnosticLimits.tlsEvents) return ++tlsEvents;
    if (!tlsCapped) {
      tlsCapped = true;
      emit({kind: 'tls', phase: 'limit-reached'});
    }
    return null;
  }
  // Record a fixed TCP-accept category before negotiation. Raw sockets and
  // TLS sockets are deliberately not associated by addresses or port numbers.
  // This distinguishes no TCP acceptance from a stalled handshake without
  // inspecting endpoint names, TLS data, credentials or user content.
  server.on('connection', () => {
    if (tcpEvents < RuntimeDiagnosticLimits.tcpEvents) {
      emit({kind: 'tcp', phase: 'accepted', sequence: ++tcpEvents});
    } else if (!tcpCapped) {
      tcpCapped = true;
      emit({kind: 'tcp', phase: 'limit-reached'});
    }
  });
  server.on('secureConnection', socket => {
    const sequence = nextTLS();
    if (sequence == null) return;
    connectionIDs.set(socket, sequence);
    emit({kind: 'tls', phase: 'established', sequence});
  });
  server.on('tlsClientError', error => {
    const sequence = nextTLS();
    if (sequence != null) emit({kind: 'tls', phase: 'error', sequence, category: tlsCategory(error)});
  });

  // Three exact fixture routes distinguish catalog, pre-chat CSRF session,
  // and streaming POST. A query, other method or path is never observed.
  // Do not attach a body listener. Prepend to observe immediate auth errors.
  server.prependListener('request', (req, res) => {
    const kind = req.method === 'GET' && req.url === '/api/chat' ? 'catalog'
      : req.method === 'GET' && req.url === '/api/session' ? 'session'
      : req.method === 'POST' && req.url === '/api/chat' ? 'chat' : null;
    if (kind === null) return;
    if (requestCounts[kind] >= requestLimits[kind]) {
      if (!requestCapped.has(kind)) {
        requestCapped.add(kind);
        emit({kind, phase: 'limit-reached'});
      }
      return;
    }
    const sequence = ++requestCounts[kind];
    const started = performance.now();
    const connection = connectionIDs.get(req.socket) ?? null;
    const authorizationPresent = Boolean(req.headers.authorization);
    const emitPhase = (phase, extra = {}) => emit({
      kind, sequence, connection, phase,
      // Existing journal already records presence; never retain the value.
      authorizationPresent,
      elapsedMs: Math.max(0, Math.round(performance.now() - started)), ...extra,
    });
    let terminal = false;
    res.once('finish', () => {
      if (terminal) return;
      terminal = true;
      // Node finish means its response has been handed off for transmission,
      // not that the simulator's client actually received it.
      const status = Number.isInteger(res.statusCode) && res.statusCode >= 100 && res.statusCode <= 599
        ? res.statusCode : null;
      emitPhase('finished', {status});
    });
    res.once('close', () => {
      if (terminal || res.writableFinished) return;
      terminal = true;
      emitPhase('closed-before-finish');
    });
    emitPhase('received');
  });
}
