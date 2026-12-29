// Test-fixture-only observation. Never grant trust, replay requests, change a
// response, or write diagnostic events into the acceptance journal.
export const RuntimeDiagnosticLimits = Object.freeze({tlsEvents: 64, catalogRequests: 32});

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
  let tlsEvents = 0, catalogRequests = 0, tlsCapped = false, catalogCapped = false;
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

  // The startup catalog transaction is a GET to this exact path. A query
  // string, another path, or POST chat content must not broaden observation.
  // Prepend so the observer sees even an immediate authentication rejection.
  server.prependListener('request', (req, res) => {
    if (req.method !== 'GET' || req.url !== '/api/chat') return;
    if (catalogRequests >= RuntimeDiagnosticLimits.catalogRequests) {
      if (!catalogCapped) {
        catalogCapped = true;
        emit({kind: 'catalog', phase: 'limit-reached'});
      }
      return;
    }
    const sequence = ++catalogRequests;
    const started = performance.now();
    const connection = connectionIDs.get(req.socket) ?? null;
    const authorizationPresent = Boolean(req.headers.authorization);
    const emitPhase = (phase, extra = {}) => emit({
      kind: 'catalog', sequence, connection, phase,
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
